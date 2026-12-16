# CamBoard Architecture

CamBoard turns a projected whiteboard into an interactive surface by tracking a pen or colored marker with a device camera. The shared model is: camera frame -> marker detection -> normalized point -> four-point calibration -> pointer/drawing/click output.

## Main application
The primary app is one Flutter project in `flutter/`, targeting Android, Web, and Windows. `flutter_webrtc` supplies a cross-platform local camera stream; the UI exposes camera status, switching, pause, calibration, and Track/Draw/Click modes. `SharedPreferences` stores calibration points. Marker detection is intentionally isolated from presentation so Android/Windows can use a native processor and Web can use Canvas/ImageBitmap without changing the interaction model.

## Supporting implementations
`python/` contains an OpenCV desktop fallback with optional PyAutoGUI output. `web/` contains a no-dependency browser prototype for quick testing. `system/` documents projector placement, lighting, calibration order, and the normalized coordinate contract.

## Design
Optical Classroom uses a bright, trustworthy educational instrument aesthetic: off-white canvas, cobalt controls, ink navy text, mint success, and amber warning. The layout keeps a live camera rail beside a wide projected-surface work area. Four-corner calibration markers and lens rings make the optical mapping legible during setup. Controls are direct and classroom-safe: Start, Pause, Recalibrate, Switch camera, Track, Draw, and Click.
