"""Incremental archive update.

Goal: read each photo/video ONCE. Afterwards only what is new or changed is read, automatically:
  * a folder whose modification time is unchanged is not listed again (it cannot have gained/lost/renamed a file);
  * a file that was moved or renamed keeps its faces (size + mtime + extension, when unique);
  * a byte-identical copy (backup on another disk) takes the faces of the original — one is read, the rest are cloned;
  * a file that disappeared leaves the archive (but an unreadable/empty-looking folder deletes nothing).
Correctness rules (each one fixes a bug found in review):
  * folders are remembered only after a COMPLETE run (all kinds, no --limit, not interrupted, no failed file inside);
  * size/mtime stored for a file are those seen BEFORE it was read (a file edited meanwhile is re-read next time);
  * the quick signature is cleared whenever a file is re-read, and copies are proven by hashing (whole file ≤16 MB, else 5 samples).
"""
import hashlib
import json
import multiprocessing as mp
import os
import time
from dataclasses import dataclass, field

from . import config, db as dbm
from .engine import get_engine, init_engine
from .media import scan_media

OK_STATUSES = ("ok", "no-frames")


@dataclass
class Options:
    roots: list = field(default_factory=list)
    workers: int = 4              # 0 = in this process (used by tests)
    kinds: str = "all"            # all | image | video
    video_step: float = config.VIDEO_STEP_SECONDS
    max_frames: int = config.VIDEO_MAX_FRAMES
    min_bytes: int = 20_000
    limit: int = 0
    rescan: bool = False          # re-read every file
    full: bool = False            # re-list every folder (weekly safety check)
    clone: bool = True            # reuse faces of identical copies

    @property
    def complete(self):           # a run that may mark folders as fully scanned
        return self.kinds == "all" and not self.limit


# ------------------------------------------------------------------ worker (runs in a pool process)
def worker(task):
    """task = (path, kind, step, max_frames, ...) → (path, [(t_ms,x,y,w,h,score,emb_bytes)], status)"""
    path, kind, step, max_frames = task[:4]
    try:
        faces, status = scan_media(path, kind, step, max_frames)
    except Exception as e:                                  # one bad file never stops a run
        return path, [], "error:%s" % str(e)[:80]
    if faces is None:
        return path, [], status
    return path, [(t, x, y, w, h, sc, emb.tobytes()) for (t, x, y, w, h, sc, emb) in faces], status


# ------------------------------------------------------------------ change detection
def scan_changes(db, roots, o, listdir=os.scandir):
    """→ dict(tasks, removed, new_dirs, vanished, stats). Never touches the database."""
    known = {p: (i, s, m, st) for i, p, s, m, st in db.execute("SELECT id,path,size,mtime,status FROM files")}
    by_dir = {}
    for p in known:
        by_dir.setdefault(os.path.dirname(p), []).append(p)
    use_dirs = not (o.full or o.rescan) and dbm.get_meta(db, "dirs_min_bytes") == str(o.min_bytes)
    dirs = {p: (m, json.loads(sub)) for p, m, sub in db.execute("SELECT path,mtime,subdirs FROM dirs")} if use_dirs else {}
    tasks, removed, new_dirs, vanished = [], [], [], []
    stats = {"media": 0, "skipped": 0, "dirs": 0, "dirs_skipped": 0, "unreadable": []}
    stack = list(roots)
    while stack:
        d = stack.pop()
        try:
            st = os.stat(d)
        except OSError:
            continue
        stats["dirs"] += 1
        row = dirs.get(d)
        if row and abs(row[0] - st.st_mtime) < 0.001:
            stats["dirs_skipped"] += 1
            stack += [os.path.join(d, x) for x in row[1]]
            continue
        try:
            entries = list(listdir(d))
        except OSError:
            stats["unreadable"].append(d)                    # never treat an unreadable folder as empty
            continue
        subs, present = [], set()
        for e in entries:
            n = e.name
            try:
                is_dir = e.is_dir(follow_symlinks=False)
            except OSError:
                continue
            if is_dir:
                if n in config.SKIP_DIRS or n.startswith("."):
                    continue
                subs.append(n)
                continue
            kind = config.media_kind(n)
            if not kind:
                continue
            path = os.path.join(d, n)
            present.add(path)
            stats["media"] += 1
            if o.kinds != "all" and kind != o.kinds:
                continue
            try:
                fs = os.stat(path)
            except OSError:
                continue
            k = known.get(path)
            if k and k[1] == fs.st_size and abs(k[2] - fs.st_mtime) < 1 and k[3] in OK_STATUSES and not o.rescan:
                stats["skipped"] += 1
                continue
            if fs.st_size < o.min_bytes:
                continue
            tasks.append((path, kind, o.video_step, o.max_frames, fs.st_size, fs.st_mtime))      # size/mtime as seen BEFORE reading
        gone = [p for p in by_dir.get(d, []) if p not in present]
        if gone and not present and len(gone) >= 5:          # a listing that suddenly shows nothing is suspicious (share dropped?)
            stats["unreadable"].append(d + " (فارغ فجأة — لم يُحذف شيء)")
        else:
            removed += [(known[p][0], p, known[p][1], known[p][2]) for p in gone]
        if row:
            vanished += [os.path.join(d, x) for x in set(row[1]) - set(subs)]
        new_dirs.append((d, st.st_mtime, json.dumps(subs)))
        stack += [os.path.join(d, x) for x in subs]
    for v in vanished:                                       # whole folders that disappeared
        pre = v + "/"
        removed += [(known[p][0], p, known[p][1], known[p][2]) for p in known if p.startswith(pre)]
    return {"tasks": tasks, "removed": removed, "new_dirs": new_dirs, "vanished": vanished, "stats": stats}


