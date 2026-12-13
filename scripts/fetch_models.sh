#!/bin/bash
# Downloads the two face models (YuNet detector, SFace recognizer) from OpenCV Zoo into ./models and verifies SHA-256.
# Sources: https://github.com/opencv/opencv_zoo  (YuNet: MIT, SFace: Apache-2.0). Run once per Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="https://github.com/opencv/opencv_zoo/raw/main/models"
mkdir -p models
get() { # name url
  if [ ! -f "models/$1" ]; then curl -fL --max-time 600 -o "models/$1" "$2"; fi
}
get face_detection_yunet_2023mar.onnx  "$BASE/face_detection_yunet/face_detection_yunet_2023mar.onnx"
get face_recognition_sface_2021dec.onnx "$BASE/face_recognition_sface/face_recognition_sface_2021dec.onnx"
(cd models && grep -v '^#' CHECKSUMS.txt | shasum -a 256 -c -)
