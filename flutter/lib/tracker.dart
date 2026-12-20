import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'homography.dart';
import 'precision.dart';

class MarkerTarget {
  const MarkerTarget({required this.name, required this.hue, required this.hueTolerance, required this.satMin, required this.valMin});

  final String name;
  final double hue;
  final double hueTolerance;
  final double satMin;
  final double valMin;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'hue': hue,
        'hueTolerance': hueTolerance,
        'satMin': satMin,
        'valMin': valMin,
      };

  factory MarkerTarget.fromJson(Map<String, dynamic> json) => MarkerTarget(
        name: json['name'] as String? ?? 'custom',
        hue: (json['hue'] as num).toDouble(),
        hueTolerance: (json['hueTolerance'] as num).toDouble(),
        satMin: (json['satMin'] as num).toDouble(),
        valMin: (json['valMin'] as num).toDouble(),
      );

  static const MarkerTarget finger = MarkerTarget(name: 'finger', hue: 0, hueTolerance: 22, satMin: 0.32, valMin: 0.28);

  static const List<MarkerTarget> presets = <MarkerTarget>[
    MarkerTarget(name: 'red', hue: 0, hueTolerance: 22, satMin: 0.32, valMin: 0.28),
    MarkerTarget(name: 'orange', hue: 28, hueTolerance: 18, satMin: 0.4, valMin: 0.3),
    MarkerTarget(name: 'yellow', hue: 55, hueTolerance: 18, satMin: 0.42, valMin: 0.42),
    MarkerTarget(name: 'green', hue: 120, hueTolerance: 40, satMin: 0.3, valMin: 0.25),
    MarkerTarget(name: 'blue', hue: 220, hueTolerance: 38, satMin: 0.32, valMin: 0.25),
    MarkerTarget(name: 'magenta', hue: 315, hueTolerance: 26, satMin: 0.32, valMin: 0.25),
  ];

  static MarkerTarget preset(String name) =>
      presets.firstWhere((target) => target.name == name, orElse: () => presets.first);
}

double _hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

double rgbToHue(num r, num g, num b) {
  final rf = r / 255, gf = g / 255, bf = b / 255;
  final maxC = [rf, gf, bf].reduce((a, b) => a > b ? a : b);
  final minC = [rf, gf, bf].reduce((a, b) => a < b ? a : b);
  final delta = maxC - minC;
  if (delta < 1e-6) return 0;
  double hue;
  if (maxC == rf) {
    hue = ((gf - bf) / delta) % 6;
  } else if (maxC == gf) {
    hue = (bf - rf) / delta + 2;
  } else {
    hue = (rf - gf) / delta + 4;
  }
  hue *= 60;
  return hue < 0 ? hue + 360 : hue;
}

class TrackerResult {
  const TrackerResult({
    required this.point,
    required this.confidence,
    required this.size,
    required this.smoothed,
    this.velocity = Offset.zero,
    this.dt = 1 / 30,
  });

  final Offset point;
  final double confidence;
  final int size;
  final Offset smoothed;
  final Offset velocity;
  final double dt;
}

/// Detects a colour-coded marker in an RGBA frame and smooths it with a Kalman filter.
class MarkerTracker {
  MarkerTracker({this.target = const MarkerTarget(name: 'red', hue: 0, hueTolerance: 22, satMin: 0.32, valMin: 0.28), this.minBlob = 4});

  MarkerTarget target;
  int minBlob;
  final KalmanFilter kalman = KalmanFilter();
  final OneEuroFilter2D filter = OneEuroFilter2D();
  final AdaptiveGate gate = AdaptiveGate();
  double confidence = 0;
  Offset? lastSeen;
  double _lastDetectSeconds = 0;
  double dt = 1 / 30;

  void reset() {
    kalman.reset();
    filter.reset();
    gate.reset();
    confidence = 0;
    lastSeen = null;
    _lastDetectSeconds = 0;
  }

  double _matchWeight(int r, int g, int b) {
    final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
    if (maxC < 1) return 0;
    final sat = (maxC - minC) / maxC;
    final val = maxC / 255;
    if (val < target.valMin || sat < target.satMin) return 0;
    final dh = _hueDistance(rgbToHue(r, g, b), target.hue);
    if (dh > target.hueTolerance) return 0;
    return (1 - dh / target.hueTolerance) *
        (sat - target.satMin).clamp(0.0, 1.0) *
        (val - target.valMin).clamp(0.0, 1.0);
  }

