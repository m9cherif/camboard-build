import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'homography.dart';

double _clamp(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

/// Low-latency adaptive low-pass filter (Casiez et al.).
class OneEuroFilter {
  OneEuroFilter({this.minCutoff = 0.9, this.beta = 0.035, this.dCutoff = 1.0});

  double minCutoff;
  double beta;
  double dCutoff;
  double? _x;
  double? _prevRaw;
  double _dx = 0;
  double? _t;

  static double _alpha(double cutoff, double dt) {
    final tau = 1 / (2 * math.pi * cutoff);
    return 1 / (1 + tau / dt);
  }

  void reset() {
    _x = null;
    _prevRaw = null;
    _dx = 0;
    _t = null;
  }

  double filter(double value, double t) {
    if (_x == null) {
      _x = value;
      _prevRaw = value;
      _t = t;
      return value;
    }
    final dt = math.max(1e-3, t - (_t ?? t));
    _t = t;
    final rawDx = (value - (_prevRaw ?? value)) / dt;
    _prevRaw = value;
    _dx = _dx + _alpha(dCutoff, dt) * (rawDx - _dx);
    final cutoff = minCutoff + beta * _dx.abs();
    final a = _alpha(cutoff, dt);
    _x = _x! + a * (value - _x!);
    return _x!;
  }

  double get velocity => _dx;
}

class OneEuroFilter2D {
  OneEuroFilter2D({double minCutoff = 0.9, double beta = 0.035, double dCutoff = 1.0})
      : fx = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff),
        fy = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff);

  final OneEuroFilter fx;
  final OneEuroFilter fy;

  void reset() {
    fx.reset();
    fy.reset();
  }

  Offset filter(Offset value, double t) => Offset(fx.filter(value.dx, t), fy.filter(value.dy, t));

  Offset get velocity => Offset(fx.velocity, fy.velocity);
}

/// Sub-pixel weighted centroid refinement in a local window.
Offset? refineCentroid(double Function(int x, int y) sample, Offset start, {int radius = 6, int iterations = 2}) {
  var x = start.dx;
  var y = start.dy;
  for (var it = 0; it < iterations; it++) {
    var sw = 0.0, sx = 0.0, sy = 0.0;
    final cx = x.round();
    final cy = y.round();
    for (var dy = -radius; dy <= radius; dy++) {
      for (var dx = -radius; dx <= radius; dx++) {
        final w = sample(cx + dx, cy + dy);
        if (w == 0) continue;
        sw += w;
        sx += (cx + dx) * w;
        sy += (cy + dy) * w;
      }
    }
    if (sw <= 1e-6) return null;
    final nx = sx / sw, ny = sy / sw;
    final moved = math.sqrt((nx - x) * (nx - x) + (ny - y) * (ny - y));
    x = nx;
    y = ny;
    if (moved < 0.02) break;
  }
  return Offset(x, y);
}

class AdaptiveGate {
  AdaptiveGate({this.base = 0.14, this.grow = 0.02, this.maxRadius = 0.45, this.maxMiss = 6});

  double base;
  double grow;
  double maxRadius;
  int maxMiss;
  Offset? point;
  Offset velocity = Offset.zero;
  int misses = 0;

  void reset() {
    point = null;
    velocity = Offset.zero;
    misses = 0;
  }

  bool get lost => point == null || misses > maxMiss;

  void hit(Offset p, double dt) {
    if (point != null) {
      final alpha = 0.35;
      final safeDt = dt < 1e-3 ? 1e-3 : dt;
      velocity = velocity * (1 - alpha) + (p - point!) * (alpha / safeDt);
    }
    point = p;
    misses = 0;
  }

  void miss() => misses++;

  Offset? predict(double dt) => point == null ? null : point! + velocity * dt;

  /// Normalized ROI in 0..1 coordinates, or null when tracking is lost.
  List<double>? roi() {
    if (lost || point == null) return null;
    final speed = velocity.distance;
    final half = _clamp(base + misses * grow + speed * 0.08, base, maxRadius);
    final p = point!;
    return <double>[
      _clamp(p.dx - half, 0, 1),
      _clamp(p.dy - half, 0, 1),
      _clamp(p.dx + half, 0, 1),
      _clamp(p.dy + half, 0, 1),
    ];
  }
}

