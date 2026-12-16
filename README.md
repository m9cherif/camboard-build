# CamBoard Interactive Projector

CamBoard turns a projected whiteboard into an interactive surface using the device camera instead of a dedicated ceiling sensor. Camera frames stay on the device.

Three implementations share the same model: **camera frame -> board detection -> marker tracking -> four-point homography -> pointer / ink / click**.

| Target | Path | Stack |
| --- | --- | --- |
| Browser (PWA) | `index.html`, `web/` | Vanilla JS, Canvas, WebRTC |
| Desktop agent | `python/` | OpenCV, WebSocket bridge |
| Mobile / desktop app | `flutter/` | Flutter + flutter_webrtc |

## Board detection without an API key

Board detection runs locally first, and AI is optional:

- **Local CV detector (always on):** brightness/edge scoring plus corner refinement, then a rectangularity/aspect `quadScore`.
- **Ollama vision (keyless, local):** any vision model (`llava`, `moondream`, `qwen2.5vl`, `gemma3`) at `http://127.0.0.1:11434`. No API key; the model only seeds corners, which are then validated and re-ordered locally.
- **Puter.js (keyless, browser only):** optional browser-side vision provider in `web/js/ai.js`.

There is no keyless hosted vision model in Pollinations (only text models), so remote AI vision is not used. Degenerate or low-area quads are rejected instead of being applied.

## Features

- Keyless AI board detection + manual four-corner calibration with draggable corners and magnifier.
- Precise HSV marker tracking with presets, learn-colour, sub-pixel centroid refinement, One Euro smoothing, adaptive ROI gating, motion prediction, Kalman smoothing and confidence.
- Modes: Track, Draw, Erase, Click (dwell), Scroll.
- Tools: pen, highlighter, line, rectangle, ellipse, arrow and laser pointer; multi-page ink with prev/next/new page, undo, redo, clear, save board as PNG.
- Precision controls: latency compensation, grid snap, grid overlay; temporal quad consensus for stable automatic calibration.
- Presentation keys through the bridge (start/end/next/prev/black).
- Camera device/resolution selection, mirror, pause/resume, fullscreen, wake lock, screen recording (web).
- Full host control through the agent bridge: pointer move/click/scroll, keyboard, media, volume, brightness, screenshot, app launch allowlist, lock, clipboard, notifications, window/screen info.
- Persisted settings and calibration, calibration import/export.

## Browser app

```bash
cd web && npm test          # 38 unit tests, no dependencies
python3 -m http.server 8080 # then open http://localhost:8080/
```

Serve over HTTPS or localhost so the camera works. `web/sw.js` and `web/manifest.webmanifest` make it installable.

## Desktop agent

```bash
cd python
pip install -r requirements.txt
python -m camboard --selftest           # synthetic pipeline check
python -m camboard --camera 0 --mouse   # live tracking + pointer output
python -m camboard --serve --mouse      # WebSocket bridge + web UI on :8080
```

See `python/README.md` for flags and hotkeys. Use `--dry-run` to log control actions without executing them.

## Flutter app

```bash
cd flutter
flutter pub get
flutter analyze
flutter test
flutter run -d chrome    # Web
flutter run -d windows   # Windows
flutter run -d <android> # Android
```

The app does live board detection (local + optional Ollama), calibration, marker tracking, ink, dwell click/scroll, and bridge control. On Android add camera permission to `android/app/src/main/AndroidManifest.xml`; on Windows enable camera privacy permission.

## Device control bridge

The Python agent exposes a token-authenticated WebSocket (`--serve`, `--token`). The web and Flutter clients send `{"type":"cmd","action":"pointer.move","args":{"x":0.5,"y":0.4}}` and receive `ack`/`error`. Control actions are allowlisted, and launching apps requires an explicit allowlist. See `system/DEPLOYMENT.md`.

## Tests

```bash
cd web && npm test
cd python && python3 -m unittest discover -s tests -t .
cd flutter && flutter test
```

Python/OpenCV on constrained hosts may need `OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1`.

## Projector system

Follow `system/DEPLOYMENT.md`: fixed camera, four corners in top-left/top-right/bottom-right/bottom-left order, and a normalized `(x, y)` in 0..1 as the shared contract.
