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

/// Smooths finger extension measurements and re-applies deterministic pose
/// rules. This reduces open/closed flicker for distant hands.
class HandPoseSmoother {
  double? _thumb;
  double? _index;
  double? _middle;
  double? _ring;
  double? _pinky;
  double? _separation;

  void reset() {
    _thumb = null;
    _index = null;
    _middle = null;
    _ring = null;
    _pinky = null;
    _separation = null;
  }

  HandPose update(HandPose raw, {double alpha = 0.35}) {
    if (!raw.valid) return raw;
    double smooth(double? previous, double value) => previous == null ? value : previous + (value - previous) * alpha;
    final thumbExt = _thumb = smooth(_thumb, raw.thumbExtension);
    final indexExt = _index = smooth(_index, raw.indexExtension);
    final middleExt = _middle = smooth(_middle, raw.middleExtension);
    final ringExt = _ring = smooth(_ring, raw.ringExtension);
    final pinkyExt = _pinky = smooth(_pinky, raw.pinkyExtension);
    final separation = _separation = smooth(_separation, raw.thumbSeparation);
    final thumb = thumbExt >= 0.58 && separation >= 0.38;
    final index = indexExt >= 0.58;
    final middle = middleExt >= 0.58;
    final ring = ringExt >= 0.58;
    final pinky = pinkyExt >= 0.58;
    final otherMax = math.max(math.max(middleExt, ringExt), pinkyExt);
    return HandPose(
      thumb: thumb,
      index: index,
      middle: middle,
      ring: ring,
      pinky: pinky,
      indexMiddleDistance: raw.indexMiddleDistance,
      thumbIndexDistance: raw.thumbIndexDistance,
      leftPinch: raw.leftPinch,
      rightPinch: raw.rightPinch,
      openPalm: index && middle && ring && pinky,
      closedFist: !thumb && !index && !middle && !ring && !pinky,
      indexOnly: indexExt >= 0.45 && indexExt > otherMax + 0.10,
      thumbExtension: thumbExt,
      indexExtension: indexExt,
      middleExtension: middleExt,
      ringExtension: ringExt,
      pinkyExtension: pinkyExt,
      thumbSeparation: separation,
      valid: true,
    );
  }
}

/// Requires consecutive frames before changing intent, preventing pose flicker
/// from starting or stopping a stroke for one noisy frame.
class HandIntentFilter {
  HandIntent _current = HandIntent.neutral;
  HandIntent _candidate = HandIntent.neutral;
  int _count = 0;

  void reset() {
    _current = HandIntent.neutral;
    _candidate = HandIntent.neutral;
    _count = 0;
  }

  HandIntent update(HandIntent raw, {int confirmFrames = 2}) {
    if (raw == _current) {
      _candidate = raw;
      _count = 0;
      return _current;
    }
    if (raw == _candidate) {
      _count++;
    } else {
      _candidate = raw;
      _count = 1;
    }
    if (_count >= confirmFrames) {
      _current = raw;
      _count = 0;
    }
    return _current;
  }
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
  double? _lastTipX;
  double? _lastTipY;
  double? _lastTipAtMs;
  double _tipVelocityX = 0;
  double _tipVelocityY = 0;
  double? _lastHandScale;
  int _cropMisses = 0;
  int _emptyFrames = 0;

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
          // Lower thresholds for distant hands. The surface/contact gates in
          // TouchDetector prevent weak landmarks from starting interaction.
          minHandDetectionConfidence: 0.25,
          minHandPresenceConfidence: 0.25,
          minTrackingConfidence: 0.25,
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

  int _nextTimestamp(double timestampMs) {
    var timestamp = timestampMs.floor();
    if (timestamp <= _lastTimestamp) timestamp = _lastTimestamp + 1;
    _lastTimestamp = timestamp;
    return timestamp;
  }

