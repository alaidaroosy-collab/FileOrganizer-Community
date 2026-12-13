"""Turn photos and videos into frames and run the engine on them. Returns plain tuples (t_ms, x, y, w, h, score, emb)."""
import os
import re
import shutil
import subprocess
import tempfile
import threading
import time

import cv2
import numpy as np

from . import config
from .engine import faces_in

try:                                         # a 120-megapixel panorama is a valid photo, not an attack
    from PIL import Image
    Image.MAX_IMAGE_PIXELS = None
except Exception:                            # PIL is optional: only used to read the JPEG size for fast reduced decoding
    Image = None


def load_image(path, ext):
    """Decode downscaled. JPEGs use libjpeg's 1/2 1/4 1/8 scaling (≈5× faster for 24 MP photos); HEIC/RAW/GIF go through `sips`."""
    if ext in config.IMG_SIPS:
        tmp = tempfile.mkdtemp(prefix="fo-face-")
        try:
            out = os.path.join(tmp, "x.jpg")
            subprocess.run(["sips", "-Z", str(config.MAX_SIDE_IMG), "-s", "format", "jpeg", path, "--out", out], capture_output=True, timeout=60)
            return cv2.imread(out) if os.path.exists(out) else None
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    flag = cv2.IMREAD_COLOR
    if ext in ("jpg", "jpeg", "jpe") and Image is not None:
        try:
            with Image.open(path) as im:
                m = max(im.size)
            for f, fl in ((8, cv2.IMREAD_REDUCED_COLOR_8), (4, cv2.IMREAD_REDUCED_COLOR_4), (2, cv2.IMREAD_REDUCED_COLOR_2)):
                if m / f >= config.MAX_SIDE_IMG:
                    flag = fl
                    break
        except Exception:
            pass
    return cv2.imread(path, flag)


def fit_image(img, side=config.MAX_SIDE_IMG):
    H, W = img.shape[:2]
    s = side / max(H, W)
    if s < 1:
        img = cv2.resize(img, (int(W * s), int(H * s)), interpolation=cv2.INTER_AREA)
    return img


def to_canvas(img):
    """Place a frame on the centred CANVAS×CANVAS black canvas (same geometry as ffmpeg's scale+pad)."""
    C = config.CANVAS
    H, W = img.shape[:2]
    sc = C / max(H, W)
    img = cv2.resize(img, (max(1, int(W * sc)), max(1, int(H * sc))), interpolation=cv2.INTER_AREA)
    canvas = np.zeros((C, C, 3), np.uint8)
    h2, w2 = img.shape[:2]
    y0, x0 = (C - h2) // 2, (C - w2) // 2
    canvas[y0:y0 + h2, x0:x0 + w2] = img
    return canvas


def scan_image(path, ext):
    img = load_image(path, ext)
    if img is None:
        return None, "unreadable"
    return [(0,) + tuple(f) for f in faces_in(fit_image(img))], "ok"


def scan_video_stream(path, step, max_frames):
    """Fallback for containers OpenCV cannot seek: decode only key-frames with ffmpeg, keep one every `step` seconds."""
    C = config.CANVAS
    vf = ("select='isnan(prev_selected_t)+gte(t-prev_selected_t\\,%s)',scale=%d:%d:force_original_aspect_ratio=decrease,"
          "pad=%d:%d:(ow-iw)/2:(oh-ih)/2,showinfo") % (step, C, C, C, C)
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "info", "-skip_frame", "nokey", "-i", path, "-an", "-sn", "-dn",
           "-vf", vf, "-fps_mode", "vfr", "-frames:v", str(max_frames), "-f", "rawvideo", "-pix_fmt", "bgr24", "pipe:1"]
    try:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None, "ffmpeg missing"
    times = []

    def drain():
        for line in iter(p.stderr.readline, b""):
            m = re.search(rb"pts_time:([0-9.]+)", line)
            if m:
                times.append(float(m.group(1)))
    th = threading.Thread(target=drain, daemon=True)
    th.start()
    size = C * C * 3
    out, i, t0 = [], 0, time.time()
    while True:
        buf = p.stdout.read(size)
        if len(buf) < size:
            break
        img = np.frombuffer(buf, np.uint8).reshape(C, C, 3)
        t_ms = int(times[i] * 1000) if i < len(times) else i * int(step * 1000)
        out += [(t_ms,) + tuple(f) for f in faces_in(img)]
        i += 1
        if time.time() - t0 > config.VIDEO_MAX_SECONDS_PER_FILE:     # one file never blocks a run for long
            p.kill()
            break
    p.stdout.close(); p.wait(); th.join(2)
    return ([], "no-frames") if i == 0 else (out, "ok")


def scan_video_seek(path, step, max_frames):
    """Jump to a frame every `step` seconds instead of reading the whole file (the disk is the bottleneck)."""
    cap = cv2.VideoCapture(path)
    if not cap.isOpened():
        return None, "unopenable"
    fps = cap.get(cv2.CAP_PROP_FPS) or 0
    n = cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0
    if fps <= 0 or n <= 0:
        cap.release()
        return None, "no-duration"
    dur = n / fps
    out, t, k, t0 = [], min(1.0, dur / 2), 0, time.time()
    while t < dur and k < max_frames:
        cap.set(cv2.CAP_PROP_POS_MSEC, t * 1000)
        ok, img = cap.read()
        if not ok:
            break
        out += [(int(t * 1000),) + tuple(f) for f in faces_in(to_canvas(img))]
        t += step; k += 1
        if time.time() - t0 > config.VIDEO_MAX_SECONDS_PER_FILE:
            break
    cap.release()
    return out, "ok"


def scan_video(path, step, max_frames):
    """Seek-based sampling first; if the container cannot be opened/seeked, fall back to the key-frame stream."""
    faces, status = scan_video_seek(path, max(step, config.VIDEO_STEP_SECONDS), max_frames)
    if faces is None:
        faces, status = scan_video_stream(path, min(step, 2.0), max_frames)
    return faces, status


def scan_media(path, kind, step=config.VIDEO_STEP_SECONDS, max_frames=config.VIDEO_MAX_FRAMES):
    """→ (faces, status). `faces` is None when the file could not be read (status says why)."""
    ext = path.rsplit(".", 1)[-1].lower() if "." in path else ""
    if kind == "image":
        return scan_image(path, ext)
    return scan_video(path, step, max_frames)
