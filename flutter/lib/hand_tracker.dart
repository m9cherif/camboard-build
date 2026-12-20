import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mediapipe_vision/mediapipe_vision.dart';

class HandDetection {
  const HandDetection({
    required this.landmarks,
    required this.width,
    required this.height,
    required this.confidence,
    required this.handedness,
    required this.timestampMs,
    this.worldLandmarks = const <Landmark>[],
  });

  final List<NormalizedLandmark> landmarks;
  final List<Landmark> worldLandmarks;
  final int width;
  final int height;
  final double confidence;
  final String handedness;
  final int timestampMs;

  NormalizedLandmark get tip => landmarks[8];
}

class HandGesture {
  const HandGesture({
    required this.thumb,
    required this.index,
    required this.middle,
    required this.ring,
    required this.pinky,
    required this.indexMiddleDistance,
    required this.thumbIndexDistance,
    required this.leftPinch,
    required this.rightPinch,
    required this.openPalm,
    required this.closedFist,
  });

  final bool thumb;
  final bool index;
  final bool middle;
  final bool ring;
  final bool pinky;
  final double indexMiddleDistance;
  final double thumbIndexDistance;
  final bool leftPinch;
  final bool rightPinch;
  final bool openPalm;
  final bool closedFist;
}

double _pointDistance(NormalizedLandmark a, NormalizedLandmark b) => math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));

double _pixelDistance(NormalizedLandmark a, NormalizedLandmark b, int width, int height) => math.sqrt(math.pow((a.x - b.x) * width, 2) + math.pow((a.y - b.y) * height, 2));

HandGesture detectHandGesture(HandDetection hand) {
  final landmarks = hand.landmarks;
  final wrist = landmarks[0];
  final thumb = _pointDistance(landmarks[4], wrist) > _pointDistance(landmarks[3], wrist);
  final index = _pointDistance(landmarks[8], wrist) > _pointDistance(landmarks[6], wrist);
  final middle = _pointDistance(landmarks[12], wrist) > _pointDistance(landmarks[10], wrist);
  final ring = _pointDistance(landmarks[16], wrist) > _pointDistance(landmarks[14], wrist);
  final pinky = _pointDistance(landmarks[20], wrist) > _pointDistance(landmarks[18], wrist);
  final scale = hand.width / 640;
  final leftThreshold = 25 * scale;
  final rightThreshold = 35 * scale;
  final indexMiddleDistance = _pixelDistance(landmarks[8], landmarks[12], hand.width, hand.height);
  final thumbIndexDistance = _pixelDistance(landmarks[4], landmarks[8], hand.width, hand.height);
  final openPalm = thumb && index && middle && ring && pinky;
  final closedFist = !thumb && !index && !middle && !ring && !pinky;
  final leftPinch = index && middle && indexMiddleDistance < leftThreshold;
  final rightPinch = index && thumb && thumbIndexDistance < rightThreshold;
  return HandGesture(
    thumb: thumb,
    index: index,
    middle: middle,
    ring: ring,
    pinky: pinky,
    indexMiddleDistance: indexMiddleDistance,
    thumbIndexDistance: thumbIndexDistance,
    leftPinch: leftPinch,
    rightPinch: rightPinch,
    openPalm: openPalm,
    closedFist: closedFist,
  );
}

class HandTracker {
  HandLandmarker? _landmarker;
  Future<bool>? _initializing;
  int _lastTimestamp = 0;
  bool _loading = false;
  String? _error;

  bool get ready => _landmarker != null;
  bool get loading => _loading;
  String? get error => _error;

  Future<bool> ensure() {
    if (_landmarker != null) return Future<bool>.value(true);
    return _initializing ??= _create();
  }

  Future<bool> _create() async {
    _loading = true;
    _error = null;
    try {
      _landmarker = await HandLandmarker.create(
        HandLandmarkerOptions(
          model: VisionModels.handLandmarker,
          runningMode: RunningMode.video,
          numHands: 1,
          minHandDetectionConfidence: 0.7,
          minHandPresenceConfidence: 0.7,
          minTrackingConfidence: 0.7,
        ),
      );
      return true;
    } catch (error) {
      _error = '$error';
      return false;
    } finally {
      _loading = false;
      _initializing = null;
    }
  }

  Future<HandDetection?> detect(Uint8List rgba, int width, int height, double timestampMs) async {
    final landmarker = _landmarker;
    if (landmarker == null || width <= 0 || height <= 0) return null;
    var timestamp = timestampMs.floor();
    if (timestamp <= _lastTimestamp) timestamp = _lastTimestamp + 1;
    _lastTimestamp = timestamp;
    try {
      final result = await landmarker.detectForVideo(
        VisionImage.fromPixels(
          pixels: rgba,
          width: width,
          height: height,
          format: VisionPixelFormat.rgba,
        ),
        timestampMilliseconds: timestamp,
      );
      _error = null;
      final hands = result.handLandmarks;
      if (hands.isEmpty || hands.first.length < 21) return null;
      final handedness = result.handedness.isNotEmpty && result.handedness.first.isNotEmpty ? result.handedness.first.first : null;
      final score = handedness != null && handedness.score.isFinite ? handedness.score : 0.95;
      return HandDetection(
        landmarks: hands.first,
        worldLandmarks: result.handWorldLandmarks.isNotEmpty ? result.handWorldLandmarks.first : const <Landmark>[],
        width: result.imageWidth > 0 ? result.imageWidth : width,
        height: result.imageHeight > 0 ? result.imageHeight : height,
        confidence: score.clamp(0.5, 1.0).toDouble(),
        handedness: handedness?.categoryName ?? 'Unknown',
        timestampMs: timestamp,
      );
    } catch (error) {
      _error = '$error';
      return null;
    }
  }

  Future<void> dispose() async {
    final landmarker = _landmarker;
    _landmarker = null;
    _initializing = null;
    if (landmarker != null) {
      try {
        await landmarker.dispose();
      } catch (_) {}
    }
  }
}
