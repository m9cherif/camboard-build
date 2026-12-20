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
    this.scrollZone = 0.18,
    this.latencyMs = 24,
    this.fps = 30,
    this.snap = false,
    this.gridSize = 0.05,
    this.grid = false,
    this.tool = 'pen',
    this.inkColor = 0xFFE11D48,
    this.inkWidth = 4,
    this.target = MarkerTarget.finger,
    this.calibration = const <Offset>[],
    this.aiEnabled = false,
    this.ollamaBase = 'http://127.0.0.1:11434',
    this.ollamaModel = 'llava',
    this.autoStart = true,
    this.autoDetect = true,
    this.showHud = true,
    this.showQuad = true,
    this.underlay = true,
    this.clickSound = false,
    this.livePointer = true,
    this.cameraId = '',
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
  double scrollZone;
  double latencyMs;
  int fps;
  bool snap;
  double gridSize;
  bool grid;
  String tool;
  int inkColor;
  double inkWidth;
  MarkerTarget target;
  List<Offset> calibration;
  bool aiEnabled;
  String ollamaBase;
  String ollamaModel;
  bool autoStart;
  bool autoDetect;
  bool showHud;
  bool showQuad;
  bool underlay;
  bool clickSound;
  bool livePointer;
  String cameraId;
  String bridgeUrl;
  String bridgeToken;

  static const String _key = 'camboard.settings.v2';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode,
        'mirror': mirror,
        'paused': paused,
        'smoothing': smoothing,
        'minBlob': minBlob,
        'dwellMs': dwellMs,
        'scrollSpeed': scrollSpeed,
        'scrollZone': scrollZone,
        'latencyMs': latencyMs,
        'fps': fps,
        'snap': snap,
        'gridSize': gridSize,
        'grid': grid,
        'tool': tool,
        'inkColor': inkColor,
        'inkWidth': inkWidth,
        'target': target.toJson(),
        'calibration': calibration.map((p) => <double>[p.dx, p.dy]).toList(),
        'aiEnabled': aiEnabled,
        'ollamaBase': ollamaBase,
        'ollamaModel': ollamaModel,
        'autoStart': autoStart,
        'autoDetect': autoDetect,
        'showHud': showHud,
        'showQuad': showQuad,
        'underlay': underlay,
        'clickSound': clickSound,
        'livePointer': livePointer,
        'cameraId': cameraId,
        'bridgeUrl': bridgeUrl,
        'bridgeToken': bridgeToken,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        mode: json['mode'] as String? ?? 'Track',
        mirror: json['mirror'] as bool? ?? true,
        paused: json['paused'] as bool? ?? false,
        smoothing: (json['smoothing'] as num?)?.toDouble() ?? 0.18,
        minBlob: (json['minBlob'] as num?)?.toInt() ?? 4,
        dwellMs: (json['dwellMs'] as num?)?.toInt() ?? 900,
        scrollSpeed: (json['scrollSpeed'] as num?)?.toInt() ?? 220,
        scrollZone: (json['scrollZone'] as num?)?.toDouble() ?? 0.18,
        latencyMs: (json['latencyMs'] as num?)?.toDouble() ?? 24,
        fps: (json['fps'] as num?)?.toInt() ?? 30,
        snap: json['snap'] as bool? ?? false,
        gridSize: (json['gridSize'] as num?)?.toDouble() ?? 0.05,
        grid: json['grid'] as bool? ?? false,
        tool: json['tool'] as String? ?? 'pen',
        inkColor: (json['inkColor'] as num?)?.toInt() ?? 0xFFE11D48,
        inkWidth: (json['inkWidth'] as num?)?.toDouble() ?? 4,
        target: json['target'] == null
            ? MarkerTarget.presets.first
            : MarkerTarget.fromJson(json['target'] as Map<String, dynamic>),
        calibration: (json['calibration'] as List<dynamic>? ?? <dynamic>[])
            .map((p) => Offset(((p as List<dynamic>)[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
        aiEnabled: json['aiEnabled'] as bool? ?? false,
        ollamaBase: json['ollamaBase'] as String? ?? 'http://127.0.0.1:11434',
        ollamaModel: json['ollamaModel'] as String? ?? 'llava',
        autoStart: json['autoStart'] as bool? ?? true,
        autoDetect: json['autoDetect'] as bool? ?? true,
        showHud: json['showHud'] as bool? ?? true,
        showQuad: json['showQuad'] as bool? ?? true,
        underlay: json['underlay'] as bool? ?? true,
        clickSound: json['clickSound'] as bool? ?? false,
        livePointer: json['livePointer'] as bool? ?? true,
        cameraId: json['cameraId'] as String? ?? '',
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
