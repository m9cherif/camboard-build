# CamBoard Architecture

Camera frame -> board detection -> marker tracking -> normalized point -> four-point homography -> pointer/ink/click output. Processing is local; frames are never uploaded by default.

## Shared contract
Every implementation emits a normalized point `(x, y)` in 0..1. Calibration corners are ordered top-left, top-right, bottom-right, bottom-left. A planar homography maps camera space to board space, and its inverse maps taps back to the camera.

## Layers
- **Detection:** `web/js/detector.js`, `python/camboard/detect.py`, `flutter/lib/ai.dart` (`LocalBoardDetector`). Bright-component/edge scoring, corner refinement, `quadScore` validation (rectangularity + aspect), rejection of degenerate quads.
- **AI seeding (keyless):** `web/js/ai.js`, `python/camboard/ai.py`, `flutter/lib/ai.dart`. Ollama `/api/generate` with a vision model, or Puter.js in the browser. The model returns corners as JSON; parsing normalizes pixel or 0..1 coordinates, re-orders, validates area, and falls back to local CV on failure.
- **Tracking:** `web/js/tracker.js`, `python/camboard/tracker.py`, `flutter/lib/tracker.dart`. HSV thresholding with weighted centroid, learn-colour, and a Kalman filter for smoothing.
- **Calibration:** `web/js/calibration.js`, `python/camboard/calibration.py`, `flutter/lib/homography.dart`. Homography solve, inverse, persistence, import/export.
- **Control:** `web/js/control.js`, `python/camboard/control.py`, `flutter/lib/control.dart`. Token-authenticated WebSocket bridge; allowlisted actions; dry-run mode.
- **Gestures:** `web/js/gestures.js`, `python/camboard/gestures.py`. Dwell click, right click, scroll zones.

## Flutter structure
`main.dart` owns the camera renderer, a `RepaintBoundary` snapshot loop, calibration state and UI. `homography.dart` (geometry + Kalman), `tracker.dart` (marker tracking), `ai.dart` (board AI + local detector), `control.dart` (bridge client), `settings.dart` (persistence), `board_painter.dart` (ink and overlay painters).

## Supporting implementations
`python/` is the desktop agent and bridge host. `web/` is the dependency-free PWA used for quick testing and as the reference UI. `system/` documents placement, lighting, calibration order and the coordinate contract.

## Design
Off-white canvas, cobalt controls, ink navy text, mint success, amber warning. A live camera rail sits beside a wide board work area; lens-ring corner markers and a dwell ring make the optical mapping legible during setup. Controls stay classroom-safe: Start, Pause, Recalibrate, Switch camera, Track, Draw, Erase, Click, Scroll.
