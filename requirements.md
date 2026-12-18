# CamBoard Requirements

1. Provide the same camera-based interactive-board concept in a browser PWA, a Python/OpenCV desktop agent, and a Flutter app for Android, Web and Windows.
2. Detect the board surface automatically with local computer vision and server-side NVIDIA AI assistance, with optional local Ollama vision; never require a browser key, account, or login.
3. Reject unreliable board quads (degenerate, low area, extreme aspect) and fall back to manual calibration.
4. Support four-point calibration with draggable corners, persist it locally, and export/import it.
5. Track a bare finger or a bright/coloured marker with configurable presets, learn-colour, and Kalman smoothing; expose confidence.
6. Modes: Track, Draw, Erase, Click (dwell), Scroll; plus ink colour/width, undo, redo, clear, and PNG export.
7. Show the detected point as an overlay and expose pause/resume, recalibrate, and camera switching.
8. Map the calibrated point into board space, and optionally control the host: pointer, keyboard, media, volume, brightness, screenshot, allowlisted app launch, lock, clipboard, notifications.
9. Keep device control behind an explicit, token-authenticated bridge with an action allowlist and a dry-run mode; app launch requires an allowlist.
10. Do not upload camera frames by default. Processing is local on the device.
11. Provide automated tests for geometry, detection, tracking, calibration, AI parsing, and the pipeline in each implementation.
12. Deployment still needs camera placement, lighting, marker colour and OS permissions tuned; document these.
