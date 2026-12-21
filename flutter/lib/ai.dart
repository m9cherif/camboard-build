import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:http/http.dart' as http;

import 'homography.dart';

/// Keyless AI board detection.
///
/// The default provider is a local Ollama vision model (no API key). The returned
/// quad is always refined locally with edge scoring, so precision does not depend
/// on the model.
class BoardAiProvider {
  BoardAiProvider({this.baseUrl = 'http://127.0.0.1:11434', this.model = 'llava'});

  String baseUrl;
  String model;

  static String prompt(int width, int height) => 'You are a precise computer-vision assistant. The image is a camera view of a projector screen or whiteboard. '
      'Locate the four outermost corners of the board surface (not the room, walls or table). '
      'Return ONLY minified JSON of the form {"corners":[[x,y],[x,y],[x,y],[x,y]],"confidence":0-1} '
      'where x,y are pixel coordinates in a ${width}x$height image. '
      'Order: top-left, top-right, bottom-right, bottom-left. '
      'If no board is visible return {"corners":[],"confidence":0}.';

  Future<bool> available() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/api/tags')).timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> models() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/api/tags')).timeout(const Duration(seconds: 3));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      return (body['models'] as List<dynamic>? ?? <dynamic>[]).map((m) => (m as Map<String, dynamic>)['name'] as String? ?? '').toList();
    } catch (_) {
      return <String>[];
    }
  }

  Future<List<Offset>?> detectBoard(Uint8List pngBytes, int width, int height) async {
    final models0 = await models();
    var modelName = model;
    if (models0.isNotEmpty && !models0.any((m) => m.startsWith(model))) {
      final vision = models0.where((m) => RegExp('llava|vision|moondream|minicpm|qwen.*vl|gemma3', caseSensitive: false).hasMatch(m));
      if (vision.isEmpty) return null;
      modelName = vision.first;
    }
    final payload = <String, dynamic>{
      'model': modelName,
      'prompt': prompt(width, height),
      'images': <String>[base64Encode(pngBytes)],
      'stream': false,
      'format': 'json',
      'options': <String, dynamic>{'temperature': 0},
    };
    try {
      final response =
          await http.post(Uri.parse('$baseUrl/api/generate'), headers: <String, String>{'Content-Type': 'application/json'}, body: jsonEncode(payload)).timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      return parseQuad(body['response'] as String? ?? '', width, height);
    } catch (_) {
      return null;
    }
  }

  static List<Offset>? parseQuad(String text, int width, int height) {
    if (text.isEmpty) return null;
    final cleaned = text.replaceAll(RegExp(r'```json|```', caseSensitive: false), '').trim();
    dynamic parsed;
    try {
      parsed = jsonDecode(cleaned);
    } catch (_) {
      final match = RegExp(r'\{.*\}', dotAll: true).firstMatch(cleaned);
      if (match != null) {
        try {
          parsed = jsonDecode(match.group(0)!);
        } catch (_) {
          parsed = null;
        }
      }
      if (parsed == null) {
        final array = RegExp(r'\[.*\]', dotAll: true).firstMatch(cleaned);
        if (array != null) {
          try {
            parsed = <String, dynamic>{'corners': jsonDecode(array.group(0)!)};
          } catch (_) {
            return null;
          }
        }
      }
    }
    if (parsed == null) return null;
    dynamic corners;
    if (parsed is List) {
      corners = parsed;
    } else if (parsed is Map) {
      corners = parsed['corners'] ?? parsed['points'] ?? parsed['quad'];
    }
    if (corners is! List || corners.length != 4) return null;
    final pts = <Offset>[];
    for (final corner in corners) {
      if (corner is List && corner.length >= 2) {
        pts.add(Offset((corner[0] as num).toDouble(), (corner[1] as num).toDouble()));
      } else if (corner is Map) {
        pts.add(Offset((corner['x'] as num).toDouble(), (corner['y'] as num).toDouble()));
      } else {
        return null;
      }
    }
    final maxCoord = pts.map((p) => p.dx > p.dy ? p.dx : p.dy).reduce((a, b) => a > b ? a : b);
    final normalized = maxCoord <= 1.5;
    final scaled = pts.map((p) => normalized ? p : Offset(p.dx / width, p.dy / height)).map((p) => Offset(p.dx.clamp(0.0, 1.0), p.dy.clamp(0.0, 1.0))).toList();
    final quad = orderQuad(scaled);
    final area = polygonArea(quad);
    if (area < 0.04 || area > 0.995) return null;
    return quad;
  }
}

