Android APK is built locally and served as camboard-android.apk.

Windows builds are produced by .github/workflows/build.yml on a Windows runner. After the workflow completes, copy camboard-windows.zip into this downloads directory and publish the website again; the site can then link it as /downloads/camboard-windows.zip.

The Flutter app now includes local + keyless Ollama board detection, four-corner calibration, marker tracking, ink, dwell click/scroll, and device-bridge control. Run `cd flutter && flutter pub get && flutter analyze && flutter test` before packaging a release.
