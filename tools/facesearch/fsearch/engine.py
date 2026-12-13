"""Face detection + recognition behind one small interface.

To use another model (e.g. ArcFace, or a native Core ML engine): subclass `FaceEngine`, give it a new `model_id`, and call
`set_engine(...)`. The archive records `model_id` and refuses to mix embeddings from different models (see db.check_model).
"""
import os
from collections import namedtuple

import numpy as np

from . import config

# normalised box (0..1 of the analysed frame), detector score, unit-length embedding
Face = namedtuple("Face", "x y w h score emb")


class FaceEngine:
    model_id = "abstract"
    dim = config.EMB_DIM

    def faces(self, bgr):
        """All usable faces in a BGR uint8 image → [Face]. Embeddings must be float32 with length 1."""
        raise NotImplementedError


class OpenCVEngine(FaceEngine):
    """YuNet (detection + 5 landmarks, MIT) and SFace (128-d identity embedding, Apache-2.0) from the OpenCV Zoo."""
    model_id = config.MODEL_ID

    def __init__(self, models_dir=config.MODELS_DIR):
        import cv2
        self._cv2 = cv2
        det, rec = (os.path.join(models_dir, config.DET_MODEL_FILE), os.path.join(models_dir, config.REC_MODEL_FILE))
        for p in (det, rec):
            if not os.path.exists(p):
                raise FileNotFoundError("النموذج غير موجود: " + p)
        cv2.setNumThreads(1)
        self._det = cv2.FaceDetectorYN.create(det, "", (320, 320), 0.85, 0.3, 5000)
        self._rec = cv2.FaceRecognizerSF.create(rec, "")

    def faces(self, img):
        cv2 = self._cv2
        H, W = img.shape[:2]
        self._det.setInputSize((W, H))
        _, rows = self._det.detect(img)
        out = []
        if rows is None:
            return out
        for r in rows:
            if r[2] < config.MIN_FACE_PX or r[3] < config.MIN_FACE_PX:
                continue
            try:
                f = self._rec.feature(self._rec.alignCrop(img, r)).flatten().astype(np.float32)
            except cv2.error:
                continue
            n = float(np.linalg.norm(f))
            if n == 0:
                continue
            out.append(Face(float(r[0]) / W, float(r[1]) / H, float(r[2]) / W, float(r[3]) / H, float(r[14]), f / n))
        return out


_ENGINE = None


def get_engine():
    """One engine per process (created lazily; each worker process makes its own)."""
    global _ENGINE
    if _ENGINE is None:
        _ENGINE = OpenCVEngine()
    return _ENGINE


def set_engine(engine):
    """Install an engine (tests, or a different model)."""
    global _ENGINE
    _ENGINE = engine


def init_engine():
    """Pool initializer: build the engine inside the worker before the first task."""
    get_engine()


def faces_in(img):
    return get_engine().faces(img)
