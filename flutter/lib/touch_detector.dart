import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'hand_tracker.dart';
import 'surface_geometry.dart';
import 'surface_profile.dart';

enum TouchState { touch, hover, release, lost }

class ContactWeights {
  const ContactWeights({
    this.geometry = 0.17,
    this.localization = 0.12,
    this.poseContact = 0.30,
    this.visual = 0.14,
    this.temporal = 0.12,
    this.motion = 0.08,
    this.blanch = 0.08,
  });

  final double geometry;
  final double localization;
  final double poseContact;
  final double visual;
  final double temporal;
  final double motion;
  final double blanch;

  double get total => geometry + localization + poseContact + visual + temporal + motion + blanch;
}

class TouchConfig {
  const TouchConfig({
    this.sensitivity = 0.5,
    this.activateThreshold = 0.72,
    this.releaseThreshold = 0.50,
    this.activateFrames = 3,
    this.releaseFrames = 2,
    this.scoreSmoothing = 0.45,
    this.surfaceMode = SurfaceMode.verticalBoard,
    this.surfaceType = SurfaceType.unknown,
    this.weights = const ContactWeights(),
  });

  final double sensitivity;
  final double activateThreshold;
  final double releaseThreshold;
  final int activateFrames;
  final int releaseFrames;
  final double scoreSmoothing;
  final SurfaceMode surfaceMode;
  final SurfaceType surfaceType;
  final ContactWeights weights;

  double get _sensitivityBias => (sensitivity.clamp(0.0, 1.0).toDouble() - 0.5) * 0.16;

  double get effectiveActivateThreshold => (activateThreshold - _sensitivityBias).clamp(0.25, 0.95).toDouble();

  double get effectiveReleaseThreshold {
    final activate = effectiveActivateThreshold;
    return (releaseThreshold - _sensitivityBias).clamp(0.10, math.max(0.10, activate - 0.04)).toDouble();
  }
}

class TouchEstimate {
  const TouchEstimate({
    required this.state,
    required this.score,
    required this.confidence,
    required this.insideBoard,
    required this.indexExtended,
    required this.bendDegrees,
    required this.orientationDegrees,
    required this.depthCue,
    required this.motionCue,
    required this.motionSpeed,
    required this.visualCue,
    required this.silhouetteCue,
    required this.blanchCue,
    required this.surfaceGeometryConfidence,
    required this.localizationConfidence,
    required this.poseConfidence,
    required this.temporalConfidence,
    required this.surfaceMode,
    required this.surfaceType,
    required this.calibrationConfidence,
    required this.surfacePoint,
    required this.surfaceEdgeMargin,
    required this.distanceAvailable,
    required this.distanceStatus,
    required this.jump,
    this.tipPoint,
    this.mappedPoint,
  });

  final TouchState state;
  final double score;
  final double confidence;
  final bool insideBoard;
  final bool indexExtended;
  final double bendDegrees;
  final double orientationDegrees;
  final double depthCue;
  final double motionCue;
  final double motionSpeed;
  final double visualCue;
  final double silhouetteCue;
  final double blanchCue;
  final double surfaceGeometryConfidence;
  final double localizationConfidence;
  final double poseConfidence;
  final double temporalConfidence;
  final SurfaceMode surfaceMode;
  final SurfaceType surfaceType;
  final double calibrationConfidence;
  final Offset? surfacePoint;
  final double surfaceEdgeMargin;
  final bool distanceAvailable;
  final String distanceStatus;
  final bool jump;
  final Offset? tipPoint;
  final Offset? mappedPoint;
}

class _P3 {
  const _P3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;
}

class TouchDetector {
  TouchDetector({TouchConfig config = const TouchConfig()}) : _config = config;

  TouchConfig _config;
  bool _pressed = false;
  int _activateCount = 0;
  int _releaseCount = 0;
  Offset? _lastTip;
  double _lastTimestamp = 0;
  double _smoothedSpeed = 0;
  double? _lastDepth;
  double? _lastVisual;
  double? _smoothedScore;
  double? _padLumBaseline;
  double? _padSatBaseline;
  int _releaseDisplayFrames = 0;

  TouchConfig get config => _config;
  set config(TouchConfig value) => _config = value;

  void reset() {
    _pressed = false;
    _activateCount = 0;
    _releaseCount = 0;
    _lastTip = null;
    _lastTimestamp = 0;
    _smoothedSpeed = 0;
    _lastDepth = null;
    _lastVisual = null;
    _smoothedScore = null;
    _padLumBaseline = null;
    _padSatBaseline = null;
    _releaseDisplayFrames = 0;
  }

