import json
import os
import sqlite3
import sys
import tempfile
import unittest
from argparse import Namespace
from contextlib import redirect_stdout
from io import StringIO

import numpy as np

from helpers import Base, make_image
from fsearch import cli, config, db as dbm, report, tagging


class DbTests(Base):
    def test_schema_is_created_versioned_and_old_archives_are_upgraded(self):
        p = os.path.join(self.root, "old.sqlite"); c = sqlite3.connect(p)
        c.executescript("CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, size INTEGER, mtime REAL, kind TEXT, nfaces INTEGER, status TEXT, scanned REAL);"
                        "CREATE TABLE faces(id INTEGER PRIMARY KEY, file_id INTEGER, t_ms INTEGER, x REAL, y REAL, w REAL, h REAL, score REAL, emb BLOB);"
                        "CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);"); c.execute("INSERT INTO files VALUES(1,'/a',1,1,'image',0,'ok',1)"); c.commit(); c.close()
        db = dbm.connect(p)
        self.assertIn("sig", {r[1] for r in db.execute("PRAGMA table_info(files)")})
        self.assertEqual(dbm.get_meta(db, "schema_version"), str(config.SCHEMA_VERSION))
        self.assertEqual(db.execute("SELECT COUNT(*) FROM files").fetchone()[0], 1, "upgrade never drops data")
        db.close()

    def test_embeddings_of_different_models_are_never_mixed(self):
        db = dbm.connect(self.db_path); dbm.check_model(db, "model-a")
        dbm.check_model(db, "model-a")
        with self.assertRaises(dbm.ModelMismatch): dbm.check_model(db, "model-b")

    def test_only_one_index_run_at_a_time(self):
        first = dbm.acquire_lock(self.db_path)
        with self.assertRaises(dbm.LockedError): dbm.acquire_lock(self.db_path)
        first.close()
        dbm.acquire_lock(self.db_path).close()

    def test_online_backup_is_consistent_and_readonly_connect_works(self):
        db = dbm.connect(self.db_path); db.execute("INSERT INTO files(path,size,mtime,kind,nfaces,status,scanned) VALUES('/a',1,1,'image',1,'ok',1)")
        db.execute("INSERT INTO faces(file_id,t_ms,x,y,w,h,score,emb) VALUES(1,0,0,0,1,1,1,?)", (np.zeros(128, np.float32).tobytes(),)); db.commit()
        dest = os.path.join(self.root, "bk", "copy.sqlite")
        self.assertEqual(dbm.online_backup(self.db_path, dest), (1, 1))
        ro = dbm.connect(dest, readonly=True)
        self.assertEqual(dbm.counts(ro)["faces"], 1)
        with self.assertRaises(sqlite3.OperationalError): ro.execute("DELETE FROM files")


class CliTests(Base):
    def run_cmd(self, fn, **kw):
        out = StringIO()
        with redirect_stdout(out):
            try:
                fn(Namespace(**kw))
                code = 0
            except SystemExit as e:
                code = e.code if isinstance(e.code, int) else (print(e.code) or 1)
        return code, out.getvalue()

    def test_stats_json_on_a_missing_archive_is_all_zeros(self):
        code, out = self.run_cmd(cli.cmd_stats, db=os.path.join(self.root, "none.sqlite"), json=True)
        self.assertEqual(json.loads(out)["files"], 0)

    def test_migrate_copies_verifies_and_never_deletes_the_source(self):
        make_image(os.path.join(self.tree, "a.jpg"), 1); self.index()
        dst = os.path.join(self.root, "project", "faces.sqlite")
        code, out = self.run_cmd(cli.cmd_migrate_db, source=self.db_path, to=dst, force=False)
        self.assertEqual(code, 0, out); self.assertIn("✓ متطابق", out)
        self.assertTrue(os.path.exists(self.db_path), "source kept")
        code, out = self.run_cmd(cli.cmd_migrate_db, source=self.db_path, to=dst, force=False)
        self.assertNotEqual(code, 0, "refuses to overwrite an existing archive")

    def test_forget_requires_confirmation(self):
        make_image(os.path.join(self.tree, "a.jpg"), 1); self.index()
        code, _ = self.run_cmd(cli.cmd_forget, db=self.db_path, yes=False)
        self.assertNotEqual(code, 0); self.assertTrue(os.path.exists(self.db_path))

    def test_parser_knows_every_command(self):
        p = cli.build_parser()
        for cmd in ("index", "stats", "backup", "verify", "doctor"):
            self.assertEqual(p.parse_args([cmd]).cmd, cmd)
        a = p.parse_args(["query", "--refs", "a.jpg", "--name", "x", "--kinds", "video", "--json"])
        self.assertEqual((a.kinds, a.json, a.strong, a.min), ("video", True, config.STRONG, config.PROBABLE))


