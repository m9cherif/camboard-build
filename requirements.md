# CamBoard Requirements

1. Provide four implementations of the same camera-based interactive-board concept: browser, Python/OpenCV desktop, Flutter Android, and a projector-ready system integration.
2. Support device-camera permission handling and visible camera/connection state.
3. Support four-point calibration and persist the calibration in local storage where available.
4. Track a bright/colored pen or marker with adjustable detection settings.
5. Show the detected point as an overlay and expose drawing, undo, clear, pause, recalibrate, and camera-switch controls.
6. Map the calibrated point to the projected-board coordinate system. The system integration may optionally emit mouse movement/click events.
7. Do not upload camera frames by default. Processing is local on the device.
8. The first implementation is a functional prototype; robust classroom deployment still needs camera placement, lighting, marker color, and OS permissions to be tuned.