  TouchEstimate update({
    required HandDetection? hand,
    required Offset? mappedPoint,
    required bool insideBoard,
    required double timestampSeconds,
    Uint8List? rgba,
    SurfaceGeometry? surface,
    bool interactionAllowed = true,
  }) {
    final lost = TouchEstimate(
      state: TouchState.lost,
      score: 0,
      confidence: 0,
      insideBoard: insideBoard,
      indexExtended: false,
      bendDegrees: 180,
      orientationDegrees: 0,
      depthCue: 0,
      motionCue: 0,
      motionSpeed: 0,
      visualCue: 0,
      silhouetteCue: 0,
      blanchCue: 0,
      surfaceGeometryConfidence: 0,
      localizationConfidence: 0,
      poseConfidence: 0,
      temporalConfidence: 0,
      surfaceMode: _config.surfaceMode,
      surfaceType: _config.surfaceType,
      calibrationConfidence: surface?.quality ?? 0,
      surfacePoint: null,
      surfaceEdgeMargin: 0,
      distanceAvailable: false,
      distanceStatus: 'No hand tracking',
      jump: false,
      tipPoint: null,
      mappedPoint: mappedPoint,
    );
    if (hand == null || hand.landmarks.length < 21 || hand.confidence < 0.35 || hand.width <= 0 || hand.height <= 0) {
      reset();
      return lost;
    }

    final image = _imagePoints(hand);
    final imageHandScale = _distance(image[0], image[9]);
    if (!imageHandScale.isFinite || imageHandScale < 3) {
      reset();
      return lost;
    }

    final world = _worldPoints(hand);
    final posePoints = world ?? image;
    final poseScale = _distance(posePoints[0], posePoints[9]);
    if (!poseScale.isFinite || poseScale < 1e-5) {
      reset();
      return lost;
    }

    final tip = hand.landmarks[8];
    final tipPoint = Offset(tip.x, tip.y);
    final dt = _lastTimestamp > 0 ? (timestampSeconds - _lastTimestamp).clamp(0.008, 0.25).toDouble() : 1 / 30;
    var jump = false;
    var speed = 0.0;
    if (_lastTip != null) {
      final step = (tipPoint - _lastTip!).distance;
      speed = step / dt;
      _smoothedSpeed = _smoothedSpeed == 0 ? speed : _smoothedSpeed * 0.65 + speed * 0.35;
      jump = step > 0.45;
    }
    _lastTip = tipPoint;
    _lastTimestamp = timestampSeconds;

    final index = _fingerPose(posePoints, 5, 6, 7, 8);
    final middle = _fingerPose(posePoints, 9, 10, 11, 12);
    final ring = _fingerPose(posePoints, 13, 14, 15, 16);
    final pinky = _fingerPose(posePoints, 17, 18, 19, 20);
    final otherCurled = <double>[middle.extension, ring.extension, pinky.extension].where((extension) => extension < 0.45).length;
    final poseScore = (index.extension * (0.85 + (otherCurled >= 2 ? 0.15 : (otherCurled == 1 ? 0.08 : 0.0)))).clamp(0.0, 1.0).toDouble();

    final depth = _depthCue(posePoints, image, world, poseScale);
    final analysis = _fingertipAnalysis(hand, image, rgba);
    final baselineLum = _padLumBaseline;
    final baselineSat = _padSatBaseline;
    final blanchCue = baselineLum == null || baselineSat == null
        ? 0.5
        : (0.5 + ((analysis.padLum - baselineLum) / math.max(12.0, baselineLum * 0.12)) * 0.35 + ((baselineSat - analysis.padSat) / math.max(0.08, baselineSat * 0.20)) * 0.15)
            .clamp(0.0, 1.0)
            .toDouble();
    final stability = (1 - (speed / 2.5)).clamp(0.0, 1.0).toDouble();
    final orientation = math.atan2(image[8].y - image[7].y, image[8].x - image[7].x) * 180 / math.pi;
    final depthDelta = _lastDepth == null ? 0.0 : ((depth - _lastDepth!) / dt).clamp(-2.0, 2.0).toDouble();
    final motionCue = (0.5 + depthDelta * 0.35).clamp(0.0, 1.0).toDouble();
    _lastDepth = depth;
    if (!_pressed && depth < 0.20 && speed < 0.8 && analysis.padLum > 0 && analysis.padSat > 0) {
      _padLumBaseline = baselineLum == null ? analysis.padLum : baselineLum * 0.95 + analysis.padLum * 0.05;
      _padSatBaseline = baselineSat == null ? analysis.padSat : baselineSat * 0.95 + analysis.padSat * 0.05;
    }
    final visualConsistency = _lastVisual == null ? 0.5 : (1 - (analysis.visual - _lastVisual!).abs() * 2).clamp(0.0, 1.0).toDouble();
    _lastVisual = analysis.visual;
    final temporal = (stability * 0.6 + visualConsistency * 0.4).clamp(0.0, 1.0).toDouble();

    final observation = surface?.observe(tipPoint);
    final surfaceConfidence =
        observation == null ? 0.0 : (observation.perspectiveConfidence * (observation.inside ? (0.55 + 0.45 * math.min(observation.edgeMargin / 0.08, 1.0)) : 0.15)).clamp(0.0, 1.0).toDouble();
    final localization = _localizationConfidence(hand, image, tipPoint);
    final vertical = _config.surfaceMode == SurfaceMode.verticalBoard;
    final depthWeight = vertical ? 0.70 : 0.55;
    final contactCore = poseScore * ((1 - depthWeight) + depthWeight * depth);
    final weights = _config.weights;
    final effectiveVisualWeight = _config.surfaceType == SurfaceType.projected ? weights.visual * 0.5 : weights.visual;
    final total = (weights.geometry + weights.localization + weights.poseContact + effectiveVisualWeight + weights.temporal + weights.motion + weights.blanch).clamp(1e-6, double.infinity).toDouble();
    var score = (contactCore * weights.poseContact +
            analysis.visual * effectiveVisualWeight +
            temporal * weights.temporal +
            motionCue * weights.motion +
            blanchCue * weights.blanch +
            surfaceConfidence * weights.geometry +
            localization * weights.localization) /
        total;
    score *= 0.85 + hand.confidence.clamp(0.5, 1.0) * 0.15;
    final release = _config.effectiveReleaseThreshold;
    final inside = observation?.inside ?? insideBoard;
    if (!inside) {
      score = math.min(score * 0.35, math.max(0.0, release - 0.05));
    }
    if (surfaceConfidence < 0.25 || localization < 0.35) {
      score = math.min(score, math.max(0.0, release - 0.05));
    }
    if (index.extension < 0.35) {
      score = math.min(score, math.max(0.0, release - 0.05));
    }
    if (depth < (vertical ? 0.15 : 0.05)) {
      score = math.min(score, math.max(0.0, release - 0.05));
    }
    if (!interactionAllowed) {
      score = math.min(score, math.max(0.0, release - 0.05));
    }
    score = score.clamp(0.0, 1.0).toDouble();
    final previousSmoothed = _smoothedScore;
    final stableScore = previousSmoothed == null ? score : previousSmoothed + (score - previousSmoothed) * _config.scoreSmoothing.clamp(0.05, 1.0);
    _smoothedScore = stableScore;

    if (jump) {
      _pressed = false;
      _activateCount = 0;
      _releaseCount = 0;
      _releaseDisplayFrames = 0;
    } else {
      final activate = _config.effectiveActivateThreshold;
      if (!_pressed) {
        if (stableScore >= activate) {
          _activateCount++;
        } else {
          _activateCount = 0;
        }
        if (_activateCount >= math.max(1, _config.activateFrames)) {
          _pressed = true;
          _activateCount = 0;
          _releaseCount = 0;
          _releaseDisplayFrames = 0;
        }
      } else {
        if (math.min(score, stableScore) <= release) {
          _releaseCount++;
        } else {
          _releaseCount = 0;
        }
        if (_releaseCount >= math.max(1, _config.releaseFrames)) {
          _pressed = false;
          _releaseCount = 0;
          _activateCount = 0;
          _releaseDisplayFrames = math.max(1, _config.releaseFrames);
        }
      }
    }

    TouchState state = TouchState.hover;
    if (_pressed) {
      state = TouchState.touch;
    } else if (_releaseDisplayFrames > 0) {
      state = TouchState.release;
      _releaseDisplayFrames--;
    }

    return TouchEstimate(
      state: state,
      score: score,
      confidence: score,
      insideBoard: insideBoard,
      indexExtended: index.extension >= 0.5,
      bendDegrees: index.bendDegrees,
      orientationDegrees: orientation,
      depthCue: depth,
      motionCue: motionCue,
      motionSpeed: _smoothedSpeed,
      visualCue: analysis.visual,
      silhouetteCue: analysis.silhouette,
      blanchCue: blanchCue,
      surfaceGeometryConfidence: surfaceConfidence,
      localizationConfidence: localization,
      poseConfidence: poseScore,
      temporalConfidence: temporal,
      surfaceMode: _config.surfaceMode,
      surfaceType: _config.surfaceType,
      calibrationConfidence: observation?.calibrationQuality ?? surface?.quality ?? 0,
      surfacePoint: observation?.surfacePoint,
      surfaceEdgeMargin: observation?.edgeMargin ?? 0,
      distanceAvailable: observation?.distanceAvailable ?? false,
      distanceStatus: observation?.distanceStatus ?? 'No calibrated surface',
      jump: jump,
      tipPoint: tipPoint,
      mappedPoint: mappedPoint,
    );
  }