  TrackerResult? detect(Uint8List rgba, int width, int height, {List<double>? roi}) {
    var sumX = 0.0, sumY = 0.0, sumW = 0.0;
    var count = 0;
    final step = (width * height) > 120000 ? 2 : 1;
    final x0 = roi == null ? 0 : (roi[0] * width).floor().clamp(0, width - 1);
    final y0 = roi == null ? 0 : (roi[1] * height).floor().clamp(0, height - 1);
    final x1 = roi == null ? width - 1 : (roi[2] * width).ceil().clamp(0, width - 1);
    final y1 = roi == null ? height - 1 : (roi[3] * height).ceil().clamp(0, height - 1);
    for (var y = y0; y <= y1; y += step) {
      for (var x = x0; x <= x1; x += step) {
        final i = (y * width + x) * 4;
        final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
        final maxC = [r, g, b].reduce((a, b) => a > b ? a : b);
        final minC = [r, g, b].reduce((a, b) => a < b ? a : b);
        if (maxC < 1) continue;
        final sat = (maxC - minC) / maxC;
        final val = maxC / 255;
        if (val < target.valMin || sat < target.satMin) continue;
        final hue = rgbToHue(r, g, b);
        final dh = _hueDistance(hue, target.hue);
        if (dh > target.hueTolerance) continue;
        final weight = (1 - dh / target.hueTolerance) * (sat - target.satMin).clamp(0.0, 1.0) * (val - target.valMin).clamp(0.0, 1.0);
        sumX += x * weight;
        sumY += y * weight;
        sumW += weight;
        count++;
      }
    }
    final now = DateTime.now().microsecondsSinceEpoch / 1e6;
    dt = _lastDetectSeconds == 0 ? 1 / 30 : (now - _lastDetectSeconds).clamp(1e-3, 0.5);
    _lastDetectSeconds = now;
    if (count < minBlob || sumW <= 0) {
      confidence *= 0.6;
      gate.miss();
      return null;
    }
    final coarse = Offset(sumX / sumW, sumY / sumW);
    final refined = refineCentroid(
          (x, y) {
            if (x < 0 || y < 0 || x >= width || y >= height) return 0;
            final i = (y * width + x) * 4;
            return _matchWeight(rgba[i], rgba[i + 1], rgba[i + 2]);
          },
          coarse,
          radius: 4,
        ) ??
        coarse;
    final point = refined;
    final proximity = lastSeen == null
        ? 1.0
        : (1 - (point - lastSeen!).distance / (width * 0.5)).clamp(0.0, 1.0);
    confidence = ((count / 90).clamp(0.0, 1.0) * 0.7 + proximity * 0.3).clamp(0.0, 1.0);
    lastSeen = point;
    gate.hit(point, dt);
    final smoothed = filter.filter(point, now);
    kalman.update(point, dt);
    return TrackerResult(point: point, confidence: confidence, size: count, smoothed: smoothed, velocity: filter.velocity, dt: dt);
  }

  MarkerTarget learnFrom(Uint8List rgba, int width, int height, Offset center, int radius) {
    final hues = <double>[];
    for (var dy = -radius; dy <= radius; dy++) {
      for (var dx = -radius; dx <= radius; dx++) {
        final x = (center.dx.round() + dx).clamp(0, width - 1);
        final y = (center.dy.round() + dy).clamp(0, height - 1);
        final i = (y * width + x) * 4;
        final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
        final maxC = [r, g, b].reduce((a, b) => a > b ? a : b);
        final minC = [r, g, b].reduce((a, b) => a < b ? a : b);
        if (maxC < 1) continue;
        final sat = (maxC - minC) / maxC;
        if (sat < 0.2 || maxC < 51) continue;
        hues.add(rgbToHue(r, g, b));
      }
    }
    if (hues.isEmpty) return target;
    final mean = hues.reduce((a, b) => a + b) / hues.length;
    final spread = hues.map((h) => _hueDistance(h, mean)).reduce((a, b) => a > b ? a : b);
    target = MarkerTarget(
      name: 'custom',
      hue: mean,
      hueTolerance: (spread * 1.7 + 12).clamp(14, 55),
      satMin: 0.18,
      valMin: 0.15,
    );
    return target;
  }
}