class QuadConsensus {
  QuadConsensus({this.size = 5});

  final int size;
  final List<List<Offset>> _frames = <List<Offset>>[];

  int get count => _frames.length;

  void reset() => _frames.clear();

  /// Returns median corners and maximum spread (normalized units).
  ({List<Offset> corners, double spread})? push(List<Offset> corners) {
    if (corners.length != 4) return null;
    _frames.add(List<Offset>.from(corners));
    if (_frames.length > size) _frames.removeAt(0);
    if (_frames.isEmpty) return null;
    final out = <Offset>[];
    var spread = 0.0;
    for (var i = 0; i < 4; i++) {
      final xs = _frames.map((f) => f[i].dx).toList()..sort();
      final ys = _frames.map((f) => f[i].dy).toList()..sort();
      final mid = xs.length ~/ 2;
      final mx = xs.length.isOdd ? xs[mid] : (xs[mid - 1] + xs[mid]) / 2;
      final my = ys.length.isOdd ? ys[mid] : (ys[mid - 1] + ys[mid]) / 2;
      out.add(Offset(mx, my));
      for (final f in _frames) {
        final d = (f[i] - Offset(mx, my)).distance;
        if (d > spread) spread = d;
      }
    }
    return (corners: out, spread: spread);
  }
}

/// Least-squares homography from N >= 4 correspondences via normal equations.
Homography? fitHomographyN(List<Offset> src, List<Offset> dst) {
  if (src.length < 4 || src.length != dst.length) return null;
  final ata = List<List<double>>.generate(8, (_) => List<double>.filled(8, 0));
  final atb = List<double>.filled(8, 0);
  void addRow(List<double> a, double b) {
    for (var r = 0; r < 8; r++) {
      if (a[r] == 0) continue;
      atb[r] += a[r] * b;
      for (var c = 0; c < 8; c++) {
        if (a[c] != 0) ata[r][c] += a[r] * a[c];
      }
    }
  }

  for (var i = 0; i < src.length; i++) {
    final x = src[i].dx, y = src[i].dy, u = dst[i].dx, v = dst[i].dy;
    addRow(<double>[x, y, 1, 0, 0, 0, -u * x, -u * y], u);
    addRow(<double>[0, 0, 0, x, y, 1, -v * x, -v * y], v);
  }
  final m = List<List<double>>.generate(8, (i) => <double>[...ata[i], atb[i]]);
  for (var i = 0; i < 8; i++) {
    m[i][i] += 1e-9;
  }
  for (var col = 0; col < 8; col++) {
    var pivot = col;
    for (var r = col + 1; r < 8; r++) {
      if (m[r][col].abs() > m[pivot][col].abs()) pivot = r;
    }
    if (m[pivot][col].abs() < 1e-12) return null;
    final tmp = m[col];
    m[col] = m[pivot];
    m[pivot] = tmp;
    final pv = m[col][col];
    for (var c = col; c <= 8; c++) {
      m[col][c] /= pv;
    }
    for (var r = 0; r < 8; r++) {
      if (r == col) continue;
      final f = m[r][col];
      if (f.abs() < 1e-12) continue;
      for (var c = col; c <= 8; c++) {
        m[r][c] -= f * m[col][c];
      }
    }
  }
  final h = <double>[for (var i = 0; i < 8; i++) m[i][8]];
  return Homography(<double>[...h, 1]);
}

Offset predictPoint(Offset point, Offset velocity, double latencyMs) {
  if (latencyMs <= 0 || velocity == Offset.zero) return point;
  return point + velocity * (latencyMs / 1000);
}

Offset snapPoint(Offset point, double grid) {
  if (grid <= 0) return point;
  return Offset(_clamp((point.dx / grid).round() * grid, 0, 1), _clamp((point.dy / grid).round() * grid, 0, 1));
}
