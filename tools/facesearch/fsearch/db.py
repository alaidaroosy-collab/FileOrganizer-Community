"""The archive: one SQLite file. Schema is versioned; the model that produced the embeddings is recorded and enforced."""
import os
import sqlite3
import time

from . import config

SCHEMA = """
CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, size INTEGER, mtime REAL, kind TEXT, nfaces INTEGER, status TEXT, scanned REAL, sig TEXT);
CREATE TABLE IF NOT EXISTS faces(id INTEGER PRIMARY KEY, file_id INTEGER, t_ms INTEGER, x REAL, y REAL, w REAL, h REAL, score REAL, emb BLOB);
CREATE INDEX IF NOT EXISTS faces_file ON faces(file_id);
CREATE INDEX IF NOT EXISTS files_size ON files(size);
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS dirs(path TEXT PRIMARY KEY, mtime REAL, subdirs TEXT);
"""


class LockedError(RuntimeError):
    """Another index run holds the archive."""


class ModelMismatch(RuntimeError):
    """The archive was built with another model; mixing embeddings would silently give wrong matches."""


def connect(path, readonly=False):
    if readonly and os.path.exists(path):
        return sqlite3.connect("file:%s?mode=ro" % path, uri=True, timeout=30)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    db = sqlite3.connect(path, timeout=60)
    db.execute("PRAGMA journal_mode=WAL")
    ensure_schema(db)
    return db


def ensure_schema(db):
    """Create what is missing and bring older archives up to date (additive only — never drops data)."""
    db.executescript(SCHEMA)
    cols = {r[1] for r in db.execute("PRAGMA table_info(files)")}
    if "sig" not in cols:
        db.execute("ALTER TABLE files ADD COLUMN sig TEXT")
    if get_meta(db, "schema_version") is None:
        set_meta(db, "schema_version", str(config.SCHEMA_VERSION))
    db.commit()


def get_meta(db, key, default=None):
    r = db.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
    return r[0] if r else default


def set_meta(db, key, value):
    db.execute("INSERT OR REPLACE INTO meta VALUES(?,?)", (key, str(value)))


def check_model(db, model_id=config.MODEL_ID):
    """Record the model on first use; refuse to mix embeddings from different models afterwards."""
    have = get_meta(db, "model_id")
    if have is None:
        if db.execute("SELECT 1 FROM faces LIMIT 1").fetchone() is None:
            set_meta(db, "model_id", model_id); db.commit()
        else:
            set_meta(db, "model_id", model_id); db.commit()     # archives built before versioning: all were made with this model
        return
    if have != model_id:
        raise ModelMismatch("الأرشيف مبني بنموذج «%s» والنموذج الحالي «%s». أعد بناءه (forget ثم index) ولا تخلطهما." % (have, model_id))


def acquire_lock(db_path):
    """Exclusive, non-blocking lock so only one index run works on an archive. Returns the open file (keep it referenced)."""
    import fcntl
    os.makedirs(os.path.dirname(db_path), exist_ok=True)
    fh = open(db_path + ".lock", "w")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fh.close()
        raise LockedError("فهرسة أخرى تعمل الآن — لا حاجة لتشغيل ثانية (تتزاحمان على الأنوية).")
    return fh


def online_backup(src_path, dest_path):
    """Consistent copy while another process may be writing (SQLite backup API). Returns (files, faces) of the copy."""
    os.makedirs(os.path.dirname(dest_path), exist_ok=True)
    src = sqlite3.connect("file:%s?mode=ro" % src_path, uri=True, timeout=60)
    dst = sqlite3.connect(dest_path)
    try:
        src.backup(dst)
        n = (dst.execute("SELECT COUNT(*) FROM files").fetchone()[0], dst.execute("SELECT COUNT(*) FROM faces").fetchone()[0])
    finally:
        dst.close(); src.close()
    return n


def counts(db):
    q = lambda s: db.execute(s).fetchone()[0]
    return {"files": q("SELECT COUNT(*) FROM files"), "images": q("SELECT COUNT(*) FROM files WHERE kind='image'"),
            "videos": q("SELECT COUNT(*) FROM files WHERE kind='video'"), "faces": q("SELECT COUNT(*) FROM faces"),
            "withFaces": q("SELECT COUNT(*) FROM files WHERE nfaces>0"),
            "lastUpdate": float(get_meta(db, "last_update", 0) or 0)}


def touch_last_update(db):
    set_meta(db, "last_update", time.time())