class ReportTests(Base):
    def test_report_files_and_html_escaping(self):
        res = [{"path": "/x/<b>a.jpg", "kind": "image", "score": 0.7, "tier": "قوي", "face_id": 1, "hits": [(0, .7, .1, .1, .2, .2, 1)]},
               {"path": "/x/v.mp4", "kind": "video", "score": 0.6, "tier": "قوي", "face_id": 2, "hits": [(0, .6, .1, .1, .2, .2, 2)], "segments": [[1000, 3000, .6]]}]
        out = os.path.join(self.root, "res"); report.write_report(out, "<script>x</script>", res, 10, 0.5, make_thumb=lambda f: None)
        for f in ("index.html", "results.json", "results.csv"):
            self.assertTrue(os.path.exists(os.path.join(out, f)), f)
        with open(os.path.join(out, "index.html"), encoding="utf-8") as fh: page = fh.read()
        self.assertNotIn("<script>", page); self.assertIn("&lt;script&gt;", page); self.assertIn("0:01–0:03", page)
        with open(os.path.join(out, "results.json"), encoding="utf-8") as fh: saved = json.load(fh)
        self.assertNotIn("hits", saved[0], "raw face boxes are not written to the report")

    def test_result_dir_name_is_safe(self):
        d = report.result_dir("/r", "أحمد/../x y")
        self.assertTrue(d.startswith("/r/") and ".." not in os.path.basename(d) and "/" not in os.path.basename(d))


class TagTests(Base):
    def test_tags_are_added_once_and_only_to_matching_files(self):
        import shutil
        if not shutil.which("xattr"): self.skipTest("xattr")
        a, b = make_image(os.path.join(self.tree, "a.jpg"), 1), make_image(os.path.join(self.tree, "b.jpg"), 2)
        out = os.path.join(self.root, "res"); os.makedirs(out)
        with open(os.path.join(out, "results.json"), "w") as fh: json.dump([{"path": a, "score": .9}, {"path": b, "score": .3}], fh)
        self.assertEqual(tagging.apply_tags(out, "أحمد", min_score=.5, yes=False), 1, "preview counts, changes nothing")
        self.assertEqual(tagging.read_tags(a), [])
        self.assertEqual(tagging.apply_tags(out, "أحمد", min_score=.5, yes=True), 1)
        self.assertEqual([t.split("\n")[0] for t in tagging.read_tags(a)], ["أحمد"]); self.assertEqual(tagging.read_tags(b), [])
        self.assertEqual(tagging.apply_tags(out, "أحمد", min_score=.5, yes=True), 0, "idempotent")


class EngineSmokeTests(unittest.TestCase):
    def test_real_models_load_and_noise_has_no_face(self):
        det = os.path.join(config.MODELS_DIR, config.DET_MODEL_FILE)
        if not os.path.exists(det): self.skipTest("models not available")
        from fsearch.engine import OpenCVEngine
        e = OpenCVEngine()
        self.assertEqual(e.model_id, config.MODEL_ID)
        self.assertEqual(e.faces(np.random.default_rng(0).integers(0, 255, (480, 640, 3), dtype=np.uint8)), [])

    def test_model_checksums_match_the_recorded_ones(self):
        import hashlib
        cs = os.path.join(config.PROJECT_ROOT, "models", "CHECKSUMS.txt")
        if not os.path.exists(cs): self.skipTest("no checksums")
        for line in open(cs, encoding="utf-8"):
            p = line.split()
            if len(p) == 2 and not line.startswith("#") and os.path.exists(os.path.join(config.MODELS_DIR, p[1])):
                with open(os.path.join(config.MODELS_DIR, p[1]), "rb") as fh: self.assertEqual(hashlib.sha256(fh.read()).hexdigest(), p[0], p[1])


class MediaTests(Base):
    def test_canvas_geometry_and_fit(self):
        from fsearch import media
        wide = np.full((360, 640, 3), 200, np.uint8); c = media.to_canvas(wide)
        self.assertEqual(c.shape, (config.CANVAS, config.CANVAS, 3))
        self.assertTrue(c[:10].sum() == 0 and c[-10:].sum() == 0, "letterbox bars are black")
        self.assertGreater(c[config.CANVAS // 2, config.CANVAS // 2, 0], 100)
        self.assertEqual(max(media.fit_image(np.zeros((4000, 3000, 3), np.uint8)).shape[:2]), config.MAX_SIDE_IMG)

    def test_load_image_reduced_jpeg_and_png(self):
        from fsearch import media
        j = make_image(os.path.join(self.tree, "big.jpg"), 1, size=(4000, 6000))
        img = media.load_image(j, "jpg"); self.assertLessEqual(max(img.shape[:2]), 3000, "reduced decode")
        self.assertIsNone(media.load_image(os.path.join(self.tree, "missing.jpg"), "jpg"))


if __name__ == "__main__":
    unittest.main()
