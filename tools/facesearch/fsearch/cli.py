"""Command line. The Swift UI runs these commands and reads their output (see query.py for the line contract)."""
import argparse
import datetime
import hashlib
import json
import os
import shutil
import sqlite3
import sys

from . import __version__, config, db as dbm, query as q, report, tagging


def emit(s):
    print(s, flush=True)


def _die(msg):
    sys.exit(msg)


# ------------------------------------------------------------------ index
def cmd_index(a):
    from .indexer import Options, run_index
    o = Options(roots=a.roots or config.default_roots(), workers=a.workers, kinds=a.kinds, video_step=a.video_step, max_frames=a.max_frames,
                min_bytes=a.min_bytes, limit=a.limit, rescan=a.rescan, full=a.full, clone=not a.no_clone)
    try:
        run_index(o, a.db, log=emit)
    except (dbm.LockedError, dbm.ModelMismatch, FileNotFoundError) as e:
        _die(str(e))


# ------------------------------------------------------------------ query
def cmd_query(a):
    min_score = config.LOOSE if a.loose else a.min
    if not os.path.exists(a.db):
        _die("لا يوجد أرشيف بعد — شغّل index أولاً")
    db = dbm.connect(a.db, readonly=True)
    have = dbm.get_meta(db, "model_id")
    if have and have != config.MODEL_ID:
        _die("الأرشيف مبني بنموذج «%s» والنموذج الحالي «%s»." % (have, config.MODEL_ID))
    try:
        refs = q.reference_embeddings(a.refs, a.pick, log=emit)
        extra = q.embeddings_of_faces(db, a.also_face) if a.also_face else None
        if extra is not None:
            import numpy as np
            refs = np.vstack([refs, extra])
        res, n_faces = q.search_archive(db, refs, a.kinds, a.mode, a.strong, min_score, log=emit)
    except q.QueryError as e:
        _die(str(e))
    q.mark_online(res, a.top)
    n_img = sum(1 for f in res if f["kind"] == "image")
    strong = sum(1 for f in res if f["tier"] == "قوي")
    emit("المرجع: %d صورة | فهرس: %d وجه في %d ملف" % (len(refs), n_faces, db.execute("SELECT COUNT(*) FROM files WHERE nfaces>0").fetchone()[0]))
    emit("النتائج: %d صورة + %d فيديو  (قوي ≥ %.2f: %d)" % (n_img, len(res) - n_img, a.strong, strong))
    if not res:
        return
    root = a.out or config.RESULTS_ROOT
    if not a.out and not config.project_root():
        _die("مسار مشروع FileOrganizer غير متاح — لا أكتب نتائج في أي مكان آخر")
    out = report.result_dir(root, a.name)
    report.write_report(out, a.name, res, a.top, a.strong)
    emit("التقرير: " + os.path.join(out, "index.html"))
    if a.json:
        emit("RESULT_DIR=" + out)


# ------------------------------------------------------------------ stats / maintenance
def cmd_stats(a):
    if os.path.exists(a.db):
        c = dbm.counts(dbm.connect(a.db, readonly=True))
    else:
        c = {"files": 0, "images": 0, "videos": 0, "faces": 0, "withFaces": 0, "lastUpdate": 0.0}
    if a.json:
        print(json.dumps(c))
        return
    bad = 0
    if os.path.exists(a.db):
        bad = dbm.connect(a.db, readonly=True).execute("SELECT COUNT(*) FROM files WHERE status NOT IN ('ok','no-frames')").fetchone()[0]
    for k, v in (("ملفات مفهرسة", c["files"]), ("صور", c["images"]), ("فيديو", c["videos"]), ("ملفات فيها وجوه", c["withFaces"]), ("وجوه", c["faces"]), ("ملفات تعذّرت", bad)):
        print("%-16s %s" % (k, v))
    print("قاعدة البيانات:", a.db, "(%.1f MB)" % (os.path.getsize(a.db) / 1e6 if os.path.exists(a.db) else 0))


def cmd_forget(a):
    if not a.yes:
        _die("هذا يحذف فهرس الوجوه كاملاً (بيانات حيوية). أضف --yes للتأكيد.")
    for suf in ("", "-wal", "-shm"):
        try:
            os.remove(a.db + suf)
        except OSError:
            pass
    print("حُذف الفهرس:", a.db)


