"""Paths, thresholds and file-type tables. Nothing else in the package hard-codes a disk name or a number."""
import os

# Public builds use the checkout by default; callers can choose another existing root.
PROJECT_ROOT = os.path.abspath(os.path.expanduser(os.environ.get("FO_PROJECT_ROOT") or os.path.join(os.path.dirname(__file__), "../../..")))
MODELS_DIR = os.path.join(PROJECT_ROOT, "models")
RESULTS_ROOT = os.path.join(PROJECT_ROOT, "face-search-results")
INDEX_DIR = os.path.join(PROJECT_ROOT, "face-index")
PROJECT_DB = os.path.join(INDEX_DIR, "faces.sqlite")
# Where the archive lived before it moved into the project (kept only so `migrate-db` can find it).
LEGACY_DB = os.path.expanduser("~/Library/Application Support/FileOrganizer/FaceIndex/faces.sqlite")

DET_MODEL_FILE = "face_detection_yunet_2023mar.onnx"
REC_MODEL_FILE = "face_recognition_sface_2021dec.onnx"
MODEL_ID = "yunet-2023mar+sface-2021dec"      # stored in the archive: embeddings of different models must never be mixed
EMB_DIM = 128
SCHEMA_VERSION = 2

# --- decoding
IMG_CV = {"jpg", "jpeg", "jpe", "png", "bmp", "webp", "tif", "tiff"}
IMG_SIPS = {"heic", "heif", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "srw", "pef", "gif"}
VID = {"mp4", "mov", "m4v", "avi", "mkv", "mxf", "webm", "mts", "m2ts", "3gp", "mpg", "mpeg", "wmv", "flv"}
SKIP_DIRS = {".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", "node_modules", ".git", ".Trash",
             "Caches", "Cache", "Code Cache", "GPUCache", "Media Cache Files", "Media Cache", "Proxies", "Proxy", "Thumbnails",
             "Premiere Pro Video Previews", "Adobe Premiere Pro Video Previews", "Adobe Premiere Pro Audio Previews",
             "face-search-results", "face-index"}          # never index our own output (face crops would match the person again)
MAX_SIDE_IMG = 1280       # photos are analysed at most this wide/tall
CANVAS = 1024             # video frames sit on a centred CANVAS×CANVAS canvas so face boxes mean the same thing everywhere
MIN_FACE_PX = 36          # smaller faces are too unreliable to match

# --- matching (SFace cosine). 0.363 is OpenCV's published threshold but measured far too loose on real archives
#     (many look-alike bearded men in ghutra/glasses); these two were calibrated on the user's own archive.
STRONG, PROBABLE, LOOSE = 0.50, 0.45, 0.363
CANDIDATE = PROBABLE

# --- video sampling
VIDEO_STEP_SECONDS = 4.0
VIDEO_MAX_FRAMES = 3000
VIDEO_MAX_SECONDS_PER_FILE = 900
FULL_HASH_UP_TO = 16 * 1024 * 1024       # copies up to this size are proven by hashing the whole file


def project_root():
    """The approved project folder, or None when that disk is not connected (then nothing is written anywhere else)."""
    return PROJECT_ROOT if os.path.isdir(PROJECT_ROOT) else None


def default_db():
    """The archive inside the project. While it has not been migrated yet, the legacy location keeps working (with a note)."""
    if os.path.exists(PROJECT_DB) or not os.path.exists(LEGACY_DB):
        return PROJECT_DB
    return LEGACY_DB


def default_roots():
    """What `index` scans without arguments: the user's media folders and every mounted volume (network shares included)."""
    home = os.path.expanduser("~")
    roots = [os.path.join(home, d) for d in ("Pictures", "Movies", "Downloads", "Documents", "Desktop")]
    try:
        for v in sorted(os.listdir("/Volumes")):
            p = os.path.join("/Volumes", v)
            if os.path.ismount(p) and "Installer" not in v and not os.path.islink(p):
                roots.append(p)
    except OSError:
        pass
    return [r for r in roots if os.path.isdir(r)]


def media_kind(name):
    """'image' | 'video' | None, from the file name alone."""
    if name.startswith(".") or "." not in name:
        return None
    ext = name.rsplit(".", 1)[-1].lower()
    return "image" if ext in IMG_CV or ext in IMG_SIPS else "video" if ext in VID else None
