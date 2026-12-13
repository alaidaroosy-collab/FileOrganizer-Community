"""Shared test tools: a fake face engine (embedding = the picture's own shape, so equal pictures match and different ones do not)."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

import cv2
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from fsearch import db as dbm, engine, indexer          # noqa: E402
from fsearch.engine import Face, FaceEngine              # noqa: E402


class FakeEngine(FaceEngine):
    model_id = "fake"

    def faces(self, img):
        small = cv2.resize(cv2.cvtColor(img, cv2.COLOR_BGR2GRAY), (16, 8), interpolation=cv2.INTER_AREA).astype(np.float32).flatten()
        v = small - small.mean()
        n = float(np.linalg.norm(v))
        if n < 1e-3:
            return []
        return [Face(0.25, 0.25, 0.5, 0.5, 0.99, (v / n).astype(np.float32))]


def make_image(path, seed, noise=0.0, size=(480, 640)):
    """A deterministic 'face picture'. Same seed (+ tiny noise) = the same person; another seed = another person."""
    rng = np.random.default_rng(seed)
    a = rng.integers(0, 255, (size[0], size[1], 3), dtype=np.uint8).astype(np.float32)
    if noise:
        a = a + np.random.default_rng(seed + 1000).normal(0, noise, a.shape)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    cv2.imwrite(path, np.clip(a, 0, 255).astype(np.uint8), [cv2.IMWRITE_JPEG_QUALITY, 92])
    return path


def have_ffmpeg():
    return shutil.which("ffmpeg") is not None


def make_video(path, seconds=12):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=duration=%d:size=640x360:rate=25" % seconds,
                    "-c:v", "libx264", "-g", "25", "-pix_fmt", "yuv420p", path], check=True)
    return path


class Base(unittest.TestCase):
    """Temp tree + temp archive + the fake engine installed for the test."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.realpath(self.tmp.name)
        self.tree = os.path.join(self.root, "tree")
        os.makedirs(self.tree)
        self.db_path = os.path.join(self.root, "idx", "faces.sqlite")
        engine.set_engine(FakeEngine())
        self.logs = []

    def tearDown(self):
        engine.set_engine(None)
        self.tmp.cleanup()

    def opts(self, **kw):
        base = dict(roots=[self.tree], workers=0, min_bytes=1000)
        base.update(kw)
        return indexer.Options(**base)

    def index(self, **kw):
        self.logs = []
        return indexer.run_index(self.opts(**kw), self.db_path, log=self.logs.append)

    def db(self):
        return dbm.connect(self.db_path)

    def paths(self):
        return {r[0] for r in self.db().execute("SELECT path FROM files")}

    def later(self):
        """Make sure the next file/dir mtime differs from the previous one (filesystem timestamp resolution)."""
        import time
        time.sleep(1.1)
