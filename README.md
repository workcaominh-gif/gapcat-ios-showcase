# Gap Cat (iOS) showcase

Gap Cat is an iPhone app for drivers in Vietnam. It warns about forward collisions, lane departure, speed limits and following distance, and speaks the warning in Vietnamese. All of it runs on the phone with Core ML: no video leaves the device. It also keeps a trip log, can record dashcam video, remembers where the car is parked, and has a small assistant called Mimi. The app is live on the App Store: <https://apps.apple.com/vn/app/gap-cat/id6817267633>. It only warns; nothing in it brakes or steers.

This repo is a showcase, not the app source. The app is a commercial product, and its test library contains third-party clips, so the source is not published. What is here: screenshots, the architecture, the on-device model list with the numbers that were measured, the release history, the Android port status, links to the companion model repos, and a few standalone Swift files from the alert logic with a test you can run.

## Demo

<!-- inline-videos -->
**Demo** ([full-quality file](media/demo.mp4))

https://github.com/user-attachments/assets/dff79676-b32a-4c67-8375-77b01cc63373


**Video:** [media/demo.mp4](media/demo.mp4) (24 s, 960x540). This is a screenshot walkthrough, not a screen recording: captioned pans over the Simulator screenshots below. No clean recording of the app exists on the author's machine; the one full Simulator recording shows third-party YouTube dashcam clips and is not published. To regenerate: `python3 scripts/make_walkthrough.py` (see How to run).

![Gap Cat screens](media/preview.jpg)

Left to right: home, trip log, settings, collision settings with the model picker, cabin alert. These are iOS Simulator captures from 05/12/2026 (build 910 line, iPhone 16e) with demo trip data; the model list in the picker is the one from that build, not the 1.2 list. The Simulator has no camera, so driving screens cannot be captured there.

A narrated Simulator walkthrough exists (`mvp_demo_vi.mp4`, 3 min 13 s) but it shows YouTube dashcam clips, so it is **not** included. The App Store page has the official screenshots.

Full-size images: [home](media/home.jpg), [trip log](media/trip-log.jpg), [settings](media/settings.jpg), [safety settings and model picker](media/safety-and-model-picker.jpg), [cabin alert](media/cabin-alert.jpg), [in-app how-to](media/how-it-works.jpg).

## Results

The app does not have a single benchmark number; the collision-model scores belong to the model repos. What was measured on the phone and in the app:

| Item | Value | Conditions | Source |
|---|---|---|---|
| Collision model, one run, iPhone 15 Pro | p50 82.7 ms (56 runs, 9 skipped busy) before the 18/11 performance-tier change; 78.4 ms on the Low tier | Nexar clip, real-time replay, 16-frame model of that date (not the current A+ VN package) | [1] |
| Whole frame, iPhone 15 Pro | p50 25.8 / p95 42.2 ms before; 11.1 / 28.2 ms on the Low tier | same run | [1] |
| Detector, iPhone 15 Pro | p50 6.6 ms (p95 9.8) | same run, detector of that date | [1] |
| Lane model, iPhone 15 Pro | p50 11.1 ms | same run | [1] |
| Alert core (events, LDW, signs, prioritiser, interlock) | p50 0.02-0.03 ms, p95 under 0.1 ms | Simulator on a Mac, four clips | [2] |
| Current collision models (A+ VN family, 16 frames, 224 px, fp16, about 43 MB each) | on-phone latency not measured | | [3] |
| YOLO26n on iPhone | not measured (Mac CPU only: 37 ms per call) | | [4] |
| Mimi assistant | see the [mimi-driving-assistant](https://github.com/workcaominh-gif/mimi-driving-assistant) repo | | |

Numbers from other runs of the same phone differ with heat: one 13/11 run on the same iPhone measured a learned model at p50 228-272 ms when the phone reached critical thermal state. Treat phone timings as single runs, not benchmarks.

[1] `docs/` of the private repo: `ios/reports/perf-tier/README.md` (18/11/2026, iPhone 15 Pro, `clip_00132`).
[2] `docs/ios-dev04.md` replay-bench table (13/11/2026, Simulator).
[3] `docs/FCW_SMALL_MODELS_STATE.md` ("UNVERIFIED on device: latency of the 16-frame models").
[4] `docs/hydra_h2h.md`, `docs/LEAD_LANES_STATE.md`.

## What worked / what failed

- Worked: everything runs offline on the phone; the learned collision model sits behind a rule gate that can only lower its level; Vietnamese callouts are pre-rendered voice clips, so there is no speech-synthesis delay; the trip log, parking finder and dashcam recording work on device.
- Failed or dropped: a 13/11 iPhone 15 Pro run gave wrong risks for one earlier two-frame model while the same package matched in the Simulator (the cause was still open in the log at that time). The first 16-frame models fired on passing trucks and in parking lots, which led to the rule gate and to hard-negative training (see the model repos). Simulator replay could never exercise lane-departure warning (no lane found in replayed frames, speed fixed by hand). Mimi was taken off the driving screen for safety (see the Mimi repo).
- Not proven: a full UI test run on 05/12/2026 passed 25 of 36 UI tests; the other 11 failed on test navigation and one possible app bug (heat map not drawn on a crash clip in the Simulator, cause unverified).

## How it works

```mermaid
flowchart LR
    CAM[Camera 30 fps] --> DET[YOLO26n detector<br/>cars, people, bikes, signs]
    CAM --> LANE[openpilot lanes and path<br/>TwinLite fallback]
    CAM --> WIN[16-frame window<br/>8 fps, 224 px]
    WIN --> FCW[Collision model<br/>Core ML, risk 0..1]
    GPS[GPS speed] --> PIPE
    DET --> PIPE
    LANE --> PIPE
    FCW --> PIPE
    subgraph PIPE[Alert pipeline]
      direction TB
      G1[Alarm gate: speed, distance, TTC, hold time] --> G2[Persistence and dropout tolerance]
      G2 --> G3[Cooldown and per-minute cap]
      G3 --> G4[Priority: collision > too close > lane > over limit > sign]
    end
    PIPE --> VOICE[One Vietnamese voice callout<br/>pre-rendered audio]
    PIPE --> HUD[Border colour and distance readout]
```

- The collision model reads a 2 s window (16 frames at 8 fps). Its risk is graded with the model's own warn and danger thresholds. The alarm gate can only lower that level, or add one geometric emergency; it never acts on the car.
- TTC cooperation: the app can combine the object TTC rule with the learned risk as AND (both must agree) or OR; which mode is the default in 1.2 is (unverified) in this repo.
- Arbiter: if the learned model is off, loading, failed or stale, there is no collision event at all, and the driving screen says the warning is not active.
- Rules and numbers for the gate are in [docs/ALARM_GATE.md](docs/ALARM_GATE.md).

### On-device models

Sizes are the bundled folder sizes of the build 912 tree (`du`); the weights are not in this repo.

| Model | Role | Size | Latency on iPhone |
|---|---|---|---|
| `student_vits_versionAplusVN_fp16` ("A+ VN", default) | collision risk, 16 frames, 224 px, CPU-only compute units | 43 MB | not measured |
| `student_vits_aplusvn_hn1_fp16` (truck false-alarm filter) | collision risk | 43 MB | not measured |
| `student_vits_aplusvn_b3d_fp16` (extra teacher) | collision risk | 43 MB | not measured |
| `student_vits_kd_vn_heat_fp16` ("VN 16 frames, danger spot") | collision risk plus danger heat map | 43 MB | p50 about 75 ms at "fair" thermal (13/11 run, single) |
| `BDD100K_YOLO26n` (+ `_Square`) | vehicle, person, sign detection | 4.8 MB each | 6.6 ms p50 (18/11, iPhone 15 Pro, detector of that date) |
| `OpenpilotVision` | lanes, path, lead | 38 MB | not measured per run (p50 4.1 ms listed for the openpilot step in the 18/11 High-tier run) |
| `TwinLiteMedium`, `TwinLiteMediumVN`, `TwinLiteSmall` | lane segmentation | 1.2 MB, 1.2 MB, 0.42 MB | 11.1 ms p50 (lane step, 18/11) |
| `SignReader`, `ProhibitionReader` | speed-limit and prohibition sign classifiers | 0.17 MB each | 2.8 ms p50 (13/11 run) |
| `LightColour` | traffic-light colour | 0.02 MB | not measured |
| `VehicleAppearance`, `VehicleHeading` | tracker re-identification, vehicle heading | 14 MB, 23 MB | appearance p50 11.8 ms (18/11) |

Source for the list and thresholds: `ios/DistanceCamera/Models/FCW/fcw_models_manifest.json` (build 912 worktree). Default warn / danger risk for A+ VN: 0.96 / 0.98 (the manifest marks the thresholds of the truck-filter and extra-teacher variants as not verified).

## How to run

**Install the app (iPhone).** Needs an iPhone; the minimum iOS version is on the App Store page (not stated in this repo). Open <https://apps.apple.com/vn/app/gap-cat/id6817267633> on the phone and tap Get. Or on a Mac with the App Store: `open "https://apps.apple.com/vn/app/gap-cat/id6817267633"`. The driving screens need camera and location permission and a phone mounted on the dashboard.

**Compile and run the Swift snippets (Mac).** Tested with Xcode command-line tools (Apple Swift 6.4.2 on macOS), Foundation only, no network, no model, no Simulator:

```sh
git clone https://github.com/workcaominh-gif/gapcat-ios-showcase.git
cd gapcat-ios-showcase/snippets
./scripts/run_tests.sh
```

Expected last line of output: `PASS: alarm gate (71 checks)`. The script runs `swiftc -O Sources/*.swift Tests/alarmgate/main.swift` into a temp folder and executes it. It needs `zsh` (the macOS default).

**Rebuild the demo video (optional).** Needs Python 3 with Pillow (tested with Pillow 13.0.0; `python3 -m venv .venv && . .venv/bin/activate && pip install pillow`) and `ffmpeg` on the PATH, plus macOS fonts at `/System/Library/Fonts/Supplemental/`:

```sh
cd gapcat-ios-showcase
python3 scripts/make_walkthrough.py     # writes media/demo.mp4 (about 0.5 MB) and media/demo.gif (about 3 MB)
```

`snippets/Sources/` holds the alert logic as it is in the app (`AlertCore`, `AlertPrioritiser`, `AlertInterlock`, `AlarmGate`, `FCWArbiter`, `AEBGate`, `TrajectoryThreat`, thresholds and the model manifest parser). They are excerpts: comments refer to the app's own test folders that are not published, and the Vietnamese strings are the app's callout text. The arbiter's own test needs the app's manifest and is not included.

## Checkpoints

None are published here. The collision weights live in the companion repos listed below; the Core ML packages above are app assets.

## Release history

| Version | Date | Notes |
|---|---|---|
| 1.0 | 29/09/2026 | first App Store release |
| 1.1 | 16/11/2026 | the patch log below covers builds of the 1.1 line up to 910 on 05/12 |
| 1.2 (build 991) | 06/12/2026 | submitted 05/12 as is, live 06/12 |

Build notes from the development patch log (all in the 1.1 line, Vietnamese in the original): build 910 added the "VN 16 frames, danger spot" model; 906 restored four collision models and showed pedestrian and two-wheeler distance; 900 returned to YOLO26n for the lead car and distance and redrew lanes with TwinLite; 893 re-enabled the collision warning with eight small models; 886 and 880 made the lead distance always visible from openpilot lanes; 835 added exact-GPS parking, a Find-My-style finder and floor estimate; 820 made the assistant understand time-based questions; 757 added fixed-camera warnings from OpenStreetMap data. Source: `docs/GAPCAT_PATCH_NOTES.md`.

## Android port

A Kotlin app exists (`android/`, C++/NCNN inference, Compose UI in phases 1-5, version 2.1 build 911). It has the same alert core ported from the Python reference, pre-rendered Piper voice (304 segments, 1.2 MiB) and a video replay benchmark. It was tested on an emulator only in the logs found; whether it runs on a physical phone is unverified, and there are no phone timings (emulator on a Mac: detection p50 755 ms, which says nothing about phones). Whether it is on any store: unverified.

## Companion repos

- [collision-anticipation-jepa](https://github.com/workcaominh-gif/collision-anticipation-jepa)
- [dashcam-collision-model-zoo](https://github.com/workcaominh-gif/dashcam-collision-model-zoo)
- [vietnam-collision-finetune](https://github.com/workcaominh-gif/vietnam-collision-finetune)
- [lane-departure-openpilot](https://github.com/workcaominh-gif/lane-departure-openpilot)
- [vn-speed-sign-reader](https://github.com/workcaominh-gif/vn-speed-sign-reader)
- [mono-occupancy-world-model](https://github.com/workcaominh-gif/mono-occupancy-world-model)
- [mimi-driving-assistant](https://github.com/workcaominh-gif/mimi-driving-assistant)

(Repo names; the links work once each repo is published.)

## Data and licences

See [NOTICE.md](NOTICE.md). Training and evaluation data are credited in the companion repos. Nexar Open Data License citation: Moura, Daniel C., and Zvitia, Orly. "Nexar Collison Dataset." Hugging Face, 2025, https://huggingface.co/datasets/nexar-ai/nexar_collision_prediction

## Limitations

- Warning only. The app is a driver aid, not a safety system, and it has no certification.
- Phone timings above are single runs on one iPhone 15 Pro and move with heat; the current collision models have no recorded phone latency.
- Thresholds for two of the four collision variants (truck filter, extra teacher) are not verified.
- The showcase cannot be reproduced end to end because the app and its clip library are private.
- Android on a physical phone: unverified.

## Citation of third-party work

openpilot (comma.ai), YOLO26 (Ultralytics), BDD100K, TwinLiteNet+, BADAS (Nexar), V-JEPA 2 (Meta), Nexar Collision Prediction dataset, OpenStreetMap, Piper and VieNeu voices. See NOTICE.md.
