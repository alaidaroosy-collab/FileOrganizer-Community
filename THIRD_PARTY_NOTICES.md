# Third-party notices

FO's face search (`tools/facesearch`) uses two models from the OpenCV Zoo (https://github.com/opencv/opencv_zoo).
The model files are downloaded by `scripts/fetch_models.sh`; they are not stored in this repository.

| Model | Use | License |
|---|---|---|
| YuNet `face_detection_yunet_2023mar.onnx` | face detection | MIT — Copyright (c) 2020 Shiqi Yu |
| SFace `face_recognition_sface_2021dec.onnx` | face recognition (128-d embedding) | Apache License 2.0 |

OpenCV itself is distributed under the Apache License 2.0.
