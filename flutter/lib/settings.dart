import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:shared_preferences/shared_preferences.dart';

import 'surface_profile.dart';
import 'touch_detector.dart';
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
    this.cameraWidth = 1280,
    this.cameraHeight = 720,
    this.surfaceMode = 'verticalBoard',
    this.surfaceType = 'unknown',
    this.showDebug = false,
    this.nvidiaEnabled = false,
    this.nvidiaEndpoint = 'https://camboard.chrif.net/web/api/nvidia.php',
    this.nvidiaModel = 'nvidia/nemotron-3.5-super-vl-120b-a12b',
    this.snap = false,
    this.gridSize = 0.05,
    this.grid = false,
    this.tool = 'pen',
    this.inkColor = 0xFFE11D48,
    this.inkWidth = 4,
    this.target = MarkerTarget.finger,
    this.calibration = const <Offset>[],
    this.calibrationProfiles = const <String, CalibrationProfile>{},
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
    this.touchSurface = true,
    this.interactRequiresThumb = false,
    this.touchSensitivity = 0.5,
    this.touchActivation = 0.72,
    this.touchRelease = 0.50,
    this.touchActivationFrames = 3,
    this.touchReleaseFrames = 2,
    this.weightGeometry = 0.17,
    this.weightLocalization = 0.12,
    this.weightPose = 0.32,
    this.weightVisual = 0.16,
    this.weightTemporal = 0.13,
    this.weightMotion = 0.08,
    this.weightBlanch = 0.08,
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
  int cameraWidth;
  int cameraHeight;
  String surfaceMode;
  String surfaceType;
  bool showDebug;
  bool nvidiaEnabled;
  String nvidiaEndpoint;
  String nvidiaModel;
  bool snap;
  double gridSize;
  bool grid;
  String tool;
  int inkColor;
  double inkWidth;
  MarkerTarget target;
  List<Offset> calibration;
  Map<String, CalibrationProfile> calibrationProfiles;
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
  bool touchSurface;
  bool interactRequiresThumb;
  double touchSensitivity;
  double touchActivation;
  double touchRelease;
  int touchActivationFrames;
  int touchReleaseFrames;
  double weightGeometry;
  double weightLocalization;
  double weightPose;
  double weightVisual;
  double weightTemporal;
  double weightMotion;
  double weightBlanch;
  String cameraId;
  String bridgeUrl;
  String bridgeToken;

  static const String _key = 'camboard.settings.v2';

  TouchConfig get touchConfig => TouchConfig(
        sensitivity: touchSensitivity,
        activateThreshold: touchActivation,
        releaseThreshold: touchRelease,
        activateFrames: touchActivationFrames,
        releaseFrames: touchReleaseFrames,
        surfaceMode: surfaceModeFromName(surfaceMode),
        surfaceType: surfaceTypeFromName(surfaceType),
        weights: ContactWeights(
          geometry: weightGeometry,
          localization: weightLocalization,
          poseContact: weightPose,
          visual: weightVisual,
          temporal: weightTemporal,
          motion: weightMotion,
          blanch: weightBlanch,
        ),
      );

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
        'cameraWidth': cameraWidth,
        'cameraHeight': cameraHeight,
        'surfaceMode': surfaceMode,
        'surfaceType': surfaceType,
        'showDebug': showDebug,
        'nvidiaEnabled': nvidiaEnabled,
        'nvidiaEndpoint': nvidiaEndpoint,
        'nvidiaModel': nvidiaModel,
        'snap': snap,
        'gridSize': gridSize,
        'grid': grid,
        'tool': tool,
        'inkColor': inkColor,
        'inkWidth': inkWidth,
        'target': target.toJson(),
        'calibration': calibration.map((p) => <double>[p.dx, p.dy]).toList(),
        'calibrationProfiles': calibrationProfiles.map((key, value) => MapEntry<String, dynamic>(key, value.toJson())),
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
        'touchSurface': touchSurface,
        'interactRequiresThumb': interactRequiresThumb,
        'touchSensitivity': touchSensitivity,
        'touchActivation': touchActivation,
        'touchRelease': touchRelease,
        'touchActivationFrames': touchActivationFrames,
        'touchReleaseFrames': touchReleaseFrames,
        'weightGeometry': weightGeometry,
        'weightLocalization': weightLocalization,
        'weightPose': weightPose,
        'weightVisual': weightVisual,
        'weightTemporal': weightTemporal,
        'weightMotion': weightMotion,
        'weightBlanch': weightBlanch,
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
        cameraWidth: (json['cameraWidth'] as num?)?.toInt() ?? 1280,
        cameraHeight: (json['cameraHeight'] as num?)?.toInt() ?? 720,
        surfaceMode: surfaceModeFromName(json['surfaceMode'] as String?).name,
        surfaceType: surfaceTypeFromName(json['surfaceType'] as String?).name,
        showDebug: json['showDebug'] as bool? ?? false,
        nvidiaEnabled: json['nvidiaEnabled'] as bool? ?? false,
        nvidiaEndpoint: json['nvidiaEndpoint'] as String? ?? 'https://camboard.chrif.net/web/api/nvidia.php',
        nvidiaModel: json['nvidiaModel'] as String? ?? 'nvidia/nemotron-3.5-super-vl-120b-a12b',
        snap: json['snap'] as bool? ?? false,
        gridSize: (json['gridSize'] as num?)?.toDouble() ?? 0.05,
        grid: json['grid'] as bool? ?? false,
        tool: json['tool'] as String? ?? 'pen',
        inkColor: (json['inkColor'] as num?)?.toInt() ?? 0xFFE11D48,
        inkWidth: (json['inkWidth'] as num?)?.toDouble() ?? 4,
        target: json['target'] == null ? MarkerTarget.presets.first : MarkerTarget.fromJson(json['target'] as Map<String, dynamic>),
        calibration: (json['calibration'] as List<dynamic>? ?? <dynamic>[]).map((p) => Offset(((p as List<dynamic>)[0] as num).toDouble(), (p[1] as num).toDouble())).toList(),
        calibrationProfiles: ((json['calibrationProfiles'] as Map<String, dynamic>?) ?? <String, dynamic>{}).map(
          (key, value) => MapEntry<String, CalibrationProfile>(key, CalibrationProfile.fromJson(key, value)),
        ),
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
        touchSurface: json['touchSurface'] as bool? ?? true,
        interactRequiresThumb: json['interactRequiresThumb'] as bool? ?? false,
        touchSensitivity: (json['touchSensitivity'] as num?)?.toDouble() ?? 0.5,
        touchActivation: (json['touchActivation'] as num?)?.toDouble() ?? 0.72,
        touchRelease: (json['touchRelease'] as num?)?.toDouble() ?? 0.50,
        touchActivationFrames: (json['touchActivationFrames'] as num?)?.toInt() ?? 3,
        touchReleaseFrames: (json['touchReleaseFrames'] as num?)?.toInt() ?? 2,
        weightGeometry: (json['weightGeometry'] as num?)?.toDouble() ?? 0.17,
        weightLocalization: (json['weightLocalization'] as num?)?.toDouble() ?? 0.12,
        weightPose: (json['weightPose'] as num?)?.toDouble() ?? 0.32,
        weightVisual: (json['weightVisual'] as num?)?.toDouble() ?? 0.16,
        weightTemporal: (json['weightTemporal'] as num?)?.toDouble() ?? 0.13,
        weightMotion: (json['weightMotion'] as num?)?.toDouble() ?? 0.08,
        weightBlanch: (json['weightBlanch'] as num?)?.toDouble() ?? 0.08,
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