  double _localizationConfidence(HandDetection hand, List<_P3> image, Offset tip) {
    var visibilitySum = 0.0;
    var visibilityCount = 0;
    for (final landmark in hand.landmarks) {
      final value = landmark.presence ?? landmark.visibility;
      if (value != null && value.isFinite) {
        visibilitySum += value;
        visibilityCount++;
      }
    }
    final landmarkConfidence = visibilityCount == 0 ? 0.8 : (visibilitySum / visibilityCount).clamp(0.0, 1.0).toDouble();
    final scale = ((_distance(image[0], image[9])) / 120).clamp(0.0, 1.0).toDouble();
    final border = <double>[tip.dx, 1 - tip.dx, tip.dy, 1 - tip.dy].reduce(math.min).clamp(0.0, 0.25).toDouble();
    final edge = (border / 0.03).clamp(0.0, 1.0).toDouble();
    return (hand.confidence.clamp(0.0, 1.0) * 0.50 + landmarkConfidence * 0.20 + scale * 0.15 + edge * 0.15).clamp(0.0, 1.0).toDouble();
  }

  List<_P3> _imagePoints(HandDetection hand) => hand.landmarks.map((point) => _P3(point.x * hand.width, point.y * hand.height, point.z * hand.width)).toList(growable: false);

