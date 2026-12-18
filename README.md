# CamBoard Interactive Projector

CamBoard turns a projected whiteboard into an interactive surface using the device camera instead of a dedicated ceiling sensor. Camera frames stay on the device.

Three implementations share the same model: **camera frame -> board detection -> marker tracking -> four-point homography -> pointer / ink / click**.

| Target | Path | Stack |
| --- | --- | --- |
| Browser (PWA) | `index.html`, `web/` | Vanilla JS, Canvas, WebRTC |
| Desktop agent | `python/` | OpenCV, WebSocket bridge |
| Mobile / desktop app | `flutter/` | Flutter + flutter_webrtc |

## Board detection without an API key

Everything works out of the box with no account, API key, or login:

- **On-device board detector (default and automatic):** finds the board outline from the camera frame and refines corners locally. Press **Detect board** or let auto-detect run on the first frame.
- **Manual calibration:** if automatic detection misses, press **Calibrate** and place the four corners with the magnifier.
- **Optional local Ollama vision:** if you already run a local vision model (`llava`, `moondream`, `gemma3`) at `http://127.0.0.1:11434`, it can seed board corners through the Python API. It is not required for the browser app.

## NVIDIA AI helper and vision

The **AI helper** and AI-assisted board/fingertip detection use NVIDIA through the server-side `/web/api/nvidia.php` proxy. No key or login is needed in the browser, and the key is never shipped to clients.

- Local on-device vision handles continuous tracking; NVIDIA AI helps detect board corners and reacquire the pointing fingertip about once per second.
- If the server proxy is unavailable, the app falls back to local Ollama/Pollinations providers; free Pollinations requests may still cool down and retry automatically.
- AI board detection and fingertip reacquisition send camera frames to NVIDIA via the proxy. The AI helper sends only the typed question.
- Board detection itself never depends on an external AI provider.

## Features

- Automatic on-device board detection + manual four-corner calibration with draggable corners and magnifier.
- NVIDIA-powered AI setup assistant and vision through a server-side proxy, with local/free fallbacks.
- Precise tracking for a bare finger (automatic skin/fingertip fallback) or a colored marker with presets, learn-colour, sub-pixel centroid refinement, One Euro smoothing, adaptive ROI gating, motion prediction, Kalman smoothing and confidence.
- Modes: Track, Draw, Erase, Click (dwell), Scroll.
- Tools: pen, highlighter, line, rectangle, ellipse, arrow and laser pointer; multi-page ink with prev/next/new page, undo, redo, clear, save board as PNG.
- Precision controls: latency compensation, grid snap, grid overlay; temporal quad consensus for stable automatic calibration.
- Presentation keys through the bridge (start/end/next/prev/black).
- Camera device/resolution selection, mirror, pause/resume, fullscreen, wake lock, screen recording (web).
- Full host control through the agent bridge: pointer move/click/scroll, keyboard, media, volume, brightness, screenshot, app launch allowlist, lock, clipboard, notifications, window/screen info.
- Persisted settings and calibration, calibration import/export.

## Browser app

```bash
cd web && bun test          # 79 unit tests, no dependencies
python3 -m http.server 8080 # then open http://localhost:8080/
```

Serve over HTTPS or localhost so the camera works. `web/sw.js` and `web/manifest.webmanifest` make it installable.

## Desktop agent

```bash
cd python
pip install -r requirements.txt
python -m camboard --selftest           # synthetic pipeline check
python -m camboard --camera 0 --mouse   # live tracking + pointer output
python -m camboard --serve              # WebSocket bridge + web UI on :8080
python -m camboard --serve --bridge-only # control bridge without camera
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

The app does live board detection (local + optional Ollama), calibration, marker tracking, ink, dwell click/scroll, and bridge control. The Windows app includes built-in device control through WebView2, so no Python bridge or pairing token is needed. On Android add camera permission to `android/app/src/main/AndroidManifest.xml`; on Windows enable camera privacy permission.

## Device control bridge

In the Windows app, `flutter/lib/device_bridge.dart` provides built-in native control over WebView2 `postMessage`, so control connects automatically without a token, local server, or mixed-content WebSocket. In a browser, the Python agent exposes a token-authenticated WebSocket (`--serve`, `--token`). Both transports send `{"type":"cmd","action":"pointer.move","args":{"x":0.5,"y":0.4}}` and receive `ack`/`error`. Control actions are allowlisted, and launching apps requires an explicit allowlist. See `system/DEPLOYMENT.md`.

## Tests

```bash
cd web && bun test
cd python && python3 -m unittest discover -s tests -t .
cd flutter && flutter test
```

Python/OpenCV on constrained hosts may need `OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1`.

## Projector system

Follow `system/DEPLOYMENT.md`: fixed camera, four corners in top-left/top-right/bottom-right/bottom-left order, and a normalized `(x, y)` in 0..1 as the shared contract.
