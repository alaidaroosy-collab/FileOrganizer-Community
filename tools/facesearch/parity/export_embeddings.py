#!/usr/bin/env python3
"""Parity harness for the Swift port: write what THIS (reference) engine produces for a folder of photos.

    python3 -E -B tools/facesearch/parity/export_embeddings.py <folder-of-photos> <out.json>

The Swift engine must reproduce, for every photo: the same number of faces, boxes within ~2 px, and embeddings whose cosine with
the reference embedding is >= 0.99 (see docs/SWIFT-PORT-SPEC-AR.md). Use photos you own; the output is biometric data: keep it local.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from fsearch import config                      # noqa: E402
from fsearch.engine import get_engine           # noqa: E402
from fsearch.media import fit_image, load_image  # noqa: E402


def main(folder, out):
    eng = get_engine()
    result = {"model_id": eng.model_id, "dim": eng.dim, "files": {}}
    for name in sorted(os.listdir(folder)):
        ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
        if ext not in config.IMG_CV and ext not in config.IMG_SIPS:
            continue
        img = load_image(os.path.join(folder, name), ext)
        if img is None:
            continue
        img = fit_image(img)
        result["files"][name] = {"analysed_size": [img.shape[1], img.shape[0]],
                                 "faces": [{"box": [f.x, f.y, f.w, f.h], "score": f.score, "emb": [float(v) for v in f.emb]} for f in eng.faces(img)]}
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(result, fh)
    print("%d صورة → %d وجه  ← %s" % (len(result["files"]), sum(len(v["faces"]) for v in result["files"].values()), out))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