class LocalBoardDetector {
  /// Edge + brightness based detector used to refine or fully replace AI
  /// corners. Both bright boards (whiteboards/screens) and dark boards
  /// (blackboards) are considered; the best rectangular candidate wins.
  List<Offset>? detect(Uint8List rgba, int width, int height, {int step = 4}) {
    if (width < 8 || height < 8 || rgba.length < width * height * 4) return null;
    var sum = 0.0;
    var pixels = 0;
    for (var i = 0; i + 3 < rgba.length; i += 4) {
      sum += 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
      pixels++;
    }
    if (pixels == 0) return null;
    final mean = sum / pixels;
    final bright = _bounds(rgba, width, height, step, (value) => value > mean * 1.08 && value > 90);
    final dark = _bounds(rgba, width, height, step, (value) => value < mean * 0.78 && value < 90);
    final candidates = <List<Offset>>[if (bright != null) bright, if (dark != null) dark];
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final areaA = polygonArea(a);
      final areaB = polygonArea(b);
      final scoreA = quadScore(a) * 0.75 + areaA.clamp(0.0, 1.0) * 0.25;
      final scoreB = quadScore(b) * 0.75 + areaB.clamp(0.0, 1.0) * 0.25;
      return scoreB.compareTo(scoreA);
    });
    return candidates.first;
  }

  List<Offset>? _bounds(Uint8List rgba, int width, int height, int step, bool Function(double value) accept) {
    var minX = width, minY = height, maxX = 0, maxY = 0;
    var count = 0;
    for (var y = 0; y < height; y += step) {
      for (var x = 0; x < width; x += step) {
        final i = (y * width + x) * 4;
        final value = 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
        if (!accept(value)) continue;
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        count++;
      }
    }
    if (count < 40 || maxX <= minX || maxY <= minY) return null;
    // A bounding box touching the frame border is almost always the room or
    // wall, not a board we can calibrate reliably.
    if (minX <= 2 || minY <= 2 || maxX >= width - 3 || maxY >= height - 3) return null;
    final quad = orderQuad(<Offset>[
      Offset(minX / width, minY / height),
      Offset(maxX / width, minY / height),
      Offset(maxX / width, maxY / height),
      Offset(minX / width, maxY / height),
    ]);
    final area = polygonArea(quad);
    if (area < 0.05 || area > 0.97) return null;
    if (_edgeSupport(rgba, width, height, quad) < 7.0) return null;
    return quad;
  }

  double _edgeSupport(Uint8List rgba, int width, int height, List<Offset> quad) {
    double lumAt(int x, int y) {
      if (x < 0 || y < 0 || x >= width || y >= height) return 0;
      final i = (y * width + x) * 4;
      return rgba[i] * 0.299 + rgba[i + 1] * 0.587 + rgba[i + 2] * 0.114;
    }

    double edge(int ax, int ay, int bx, int by, int nx, int ny) {
      var sum = 0.0;
      var count = 0;
      for (var i = 1; i < 12; i++) {
        final t = i / 12;
        final x = (ax + (bx - ax) * t).round();
        final y = (ay + (by - ay) * t).round();
        final a = lumAt(x + nx * 3, y + ny * 3);
        final b = lumAt(x - nx * 3, y - ny * 3);
        if (a > 0 && b > 0) {
          sum += (a - b).abs();
          count++;
        }
      }
      return count == 0 ? 0 : sum / count;
    }

    final q = orderQuad(quad);
    final top = edge((q[0].dx * width).round(), (q[0].dy * height).round(), (q[1].dx * width).round(), (q[1].dy * height).round(), 0, 1);
    final bottom = edge((q[3].dx * width).round(), (q[3].dy * height).round(), (q[2].dx * width).round(), (q[2].dy * height).round(), 0, 1);
    final left = edge((q[0].dx * width).round(), (q[0].dy * height).round(), (q[3].dx * width).round(), (q[3].dy * height).round(), 1, 0);
    final right = edge((q[1].dx * width).round(), (q[1].dy * height).round(), (q[2].dx * width).round(), (q[2].dy * height).round(), 1, 0);
    return (top + bottom + left + right) / 4;
  }
}
