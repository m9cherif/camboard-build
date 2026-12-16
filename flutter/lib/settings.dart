import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:shared_preferences/shared_preferences.dart';

import 'tracker.dart';

class AppSettings {
  AppSettings({
    this.mode = 'Track',
    this.mirror = true,
    this.paused = false,
    this.smoothing = 0.18,
    this.minBlob = 4,
    this.dwellMs = 900,
    this.scrollSpeed = 220,
    this.latencyMs = 24,
    this.snap = false,
    this.gridSize = 0.05,
    this.grid = false,
    this.tool = 'pen',
    this.target = const MarkerTarget(name: 'red', hue: 0, hueTolerance: 22, satMin: 0.32, valMin: 0.28),
    this.calibration = const <Offset>[],
    this.aiEnabled = true,
    this.ollamaBase = 'http://127.0.0.1:11434',
    this.ollamaModel = 'llava',
    this.bridgeUrl = '',
    this.bridgeToken = '',
  });

  String mode;
  bool mirror;
  bool paused;
  double smoothing;
  int minBlob;
  int dwellMs;
  int scrollSpeed;
  double latencyMs;
  bool snap;
  double gridSize;
  bool grid;
  String tool;
  MarkerTarget target;
  List<Offset> calibration;
  bool aiEnabled;
  String ollamaBase;
  String ollamaModel;
  String bridgeUrl;
  String bridgeToken;

  static const String _key = 'camboard.settings.v2';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode,
        'mirror': mirror,
        'smoothing': smoothing,
        'minBlob': minBlob,
        'dwellMs': dwellMs,
        'scrollSpeed': scrollSpeed,
        'latencyMs': latencyMs,
        'snap': snap,
        'gridSize': gridSize,
        'grid': grid,
        'tool': tool,
        'target': target.toJson(),
        'calibration': calibration.map((p) => <double>[p.dx, p.dy]).toList(),
        'aiEnabled': aiEnabled,
        'ollamaBase': ollamaBase,
        'ollamaModel': ollamaModel,
        'bridgeUrl': bridgeUrl,
        'bridgeToken': bridgeToken,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        mode: json['mode'] as String? ?? 'Track',
        mirror: json['mirror'] as bool? ?? true,
        smoothing: (json['smoothing'] as num?)?.toDouble() ?? 0.18,
        minBlob: (json['minBlob'] as num?)?.toInt() ?? 4,
        latencyMs: (json['latencyMs'] as num?)?.toDouble() ?? 24,
        snap: json['snap'] as bool? ?? false,
        gridSize: (json['gridSize'] as num?)?.toDouble() ?? 0.05,
        grid: json['grid'] as bool? ?? false,
        tool: json['tool'] as String? ?? 'pen',
        dwellMs: (json['dwellMs'] as num?)?.toInt() ?? 900,
        scrollSpeed: (json['scrollSpeed'] as num?)?.toInt() ?? 220,
        target: json['target'] == null ? MarkerTarget.presets.first : MarkerTarget.fromJson(json['target'] as Map<String, dynamic>),
        calibration: (json['calibration'] as List<dynamic>? ?? <dynamic>[])
            .map((p) => Offset(((p as List<dynamic>)[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
        aiEnabled: json['aiEnabled'] as bool? ?? true,
        ollamaBase: json['ollamaBase'] as String? ?? 'http://127.0.0.1:11434',
        ollamaModel: json['ollamaModel'] as String? ?? 'llava',
        bridgeUrl: json['bridgeUrl'] as String? ?? '',
        bridgeToken: json['bridgeToken'] as String? ?? '',
      );

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(toJson()));
  }

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return AppSettings();
    }
  }
}
