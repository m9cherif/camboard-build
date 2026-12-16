import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camboard/ai.dart';
import 'package:camboard/homography.dart';
import 'package:camboard/precision.dart';
import 'package:camboard/tracker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('homography', () {
    final src = <Offset>[const Offset(120, 80), const Offset(980, 60), const Offset(1010, 690), const Offset(90, 720)];
    final dst = <Offset>[const Offset(0, 0), const Offset(1, 0), const Offset(1, 1), const Offset(0, 1)];

    test('maps calibrated corners onto the unit square', () {
      final h = Homography.fromQuads(src, dst)!;
      for (var i = 0; i < 4; i++) {
        final p = h.apply(src[i]);
        expect(p.dx, closeTo(dst[i].dx, 1e-6));
        expect(p.dy, closeTo(dst[i].dy, 1e-6));
      }
    });

    test('maps the centre near the unit centre', () {
      final h = Homography.fromQuads(src, dst)!;
      final centre = Offset(src.map((p) => p.dx).reduce((a, b) => a + b) / 4, src.map((p) => p.dy).reduce((a, b) => a + b) / 4);
      final p = h.apply(centre);
      expect(p.dx, closeTo(0.5, 0.05));
      expect(p.dy, closeTo(0.5, 0.05));
    });

    test('inverse round-trips', () {
      final h = Homography.fromQuads(src, dst)!;
      final probe = const Offset(500, 400);
      final back = h.invert().apply(h.apply(probe));
      expect(back.dx, closeTo(probe.dx, 1e-4));
      expect(back.dy, closeTo(probe.dy, 1e-4));
    });

    test('orderQuad returns tl, tr, br, bl', () {
      final quad = orderQuad(<Offset>[const Offset(10, 10), const Offset(10, 90), const Offset(90, 90), const Offset(90, 10)]);
      expect(quad[0], const Offset(10, 10));
      expect(quad[1], const Offset(90, 10));
      expect(quad[2], const Offset(90, 90));
      expect(quad[3], const Offset(10, 90));
    });

    test('area and containment', () {
      final quad = <Offset>[const Offset(0, 0), const Offset(10, 0), const Offset(10, 10), const Offset(0, 10)];
      expect(polygonArea(quad), closeTo(100, 1e-9));
      expect(pointInQuad(quad, const Offset(5, 5)), isTrue);
      expect(pointInQuad(quad, const Offset(15, 5)), isFalse);
    });
  });

  group('kalman', () {
    test('smooths jitter around a static point', () {
      final filter = KalmanFilter();
      filter.update(const Offset(0.5, 0.5), 1 / 30);
      for (var i = 0; i < 20; i++) {
        filter.update(Offset(0.5 + (i.isEven ? 0.05 : -0.05), 0.5), 1 / 30);
      }
      final p = filter.position!;
      expect((p - const Offset(0.5, 0.5)).distance, lessThan(0.05));
    });
  });

  group('marker tracker', () {
    Uint8List frame(int width, int height, int cx, int cy, int radius, List<int> rgb) {
      final data = Uint8List(width * height * 4);
      for (var y = cy - radius; y <= cy + radius; y++) {
        for (var x = cx - radius; x <= cx + radius; x++) {
          if (x < 0 || y < 0 || x >= width || y >= height) continue;
          final i = (y * width + x) * 4;
          data[i] = rgb[0];
          data[i + 1] = rgb[1];
          data[i + 2] = rgb[2];
          data[i + 3] = 255;
        }
      }
      return data;
    }

    test('finds a red marker centroid', () {
      final tracker = MarkerTracker(minBlob: 4);
      final result = tracker.detect(frame(64, 48, 20, 15, 5, <int>[230, 20, 30]), 64, 48);
      expect(result, isNotNull);
      expect(result!.point.dx, closeTo(20, 1));
      expect(result.point.dy, closeTo(15, 1));
      expect(result.confidence, greaterThan(0));
    });

    test('ignores an empty frame', () {
      final tracker = MarkerTracker();
      expect(tracker.detect(Uint8List(64 * 48 * 4), 64, 48), isNull);
    });

    test('learnFrom returns a custom target', () {
      final tracker = MarkerTracker();
      final target = tracker.learnFrom(frame(64, 48, 30, 20, 6, <int>[30, 60, 220]), 64, 48, const Offset(30, 20), 8);
      expect(target.name, 'custom');
      expect(target.hue, closeTo(230, 15));
    });
  });

  group('ai parsing', () {
    test('parses fenced JSON corners', () {
      const reply = '```json\n{"corners":[[0.1,0.1],[0.9,0.12],[0.88,0.9],[0.12,0.88]],"confidence":0.8}\n```';
      final quad = BoardAiProvider.parseQuad(reply, 100, 100)!;
      expect(quad.length, 4);
      expect(quad[0].dx, closeTo(0.1, 1e-6));
      expect(quad[2].dy, closeTo(0.9, 1e-6));
    });

    test('parses pixel corners and normalises', () {
      final quad = BoardAiProvider.parseQuad('{"corners":[[100,80],[900,90],[910,700],[90,710]]}', 1000, 800)!;
      expect(quad[0].dx, closeTo(0.1, 1e-6));
      expect(quad[2].dy, closeTo(0.875, 1e-6));
    });

    test('rejects degenerate quads and junk', () {
      expect(BoardAiProvider.parseQuad('{"corners":[[0.4,0.4],[0.5,0.4],[0.5,0.5],[0.4,0.5]]}', 100, 100), isNull);
      expect(BoardAiProvider.parseQuad('no idea', 100, 100), isNull);
      expect(BoardAiProvider.parseQuad('', 100, 100), isNull);
    });

    test('prompt mentions size and ordering', () {
      final prompt = BoardAiProvider.prompt(640, 480);
      expect(prompt.contains('640x480'), isTrue);
      expect(prompt.contains('top-left'), isTrue);
    });
  });
  _precisionTests();
}