def cmd_tag(a):
    only = set(json.load(open(a.paths_json, encoding="utf-8"))) if a.paths_json else None
    n = tagging.apply_tags(a.results, a.name, only, a.min, a.yes)
    print(("وُسم %d ملفاً بـ«%s»" if a.yes else "سيُوسم %d ملفاً بـ«%s» (أضف --yes للتنفيذ)") % (n, a.name))


def cmd_backup(a):
    if not os.path.exists(a.db):
        _die("لا يوجد أرشيف")
    dest = a.to or os.path.join(config.INDEX_DIR, "backups", "faces-%s.sqlite" % datetime.datetime.now().strftime("%Y%m%d-%H%M%S"))
    if not a.to and not config.project_root():
        _die("مسار المشروع غير متاح — لا أكتب نسخة احتياطية في مكان آخر")
    f, n = dbm.online_backup(a.db, dest)
    print("نسخة احتياطية متسقة: %s  (%d ملف، %d وجه، %.1f MB)" % (dest, f, n, os.path.getsize(dest) / 1e6))


def cmd_migrate_db(a):
    src, dst = a.source or config.LEGACY_DB, a.to or config.PROJECT_DB
    if not os.path.exists(src):
        _die("لا يوجد أرشيف قديم في: " + src)
    if os.path.exists(dst) and not a.force:
        _die("الوجهة موجودة: %s (استعمل --force لاستبدالها)" % dst)
    if not config.project_root() and not a.to:
        _die("مسار المشروع غير متاح")
    try:
        lk = dbm.acquire_lock(src)
    except dbm.LockedError:
        _die("فهرسة تعمل الآن على الأرشيف القديم — انتظر انتهاءها ثم أعد المحاولة.")
    before = dbm.counts(dbm.connect(src, readonly=True))
    f, n = dbm.online_backup(src, dst)
    after = dbm.counts(dbm.connect(dst, readonly=True))
    lk.close()
    ok = (before["files"], before["faces"]) == (after["files"], after["faces"])
    print("نُقل إلى: %s\n  قبل: %d ملف / %d وجه | بعد: %d ملف / %d وجه | %s" % (dst, before["files"], before["faces"], after["files"], after["faces"], "✓ متطابق" if ok else "✗ غير متطابق!"))
    print("الأرشيف القديم لم يُحذف: %s — انقله إلى سلة المهملات بعد التأكد (لا مسار آخر معتمد)." % src)
    if not ok:
        sys.exit(1)


def cmd_verify(a):
    db = dbm.connect(a.db, readonly=True)
    r = db.execute("PRAGMA integrity_check").fetchone()[0]
    print("سلامة الأرشيف:", r)
    sys.exit(0 if r == "ok" else 1)


def cmd_doctor(a):
    """Everything needed to run on a new Mac, in one command. Exit code 1 when something blocking is missing."""
    bad = []
    def line(ok, label, detail="", blocking=True):
        print("%s %s %s" % ("✓" if ok else ("✗" if blocking else "•"), label, detail))
        if not ok and blocking:
            bad.append(label)
    print("FO Face Search %s" % __version__)
    pr = config.project_root()
    line(bool(pr), "المشروع", config.PROJECT_ROOT + ("" if pr else "  ← مسار المشروع غير متاح"))
    sums = {}
    cs = os.path.join(config.PROJECT_ROOT, "models", "CHECKSUMS.txt")
    if os.path.exists(cs):
        with open(cs, encoding="utf-8") as fh:
            for l in fh:
                p = l.split()
                if len(p) == 2 and not l.startswith("#"):
                    sums[p[1]] = p[0]
    for fn in (config.DET_MODEL_FILE, config.REC_MODEL_FILE):
        p = os.path.join(config.MODELS_DIR, fn)
        if not os.path.exists(p):
            line(False, "نموذج " + fn, "غير موجود — scripts/fetch_models.sh")
            continue
        with open(p, "rb") as fh:
            h = hashlib.sha256(fh.read()).hexdigest()
        line(h == sums.get(fn), "نموذج " + fn, "SHA-256 " + ("مطابق" if h == sums.get(fn) else "لا يطابق CHECKSUMS.txt"))
    for mod in ("cv2", "numpy", "PIL"):
        try:
            m = __import__(mod)
            line(True, "python:" + mod, getattr(m, "__version__", ""), blocking=(mod != "PIL"))
        except Exception:
            line(False, "python:" + mod, "غير مثبّت (يلزم موافقتك قبل التثبيت)", blocking=(mod != "PIL"))
    for tool in ("ffmpeg", "sips"):
        line(bool(shutil.which(tool)), tool, shutil.which(tool) or "غير موجود", blocking=(tool == "ffmpeg"))
    line(True, "sqlite", sqlite3.sqlite_version)
    p = a.db
    if os.path.exists(p):
        db = dbm.connect(p, readonly=True)
        c = dbm.counts(db)
        line(True, "الأرشيف", "%s | %d ملف | %d وجه" % (p, c["files"], c["faces"]))
        line(dbm.get_meta(db, "model_id", config.MODEL_ID) == config.MODEL_ID, "نموذج الأرشيف", dbm.get_meta(db, "model_id", "(غير مسجّل)"))
        line(db.execute("PRAGMA quick_check").fetchone()[0] == "ok", "سلامة الأرشيف")
        line(p == config.PROJECT_DB, "موقع الأرشيف", "داخل المشروع" if p == config.PROJECT_DB else "قديم (%s) — شغّل migrate-db" % p, blocking=False)
    else:
        line(False, "الأرشيف", "غير موجود: " + p + " — شغّل index (أو migrate-db إن كان لك أرشيف قديم)", blocking=False)
    if pr:
        free = shutil.disk_usage(pr).free / 1e9
        line(free > 2, "مساحة القرص", "%.1f GB حرة" % free)
    print("\n" + ("جاهز." if not bad else "ينقص: " + "، ".join(bad)))
    sys.exit(1 if bad else 0)


