# Flutter platform setup

## Android
Add `<uses-permission android:name="android.permission.CAMERA" />` to `android/app/src/main/AndroidManifest.xml`. Request runtime permission before opening the stream on Android 6+.

## Web
Run on localhost or HTTPS. Browser permissions are granted by the user. `flutter_webrtc` uses `navigator.mediaDevices.getUserMedia` under the hood.

## Windows
Enable the Windows Camera privacy capability for the packaged application and ensure the desktop runner has camera access. `flutter_webrtc` provides the local media stream; test against the exact Windows camera driver used in the classroom.

## Detection integration
Keep the marker detector as a service that accepts frames and returns `DetectedPoint(x, y, confidence)`. Do not upload frames. Recommended production options are OpenCV/FFI on Windows and Android, and Canvas/ImageBitmap processing on Web.