void _precisionTests() {
  test('one euro filter converges on steady signal', () {
    final f = OneEuroFilter2D();
    for (var i = 0; i < 90; i++) {
      f.filter(Offset(0.1 + 0.2 * i / 30, 0.4), i / 30);
    }
    expect(f.fx.velocity, closeTo(0.2, 0.02));
    final tail = f.filter(Offset(0.1 + 0.2 * 89 / 30, 0.4), 89 / 30);
    expect(tail.dx, closeTo(0.693, 0.04));
  });

  test('sub-pixel centroid refinement recovers center', () {
    Offset? result = refineCentroid((x, y) {
      final dx = x - 10.35, dy = y - 7.7;
      return math.exp(-((dx * dx + dy * dy) / 4.0));
    }, const Offset(10, 8), radius: 4);
    expect(result, isNotNull);
    expect(result!.dx, closeTo(10.35, 0.25));
    expect(result.dy, closeTo(7.7, 0.25));
  });

  test('adaptive gate grows on misses and dies after maxMiss', () {
    final gate = AdaptiveGate(base: 0.1, grow: 0.05, maxRadius: 0.4, maxMiss: 3);
    expect(gate.lost, isTrue);
    gate.hit(const Offset(0.5, 0.5), 1 / 30);
    final tight = gate.roi()!;
    gate.miss();
    gate.miss();
    final wide = gate.roi()!;
    expect(wide[2] - wide[0], greaterThan(tight[2] - tight[0]));
    for (var i = 0; i < 5; i++) {
      gate.miss();
    }
    expect(gate.roi(), isNull);
  });

  test('nine point homography and prediction snap', () {
    final h = Homography(<double>[1.2, 0.1, 0.05, -0.08, 1.1, 0.02, 0.001, -0.002, 1]);
    final src = <Offset>[];
    final dst = <Offset>[];
    for (var y = 0; y < 3; y++) {
      for (var x = 0; x < 3; x++) {
        final p = Offset(x / 2, y / 2);
        src.add(p);
        dst.add(h.apply(p));
      }
    }
    final fitted = fitHomographyN(src, dst);
    expect(fitted, isNotNull);
    for (final p in src) {
      final a = fitted!.apply(p);
      final b = h.apply(p);
      expect(a.dx, closeTo(b.dx, 1e-4));
      expect(a.dy, closeTo(b.dy, 1e-4));
    }
    final predicted = predictPoint(const Offset(0.2, 0.3), const Offset(1, 2), 50);
    expect(predicted.dx, closeTo(0.25, 1e-9));
    final snapped = snapPoint(const Offset(0.42, 0.61), 0.1);
    expect(snapped.dx, closeTo(0.4, 1e-9));
    expect(snapped.dy, closeTo(0.6, 1e-9));
  });
}