# ------------------------------------------------------------------ parser
def build_parser():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--db", default=config.default_db())
    s = p.add_subparsers(dest="cmd", required=True)
    i = s.add_parser("index", help="read new/changed photos+videos into the archive (incremental)")
    i.add_argument("roots", nargs="*"); i.add_argument("--workers", type=int, default=max(2, (os.cpu_count() or 4) - 2))
    i.add_argument("--video-step", type=float, default=config.VIDEO_STEP_SECONDS); i.add_argument("--max-frames", type=int, default=config.VIDEO_MAX_FRAMES)
    i.add_argument("--kinds", choices=["all", "image", "video"], default="all"); i.add_argument("--min-bytes", type=int, default=20_000)
    i.add_argument("--limit", type=int, default=0); i.add_argument("--rescan", action="store_true", help="re-read every file")
    i.add_argument("--full", action="store_true", help="re-list every folder (weekly safety check)"); i.add_argument("--no-clone", action="store_true", help="do not reuse faces of identical copies")
    qq = s.add_parser("query", help="find a person in the archive")
    qq.add_argument("--refs", nargs="+", required=True); qq.add_argument("--name", required=True)
    qq.add_argument("--min", type=float, default=config.PROBABLE); qq.add_argument("--strong", type=float, default=config.STRONG)
    qq.add_argument("--mode", choices=["max", "mean"], default="max"); qq.add_argument("--pick", type=int, default=0)
    qq.add_argument("--top", type=int, default=400); qq.add_argument("--out", default=None); qq.add_argument("--also-face", nargs="*", default=[])
    qq.add_argument("--kinds", choices=["all", "image", "video"], default="all"); qq.add_argument("--loose", action="store_true"); qq.add_argument("--json", action="store_true")
    st = s.add_parser("stats"); st.add_argument("--json", action="store_true")
    f = s.add_parser("forget"); f.add_argument("--yes", action="store_true")
    t = s.add_parser("tag"); t.add_argument("--results", required=True); t.add_argument("--name", required=True)
    t.add_argument("--min", type=float, default=config.STRONG); t.add_argument("--yes", action="store_true"); t.add_argument("--paths-json")
    b = s.add_parser("backup", help="consistent copy of the archive (safe while indexing)"); b.add_argument("--to")
    m = s.add_parser("migrate-db", help="copy the archive from its old location into the project"); m.add_argument("--from", dest="source"); m.add_argument("--to"); m.add_argument("--force", action="store_true")
    s.add_parser("verify", help="full integrity check of the archive")
    s.add_parser("doctor", help="check that this Mac is ready")
    return p


COMMANDS = {"index": cmd_index, "query": cmd_query, "stats": cmd_stats, "forget": cmd_forget, "tag": cmd_tag,
            "backup": cmd_backup, "migrate-db": cmd_migrate_db, "verify": cmd_verify, "doctor": cmd_doctor}


def main(argv=None):
    a = build_parser().parse_args(argv)
    COMMANDS[a.cmd](a)
