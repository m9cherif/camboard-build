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

class HandPose {
  const HandPose({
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
    required this.indexOnly,
    required this.thumbExtension,
    required this.indexExtension,
    required this.middleExtension,
    required this.ringExtension,
    required this.pinkyExtension,
    required this.thumbSeparation,
    required this.valid,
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
  final bool indexOnly;
  final double thumbExtension;
  final double indexExtension;
  final double middleExtension;
  final double ringExtension;
  final double pinkyExtension;
  final double thumbSeparation;
  final bool valid;
}

/// High-level hand intent used by the interaction layer.
///
/// Fully open hand = tracking only. Thumb + index open while middle/ring/pinky
/// are closed = interaction (touch / draw / erase). Other shapes stay neutral.
enum HandIntent { track, interact, neutral }

HandIntent handIntentForPose(HandPose pose, {bool requireThumb = false}) {
  if (!pose.valid) return HandIntent.neutral;
  if (pose.openPalm) return HandIntent.track;
  if (pose.indexOnly && (!requireThumb || pose.thumb)) return HandIntent.interact;
  return HandIntent.neutral;
}

double _pointDistance(NormalizedLandmark a, NormalizedLandmark b) => math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));

double _pixelDistance(NormalizedLandmark a, NormalizedLandmark b, int width, int height) => math.sqrt(math.pow((a.x - b.x) * width, 2) + math.pow((a.y - b.y) * height, 2));

double _segmentExtension(List<NormalizedLandmark> landmarks, int mcp, int pip, int dip, int tip) {
  double d(int a, int b) => _pointDistance(landmarks[a], landmarks[b]);
  final total = d(mcp, pip) + d(pip, dip) + d(dip, tip);
  if (total <= 1e-6) return 0;
  final straightness = (d(mcp, tip) / total).clamp(0.0, 1.0).toDouble();
  final outward = d(0, tip) > d(0, mcp) * 1.08 ? 1.0 : 0.0;
  return (straightness * 0.8 + outward * 0.2).clamp(0.0, 1.0).toDouble();
}

bool _tipBeyondJoint(List<NormalizedLandmark> landmarks, int mcp, int tip, int pip) {
  final wrist = landmarks[0];
  return _pointDistance(landmarks[tip], wrist) > _pointDistance(landmarks[pip], wrist) * 1.03;
}

HandPose detectHandGesture(HandDetection hand) {
  final landmarks = hand.landmarks;
  if (landmarks.length < 21) {
    return const HandPose(
      thumb: false,
      index: false,
      middle: false,
      ring: false,
      pinky: false,
      indexMiddleDistance: 0,
      thumbIndexDistance: 0,
      leftPinch: false,
      rightPinch: false,
      openPalm: false,
      closedFist: false,
      indexOnly: false,
      thumbExtension: 0,
      indexExtension: 0,
      middleExtension: 0,
      ringExtension: 0,
      pinkyExtension: 0,
      thumbSeparation: 0,
      valid: false,
    );
  }
  final handScale = math.max(_pointDistance(landmarks[0], landmarks[9]), 1e-6);
  final thumbExt = _segmentExtension(landmarks, 1, 2, 3, 4);
  final thumbSeparation = _pointDistance(landmarks[4], landmarks[5]) / handScale;
  final indexExt = _segmentExtension(landmarks, 5, 6, 7, 8);
  final middleExt = _segmentExtension(landmarks, 9, 10, 11, 12);
  final ringExt = _segmentExtension(landmarks, 13, 14, 15, 16);
  final pinkyExt = _segmentExtension(landmarks, 17, 18, 19, 20);
  final index = indexExt >= 0.58 && _tipBeyondJoint(landmarks, 5, 8, 6);
  final middle = middleExt >= 0.58 && _tipBeyondJoint(landmarks, 9, 12, 10);
  final ring = ringExt >= 0.58 && _tipBeyondJoint(landmarks, 13, 16, 14);
  final pinky = pinkyExt >= 0.58 && _tipBeyondJoint(landmarks, 17, 20, 18);
  // MediaPipe often reports the thumb as straight even when it is tucked
  // across the palm. Use thumb/index-MCP separation to detect openness.
  final thumb = thumbExt >= 0.58 && thumbSeparation >= 0.38;
  final scale = hand.width / 640;
  final leftThreshold = 25 * scale;
  final rightThreshold = 35 * scale;
  final indexMiddleDistance = _pixelDistance(landmarks[8], landmarks[12], hand.width, hand.height);
  final thumbIndexDistance = _pixelDistance(landmarks[4], landmarks[8], hand.width, hand.height);
  // The thumb is often reported as straight even when tucked. Treat the
  // four non-thumb fingers as the reliable shape, then optionally require a
  // spatially open thumb.
  final openPalm = index && middle && ring && pinky;
  final closedFist = !thumb && !index && !middle && !ring && !pinky;
  final otherMax = math.max(math.max(middleExt, ringExt), pinkyExt);
  final indexOnly = indexExt >= 0.45 && indexExt > otherMax + 0.10;
  final leftPinch = index && middle && indexMiddleDistance < leftThreshold;
  final rightPinch = index && thumb && thumbIndexDistance < rightThreshold;
  return HandPose(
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
    indexOnly: indexOnly,
    thumbExtension: thumbExt,
    indexExtension: indexExt,
    middleExtension: middleExt,
    ringExtension: ringExt,
    pinkyExtension: pinkyExt,
    thumbSeparation: thumbSeparation,
    valid: true,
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
