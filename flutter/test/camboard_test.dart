import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camboard/ai.dart';
import 'package:camboard/homography.dart';
import 'package:camboard/precision.dart';
import 'package:camboard/hand_tracker.dart';
import 'package:camboard/settings.dart';
import 'package:camboard/surface_geometry.dart';
import 'package:camboard/surface_profile.dart';
import 'package:camboard/nvidia_assistant.dart';
import 'package:camboard/touch_detector.dart';
import 'package:camboard/hand_tracker.dart';
import 'package:mediapipe_vision/mediapipe_vision.dart';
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
  group('touch detection', () {
    HandDetection hand({bool bent = false, double tipDepth = 0.15, double shift = 0, double confidence = 0.95}) {
      final points = List<NormalizedLandmark>.filled(21, const NormalizedLandmark(x: 0.5, y: 0.5, z: 0));
      void put(int index, double x, double y, [double z = 0]) {
        points[index] = NormalizedLandmark(x: x, y: y, z: z);
      }

      put(0, 0.5, 0.85);
      put(5, 0.45 + shift, 0.55);
      put(6, 0.40 + shift, 0.42);
      if (bent) {
        put(6, 0.55 + shift, 0.45);
        put(7, 0.55 + shift, 0.30);
        put(8, 0.30 + shift, 0.16, tipDepth);
      } else {
        put(7, 0.35 + shift, 0.29);
        put(8, 0.30 + shift, 0.16, tipDepth);
      }
      for (final group in <List<int>>[
        <int>[9, 10, 11, 12],
        <int>[13, 14, 15, 16],
        <int>[17, 18, 19, 20],
      ]) {
        final baseX = group[0] == 9 ? 0.55 : (group[0] == 13 ? 0.62 : 0.69);
        put(group[0], baseX, 0.55);
        put(group[1], baseX + 0.03, 0.62);
        put(group[2], baseX + 0.01, 0.55);
        put(group[3], baseX, 0.48);
      }
      return HandDetection(landmarks: points, width: 640, height: 480, confidence: confidence, handedness: 'Right', timestampMs: 0);
    }

    final surface = SurfaceGeometry(
      corners: <Offset>[const Offset(0, 0), const Offset(1, 0), const Offset(1, 1), const Offset(0, 1)],
      mode: SurfaceMode.verticalBoard,
      type: SurfaceType.white,
      cameraWidth: 1280,
      cameraHeight: 720,
      cameraId: 'test',
    );

    TouchEstimate feed(
      TouchDetector detector,
      int frame, {
      bool bent = false,
      double tipDepth = 0.15,
      double shift = 0,
      double confidence = 0.95,
      bool insideBoard = true,
      bool withSurface = true,
    }) =>
        detector.update(
          hand: hand(bent: bent, tipDepth: tipDepth, shift: shift, confidence: confidence),
          mappedPoint: const Offset(0.5, 0.5),
          insideBoard: insideBoard,
          timestampSeconds: frame / 30,
          surface: withSurface && insideBoard ? surface : null,
        );

    test('requires consecutive frames and hysteresis before touch', () {
      final detector = TouchDetector();
      expect(feed(detector, 0).state, TouchState.hover);
      expect(feed(detector, 1).state, TouchState.hover);
      expect(feed(detector, 2).state, TouchState.touch);

      expect(feed(detector, 3, bent: true).state, TouchState.touch);
      expect(feed(detector, 4, bent: true).state, TouchState.release);
      expect(feed(detector, 5, bent: true).state, TouchState.release);
      expect(feed(detector, 6, bent: true).state, TouchState.hover);
    });

    test('lost hand is immediate and bent or outside-board fingers hover', () {
      final detector = TouchDetector();
      expect(feed(detector, 0, bent: true).state, TouchState.hover);
      expect(feed(detector, 1, bent: true).state, TouchState.hover);
      expect(feed(detector, 2, bent: true).state, TouchState.hover);
      expect(detector.update(hand: null, mappedPoint: null, insideBoard: false, timestampSeconds: 0.1).state, TouchState.lost);

      final outside = TouchDetector();
      for (var i = 0; i < 4; i++) {
        expect(feed(outside, i, insideBoard: false).state, TouchState.hover);
      }
    });

    test('lost hand stops touch immediately and a jump prefers hover', () {
      final detector = TouchDetector();
      expect(feed(detector, 0).state, TouchState.hover);
      expect(feed(detector, 1).state, TouchState.hover);
      expect(feed(detector, 2).state, TouchState.touch);

      final jump = feed(detector, 3, shift: 0.60);
      expect(jump.jump, isTrue);
      expect(jump.state, TouchState.hover);

      expect(feed(detector, 4, shift: 0.60).state, TouchState.hover);
      expect(feed(detector, 5, shift: 0.60).state, TouchState.hover);
      expect(feed(detector, 6, shift: 0.60).state, TouchState.touch);
      final lost = detector.update(hand: null, mappedPoint: null, insideBoard: false, timestampSeconds: 0.3);
      expect(lost.state, TouchState.lost);
      expect(lost.confidence, 0);
    });

    test('sensitivity shifts effective thresholds without inverting hysteresis', () {
      const low = TouchConfig(sensitivity: 0.0);
      const high = TouchConfig(sensitivity: 1.0);
      expect(high.effectiveActivateThreshold, lessThan(low.effectiveActivateThreshold));
      expect(high.effectiveReleaseThreshold, lessThan(high.effectiveActivateThreshold));
      expect(low.effectiveReleaseThreshold, lessThan(low.effectiveActivateThreshold));
    });
  });
  group('MCI V2 synthetic', () {
    final surface = SurfaceGeometry(
      corners: <Offset>[const Offset(0.05, 0.05), const Offset(0.95, 0.05), const Offset(0.95, 0.95), const Offset(0.05, 0.95)],
      mode: SurfaceMode.verticalBoard,
      type: SurfaceType.projected,
      cameraWidth: 1280,
      cameraHeight: 720,
      cameraId: 'synthetic',
    );

    HandDetection hand({bool bent = false, double tipDepth = 0.15, double shift = 0, double confidence = 0.95}) {
      final points = List<NormalizedLandmark>.filled(21, const NormalizedLandmark(x: 0.5, y: 0.5, z: 0));
      void put(int index, double x, double y, [double z = 0]) => points[index] = NormalizedLandmark(x: x, y: y, z: z);
      put(0, 0.5, 0.85);
      put(5, 0.45 + shift, 0.55);
      put(6, bent ? 0.55 + shift : 0.40 + shift, bent ? 0.45 : 0.42);
      put(7, bent ? 0.55 + shift : 0.35 + shift, bent ? 0.30 : 0.29);
      put(8, 0.30 + shift, 0.16, tipDepth);
      for (final group in <List<int>>[
        <int>[9, 10, 11, 12],
        <int>[13, 14, 15, 16],
        <int>[17, 18, 19, 20]
      ]) {
        final base = group[0] == 9 ? 0.55 : (group[0] == 13 ? 0.62 : 0.69);
        put(group[0], base, 0.55);
        put(group[1], base + 0.03, 0.62);
        put(group[2], base + 0.01, 0.55);
        put(group[3], base, 0.48);
      }
      return HandDetection(landmarks: points, width: 640, height: 480, confidence: confidence, handedness: 'Right', timestampMs: 0);
    }

    TouchEstimate feed(
      TouchDetector detector,
      int frame, {
      bool bent = false,
      double tipDepth = 0.15,
      double shift = 0,
      double confidence = 0.95,
      bool withSurface = true,
      SurfaceGeometry? override,
      Uint8List? rgba,
    }) =>
        detector.update(
          hand: hand(bent: bent, tipDepth: tipDepth, shift: shift, confidence: confidence),
          mappedPoint: const Offset(0.5, 0.5),
          insideBoard: true,
          timestampSeconds: frame / 30,
          surface: withSurface ? (override ?? surface) : null,
          rgba: rgba,
        );

    test('surface observation reports mapped position and honest distance uncertainty', () {
      final observation = surface.observe(const Offset(0.5, 0.5));
      expect(observation.valid, isTrue);
      expect(observation.inside, isTrue);
      expect(observation.surfacePoint, isNotNull);
      expect(observation.edgeMargin, greaterThan(0));
      expect(observation.distanceAvailable, isFalse);
      expect(observation.distanceStatus, contains('Unavailable'));
    });

    test('a close finger without depth evidence remains hover', () {
      final detector = TouchDetector();
      for (var i = 0; i < 5; i++) {
        expect(feed(detector, i, tipDepth: 0.05).state, TouchState.hover);
      }
    });

    test('invalid calibration and low-confidence tracking prefer hover', () {
      final detector = TouchDetector();
      for (var i = 0; i < 4; i++) {
        expect(feed(detector, i, withSurface: false, confidence: 0.95).state, TouchState.hover);
      }
      final low = TouchDetector();
      for (var i = 0; i < 4; i++) {
        expect(feed(low, i, confidence: 0.20, override: surface).state, TouchState.lost);
      }
    });

    test('moving away releases, parallel motion remains touch, and occlusion recovers', () {
      final detector = TouchDetector();
      for (var i = 0; i < 3; i++) {
        expect(feed(detector, i).state, i == 2 ? TouchState.touch : TouchState.hover);
      }
      expect(feed(detector, 3, shift: 0.02).state, TouchState.touch);
      expect(feed(detector, 4, tipDepth: -0.10).state, TouchState.touch);
      expect(feed(detector, 5, tipDepth: -0.10).state, TouchState.release);
      expect(detector.update(hand: null, mappedPoint: null, insideBoard: false, timestampSeconds: 0.2).state, TouchState.lost);
      for (var i = 0; i < 4; i++) {
        expect(feed(detector, 10 + i).state, i >= 2 ? TouchState.touch : TouchState.hover);
      }
    });

    test('changing projected pixels do not turn a hover into touch', () {
      Uint8List frame(int value) {
        final data = Uint8List(640 * 480 * 4);
        for (var i = 0; i < data.length; i += 4) {
          data[i] = value;
          data[i + 1] = value;
          data[i + 2] = value;
          data[i + 3] = 255;
        }
        return data;
      }

      final detector = TouchDetector(config: const TouchConfig(surfaceType: SurfaceType.projected));
      for (var i = 0; i < 6; i++) {
        expect(feed(detector, i, tipDepth: 0.05, rgba: frame(i.isEven ? 30 : 220)).state, TouchState.hover);
      }
    });

    test('horizontal profile runs independently from vertical profile', () {
      final horizontalSurface = SurfaceGeometry(
        corners: surface.corners,
        mode: SurfaceMode.horizontalTable,
        type: SurfaceType.black,
        cameraWidth: 1280,
        cameraHeight: 720,
        cameraId: 'synthetic',
      );
      final detector = TouchDetector(config: const TouchConfig(surfaceMode: SurfaceMode.horizontalTable, surfaceType: SurfaceType.black));
      for (var i = 0; i < 3; i++) {
        expect(feed(detector, i, override: horizontalSurface).state, i == 2 ? TouchState.touch : TouchState.hover);
      }
    });
  });

  group('surface detection', () {
    test('local detector finds a dark board on a light background', () {
      const width = 80;
      const height = 60;
      final rgba = Uint8List(width * height * 4);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final inside = x >= 10 && x < 70 && y >= 8 && y < 52;
          final value = inside ? 20 : 210;
          final i = (y * width + x) * 4;
          rgba[i] = value;
          rgba[i + 1] = value;
          rgba[i + 2] = value;
          rgba[i + 3] = 255;
        }
      }
      final quad = LocalBoardDetector().detect(rgba, width, height, step: 1);
      expect(quad, isNotNull);
      expect(quad!.length, 4);
      expect(quad[0].dx, closeTo(10 / width, 0.02));
      expect(quad[0].dy, closeTo(8 / height, 0.02));
    });
  });

  group('settings profiles', () {
    test('surface mode, type, resolution and calibration profiles persist', () {
      final settings = AppSettings(
        surfaceMode: 'horizontalTable',
        surfaceType: 'black',
        cameraWidth: 1920,
        cameraHeight: 1080,
        calibrationProfiles: <String, CalibrationProfile>{
          'horizontalTable': CalibrationProfile(
            mode: 'horizontalTable',
            corners: <Offset>[const Offset(0.1, 0.1), const Offset(0.9, 0.1), const Offset(0.9, 0.9), const Offset(0.1, 0.9)],
            quality: 0.8,
            timestampMs: 1,
            version: 2,
            cameraWidth: 1920,
            cameraHeight: 1080,
            cameraId: 'test',
            surfaceType: 'black',
          ),
        },
      );
      final copy = AppSettings.fromJson(settings.toJson());
      expect(copy.surfaceMode, 'horizontalTable');
      expect(copy.surfaceType, 'black');
      expect(copy.cameraWidth, 1920);
      expect(copy.calibrationProfiles['horizontalTable']!.corners.length, 4);
      expect(copy.calibrationProfiles['horizontalTable']!.version, 2);
    });
  });

  group('hand intent gestures', () {
    List<NormalizedLandmark> palm({required bool thumb, required bool index, required bool middle, required bool ring, required bool pinky}) {
      final points = List<NormalizedLandmark>.generate(21, (i) => NormalizedLandmark(x: 0.5, y: 0.5, z: 0));
      void place(int mcp, int pip, int dip, int tip, bool extended, double x) {
        points[mcp] = NormalizedLandmark(x: x, y: 0.45, z: 0);
        points[pip] = NormalizedLandmark(x: x, y: extended ? 0.33 : 0.52, z: extended ? 0 : 0.12);
        points[dip] = NormalizedLandmark(x: x, y: extended ? 0.22 : 0.47, z: extended ? 0 : 0.18);
        points[tip] = NormalizedLandmark(x: x, y: extended ? 0.12 : 0.41, z: extended ? 0 : 0.22);
      }

      points[0] = const NormalizedLandmark(x: 0.5, y: 0.72, z: 0);
      place(1, 2, 3, 4, thumb, 0.35);
      place(5, 6, 7, 8, index, 0.43);
      place(9, 10, 11, 12, middle, 0.50);
      place(13, 14, 15, 16, ring, 0.57);
      place(17, 18, 19, 20, pinky, 0.64);
      return points;
    }

    HandPose pose({required bool thumb, required bool index, required bool middle, required bool ring, required bool pinky}) => detectHandGesture(
        HandDetection(landmarks: palm(thumb: thumb, index: index, middle: middle, ring: ring, pinky: pinky), width: 640, height: 480, confidence: 0.95, handedness: 'Right', timestampMs: 0));

    test('fully open hand is track only', () {
      final p = pose(thumb: true, index: true, middle: true, ring: true, pinky: true);
      expect(p.openPalm, isTrue);
      expect(handIntentForPose(p), HandIntent.track);
    });

    test('index-dominant hand is interact', () {
      final p = pose(thumb: false, index: true, middle: false, ring: false, pinky: false);
      expect(p.indexOnly, isTrue);
      expect(handIntentForPose(p), HandIntent.interact);
    });

    test('optional thumb requirement remains available', () {
      final p = pose(thumb: false, index: true, middle: false, ring: false, pinky: false);
      expect(handIntentForPose(p, requireThumb: true), HandIntent.neutral);
    });

    test('intent changes require consecutive frames', () {
      final filter = HandIntentFilter();
      expect(filter.update(HandIntent.interact), HandIntent.neutral);
      expect(filter.update(HandIntent.interact), HandIntent.interact);
      expect(filter.update(HandIntent.track), HandIntent.interact);
      expect(filter.update(HandIntent.track), HandIntent.track);
    });

    test('curled hand is neutral', () {
      final p = pose(thumb: false, index: false, middle: false, ring: false, pinky: false);
      expect(handIntentForPose(p), HandIntent.neutral);
    });
  });

  group('surface profile', () {
    test('calibration quality distinguishes a usable quad', () {
      final usable = <Offset>[const Offset(0.1, 0.1), const Offset(0.9, 0.1), const Offset(0.9, 0.85), const Offset(0.1, 0.85)];
      final tiny = <Offset>[const Offset(0.49, 0.49), const Offset(0.51, 0.49), const Offset(0.51, 0.51), const Offset(0.49, 0.51)];
      expect(calibrationQuality(usable), greaterThan(0.7));
      expect(calibrationQuality(tiny), lessThan(0.3));
      expect(calibrationGuidance(SurfaceMode.verticalBoard, usable), contains('usable'));
    });

    test('surface names round-trip to modes and types', () {
      expect(surfaceModeFromName('horizontalTable'), SurfaceMode.horizontalTable);
      expect(surfaceModeFromName('verticalBoard'), SurfaceMode.verticalBoard);
      expect(surfaceTypeFromName('projected'), SurfaceType.projected);
      expect(surfaceTypeFromName('black'), SurfaceType.black);
      expect(surfaceTypeFromName('nonsense'), SurfaceType.unknown);
    });
  });

  group('NVIDIA assistant', () {
    test('parses OpenAI-compatible text responses', () {
      const body = '{"choices":[{"message":{"content":"Surface looks white; camera sees all four corners."}}]}';
      expect(NvidiaAssistant.parseResponse(body), contains('four corners'));
      expect(NvidiaAssistant.parseResponse('not json'), isNull);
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
