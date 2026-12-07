# Notice

The MIT licence in `LICENSE` covers the Swift files in `snippets/` and the text in this repo. It does not cover the Gap Cat app, which is a commercial product and is not in this repo.

## Third-party work the app builds on (not redistributed here)
Licences below are listed as the author understands them; items marked (unverified) were not re-checked while writing this repo.

| Component | Used for | Licence |
|---|---|---|
| openpilot driving model (comma.ai) | lane lines, path, lead | MIT (unverified in this repo; check the openpilot repository) |
| YOLO26n (Ultralytics), trained on BDD100K | vehicle / sign detector | AGPL-3.0 for Ultralytics code and weights (unverified); BDD100K has its own terms |
| TwinLiteNet+ | lane segmentation fallback | see its repository (unverified) |
| BADAS-Open (Nexar) | teacher for the collision students | Apache-2.0 (as stated by the Nexar release; unverified here) |
| Nexar Collision Prediction dataset | training and evaluation clips | Nexar Open Data License. Citation: Moura, Daniel C., and Zvitia, Orly. "Nexar Collison Dataset." Hugging Face, 2025, https://huggingface.co/datasets/nexar-ai/nexar_collision_prediction |
| VieNeu / Piper Vietnamese voices | spoken warnings | see each voice's model card (unverified) |
| OpenStreetMap | speed-camera and signal locations | ODbL |

No third-party video, dataset file or model weight is included in this repo. The screenshots are Simulator captures of the app with demo data.