  List<_P3>? _worldPoints(HandDetection hand) {
    if (hand.worldLandmarks.length < 21) return null;
    final points = hand.worldLandmarks.map((point) => _P3(point.x, point.y, point.z)).toList(growable: false);
    final scale = _distance(points[0], points[9]);
    return scale.isFinite && scale > 1e-5 ? points : null;
  }

  ({double extension, double bendDegrees}) _fingerPose(List<_P3> points, int mcp, int pip, int dip, int tip) {
    final d1 = _distance2D(points[mcp], points[pip]);
    final d2 = _distance2D(points[pip], points[dip]);
    final d3 = _distance2D(points[dip], points[tip]);
    final reach = _distance2D(points[mcp], points[tip]);
    final total = d1 + d2 + d3;
    final straightness = total > 1e-8 ? reach / total : 0.0;
    final extension = ((straightness - 0.72) / 0.22).clamp(0.0, 1.0).toDouble();
    return (extension: extension, bendDegrees: _bendAngle(points[mcp], points[pip], points[dip]));
  }

  double _bendAngle(_P3 mcp, _P3 pip, _P3 dip) {
    final ax = mcp.x - pip.x, ay = mcp.y - pip.y;
    final bx = dip.x - pip.x, by = dip.y - pip.y;
    final a = math.sqrt(ax * ax + ay * ay);
    final b = math.sqrt(bx * bx + by * by);
    if (a < 1e-8 || b < 1e-8) return 0;
    final cosine = ((ax * bx + ay * by) / (a * b)).clamp(-1.0, 1.0);
    return math.acos(cosine) * 180 / math.pi;
  }

  double _depthCue(List<_P3> pose, List<_P3> image, List<_P3>? world, double poseScale) {
    final tipToMcp = (pose[8].z - pose[5].z) / poseScale;
    final tipToDip = (pose[8].z - pose[7].z) / poseScale;
    final along = (((tipToMcp + tipToDip) * 0.5) / 0.55).clamp(0.0, 1.0).toDouble();
    final projectedRatio = _distance(image[7], image[8]) / math.max(_distance(image[0], image[9]), 1e-8);
    final expectedRatio = world == null ? 0.44 : _distance(world[7], world[8]) / math.max(_distance(world[0], world[9]), 1e-8);
    final ratio = expectedRatio > 1e-5 ? projectedRatio / expectedRatio : 1.0;
    final foreshortening = ((1 - ratio) / 0.50).clamp(0.0, 1.0).toDouble();
    return (along * 0.75 + foreshortening * 0.25).clamp(0.0, 1.0).toDouble();
  }

