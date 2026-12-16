import 'dart:math' as math;
import 'dart:ui' show Offset;

/// Minimal, dependency-free planar geometry used by CamBoard.
class Homography {
  Homography(this.matrix);

  final List<double> matrix; // row-major 3x3

  static Homography? fromQuads(List<Offset> src, List<Offset> dst) {
    final a = <List<double>>[];
    final b = <double>[];
    for (var i = 0; i < 4; i++) {
      final x = src[i].dx, y = src[i].dy;
      final u = dst[i].dx, v = dst[i].dy;
      a.add(<double>[x, y, 1, 0, 0, 0, -u * x, -u * y]);
      b.add(u);
      a.add(<double>[0, 0, 0, x, y, 1, -v * x, -v * y]);
      b.add(v);
    }
    final solution = _solve(a, b);
    if (solution == null) return null;
    return Homography(<double>[...solution, 1]);
  }

  static List<double>? _solve(List<List<double>> a, List<double> b) {
    final n = b.length;
    final m = List<List<double>>.generate(n, (i) => <double>[...a[i], b[i]]);
    for (var col = 0; col < n; col++) {
      var pivot = col;
      for (var r = col + 1; r < n; r++) {
        if (m[r][col].abs() > m[pivot][col].abs()) pivot = r;
      }
      if (m[pivot][col].abs() < 1e-12) return null;
      final tmp = m[col];
      m[col] = m[pivot];
      m[pivot] = tmp;
      final pv = m[col][col];
      for (var c = col; c <= n; c++) {
        m[col][c] /= pv;
      }
      for (var r = 0; r < n; r++) {
        if (r == col) continue;
        final f = m[r][col];
        if (f.abs() < 1e-12) continue;
        for (var c = col; c <= n; c++) {
          m[r][c] -= f * m[col][c];
        }
      }
    }
    return List<double>.generate(n, (i) => m[i][n]);
  }

  Offset apply(Offset p) {
    final d = matrix[6] * p.dx + matrix[7] * p.dy + matrix[8];
    if (d.abs() < 1e-12) return p;
    return Offset(
      (matrix[0] * p.dx + matrix[1] * p.dy + matrix[2]) / d,
      (matrix[3] * p.dx + matrix[4] * p.dy + matrix[5]) / d,
    );
  }

  Homography invert() {
    final a = matrix[0], b = matrix[1], c = matrix[2];
    final d = matrix[3], e = matrix[4], f = matrix[5];
    final g = matrix[6], h = matrix[7], i = matrix[8];
    final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    if (det.abs() < 1e-12) return this;
    return Homography(<double>[
      (e * i - f * h) / det,
      (c * h - b * i) / det,
      (b * f - c * e) / det,
      (f * g - d * i) / det,
      (a * i - c * g) / det,
      (c * d - a * f) / det,
      (d * h - e * g) / det,
      (b * g - a * h) / det,
      (a * e - b * d) / det,
    ]);
  }
}

List<Offset> orderQuad(List<Offset> points) {
  final sums = points.map((p) => p.dx + p.dy).toList();
  final diffs = points.map((p) => p.dx - p.dy).toList();
  final tl = points[sums.indexOf(sums.reduce(math.min))];
  final br = points[sums.indexOf(sums.reduce(math.max))];
  final tr = points[diffs.indexOf(diffs.reduce(math.max))];
  final bl = points[diffs.indexOf(diffs.reduce(math.min))];
  return <Offset>[tl, tr, br, bl];
}

double quadScore(List<Offset> quad) {
  if (quad.length != 4) return 0;
  final q = orderQuad(quad);
  final width = (q[1] - q[0]).distance + (q[2] - q[3]).distance;
  final height = (q[3] - q[0]).distance + (q[2] - q[1]).distance;
  if (width < 1e-6 || height < 1e-6) return 0;
  final angle = (Offset a, Offset b, Offset c) {
    final v1 = a - b;
    final v2 = c - b;
    final cos = (v1.dx * v2.dx + v1.dy * v2.dy) / ((v1.distance * v2.distance) + 1e-9);
    return math.acos(cos.clamp(-1.0, 1.0)) * 180 / math.pi;
  };
  final angles = <double>[
    angle(q[0], q[1], q[2]),
    angle(q[1], q[2], q[3]),
    angle(q[2], q[3], q[0]),
    angle(q[3], q[0], q[1]),
  ];
  final rectangularity = 1 - angles.map((a) => (a - 90).abs()).reduce((x, y) => x + y) / (4 * 45);
  final aspect = math.max(width, height) / math.max(math.min(width, height), 1e-6);
  final aspectScore = 1 - (aspect - 1.55).abs() / 1.6;
  return (rectangularity.clamp(0.0, 1.0) * 0.7) + (aspectScore.clamp(0.0, 1.0) * 0.3);
}

double polygonArea(List<Offset> points) {
  if (points.length < 3) return 0;
  var sum = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = points[(i + 1) % points.length];
    sum += a.dx * b.dy - b.dx * a.dy;
  }
  return sum.abs() / 2;
}

bool pointInQuad(List<Offset> quad, Offset p) {
  var inside = false;
  for (var i = 0, j = quad.length - 1; i < quad.length; j = i++) {
    final pi = quad[i];
    final pj = quad[j];
    final intersect = (pi.dy > p.dy) != (pj.dy > p.dy) &&
        p.dx < (pj.dx - pi.dx) * (p.dy - pi.dy) / ((pj.dy - pi.dy) + 1e-12) + pi.dx;
    if (intersect) inside = !inside;
  }
  return inside;
}

class KalmanFilter {
  KalmanFilter({this.processNoise = 0.012, this.measurementNoise = 0.08, this.damper = 0.86});

  double processNoise;
  double measurementNoise;
  double damper;
  List<double>? _x;

  void reset() => _x = null;

  Offset? get position => _x == null ? null : Offset(_x![0], _x![1]);

  Offset update(Offset z, double dt) {
    if (_x == null) {
      _x = <double>[z.dx, z.dy, 0, 0];
      return z;
    }
    final px = _x![0], py = _x![1];
    final vx = _x![2] * damper, vy = _x![3] * damper;
    final nx = px + vx * dt * 60, ny = py + vy * dt * 60;
    final gain = (measurementNoise / (measurementNoise + processNoise)).clamp(0.02, 0.95);
    final ex = nx + gain * (z.dx - nx);
    final ey = ny + gain * (z.dy - ny);
    _x = <double>[ex, ey, (ex - nx) / dt / 60, (ey - ny) / dt / 60];
    return Offset(ex, ey);
  }
}
