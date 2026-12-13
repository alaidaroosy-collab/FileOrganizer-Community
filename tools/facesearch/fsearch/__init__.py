"""FO Face Search — find every photo/video of a person across the Mac and its disks. Everything runs locally.

Modules (each has one job; the CLI contract printed for the Swift UI lives in `cli.py` / `indexer.py` / `query.py`):
  config   paths, thresholds, extensions — the only place that knows disk names
  db       SQLite archive: schema + versioning, locking, online backup
  engine   FaceEngine interface + the OpenCV (YuNet + SFace) implementation; swap models here
  media    decode photos/videos into frames and run the engine on them
  indexer  incremental archive update (changed folders only, moved/duplicate files reuse faces)
  query    compare reference faces with the archive, with live counters
  report   thumbnails + HTML/CSV report
  tagging  Finder tags
  cli      argparse entry point (`facesearch.py`)
"""
__version__ = "2.0.0"