  ({double visual, double silhouette, double padLum, double padSat}) _fingertipAnalysis(HandDetection hand, List<_P3> image, Uint8List? rgba) {
    if (rgba == null || rgba.length < hand.width * hand.height * 4) {
      return (visual: 0.55, silhouette: 0.50, padLum: 0, padSat: 0);
    }
    final tip = hand.landmarks[8];
    final cx = (tip.x * hand.width).round();
    final cy = (tip.y * hand.height).round();
    final radius = (_distance(image[0], image[9]) * 0.12).round().clamp(3, 12);
    if (cx - radius < 0 || cy - radius < 0 || cx + radius >= hand.width || cy + radius >= hand.height) {
      return (visual: 0.15, silhouette: 0.10, padLum: 0, padSat: 0);
    }
    var innerLum = 0.0, outerLum = 0.0, gradient = 0.0;
    var innerCount = 0, outerCount = 0, gradientCount = 0, strongEdges = 0;
    double lumAt(int x, int y) {
      final index = (y * hand.width + x) * 4;
      return rgba[index] * 0.299 + rgba[index + 1] * 0.587 + rgba[index + 2] * 0.114;
    }

    final outer = radius * 2;
    for (var y = cy - outer; y <= cy + outer; y++) {
      for (var x = cx - outer; x <= cx + outer; x++) {
        if (x < 0 || y < 0 || x >= hand.width || y >= hand.height) continue;
        final dx = x - cx, dy = y - cy;
        final d = math.sqrt(dx * dx + dy * dy);
        final luminance = lumAt(x, y);
        if (d <= radius) {
          innerLum += luminance;
          innerCount++;
        } else {
          outerLum += luminance;
          outerCount++;
        }
        if (x + 1 < hand.width && y + 1 < hand.height) {
          final pixelGradient = (luminance - lumAt(x + 1, y)).abs() + (luminance - lumAt(x, y + 1)).abs();
          gradient += pixelGradient;
          gradientCount += 2;
          if (pixelGradient > 18) strongEdges++;
        }
      }
    }
    if (innerCount == 0 || outerCount == 0 || gradientCount == 0) {
      return (visual: 0.2, silhouette: 0.15, padLum: 0, padSat: 0);
    }
    final edge = ((gradient / gradientCount) / 28).clamp(0.0, 1.0).toDouble();
    final contrast = (((outerLum / outerCount) - (innerLum / innerCount)).abs() / 80).clamp(0.0, 1.0).toDouble();
    final edgeDensity = (strongEdges / gradientCount).clamp(0.0, 1.0).toDouble();
    final silhouette = (edge * 0.45 + contrast * 0.25 + edgeDensity * 0.30).clamp(0.0, 1.0).toDouble();
    final visual = (edge * 0.45 + contrast * 0.25 + silhouette * 0.30).clamp(0.0, 1.0).toDouble();
    final dip = hand.landmarks[7];
    final padX = ((tip.x + (dip.x - tip.x) * 0.35) * hand.width).round();
    final padY = ((tip.y + (dip.y - tip.y) * 0.35) * hand.height).round();
    final padRadius = math.max(2, (radius * 0.45).round());
    var padLum = 0.0, padSat = 0.0;
    var padCount = 0;
    for (var y = padY - padRadius; y <= padY + padRadius; y++) {
      for (var x = padX - padRadius; x <= padX + padRadius; x++) {
        if (x < 0 || y < 0 || x >= hand.width || y >= hand.height) continue;
        final dx = x - padX, dy = y - padY;
        if (dx * dx + dy * dy > padRadius * padRadius) continue;
        final index = (y * hand.width + x) * 4;
        final r = rgba[index].toDouble(), g = rgba[index + 1].toDouble(), b = rgba[index + 2].toDouble();
        padLum += r * 0.299 + g * 0.587 + b * 0.114;
        final maxChannel = math.max(r, math.max(g, b));
        final minChannel = math.min(r, math.min(g, b));
        padSat += maxChannel <= 1 ? 0 : (maxChannel - minChannel) / maxChannel;
        padCount++;
      }
    }
    return (
      visual: visual,
      silhouette: silhouette,
      padLum: padCount == 0 ? 0 : padLum / padCount,
      padSat: padCount == 0 ? 0 : padSat / padCount,
    );
  }

  double _distance(_P3 a, _P3 b) => math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z));

  double _distance2D(_P3 a, _P3 b) => math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));
}