  ({int x, int y, int width, int height})? _cropAroundLastTip(int width, int height, double timestampMs) {
    final lastX = _lastTipX;
    final lastY = _lastTipY;
    if (lastX == null || lastY == null || _cropMisses > 2) return null;
    final lastAt = _lastTipAtMs;
    final dt = lastAt == null ? 0.0 : ((timestampMs - lastAt) / 1000).clamp(0.0, 0.25).toDouble();
    final speed = math.sqrt(_tipVelocityX * _tipVelocityX + _tipVelocityY * _tipVelocityY);
    final handScale = _lastHandScale ?? 0.25;
    // Small/distant hands get a tighter crop; fast motion gets a larger crop
    // and a short velocity look-ahead so the hand stays inside it.
    final baseSize = handScale < 0.08 ? 0.26 : (handScale < 0.15 ? 0.30 : 0.36);
    final cropSize = (baseSize + speed * 0.06).clamp(0.22, 0.58).toDouble();
    final lookAhead = (0.035 + speed * 0.012).clamp(0.03, 0.10).toDouble();
    final centerX = (lastX + _tipVelocityX * lookAhead).clamp(0.0, 1.0).toDouble();
    final centerY = (lastY + _tipVelocityY * lookAhead).clamp(0.0, 1.0).toDouble();
    final cropWidth = (width * cropSize).round().clamp(64, width);
    final cropHeight = (height * cropSize).round().clamp(64, height);
    if (cropWidth >= width * 0.95 || cropHeight >= height * 0.95) return null;
    final x = ((centerX * width) - cropWidth / 2).round().clamp(0, width - cropWidth);
    final y = ((centerY * height) - cropHeight / 2).round().clamp(0, height - cropHeight);
    if (dt <= 0) {
      // No usable velocity yet.
      _tipVelocityX = 0;
      _tipVelocityY = 0;
    }
    return (x: x, y: y, width: cropWidth, height: cropHeight);
  }

  Uint8List _cropRgba(Uint8List rgba, int width, int x, int y, int cropWidth, int cropHeight) {
    final out = Uint8List(cropWidth * cropHeight * 4);
    final rowBytes = cropWidth * 4;
    for (var row = 0; row < cropHeight; row++) {
      final src = ((y + row) * width + x) * 4;
      out.setRange(row * rowBytes, (row + 1) * rowBytes, rgba, src);
    }
    return out;
  }

  HandDetection? _toDetection(HandLandmarkerResult result, int fullWidth, int fullHeight, int timestamp, ({int x, int y, int width, int height})? crop) {
    final hands = result.handLandmarks;
    if (hands.isEmpty || hands.first.length < 21) return null;
    final handedness = result.handedness.isNotEmpty && result.handedness.first.isNotEmpty ? result.handedness.first.first : null;
    final score = handedness != null && handedness.score.isFinite ? handedness.score : 0.8;
    var landmarks = hands.first;
    if (crop != null) {
      final sx = crop.width / fullWidth;
      final sy = crop.height / fullHeight;
      final ox = crop.x / fullWidth;
      final oy = crop.y / fullHeight;
      landmarks = hands.first
          .map((point) => NormalizedLandmark(
                x: ox + point.x * sx,
                y: oy + point.y * sy,
                z: point.z * sx,
                visibility: point.visibility,
                presence: point.presence,
                name: point.name,
              ))
          .toList(growable: false);
    }
    if (landmarks[8].x.isFinite && landmarks[8].y.isFinite) {
      final previousX = _lastTipX;
      final previousY = _lastTipY;
      final previousAt = _lastTipAtMs;
      final tipX = landmarks[8].x;
      final tipY = landmarks[8].y;
      final elapsed = previousAt == null ? 0.0 : ((timestamp - previousAt) / 1000).clamp(0.008, 0.25).toDouble();
      if (previousX != null && previousY != null && elapsed > 0) {
        final rawVx = (tipX - previousX) / elapsed;
        final rawVy = (tipY - previousY) / elapsed;
        _tipVelocityX = _tipVelocityX * 0.55 + rawVx * 0.45;
        _tipVelocityY = _tipVelocityY * 0.55 + rawVy * 0.45;
      }
      _lastTipX = tipX;
      _lastTipY = tipY;
      _lastTipAtMs = timestamp.toDouble();
      final dx = landmarks[9].x - landmarks[0].x;
      final dy = landmarks[9].y - landmarks[0].y;
      _lastHandScale = math.sqrt(dx * dx + dy * dy);
      _cropMisses = 0;
      _emptyFrames = 0;
    }
    return HandDetection(
      landmarks: landmarks,
      worldLandmarks: result.handWorldLandmarks.isNotEmpty ? result.handWorldLandmarks.first : const <Landmark>[],
      width: fullWidth,
      height: fullHeight,
      confidence: score.clamp(0.25, 1.0).toDouble(),
      handedness: handedness?.categoryName ?? 'Unknown',
      timestampMs: timestamp,
    );
  }

