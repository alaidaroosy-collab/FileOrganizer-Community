import os
import unittest

import numpy as np

from helpers import Base, FakeEngine, make_image
from fsearch import config, db as dbm, indexer, query as q


def unit(seed, dim=128):
    v = np.random.default_rng(seed).normal(size=dim).astype(np.float32)
    return v / np.linalg.norm(v)


def with_cos(v, c, seed=5):
    """A unit vector whose cosine with v is exactly c (so tier boundaries are tested deterministically)."""
    o = np.random.default_rng(seed).normal(size=v.shape).astype(np.float32)
    o = o - float(o @ v) * v
    o = o / np.linalg.norm(o)
    return (c * v + np.sqrt(1 - c * c) * o).astype(np.float32)


def noisy(v, amount, seed=0):
    w = v + np.random.default_rng(seed).normal(scale=amount, size=v.shape).astype(np.float32)
    return w / np.linalg.norm(w)


class SearchTests(Base):
    """Archive built by hand so the expected ranking is known exactly."""

    def build(self):
        db = dbm.connect(self.db_path)
        self.person, self.other = unit(1), unit(2)
        rows = [  # path, kind, [(t_ms, embedding)]
            ("/x/strong.jpg", "image", [(0, noisy(self.person, 0.02, 1))]),
            ("/x/maybe.jpg", "image", [(0, with_cos(self.person, 0.47))]),
            ("/x/other.jpg", "image", [(0, self.other)]),
            ("/x/clip.mp4", "video", [(t, noisy(self.person, 0.02, t)) for t in (1000, 3000, 20000)] + [(8000, self.other)]),
            ("/x/noface.jpg", "image", []),
        ]
        for path, kind, faces in rows:
            db.execute("INSERT INTO files(path,size,mtime,kind,nfaces,status,scanned) VALUES(?,?,?,?,?,?,?)", (path, 1, 1, kind, len(faces), "ok", 1))
            fid = db.execute("SELECT id FROM files WHERE path=?", (path,)).fetchone()[0]
            db.executemany("INSERT INTO faces(file_id,t_ms,x,y,w,h,score,emb) VALUES(?,?,?,?,?,?,?,?)", [(fid, t, .1, .1, .2, .2, .9, e.tobytes()) for t, e in faces])
        db.commit()
        return db

    def search(self, db, refs, **kw):
        self.lines = []
        return q.search_archive(db, refs, log=self.lines.append, **kw)

    def test_ranking_tiers_and_other_person_excluded(self):
        db = self.build()
        res, _ = self.search(db, self.person[None, :])
        names = [os.path.basename(f["path"]) for f in res]
        self.assertEqual(set(names), {"strong.jpg", "maybe.jpg", "clip.mp4"})
        self.assertNotIn("other.jpg", names); self.assertNotIn("noface.jpg", names)
        by = {os.path.basename(f["path"]): f for f in res}
        self.assertEqual(by["strong.jpg"]["tier"], "قوي"); self.assertEqual(by["clip.mp4"]["tier"], "قوي")
        self.assertEqual(by["maybe.jpg"]["tier"], "مرشّح"); self.assertAlmostEqual(by["maybe.jpg"]["score"], 0.47, places=2)
        self.assertEqual(names[-1], "maybe.jpg", "best first")

    def test_kinds_filter(self):
        db = self.build()
        img, _ = self.search(db, self.person[None, :], kinds="image")
        vid, _ = self.search(db, self.person[None, :], kinds="video")
        self.assertTrue(all(f["kind"] == "image" for f in img)); self.assertTrue(all(f["kind"] == "video" for f in vid))
        self.assertEqual([os.path.basename(f["path"]) for f in vid], ["clip.mp4"])
        self.assertTrue(self.lines[0].startswith("LOAD 1"), self.lines[0])

    def test_video_hits_are_merged_into_time_segments(self):
        db = self.build()
        res, _ = self.search(db, self.person[None, :], kinds="video")
        segs = res[0]["segments"]
        self.assertEqual([(s[0], s[1]) for s in segs], [(1000, 3000), (20000, 20000)], "1 s and 3 s are one segment; 20 s is another")

    def test_live_counters_follow_the_contract_and_end_at_the_total(self):
        db = self.build()
        self.search(db, self.person[None, :], chunk=2)
        scans = [l.split() for l in self.lines if l.startswith("SCAN")]
        self.assertTrue(scans and all(len(p) == 7 for p in scans))
        done = [int(p[1]) for p in scans]
        self.assertEqual(done, sorted(done)); self.assertEqual(done[-1], int(scans[-1][2]), "ends at the total number of files")
        self.assertEqual([int(v) for v in scans[-1][3:]], [1, 1, 2, 1], "strong img/vid, candidates img/vid (maybe.jpg is a candidate only)")

    def test_confirmed_faces_become_extra_references(self):
        db = self.build()
        fid = db.execute("SELECT f.id FROM faces f JOIN files fi ON fi.id=f.file_id WHERE fi.path='/x/maybe.jpg'").fetchone()[0]
        extra = q.embeddings_of_faces(db, [fid]); self.assertEqual(extra.shape, (1, 128))
        base, _ = self.search(db, self.person[None, :]); better, _ = self.search(db, np.vstack([self.person[None, :], extra]))
        score = lambda res: {os.path.basename(f["path"]): f["score"] for f in res}["maybe.jpg"]
        self.assertGreaterEqual(score(better), score(base)); self.assertAlmostEqual(score(better), 1.0, places=3)

    def test_mean_mode_and_loose_threshold(self):
        db = self.build()
        res, _ = self.search(db, np.vstack([unit(1)[None, :], unit(3)[None, :]]), mode="mean")
        self.assertIsInstance(res, list)
        loose, _ = self.search(db, self.person[None, :], min_score=-1)
        strict, _ = self.search(db, self.person[None, :])
        self.assertGreater(len(loose), len(strict))

    def test_empty_archive_and_kind_without_faces_give_clear_errors(self):
        db = dbm.connect(self.db_path)
        with self.assertRaises(q.QueryError): self.search(db, unit(1)[None, :])
        db.execute("INSERT INTO files(path,size,mtime,kind,nfaces,status,scanned) VALUES('/x/a.jpg',1,1,'image',0,'ok',1)"); db.commit()
        with self.assertRaises(q.QueryError): self.search(db, unit(1)[None, :])

    def test_offline_files_are_flagged(self):
        res = [{"path": "/definitely/not/here.jpg"}, {"path": os.path.abspath(__file__)}]
        q.mark_online(res, 10)
        self.assertEqual([r["online"] for r in res], [False, True])


class EndToEndWithFakeEngine(Base):
    def test_index_then_query_finds_the_same_picture_not_the_others(self):
        make_image(os.path.join(self.tree, "a.jpg"), 1); make_image(os.path.join(self.tree, "b", "a-again.jpg"), 1, noise=3)
        make_image(os.path.join(self.tree, "c.jpg"), 2); make_image(os.path.join(self.tree, "d.jpg"), 3)
        self.index()
        ref = FakeEngine().faces(__import__("cv2").imread(os.path.join(self.tree, "a.jpg")))[0].emb
        res, _ = q.search_archive(self.db(), ref[None, :], log=lambda s: None)
        self.assertEqual({os.path.basename(f["path"]) for f in res}, {"a.jpg", "a-again.jpg"})


if __name__ == "__main__":
    unittest.main()
