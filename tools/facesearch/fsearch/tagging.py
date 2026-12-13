"""Finder tags: put the person's name on matching files. This changes only the tag metadata of those files."""
import binascii
import json
import os
import plistlib
import subprocess

TAG_KEY = "com.apple.metadata:_kMDItemUserTags"


def read_tags(path):
    cur = subprocess.run(["xattr", "-px", TAG_KEY, path], capture_output=True, text=True)
    if cur.returncode != 0:
        return []
    try:
        return plistlib.loads(binascii.unhexlify("".join(cur.stdout.split())))
    except Exception:
        return []


def add_tag(path, name):
    """True when the tag was added (existing tags and their colours are kept)."""
    tags = read_tags(path)
    if name in [t.split("\n")[0] for t in tags]:
        return False
    tags.append(name)
    hexed = binascii.hexlify(plistlib.dumps(tags, fmt=plistlib.FMT_BINARY)).decode()
    return subprocess.run(["xattr", "-wx", TAG_KEY, hexed, path], capture_output=True).returncode == 0


def apply_tags(results_dir, name, only_paths=None, min_score=0.5, yes=False):
    """→ number of files that are (yes=True) or would be (yes=False) tagged."""
    with open(os.path.join(results_dir, "results.json"), encoding="utf-8") as fh:
        res = json.load(fh)
    n = 0
    for f in res:
        if only_paths is not None:
            if f["path"] not in only_paths:
                continue
        elif f["score"] < min_score:
            continue
        if not os.path.exists(f["path"]):
            continue
        if not yes:
            n += 1
        elif add_tag(f["path"], name):
            n += 1
    return n
