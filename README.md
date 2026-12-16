# CamBoard Interactive Projector

CamBoard uses a device camera instead of a dedicated ceiling sensor to turn a projected whiteboard into an interactive surface. The main application is one Flutter project targeting **Android, Web, and Windows**. It uses `flutter_webrtc` for a shared camera stream, four-point calibration, and a common UI. Camera frames remain local by default.

## Flutter app: Android, Web, Windows

From `flutter/`:

```bash
flutter pub get
flutter run -d chrome       # Web
flutter run -d windows      # Windows
flutter run -d <android>    # Android
```

The app provides camera permission/error handling, live preview, camera switching, pause/resume, Track/Draw/Click modes, four-point calibration, and saved calibration points through SharedPreferences. On Android, add camera permission to `android/app/src/main/AndroidManifest.xml`. On Windows, enable the camera privacy permission for the built executable. On Web, use HTTPS or localhost for camera access.

The current Flutter scaffold deliberately separates camera acquisition from marker detection. The next production step is to process `MediaStreamTrack` frames with a native image processor (Android/Windows) or a Canvas/ImageBitmap processor (Web), then emit a normalized `(x, y)` point into the calibrated board layer.

## Python/OpenCV fallback

Install `opencv-python`; optionally install `pyautogui` for OS mouse control. Run `python3 python/camboard.py --camera 0`, press `c`, then press Space over each marker position. Use `m` to toggle mouse output and `q` to quit.

## Projector system

Follow `system/DEPLOYMENT.md`. Keep the camera fixed, calibrate top-left, top-right, bottom-right, and bottom-left, and treat the normalized calibrated point as the shared input contract. OS-level mouse injection is opt-in.

## Important prototype note

The Flutter SDK is not installed in the current build sandbox, so Flutter compilation could not be run here. The source and dependency contract are prepared for the three requested targets; run `flutter doctor`, `flutter pub get`, and `flutter analyze` on a Flutter-enabled workstation before deployment.
