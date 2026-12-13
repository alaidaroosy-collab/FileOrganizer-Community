import os
import shutil
import unittest

import numpy as np

from helpers import Base, FakeEngine, have_ffmpeg, make_image, make_video
from fsearch import config, db as dbm, indexer


class IncrementalTests(Base):
    def test_first_run_reads_everything_then_nothing(self):
        for i in range(4):
            make_image(os.path.join(self.tree, "A", "i%d.jpg" % i), i)
        s1 = self.index()
        self.assertEqual((s1["tasks"], s1["done"]), (4, 4))
        s2 = self.index()
        self.assertEqual(s2["tasks"], 0, "nothing changed → nothing is read")
        self.assertTrue(any("لم تتغير: 2" in l for l in self.logs), self.logs)      # root + A skipped

    def test_new_file_is_the_only_one_read(self):
        make_image(os.path.join(self.tree, "A", "a.jpg"), 1); self.index(); self.later()
        make_image(os.path.join(self.tree, "A", "b.jpg"), 2)
        self.assertEqual(self.index()["tasks"], 1)
        self.assertEqual(len(self.paths()), 2)

    def test_moved_and_renamed_file_keeps_its_faces(self):
        a = make_image(os.path.join(self.tree, "A", "a.jpg"), 1); make_image(os.path.join(self.tree, "B", "b.jpg"), 2); self.index(); self.later()
        new = os.path.join(self.tree, "B", "تمت إعادة التسمية.jpg"); os.rename(a, new)
        s = self.index()
        self.assertEqual((s["tasks"], s["moved"]), (0, 1))
        self.assertIn(new, self.paths()); self.assertNotIn(a, self.paths())
        self.assertEqual(self.db().execute("SELECT COUNT(*) FROM faces").fetchone()[0], 2, "faces were kept, not duplicated")

    def test_deleted_file_and_deleted_folder_leave_the_archive(self):
        make_image(os.path.join(self.tree, "A", "a.jpg"), 1); make_image(os.path.join(self.tree, "A", "a2.jpg"), 2)
        make_image(os.path.join(self.tree, "C", "c1.jpg"), 3); make_image(os.path.join(self.tree, "C", "c2.jpg"), 4); self.index(); self.later()
        os.remove(os.path.join(self.tree, "A", "a.jpg"))
        self.assertEqual(self.index()["removed"], 1); self.later()
        shutil.rmtree(os.path.join(self.tree, "C"))
        self.assertEqual(self.index()["removed"], 2)
        self.assertEqual(len(self.paths()), 1)
        self.assertEqual(self.db().execute("SELECT COUNT(*) FROM faces").fetchone()[0], 1, "no orphan faces")

    def test_unreadable_folder_is_not_treated_as_empty(self):
        for i in range(6):
            make_image(os.path.join(self.tree, "A", "i%d.jpg" % i), i)
        self.index(); self.later()
        d = os.path.join(self.tree, "A"); os.chmod(d, 0)
        try:
            s = self.index(full=True)
        finally:
            os.chmod(d, 0o755)
        self.assertEqual(s["removed"], 0); self.assertEqual(len(self.paths()), 6)

    def test_a_listing_that_suddenly_shows_nothing_deletes_nothing(self):
        for i in range(6):
            make_image(os.path.join(self.tree, "A", "i%d.jpg" % i), i)
        self.index()
        ch = indexer.scan_changes(self.db(), [os.path.join(self.tree, "A")], self.opts(full=True), listdir=lambda d: [])
        self.assertEqual(ch["removed"], [], "share dropped? delete nothing")
        self.assertTrue(any("فارغ فجأة" in u for u in ch["stats"]["unreadable"]))

    def test_our_own_output_folders_are_never_indexed(self):
        make_image(os.path.join(self.tree, "face-search-results", "x", "t.jpg"), 1)
        make_image(os.path.join(self.tree, "face-index", "t.jpg"), 2); make_image(os.path.join(self.tree, "ok.jpg"), 3)
        self.index()
        self.assertEqual(self.paths(), {os.path.join(self.tree, "ok.jpg")})