def reuse_moved(db, tasks, removed):
    """A 'new' file that is really a removed file under another name/place keeps its faces: just update the path."""
    key = lambda p, size, mt: (size, int(mt), p.rsplit(".", 1)[-1].lower() if "." in p else "")
    gone, fresh = {}, {}
    for fid, p, size, mt in removed:
        gone.setdefault(key(p, size, mt), []).append((fid, p))
    for t in tasks:
        fresh.setdefault(key(t[0], t[4], t[5]), []).append(t)
    moved, used_paths, used_ids = 0, set(), set()
    for k, ts in fresh.items():
        if len(ts) == 1 and len(gone.get(k, [])) == 1:
            fid = gone[k][0][0]
            try:
                db.execute("UPDATE files SET path=?, scanned=? WHERE id=?", (ts[0][0], time.time(), fid))
            except Exception:
                continue
            moved += 1; used_paths.add(ts[0][0]); used_ids.add(fid)
    return ([t for t in tasks if t[0] not in used_paths], [r for r in removed if r[0] not in used_ids], moved)


# ------------------------------------------------------------------ identical copies
def quick_sig(path, size):
    """Content signature used to recognise a byte-identical copy: whole file up to 16 MB, else size + 5 samples of 1 MB."""
    h = hashlib.sha256()
    h.update(str(size).encode())
    ch = 1 << 20
    try:
        with open(path, "rb") as fh:
            if size <= config.FULL_HASH_UP_TO:
                for block in iter(lambda: fh.read(ch), b""):
                    h.update(block)
            else:
                for off in (0, size // 4, size // 2, (3 * size) // 4, size - ch):
                    fh.seek(off)
                    h.update(fh.read(ch))
    except OSError:
        return None
    return h.hexdigest()


def clone_faces(db, src_id, path, size, mtime, sig):
    old = db.execute("SELECT kind,nfaces,status FROM files WHERE id=?", (src_id,)).fetchone()
    db.execute("DELETE FROM faces WHERE file_id=(SELECT id FROM files WHERE path=?)", (path,))
    now = time.time()
    db.execute("INSERT INTO files(path,size,mtime,kind,nfaces,status,scanned,sig) VALUES(?,?,?,?,?,?,?,?) "
               "ON CONFLICT(path) DO UPDATE SET size=?,mtime=?,kind=?,nfaces=?,status=?,scanned=?,sig=?",
               (path, size, mtime, old[0], old[1], old[2], now, sig, size, mtime, old[0], old[1], old[2], now, sig))
    nid = db.execute("SELECT id FROM files WHERE path=?", (path,)).fetchone()[0]
    db.execute("INSERT INTO faces(file_id,t_ms,x,y,w,h,score,emb) SELECT ?,t_ms,x,y,w,h,score,emb FROM faces WHERE file_id=?", (nid, src_id))
    return nid


def reuse_identical(db, tasks):
    """→ (tasks still to read, copies cloned from the archive, deferred clones of originals in this same batch).
    Pre-filter: only files that share a size with something else are even looked at."""
    by_size = {}
    for fid, p, sz, mt, sig in db.execute("SELECT id,path,size,mtime,sig FROM files WHERE status='ok'"):
        by_size.setdefault(sz, []).append([fid, p, mt, sig])
    in_batch = {}
    for t in tasks:
        in_batch.setdefault(t[4], []).append(t)
    cloned, rest, deferred, seen = 0, [], [], {}
    for t in tasks:
        path, size, mtime = t[0], t[4], t[5]
        cands = by_size.get(size, [])
        if not cands and len(in_batch.get(size, [])) < 2:
            rest.append(t)
            continue
        sig = quick_sig(path, size)
        match = None
        for c in cands:
            if c[3] is None:                                 # compute lazily, and only if the file is still what was scanned
                try:
                    cs = os.stat(c[1])
                except OSError:
                    continue
                if cs.st_size != size or abs(cs.st_mtime - c[2]) >= 1:
                    continue
                c[3] = quick_sig(c[1], size)
                db.execute("UPDATE files SET sig=? WHERE id=?", (c[3], c[0]))
            if sig and c[3] == sig and c[1] != path:
                match = c
                break
        if match:
            nid = clone_faces(db, match[0], path, size, mtime, sig)
            by_size.setdefault(size, []).append([nid, path, mtime, sig]); cloned += 1
            continue
        if sig and (size, sig) in seen:                      # same batch: clone after the first one is read
            deferred.append((path, seen[(size, sig)], size, mtime, sig))
            continue
        if sig:
            seen[(size, sig)] = path
        rest.append(t)
    return rest, cloned, deferred


def finish_deferred(db, deferred):
    """Copies found inside the same batch take the faces of the original that was just read → (cloned, failed paths)."""
    n, failed = 0, []
    for path, orig, size, mtime, sig in deferred:
        r = db.execute("SELECT id,status FROM files WHERE path=?", (orig,)).fetchone()
        if r and r[1] == "ok":
            clone_faces(db, r[0], path, size, mtime, sig); n += 1
        else:
            failed.append(path)
    db.commit()
    return n, failed


# ------------------------------------------------------------------ the run
def _record(db, path, kind, size, mtime, faces, status):
    db.execute("DELETE FROM faces WHERE file_id=(SELECT id FROM files WHERE path=?)", (path,))
    now = time.time()
    db.execute("INSERT INTO files(path,size,mtime,kind,nfaces,status,scanned,sig) VALUES(?,?,?,?,?,?,?,NULL) "
               "ON CONFLICT(path) DO UPDATE SET size=?,mtime=?,kind=?,nfaces=?,status=?,scanned=?,sig=NULL",
               (path, size, mtime, kind, len(faces), status, now, size, mtime, kind, len(faces), status, now))
    fid = db.execute("SELECT id FROM files WHERE path=?", (path,)).fetchone()[0]
    db.executemany("INSERT INTO faces(file_id,t_ms,x,y,w,h,score,emb) VALUES(?,?,?,?,?,?,?,?)", [(fid,) + tuple(f) for f in faces])


def run_index(o, db_path, log=print):
    """Update the archive. Returns a summary dict. Raises dbm.LockedError / dbm.ModelMismatch."""
    lock = dbm.acquire_lock(db_path)                         # one run at a time; released when this function ends
    db = dbm.connect(db_path)
    try:
        return _run(o, db, log)
    finally:
        db.close()
        lock.close()


def _run(o, db, log):
    dbm.check_model(db, get_engine().model_id if o.workers == 0 else config.MODEL_ID)
    roots = [os.path.abspath(r) for r in o.roots]
    log("• المجلدات: " + " | ".join(roots))
    t0 = time.time()
    ch = scan_changes(db, roots, o)
    tasks, removed, new_dirs, vanished, st_ = ch["tasks"], ch["removed"], ch["new_dirs"], ch["vanished"], ch["stats"]
    tasks, removed, moved = reuse_moved(db, tasks, removed)
    deferred, copies = [], 0
    if o.clone:
        tasks, copies, deferred = reuse_identical(db, tasks)
    if o.limit:
        tasks = tasks[:o.limit]
    for fid, *_ in removed:
        db.execute("DELETE FROM faces WHERE file_id=?", (fid,)); db.execute("DELETE FROM files WHERE id=?", (fid,))
    for v in vanished:
        db.execute("DELETE FROM dirs WHERE path=? OR path LIKE ?", (v, v + "/%"))
    db.commit()
    log("• مجلدات: %d (لم تتغير: %d) | ملفات وسائط جديدة أو متغيرة: %d | نُقلت/أُعيدت تسميتها وحُفظت بصماتها: %d | حُذفت من الأرشيف: %d | نسخ متطابقة أخذت بصمات نسخها الأصلية: %d"
        % (st_["dirs"], st_["dirs_skipped"], len(tasks), moved, len(removed), copies))
    for u in st_["unreadable"][:5]:
        log("⚠︎ تعذّرت قراءة: " + u)
    log("• للفحص الآن: %d ملف  (جرد في %.0f ث)" % (len(tasks), time.time() - t0))
    summary = {"tasks": len(tasks), "moved": moved, "removed": len(removed), "copies": copies, "done": 0, "faces": 0, "failed": 0, "interrupted": False}

    failed_dirs = set()

    def finish(interrupted):
        n, failed = finish_deferred(db, deferred)
        if n:
            log("• نسخ متطابقة داخل نفس الدفعة أخذت بصمات الأصل: %d" % n)
        failed_dirs.update(os.path.dirname(p) for p in failed)
        if o.complete and not interrupted:                   # remember folders only after a complete, clean run
            save = [d for d in new_dirs if d[0] not in failed_dirs]
            db.executemany("INSERT OR REPLACE INTO dirs(path,mtime,subdirs) VALUES(?,?,?)", save)
            dbm.set_meta(db, "dirs_min_bytes", o.min_bytes)
        dbm.set_meta(db, "model_id", config.MODEL_ID if o.workers else get_engine().model_id)
        dbm.touch_last_update(db)
        db.commit()

    if not tasks:
        finish(False)
        log("✓ الأرشيف محدّث: لا ملفات جديدة")
        return summary

    tasks.sort(key=lambda t: (t[1] == "video", t[0]))        # photos first: progress is visible quickly, videos are slow
    expected = {t[0]: (t[1], t[4], t[5]) for t in tasks}
    done = faces_n = 0
    t0 = last = last_commit = time.time()
    pool = None
    if o.workers > 0:
        get_engine()                                         # fail fast (clear message) if the models are missing
        pool = mp.get_context("spawn").Pool(o.workers, initializer=init_engine)
        results = pool.imap_unordered(worker, tasks, chunksize=2)
    else:
        results = map(worker, tasks)
    try:
        for path, faces, status in results:
            kind, size, mtime = expected[path]
            _record(db, path, kind, size, mtime, faces, status)
            if status not in OK_STATUSES:
                failed_dirs.add(os.path.dirname(path)); summary["failed"] += 1
            done += 1; faces_n += len(faces)
            if done % 200 == 0 or time.time() - last_commit > 15:     # videos are slow: commit by time too (visible + safe)
                db.commit(); last_commit = time.time()
            if time.time() - last > 5:
                last = time.time(); r = done / (last - t0)
                log("  %d/%d ملف | %d وجه | %.1f ملف/ث | المتبقي ≈ %.0f دقيقة" % (done, len(tasks), faces_n, r, (len(tasks) - done) / max(r, 1e-9) / 60))
    except KeyboardInterrupt:
        summary["interrupted"] = True
        log("\n⏸ أُوقف — ما تم حفظه يبقى ويكمل من حيث توقف")
        if pool: pool.terminate()
    finally:
        db.commit()
        if pool: pool.close(); pool.join()
    summary.update(done=done, faces=faces_n)
    finish(summary["interrupted"])
    log("✓ انتهى: %d ملف، %d وجه في %.1f دقيقة. المجموع في الفهرس: %d وجه" % (done, faces_n, (time.time() - t0) / 60, db.execute("SELECT COUNT(*) FROM faces").fetchone()[0]))
    return summary