  ({int x, int y, int width, int height}) _widenCrop(({int x, int y, int width, int height}) crop, int fullWidth, int fullHeight) {
    final current = math.max(crop.width / fullWidth, crop.height / fullHeight);
    final wideSize = (current + 0.28).clamp(0.42, 0.82).toDouble();
    final cropWidth = (fullWidth * wideSize).round().clamp(64, fullWidth);
    final cropHeight = (fullHeight * wideSize).round().clamp(64, fullHeight);
    final centerX = crop.x + crop.width / 2;
    final centerY = crop.y + crop.height / 2;
    final x = (centerX - cropWidth / 2).round().clamp(0, fullWidth - cropWidth);
    final y = (centerY - cropHeight / 2).round().clamp(0, fullHeight - cropHeight);
    return (x: x, y: y, width: cropWidth, height: cropHeight);
  }

  Future<HandDetection?> _detectCrop(HandLandmarker landmarker, Uint8List rgba, int fullWidth, int fullHeight, double timestampMs, ({int x, int y, int width, int height}) crop) async {
    final timestamp = _nextTimestamp(timestampMs);
    final cropPixels = _cropRgba(rgba, fullWidth, crop.x, crop.y, crop.width, crop.height);
    final result = await landmarker.detectForVideo(
      VisionImage.fromPixels(pixels: cropPixels, width: crop.width, height: crop.height, format: VisionPixelFormat.rgba),
      timestampMilliseconds: timestamp,
    );
    return _toDetection(result, fullWidth, fullHeight, timestamp, crop);
  }

  Future<HandDetection?> detect(Uint8List rgba, int width, int height, double timestampMs) async {
    final landmarker = _landmarker;
    if (landmarker == null || width <= 0 || height <= 0 || rgba.length < width * height * 4) return null;
    try {
      final crop = _cropAroundLastTip(width, height, timestampMs);
      if (crop != null) {
        final detection = await _detectCrop(landmarker, rgba, width, height, timestampMs, crop);
        if (detection != null) {
          _error = null;
          return detection;
        }
        final wide = _widenCrop(crop, width, height);
        if (wide.width != crop.width || wide.height != crop.height) {
          final wideDetection = await _detectCrop(landmarker, rgba, width, height, timestampMs, wide);
          if (wideDetection != null) {
            _error = null;
            return wideDetection;
          }
        }
      }

      if (crop == null && _lastTipX == null && _emptyFrames % 3 == 0 && width >= 960) {
        final centerCropWidth = (width * 0.62).round().clamp(64, width);
        final centerCropHeight = (height * 0.62).round().clamp(64, height);
        final centerCrop = (
          x: ((width - centerCropWidth) / 2).round(),
          y: ((height - centerCropHeight) / 2).round(),
          width: centerCropWidth,
          height: centerCropHeight,
        );
        final detection = await _detectCrop(landmarker, rgba, width, height, timestampMs, centerCrop);
        if (detection != null) {
          _error = null;
          return detection;
        }
      }

      final timestamp = _nextTimestamp(timestampMs);
      final result = await landmarker.detectForVideo(
        VisionImage.fromPixels(pixels: rgba, width: width, height: height, format: VisionPixelFormat.rgba),
        timestampMilliseconds: timestamp,
      );
      _error = null;
      final detection = _toDetection(result, width, height, timestamp, null);
      if (detection != null) return detection;
      _cropMisses++;
      if (_cropMisses > 2) {
        _lastTipX = null;
        _lastTipY = null;
      }
      _emptyFrames++;
      return null;
    } catch (error) {
      _error = '$error';
      return null;
    }
  }

  Future<void> dispose() async {
    final landmarker = _landmarker;
    _landmarker = null;
    _initializing = null;
    _lastTipX = null;
    _lastTipY = null;
    _lastTipAtMs = null;
    _tipVelocityX = 0;
    _tipVelocityY = 0;
    _lastHandScale = null;
    _cropMisses = 0;
    _emptyFrames = 0;
    if (landmarker != null) {
      try {
        await landmarker.dispose();
      } catch (_) {}
    }
  }
}
