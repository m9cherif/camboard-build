import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Optional NVIDIA vision assistant.
///
/// The real-time touch decision is never delegated to this class. It is only
/// used for explicit, user-triggered diagnostics. Offline operation never
/// depends on it.
///
/// No API key is compiled into the application or persisted in settings. A key
/// can only come from the launch environment (`NVIDIA_API_KEY`); for packaged
/// deployments, point [endpoint] at a trusted backend proxy instead.
class NvidiaAssistant {
  NvidiaAssistant({
    this.endpoint = 'https://camboard.chrif.net/web/api/nvidia.php',
    this.model = 'nvidia/nemotron-3.5-super-vl-120b-a12b',
    String? apiKey,
  }) : _apiKey = apiKey ?? Platform.environment['NVIDIA_API_KEY'];

  final String endpoint;
  final String model;
  final String? _apiKey;

  bool get hasKey => (_apiKey ?? '').trim().isNotEmpty;

  bool get usesSecureProxy {
    final value = endpoint.toLowerCase();
    return value.endsWith('.php') || value.contains('/api/nvidia');
  }

  bool get configured => endpoint.trim().isNotEmpty && (usesSecureProxy || hasKey);

  String get status {
    if (endpoint.trim().isEmpty) return 'NVIDIA endpoint is not configured';
    if (usesSecureProxy) return 'Configured through secure proxy · $model';
    if (!hasKey) return 'NVIDIA_API_KEY is not available in the launch environment';
    return 'Configured · $model';
  }

  Future<String?> diagnose(Uint8List pngBytes, {String? prompt}) async {
    if (!configured) return null;
    final text = prompt ?? _defaultPrompt;
    final payload = <String, dynamic>{
      'model': model,
      'temperature': 0,
      'max_tokens': 700,
      'messages': <Map<String, dynamic>>[
        <String, dynamic>{
          'role': 'user',
          'content': <Map<String, dynamic>>[
            <String, dynamic>{'type': 'text', 'text': text},
            <String, dynamic>{
              'type': 'image_url',
              'image_url': <String, dynamic>{'url': 'data:image/png;base64,${base64Encode(pngBytes)}'},
            },
          ],
        },
      ],
    };
    try {
      final root = endpoint.replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.parse(usesSecureProxy ? root : '$root/chat/completions');
      final headers = <String, String>{'Content-Type': 'application/json'};
      if (!usesSecureProxy) headers['Authorization'] = 'Bearer ${(_apiKey ?? '').trim()}';
      final response = await http.post(uri, headers: headers, body: jsonEncode(payload)).timeout(const Duration(seconds: 45));
      if (response.statusCode != 200) return null;
      return parseResponse(response.body);
    } catch (_) {
      return null;
    }
  }

  static String? parseResponse(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) return null;
      final first = choices.first;
      if (first is! Map) return null;
      final message = first['message'];
      if (message is! Map) return null;
      final content = message['content'];
      if (content is String) return content.trim().isEmpty ? null : content.trim();
      if (content is List) {
        final parts = content.whereType<Map>().map((part) => part['text']?.toString() ?? '').where((part) => part.isNotEmpty);
        final joined = parts.join('\n').trim();
        return joined.isEmpty ? null : joined;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static const String _defaultPrompt = 'You are a computer-vision diagnostics assistant for CamBoard, a single-camera touch surface. '
      'Inspect this snapshot. Do not claim physical contact certainty from one RGB frame. '
      'Report: surface type and visibility, camera angle/coverage, likely fingertip, whether the finger appears to hover or touch, '
      'lighting/projection issues, occlusion, and concrete calibration or camera-placement recommendations. Be concise and evidence-based.';
}
