"""Thumbnails (face crops) and the HTML / CSV / JSON report. Written only inside the approved project folder."""
import datetime
import html
import json
import os
import re
import subprocess

import cv2
import numpy as np

from . import config
from .media import fit_image, load_image


def mmss(ms):
    s = int(ms) // 1000
    return "%d:%02d" % (s // 60, s % 60)


def thumb(f, size=150):
    """Crop of the best face in this file: from the photo itself, or from the video frame at that moment."""
    t, sc, x, y, w, h = max(f["hits"], key=lambda hh: hh[1])[:6]
    C = config.CANVAS
    if f["kind"] == "image":
        img = load_image(f["path"], f["path"].rsplit(".", 1)[-1].lower())
        if img is None:
            return None
        img = fit_image(img)
    else:
        r = subprocess.run(["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-ss", str(t / 1000.0), "-i", f["path"], "-frames:v", "1",
                            "-vf", "scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2" % (C, C, C, C),
                            "-f", "rawvideo", "-pix_fmt", "bgr24", "pipe:1"], capture_output=True, timeout=120)
        if len(r.stdout) < C * C * 3:
            return None
        img = np.frombuffer(r.stdout[:C * C * 3], np.uint8).reshape(C, C, 3)
    H, W = img.shape[:2]
    m = 0.35
    x0, y0 = max(0, int((x - m * w) * W)), max(0, int((y - m * h) * H))
    x1, y1 = min(W, int((x + w * (1 + m)) * W)), min(H, int((y + h * (1 + m)) * H))
    c = img[y0:y1, x0:x1]
    if c.size == 0:
        return None
    return cv2.resize(c, (size, int(size * c.shape[0] / c.shape[1])), interpolation=cv2.INTER_AREA)


def result_dir(root, name):
    safe = re.sub(r"[^\w؀-ۿ-]+", "_", name)
    return os.path.join(root, "%s-%s" % (safe, datetime.datetime.now().strftime("%Y%m%d-%H%M%S")))


def write_report(out, name, res, top, strong, make_thumb=thumb):
    os.makedirs(os.path.join(out, "thumbs"), exist_ok=True)
    with open(os.path.join(out, "results.json"), "w", encoding="utf-8") as fh:
        json.dump([{k: v for k, v in f.items() if k != "hits"} for f in res], fh, ensure_ascii=False, indent=1)
    cards = []
    for i, f in enumerate(res[:top]):
        t = make_thumb(f)
        fn = "thumbs/%d.jpg" % i
        if t is not None:
            cv2.imwrite(os.path.join(out, fn), t, [cv2.IMWRITE_JPEG_QUALITY, 82])
        seg = ""
        if f["kind"] == "video":
            segs = f.get("segments", [])
            seg = "<div class=t>" + " · ".join("%s–%s" % (mmss(s[0]), mmss(s[1])) if s[1] > s[0] else mmss(s[0]) for s in segs[:12]) + (" …" if len(segs) > 12 else "") + "</div>"
        cards.append("<div class='c %s'><img src='%s'><div class=s>%s %.2f</div><div class=k>%s</div>%s<div class=p><a href='file://%s'>%s</a></div></div>" % (
            "g" if f["score"] >= strong else "y", fn, "🎞" if f["kind"] == "video" else "🖼", f["score"], f["tier"], seg,
            html.escape(f["path"]), html.escape(f["path"].replace(os.path.expanduser("~"), "~"))))
    page = """<!doctype html><html lang=ar dir=rtl><meta charset=utf-8><title>نتائج البحث عن %s</title>
<style>body{font:15px -apple-system,Helvetica;margin:24px;background:#fafafa}h1{font-size:22px}.g0{display:grid;grid-template-columns:repeat(auto-fill,minmax(190px,1fr));gap:12px}
.c{background:#fff;border:2px solid #ddd;border-radius:10px;padding:8px;font-size:12px}.c.g{border-color:#f5b800}.c.y{border-color:#ddd}.c img{width:100%%;border-radius:6px}
.s{font-weight:700;margin-top:4px}.k{color:#666}.t{direction:ltr;color:#a60;margin:2px 0}.p{word-break:break-all;color:#888}.p a{color:#888}</style>
<h1>نتائج البحث عن «%s» — %d ملف (المعروض الأعلى %d)</h1><p>الإطار الأصفر = تطابق قوي (≥ %.2f). الباقي «مرشّح» ويحتاج مراجعتك. هذه أداة مراجعة وليست حكماً آلياً.</p><div class=g0>%s</div></html>""" % (
        html.escape(name), html.escape(name), len(res), min(top, len(res)), strong, "".join(cards))
    with open(os.path.join(out, "index.html"), "w", encoding="utf-8") as fh:
        fh.write(page)
    with open(os.path.join(out, "results.csv"), "w", encoding="utf-8") as fh:
        fh.write("score,tier,kind,path,segments\n")
        for f in res:
            fh.write('%.3f,%s,%s,"%s","%s"\n' % (f["score"], f["tier"], f["kind"], f["path"].replace('"', '""'),
                                                  ";".join("%s-%s" % (mmss(s[0]), mmss(s[1])) for s in f.get("segments", []))))