class BugFixTests(Base):
    """One test per bug found in review — each fails on the old implementation."""

    def test_partial_run_by_kind_does_not_mark_folders_as_done(self):
        if not have_ffmpeg(): self.skipTest("ffmpeg")
        make_image(os.path.join(self.tree, "A", "a.jpg"), 1); make_video(os.path.join(self.tree, "A", "v.mp4"))
        self.index(kinds="image")
        self.assertEqual(self.db().execute("SELECT COUNT(*) FROM dirs").fetchone()[0], 0)
        s = self.index()
        self.assertEqual(s["tasks"], 1, "the video must still be read afterwards")

    def test_limit_run_does_not_hide_the_files_it_skipped(self):
        for i in range(3):
            make_image(os.path.join(self.tree, "A", "i%d.jpg" % i), i)
        self.assertEqual(self.index(limit=1)["done"], 1)
        self.assertEqual(self.index()["tasks"], 2)

    def test_failed_file_is_retried_and_succeeds_once_fixed(self):
        bad = os.path.join(self.tree, "A", "broken.jpg"); os.makedirs(os.path.dirname(bad));
        with open(bad, "wb") as f: f.write(os.urandom(5000))
        make_image(os.path.join(self.tree, "A", "good.jpg"), 1)
        s = self.index(); self.assertEqual(s["failed"], 1)
        self.assertEqual(self.index()["tasks"], 1, "folder was not remembered, so the failed file is tried again")
        self.later(); make_image(bad, 2)
        self.assertEqual(self.index()["failed"], 0)
        self.assertEqual(self.db().execute("SELECT status FROM files WHERE path=?", (bad,)).fetchone()[0], "ok")

    def test_signature_is_cleared_when_a_file_is_read_again(self):
        a = make_image(os.path.join(self.tree, "A", "a.jpg"), 1); self.index()
        shutil.copy(a, os.path.join(self.tree, "B.jpg")); self.later(); self.index()       # copy → a's signature gets computed
        self.assertIsNotNone(self.db().execute("SELECT sig FROM files WHERE path=?", (a,)).fetchone()[0])
        self.later(); make_image(a, 9)                                                      # a becomes a different picture (in place:
        self.index(full=True)                                                               # folder mtime is unchanged → needs --full)
        self.assertIsNone(self.db().execute("SELECT sig FROM files WHERE path=?", (a,)).fetchone()[0], "stale signature would clone wrong faces")
        os.makedirs(os.path.join(self.tree, "C")); old = os.path.join(self.tree, "C", "old-content.jpg"); shutil.copy(os.path.join(self.tree, "B.jpg"), old)   # copy of a's OLD content
        self.index()
        e = {r[0]: np.frombuffer(r[1], np.float32) for r in self.db().execute("SELECT fi.path, f.emb FROM faces f JOIN files fi ON fi.id=f.file_id")}
        self.assertTrue(np.allclose(e[old], e[os.path.join(self.tree, "B.jpg")], atol=1e-5))
        self.assertFalse(np.allclose(e[old], e[a], atol=1e-3), "must not take the faces of the modified file")

    def test_size_and_mtime_are_those_seen_before_reading(self):
        p = make_image(os.path.join(self.tree, "A", "a.jpg"), 1)
        before = os.stat(p); orig = indexer.worker

        def edit_while_reading(task):                    # the file changes during the scan
            r = orig(task)
            make_image(p, 7, size=(500, 700))
            return r
        indexer.worker = edit_while_reading
        try:
            self.index()
        finally:
            indexer.worker = orig
        row = self.db().execute("SELECT size,mtime FROM files WHERE path=?", (p,)).fetchone()
        self.assertEqual(row[0], before.st_size); self.assertAlmostEqual(row[1], before.st_mtime, places=2)
        self.assertEqual(self.index(full=True)["tasks"], 1, "the edited file is read again next time")

    def test_changing_min_bytes_relists_folders(self):
        make_image(os.path.join(self.tree, "A", "a.jpg"), 1); self.index(min_bytes=1000)
        self.assertEqual(self.index(min_bytes=99_999_999)["tasks"], 0)
        self.assertTrue(any("لم تتغير: 0" in l for l in self.logs), "folders were listed again")


