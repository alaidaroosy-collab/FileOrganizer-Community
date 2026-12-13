# FileOrganizer Community

Local macOS tools for photographers and video editors, maintained by **Yahya Ahmed Alaidarous (LifeLens)**. An Arabic-first SwiftUI app, CLI, and Swift library.

This is the first public source edition of a studio tool. No broad adoption, independent security audit, or production certification is claimed.

[العربية](README-AR.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE)

## Features
- Preview media organization into configurable folder structures.
- Detect exact duplicates with full SHA-256 comparison; review similar photos separately.
- Analyze Premiere projects and exported Final Cut Pro XML, collect referenced media, and relink projects with backups.
- Generate PDF review reports and operation logs; undo supported reversible operations.
- Optional local face search using OpenCV YuNet and SFace. Private indexes and models are not distributed here.

## Build and test
Requires macOS 13+ and Swift 5.9+ (Xcode or Command Line Tools). Core Swift targets have no external package dependencies. A complete compatible Xcode toolchain is recommended for the GUI and XCTest; Command Line Tools alone may lack required components. See [current validation and limitations](VALIDATION.md).

```sh
git clone https://github.com/alaidaroosy-collab/FileOrganizer-Community.git
cd FileOrganizer-Community
swift build
swift test
FO_PROJECT_ROOT="$PWD" swift run FileOrganizer
swift run fo
```

Run the CLI without arguments for commands. Begin with disposable copies, inspect the plan, and verify results before working with originals. This is a source release; no notarized installer is supplied.

## Optional face search
Requires Python 3.10+, NumPy, OpenCV, Pillow, and FFmpeg for video.
```sh
python3 -m venv .venv
.venv/bin/python -m pip install numpy opencv-python Pillow
bash scripts/fetch_models.sh
.venv/bin/python tools/facesearch/facesearch.py doctor
.venv/bin/python -B -m unittest discover -s tools/facesearch/tests
```

Python defaults to this checkout for models, index, and results. Override with FO_PROJECT_ROOT pointing to an existing directory. SwiftUI uses system Python: use the Python CLI if dependencies are only in a virtual environment. Dependency/model downloads need internet; matching runs locally. See [usage](tools/facesearch/README-AR.md).

## Data and deletion behavior
Some maintenance commands and explicitly selected policies **permanently delete files**. These cannot be undone. Keep independent backups and start with review/quarantine.

The face-search screen can automatically update its index after opening, mounting a disk, and periodically. Default scope includes common media folders and mounted volumes. Use the CLI with explicit folders for a bounded scan. Indexes and reports can contain sensitive images and embeddings; keep them private and only process media you are authorized to use.

## Provenance and license
A clean source snapshot, excluding private history, internal handoffs, transfer archives, signature images, media, and face databases. Studio-specific paths are configurable. Original code is MIT licensed; third-party licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
