"""Compare reference faces with the archive and report live counters.

Machine contract (the Swift UI parses it — do not change without updating FaceSearchView.swift):
  LOAD <n_files>
  SCAN <files_read> <files_total> <strong_images> <strong_videos> <candidates_images> <candidates_videos>   (repeated)
  RESULT_DIR=<path>                                                                                          (with --json)
"""
import os
import sys
import time

import numpy as np

from . import config
from .engine import faces_in
from .media import fit_image


class QueryError(Exception):
    pass


def reference_embeddings(paths, pick=0, log=print):
    """1–5 reference photos → (n, 128) array. The largest face of each photo is used (`pick` chooses another)."""
    import cv2
    embs = []
    for p in paths:
        img = cv2.imread(p)
        if img is None:
            raise QueryError("تعذّر قراءة الصورة المرجعية: " + p)
        fs = sorted(faces_in(fit_image(img, 1600)), key=lambda f: f.w * f.h, reverse=True)
        if not fs:
            raise QueryError("لا يوجد وجه واضح في: " + p)
        if len(fs) > 1:
            log("⚠︎ %s فيها %d وجوه — اخترت الأكبر (غيّر بـ --pick)" % (os.path.basename(p), len(fs)))
        embs.append(fs[min(pick, len(fs) - 1)].emb)
    return np.stack(embs)


def kind_sql(kinds, alias="fi."):
    if kinds not in ("image", "video"):
        return ""
    return " WHERE %skind='%s'" % (alias, kinds)


def search_archive(db, refs, kinds="all", mode="max", strong=config.STRONG, min_score=config.PROBABLE, log=print, chunk=4000):
    """Stream the archive in chunks (so counters move while it works) → list of per-file results, best first.
    Each result: {path, kind, score, hits[(t_ms,score,x,y,w,h,face_id)], tier, face_id, segments(video)}."""
    fids = np.array([r[0] for r in db.execute("SELECT id FROM files" + kind_sql(kinds, "") + " ORDER BY id")], dtype=np.int64)
    if len(fids) == 0:
        raise QueryError("الفهرس فارغ لهذا النوع — شغّل index أولاً")
    log("LOAD %d" % len(fids))
    cur = db.execute("SELECT f.id,f.file_id,f.t_ms,f.x,f.y,f.w,f.h,f.emb,fi.path,fi.kind FROM faces f JOIN files fi ON fi.id=f.file_id"
                     + kind_sql(kinds) + " ORDER BY f.file_id")
    rows, parts, strong_f, cand_f, t_last = [], [], {}, {}, 0.0
    mean = refs.mean(axis=0)
    mean = mean / np.linalg.norm(mean)
    count = lambda d, kd: sum(1 for v in d.values() if v == kd)

    def counters(done):
        log("SCAN %d %d %d %d %d %d" % (done, len(fids), count(strong_f, "image"), count(strong_f, "video"), count(cand_f, "image"), count(cand_f, "video")))

    while True:
        part = cur.fetchmany(chunk)
        if not part:
            break
        E = np.frombuffer(b"".join(r[7] for r in part), np.float32).reshape(len(part), config.EMB_DIM)
        sc = (E @ refs.T).max(axis=1) if mode == "max" else E @ mean
        parts.append(sc.astype(np.float32))
        rows += [(r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[8], r[9]) for r in part]
        for k in np.nonzero(sc >= config.CANDIDATE)[0]:
            r = part[k]
            cand_f[r[1]] = r[9]
            if sc[k] >= strong:
                strong_f[r[1]] = r[9]
        if time.time() - t_last > 0.1:
            t_last = time.time()
            counters(int(np.searchsorted(fids, part[-1][1], side="right")))
    counters(len(fids))
    if not rows:
        raise QueryError("لا توجد وجوه في الفهرس لهذا النوع")
    best = np.concatenate(parts)
    files = {}
    for i in np.nonzero(best >= min_score)[0]:
        r = rows[i]
        sc = float(best[i])
        f = files.setdefault(r[1], {"path": r[7], "kind": r[8], "score": 0.0, "hits": []})
        f["score"] = max(f["score"], sc)
        f["hits"].append((r[2], sc, r[3], r[4], r[5], r[6], r[0]))
    res = sorted(files.values(), key=lambda f: -f["score"])
    for f in res:
        f["tier"] = "قوي" if f["score"] >= strong else "مرشّح"
        f["face_id"] = max(f["hits"], key=lambda h: h[1])[6]
        if f["kind"] == "video":                             # merge hits within 3 s into segments [start_ms, end_ms, best]
            segs = []
            for t, sc, *_ in sorted(f["hits"], key=lambda h: h[0]):
                if segs and t - segs[-1][1] <= 3000:
                    segs[-1][1] = t; segs[-1][2] = max(segs[-1][2], sc)
                else:
                    segs.append([t, t, sc])
            f["segments"] = segs
    return res, len(rows)


def embeddings_of_faces(db, face_ids):
    """Embeddings of already-indexed faces (the user's confirmed matches become extra references)."""
    out = []
    for i in face_ids:
        r = db.execute("SELECT emb FROM faces WHERE id=?", (int(i),)).fetchone()
        if r:
            out.append(np.frombuffer(r[0], np.float32))
    return np.stack(out) if out else None


def mark_online(res, limit):
    """A disk that is not connected stays searchable but cannot be opened: say so for the files we will show."""
    for f in res[:limit]:
        f["online"] = os.path.exists(f["path"])