class CopyTests(Base):
    def test_identical_copies_in_one_batch_read_once(self):
        a = make_image(os.path.join(self.tree, "A", "a.jpg"), 1)
        for n in ("copy1.jpg", "copy2.jpg"):
            shutil.copy(a, os.path.join(self.tree, "B", n)) if os.path.isdir(os.path.join(self.tree, "B")) else (os.makedirs(os.path.join(self.tree, "B")), shutil.copy(a, os.path.join(self.tree, "B", n)))
        make_image(os.path.join(self.tree, "A", "other.jpg"), 2)
        s = self.index()
        self.assertEqual(s["tasks"], 2, "one of the three identical files + the other picture")
        self.assertEqual(len(self.paths()), 4)
        emb = [np.frombuffer(r[0], np.float32) for r in self.db().execute("SELECT f.emb FROM faces f JOIN files fi ON fi.id=f.file_id WHERE fi.path LIKE '%copy%' OR fi.path LIKE '%a.jpg'")]
        self.assertEqual(len(emb), 3); self.assertTrue(all(np.allclose(emb[0], e) for e in emb))

    def test_copy_of_an_archived_file_is_cloned_without_reading(self):
        a = make_image(os.path.join(self.tree, "A", "a.jpg"), 1); self.index(); self.later()
        os.makedirs(os.path.join(self.tree, "BACKUP")); shutil.copy(a, os.path.join(self.tree, "BACKUP", "a.jpg"))
        s = self.index()
        self.assertEqual((s["tasks"], s["copies"]), (0, 1))

    def test_same_size_different_content_is_not_a_copy(self):
        a = os.path.join(self.tree, "A", "a.bin.jpg"); b = os.path.join(self.tree, "A", "b.bin.jpg"); os.makedirs(os.path.dirname(a))
        data = bytearray(os.urandom(6000))
        with open(a, "wb") as f: f.write(data)
        data[3000] ^= 1
        with open(b, "wb") as f: f.write(data)                                               # one bit differs
        self.assertNotEqual(indexer.quick_sig(a, 6000), indexer.quick_sig(b, 6000), "small files are hashed whole")
        big1 = os.path.join(self.tree, "big1"); big2 = os.path.join(self.tree, "big2"); size = config.FULL_HASH_UP_TO + 5 * (1 << 20)
        with open(big1, "wb") as f: f.truncate(size)
        shutil.copy(big1, big2)
        self.assertEqual(indexer.quick_sig(big1, size), indexer.quick_sig(big2, size))
        with open(big2, "r+b") as f: f.seek(size // 4 + 100); f.write(b"x")
        self.assertNotEqual(indexer.quick_sig(big1, size), indexer.quick_sig(big2, size), "sampled signature sees a change in a sample")

    def test_no_clone_option_reads_every_copy(self):
        a = make_image(os.path.join(self.tree, "A", "a.jpg"), 1); os.makedirs(os.path.join(self.tree, "B")); shutil.copy(a, os.path.join(self.tree, "B", "c.jpg"))
        self.assertEqual(self.index(clone=False)["tasks"], 2)


class VideoTests(Base):
    def test_video_is_sampled_by_seeking(self):
        if not have_ffmpeg(): self.skipTest("ffmpeg")
        make_video(os.path.join(self.tree, "v.mp4"), seconds=12)
        self.index()
        ts = [r[0] for r in self.db().execute("SELECT t_ms FROM faces ORDER BY t_ms")]
        self.assertEqual(ts, [1000, 5000, 9000], "one frame every 4 s starting at 1 s")


if __name__ == "__main__":
    unittest.main()
