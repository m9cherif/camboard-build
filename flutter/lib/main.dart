import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai.dart';
import 'board_painter.dart';
import 'device_bridge.dart';
import 'hand_tracker.dart';
import 'nvidia_assistant.dart';
import 'homography.dart';
import 'precision.dart';
import 'settings.dart';
import 'surface_geometry.dart';
import 'surface_profile.dart';
import 'touch_detector.dart';
import 'tracker.dart';
import 'updater.dart';

void main() => runApp(const CamBoardApp());

class CamBoardApp extends StatelessWidget {
  const CamBoardApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CamBoard',
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2457D6)),
          scaffoldBackgroundColor: const Color(0xFFEEF2F8),
          visualDensity: VisualDensity.compact,
        ),
        home: const CamBoardPage(),
      );
}

class CamBoardPage extends StatefulWidget {
  const CamBoardPage({super.key});

  @override
  State<CamBoardPage> createState() => _CamBoardPageState();
}

class _CamBoardPageState extends State<CamBoardPage> {
  static const MethodChannel _windowChannel = MethodChannel('camboard/window');

  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  final GlobalKey _previewKey = GlobalKey();
  final GlobalKey _boardKey = GlobalKey();
  final NativeControlBridge _control = NativeControlBridge((_) async {});
  final MarkerTracker _tracker = MarkerTracker();
  final HandTracker _handTracker = HandTracker();
  final OneEuroFilter _handFilterX = OneEuroFilter(minCutoff: 1.4, beta: 0.08);
  final OneEuroFilter _handFilterY = OneEuroFilter(minCutoff: 1.4, beta: 0.08);
  final BoardAiProvider _ai = BoardAiProvider();
  final LocalBoardDetector _localDetector = LocalBoardDetector();

  AppSettings _settings = AppSettings();
  MediaStream? _stream;
  List<MediaDeviceInfo> _devices = <MediaDeviceInfo>[];
  Homography? _homography;
  SurfaceGeometry? _surfaceGeometry;
  Timer? _pipeline;
  Timer? _cameraRetry;
  int _cameraSession = 0;
  int _frameWidth = 1280;
  int _frameHeight = 720;
  bool _busy = false;
  bool _calibrating = false;
  bool _fullscreen = false;
  String _status = 'Camera idle';
  Offset? _markerRaw;
  Offset? _markerMapped;
  List<Offset> _cornerPoints = <Offset>[];
  List<Stroke> _strokes = <Stroke>[];
  List<List<Stroke>> _pages = <List<Stroke>>[<Stroke>[]];
  int _pageIndex = 0;
  List<Stroke> _redo = <Stroke>[];
  Stroke? _activeStroke;
  Offset? _laserPoint;
  double _fps = 0;
  double _processMs = 0;
  double _lastFrameAt = 0;
  int _revision = 0;
  double _confidence = 0;
  double _dwellProgress = 0;
  Offset? _dwellAnchor;
  DateTime _dwellSince = DateTime.now();
  DateTime _lastClick = DateTime.fromMillisecondsSinceEpoch(0);
  String _aiState = 'idle';
  bool _controlErrorShown = false;
  String _lastInteraction = 'none';
  bool _handLoading = false;
  String? _handError;
  bool _fingerDragging = false;
  bool _fingerWasRightPinch = false;
  double? _fingerPinchStarted;
  double _fingerLastClick = 0;
  double _fingerLastRight = 0;
  double _fingerLastScroll = 0;
  double _fingerLastPointerSent = 0;
  bool _fingerTouchWasDown = false;
  Offset? _fingerScrollAnchor;
  double _fingerLastScrollAt = 0;
  double _lastClearGesture = 0;
  Uint8List? _lastRgba;
  int _lastFrameWidth = 0;
  int _lastFrameHeight = 0;
  String? _updateMessage;
  UpdateResult? _pendingUpdate;
  bool _restartingUpdate = false;
  final TouchDetector _touchDetector = TouchDetector();
  TouchState _touchState = TouchState.lost;
  TouchEstimate? _touchEstimate;
  double _touchConfidence = 0;
  HandIntent _handIntent = HandIntent.neutral;
  HandPose? _handPose;
  HandDetection? _lastHand;
  final HandPoseSmoother _poseSmoother = HandPoseSmoother();
  final HandIntentFilter _intentFilter = HandIntentFilter();

  Color _inkColor = const Color(0xFFE11D48);
  double _inkWidth = 4;

  static const List<String> _modes = <String>['Track', 'Draw', 'Erase', 'Click', 'Scroll'];
  static const List<String> _tools = <String>['pen', 'highlighter', 'line', 'rect', 'ellipse', 'arrow', 'laser'];
  static const List<Color> _colors = <Color>[
    Color(0xFFE11D48),
    Color(0xFFF97316),
    Color(0xFFFACC15),
    Color(0xFF16A34A),
    Color(0xFF2457D6),
    Color(0xFF111827),
    Color(0xFFFFFFFF),
  ];

  @override
  void initState() {
    super.initState();
    _windowChannel.setMethodCallHandler(_handleWindowCall);
    _bootstrap();
    unawaited(_checkForUpdates());
  }

  Future<dynamic> _handleWindowCall(MethodCall call) async {
    if (call.method == 'toolbarReady') {
      await _pushToolbarState();
      return null;
    }
    if (call.method != 'command') return null;
    final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : <String, dynamic>{};
    final action = args['action']?.toString() ?? '';
    switch (action) {
      case 'setMode':
        final mode = args['mode']?.toString() ?? '';
        if (_modes.contains(mode)) _setMode(mode);
        break;
      case 'undo':
        _undo();
        break;
      case 'redo':
        _redoStroke();
        break;
      case 'clear':
        _clearStrokes();
        break;
      case 'save':
        await _exportBoard();
        break;
      case 'prevPage':
        _switchPage(-1);
        break;
      case 'nextPage':
        _switchPage(1);
        break;
      case 'newPage':
        _newPage();
        break;
      case 'togglePause':
        _togglePause();
        break;
      case 'settings':
        await _windowAction('restore');
        await _openSettings();
        break;
    }
    await _pushToolbarState();
    return null;
  }

  Future<void> _pushToolbarState() async {
    if (!mounted) return;
    try {
      await _windowChannel.invokeMethod<void>('toolbarState', <String, dynamic>{
        'mode': _settings.mode,
        'paused': _settings.paused,
        'page': _pageIndex + 1,
        'pages': _pages.length,
        'canUndo': _strokes.isNotEmpty,
        'canRedo': _redo.isNotEmpty,
      });
    } catch (_) {}
  }

  void _notifyToolbar() => unawaited(_pushToolbarState());

  Future<void> _bootstrap() async {
    try {
      await _renderer.initialize();
    } catch (_) {}
    await _loadState();
    if (!mounted) return;
    if (_settings.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startCamera();
      });
    }
  }

  Future<void> _loadState() async {
    final settings = await AppSettings.load();
    final prefs = await SharedPreferences.getInstance();
    final strokesRaw = prefs.getString('camboard.ink.v2');
    final pagesRaw = prefs.getString('camboard.pages.v1');
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _inkColor = Color(settings.inkColor);
      _inkWidth = settings.inkWidth;
      _cornerPoints = List<Offset>.from(settings.calibration);
      _applyHomography();
      _applyRuntimeSettings();
      try {
        if (pagesRaw != null) {
          _pages = (jsonDecode(pagesRaw) as List<dynamic>).map((page) => (page as List<dynamic>).map((s) => Stroke.fromJson(s as Map<String, dynamic>)).toList()).toList();
        } else if (strokesRaw != null) {
          _pages = <List<Stroke>>[(jsonDecode(strokesRaw) as List<dynamic>).map((s) => Stroke.fromJson(s as Map<String, dynamic>)).toList()];
        }
      } catch (_) {
        _pages = <List<Stroke>>[<Stroke>[]];
      }
      if (_pages.isEmpty) _pages = <List<Stroke>>[<Stroke>[]];
      _pageIndex = _pageIndex.clamp(0, _pages.length - 1);
      _strokes = _pages[_pageIndex];
      _revision++;
    });
    _notifyToolbar();
  }

  bool get _useFinger => _settings.target.name == 'finger';

  void _applyRuntimeSettings() {
    _tracker.target = _settings.target;
    _tracker.minBlob = _settings.minBlob.clamp(1, 500).toInt();
    final smoothing = _settings.smoothing.clamp(0.02, 0.6).toDouble();
    _tracker.kalman.measurementNoise = smoothing;
    _tracker.kalman.processNoise = smoothing / 2;
    final cutoff = (2.2 - smoothing * 7).clamp(0.35, 2.2).toDouble();
    _tracker.filter.fx.minCutoff = cutoff;
    _tracker.filter.fy.minCutoff = cutoff;
    _ai.baseUrl = _settings.ollamaBase;
    _ai.model = _settings.ollamaModel;
    _touchDetector.config = _settings.touchConfig;
  }

  Future<void> _persist() async {
    _settings.calibration = _cornerPoints;
    _settings.calibrationProfiles = Map<String, CalibrationProfile>.from(_settings.calibrationProfiles);
    if (_cornerPoints.length == 4) {
      final existing = _settings.calibrationProfiles[_settings.surfaceMode];
      var cornersChanged = existing == null || existing.corners.length != 4;
      if (!cornersChanged) {
        for (var i = 0; i < 4; i++) {
          if ((existing.corners[i] - _cornerPoints[i]).distance > 1e-6) {
            cornersChanged = true;
            break;
          }
        }
      }
      if (cornersChanged) {
        _settings.calibrationProfiles[_settings.surfaceMode] = CalibrationProfile(
          mode: _settings.surfaceMode,
          corners: List<Offset>.from(_cornerPoints),
          quality: calibrationQuality(_cornerPoints),
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          version: 2,
          cameraWidth: _settings.cameraWidth,
          cameraHeight: _settings.cameraHeight,
          cameraId: _settings.cameraId,
          surfaceType: _settings.surfaceType,
        );
      }
    }
    _settings.target = _tracker.target;
    _settings.inkColor = _inkColor.value;
    _settings.inkWidth = _inkWidth;
    await _settings.save();
    final prefs = await SharedPreferences.getInstance();
    _pages[_pageIndex] = _strokes;
    await prefs.setString('camboard.ink.v2', jsonEncode(_strokes.map((s) => s.toJson()).toList()));
    await prefs.setString('camboard.pages.v1', jsonEncode(_pages.map((page) => page.map((s) => s.toJson()).toList()).toList()));
  }

  Future<void> _commitSettings(AppSettings next) async {
    final previousMode = _settings.surfaceMode;
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    next.touchSensitivity = next.touchSensitivity.clamp(0.0, 1.0).toDouble();
    next.touchActivation = next.touchActivation.clamp(0.35, 0.95).toDouble();
    next.touchRelease = next.touchRelease.clamp(0.15, (next.touchActivation - 0.04).clamp(0.15, 0.95)).toDouble();
    next.touchActivationFrames = next.touchActivationFrames.clamp(1, 8).toInt();
    next.touchReleaseFrames = next.touchReleaseFrames.clamp(1, 6).toInt();
    _handFilterX.reset();
    _handFilterY.reset();
    _settings = next;
    _applyRuntimeSettings();
    _inkColor = Color(_settings.inkColor);
    _inkWidth = _settings.inkWidth;
    if (next.surfaceMode != previousMode) {
      _cornerPoints = List<Offset>.from(next.calibrationProfiles[next.surfaceMode]?.corners ?? const <Offset>[]);
      _settings.calibration = List<Offset>.from(_cornerPoints);
    } else {
      _cornerPoints = List<Offset>.from(_settings.calibration);
    }
    _applyHomography();
    if (mounted) setState(() => _revision++);
    await _persist();
    if (_stream != null) _startPipeline();
    if (_useFinger) unawaited(_warmHandTracker());
    if (_settings.autoDetect && _cornerPoints.length != 4 && _stream != null) {
      _detectBoard();
    }
    _notifyToolbar();
  }

  void _applyHomography() {
    _surfaceGeometry = _cornerPoints.length == 4
        ? SurfaceGeometry(
            corners: _cornerPoints,
            mode: surfaceModeFromName(_settings.surfaceMode),
            type: surfaceTypeFromName(_settings.surfaceType),
            cameraWidth: _settings.cameraWidth,
            cameraHeight: _settings.cameraHeight,
            cameraId: _settings.cameraId,
          )
        : null;
    _homography = _surfaceGeometry?.homography;
  }

  Future<void> _refreshDevices() async {
    try {
      final all = await navigator.mediaDevices.enumerateDevices();
      final cameras = all.where((device) => device.kind == 'videoinput').toList();
      if (mounted) setState(() => _devices = cameras);
    } catch (_) {}
  }

  Future<MediaStream> _openMedia(Map<String, dynamic> video) => navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': false,
        'video': video,
      });

  Future<void> _startCamera({bool facingUser = false}) async {
    try {
      await _stopCamera();
      _cameraRetry?.cancel();
      final session = ++_cameraSession;
      if (mounted) setState(() => _status = 'Starting camera');
      final baseVideo = <String, dynamic>{
        'width': <String, dynamic>{'ideal': _settings.cameraWidth.clamp(320, 3840)},
        'height': <String, dynamic>{'ideal': _settings.cameraHeight.clamp(240, 2160)},
        'frameRate': <String, dynamic>{'ideal': _settings.fps.clamp(10, 60)},
      };
      final preferred = Map<String, dynamic>.from(baseVideo);
      if (_settings.cameraId.isNotEmpty) {
        preferred['deviceId'] = <String, dynamic>{'exact': _settings.cameraId};
      } else {
        preferred['facingMode'] = facingUser ? 'user' : 'environment';
      }
      MediaStream media;
      try {
        media = await _openMedia(preferred);
      } catch (_) {
        final fallback = Map<String, dynamic>.from(baseVideo);
        _settings.cameraId = '';
        media = await _openMedia(fallback);
      }
      _stream = media;
      for (final track in media.getTracks()) {
        track.onEnded = () {
          if (!mounted || _stream != media || session != _cameraSession) return;
          setState(() => _status = 'Camera disconnected; retrying…');
          _cameraRetry?.cancel();
          _cameraRetry = Timer(const Duration(seconds: 2), () {
            if (mounted && _stream == media) unawaited(_startCamera(facingUser: facingUser));
          });
        };
      }
      _renderer.srcObject = media;
      if (!mounted) return;
      setState(() => _status = 'Camera connected');
      _startPipeline();
      if (_useFinger) unawaited(_warmHandTracker());
      _refreshDevices();
      if (_settings.autoDetect && _cornerPoints.length != 4) {
        Future<void>.delayed(const Duration(milliseconds: 900), () {
          if (mounted) _detectBoard();
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Camera error: $error');
    }
  }

  void _startPipeline() {
    _pipeline?.cancel();
    final ms = (1000 / _settings.fps.clamp(10, 60)).round().clamp(16, 200);
    _pipeline = Timer.periodic(Duration(milliseconds: ms), (_) => _processFrame());
  }

  Future<void> _stopCamera() async {
    _cameraSession++;
    _cameraRetry?.cancel();
    _cameraRetry = null;
    _pipeline?.cancel();
    _pipeline = null;
    _stream?.getTracks().forEach((track) => track.stop());
    await _stream?.dispose();
    _stream = null;
    _renderer.srcObject = null;
    _lastRgba = null;
    _busy = false;
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    _handFilterX.reset();
    _handFilterY.reset();
    if (mounted) {
      setState(() {
        _status = 'Camera idle';
        _markerRaw = null;
        _markerMapped = null;
        _confidence = 0;
        _dwellProgress = 0;
      });
    }
  }

  Future<void> _selectCamera(String id) async {
    if (id == _settings.cameraId) return;
    _settings.cameraId = id;
    if (mounted) setState(() {});
    await _persist();
    if (_stream != null) await _startCamera();
  }

  Future<void> _switchCamera() async {
    if (_devices.length < 2) await _refreshDevices();
    if (_devices.length < 2) {
      _snack('No other camera found');
      return;
    }
    final current = _devices.indexWhere((device) => device.deviceId == _settings.cameraId);
    final next = _devices[(current + 1) % _devices.length];
    await _selectCamera(next.deviceId);
  }

  Future<ui.Image?> _captureImage({double scale = 0.7}) async {
    final context = _previewKey.currentContext;
    if (context == null) return null;
    final boundary = context.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    return boundary.toImage(pixelRatio: scale);
  }

  Future<void> _warmHandTracker() async {
    if (_handTracker.ready || _handLoading) return;
    if (!mounted) return;
    setState(() {
      _handLoading = true;
      _handError = null;
    });
    final ok = await _handTracker.ensure();
    if (!mounted) return;
    setState(() {
      _handLoading = false;
      _handError = ok ? null : (_handTracker.error ?? 'Hand model failed to load');
    });
  }

  void _resetFingerGestures({bool release = false}) {
    if (release && _fingerDragging) {
      _fingerDragging = false;
      unawaited(_setFingerButton(false));
    }
    _fingerDragging = false;
    _fingerPinchStarted = null;
    _fingerWasRightPinch = false;
  }

  void _resetTouchTracking({bool clearStroke = true}) {
    _touchDetector.reset();
    _touchState = TouchState.lost;
    _touchEstimate = null;
    _touchConfidence = 0;
    _handIntent = HandIntent.neutral;
    _lastInteraction = 'none';
    _fingerTouchWasDown = false;
    _fingerScrollAnchor = null;
    _fingerLastScrollAt = 0;
    _handPose = null;
    _lastHand = null;
    _poseSmoother.reset();
    _intentFilter.reset();
    if (clearStroke) _activeStroke = null;
  }

  Future<void> _setFingerButton(bool down) async {
    try {
      await _control.invoke(down ? 'pointer.down' : 'pointer.up', <String, dynamic>{'button': 'left'});
      _controlErrorShown = false;
    } catch (error) {
      _handleControlError(error);
    }
  }

  Future<void> _fingerClick(String button) async {
    try {
      await _control.invoke('pointer.click', <String, dynamic>{'button': button});
      _controlErrorShown = false;
      if (button == 'left' && _settings.clickSound) SystemSound.play(SystemSoundType.click);
    } catch (error) {
      _handleControlError(error);
    }
  }

  Future<void> _moveFingerPointer(Offset point) async {
    try {
      await _control.invoke('pointer.move', <String, dynamic>{'x': point.dx.clamp(0.0, 1.0), 'y': point.dy.clamp(0.0, 1.0)});
      _controlErrorShown = false;
    } catch (error) {
      _handleControlError(error);
    }
  }

  void _handleFingerGestures(HandDetection? hand, Offset? point, double now, bool insideBoard) {
    final active = hand != null && _settings.livePointer && _settings.mode == 'Track' && !_calibrating && insideBoard && point != null && _handIntent == HandIntent.interact;
    if (!active) {
      _resetFingerGestures(release: true);
      return;
    }
    final gesture = detectHandGesture(hand);
    if (gesture.leftPinch) {
      if (_fingerPinchStarted == null) {
        _fingerPinchStarted = now;
      } else if (!_fingerDragging && now - _fingerPinchStarted! >= 0.6) {
        _fingerDragging = true;
        unawaited(_setFingerButton(true));
      }
    } else if (_fingerPinchStarted != null) {
      if (_fingerDragging) {
        _fingerDragging = false;
        unawaited(_setFingerButton(false));
      } else if (now - _fingerLastClick >= 0.3) {
        _fingerLastClick = now;
        unawaited(_fingerClick('left'));
      }
      _fingerPinchStarted = null;
    } else {
      _fingerPinchStarted = null;
    }
    if (gesture.rightPinch && !_fingerWasRightPinch && now - _fingerLastRight >= 0.3) {
      _fingerLastRight = now;
      unawaited(_fingerClick('right'));
    }
    _fingerWasRightPinch = gesture.rightPinch;
    if (gesture.closedFist && now - _fingerLastScroll >= 0.3) {
      _fingerLastScroll = now;
      unawaited(_performScroll(-100));
    }
  }

  Future<void> _processFrame() async {
    if (_busy || _settings.paused || _stream == null) return;
    _busy = true;
    final stopwatch = Stopwatch()..start();
    try {
      final image = await _captureImage();
      if (image == null) return;
      _frameWidth = image.width;
      _frameHeight = image.height;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (bytes == null) return;
      final rgba = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      _lastRgba = rgba;
      _lastFrameWidth = _frameWidth;
      _lastFrameHeight = _frameHeight;
      final now = DateTime.now().millisecondsSinceEpoch / 1000;
      Offset? mapped;
      double confidence = 0;
      HandDetection? hand;
      if (_useFinger) {
        if (_handTracker.ready) {
          hand = await _handTracker.detect(rgba, _frameWidth, _frameHeight, now * 1000);
        } else if (_handError == null && !_handLoading) {
          unawaited(_warmHandTracker());
        }
        if (hand != null) {
          final tip = hand.tip;
          // Keep the pointer exactly on the observed fingertip. Do not add
          // latency prediction or smoothing offset for the finger target.
          mapped = Offset(tip.x.clamp(0.0, 1.0).toDouble(), tip.y.clamp(0.0, 1.0).toDouble());
          confidence = hand.confidence;
        }
      } else {
        final roi = _tracker.gate.lost ? null : _tracker.gate.roi();
        final result = _tracker.detect(rgba, _frameWidth, _frameHeight, roi: roi);
        if (result != null) {
          final point = result.smoothed;
          mapped = Offset(point.dx / _frameWidth, point.dy / _frameHeight);
          if (_settings.latencyMs > 0) {
            final velocity = Offset(result.velocity.dx / _frameWidth, result.velocity.dy / _frameHeight);
            mapped = predictPoint(mapped, velocity, _settings.latencyMs);
            mapped = Offset(mapped.dx.clamp(0.0, 1.0).toDouble(), mapped.dy.clamp(0.0, 1.0).toDouble());
          }
          confidence = result.confidence;
        }
      }
      final rawInside = mapped != null && mapped.dx >= 0 && mapped.dx <= 1 && mapped.dy >= 0 && mapped.dy <= 1;
      Offset? boardPoint;
      if (mapped != null) {
        boardPoint = _homography == null ? mapped : _homography!.apply(mapped);
        if (_settings.snap) boardPoint = snapPoint(boardPoint, _settings.gridSize);
        if (boardPoint.dx < 0 || boardPoint.dy < 0 || boardPoint.dx > 1 || boardPoint.dy > 1) {
          boardPoint = null;
        }
      }
      final insideBoard = rawInside && boardPoint != null;
      final previousIntent = _handIntent;
      HandIntent handIntent = HandIntent.neutral;
      if (_useFinger && hand != null) {
        final pose = _poseSmoother.update(detectHandGesture(hand));
        _handPose = pose;
        final rawIntent = handIntentForPose(pose, requireThumb: _settings.interactRequiresThumb);
        handIntent = _intentFilter.update(rawIntent);
        if ((_settings.mode == 'Draw' || _settings.mode == 'Erase') && pose.leftPinch && now - _lastClearGesture > 1.5) {
          _lastClearGesture = now;
          _clearStrokes();
        }
        if (previousIntent == HandIntent.interact && handIntent == HandIntent.track) {
          _resetFingerGestures(release: true);
          _activeStroke = null;
        }
      }
      if (_useFinger && hand == null) {
        _handPose = null;
        _poseSmoother.reset();
        _intentFilter.reset();
      }
      _lastHand = hand;
      final interactionAllowed = handIntent == HandIntent.interact;
      _handIntent = handIntent;
      TouchEstimate? touchEstimate;
      if (_useFinger) {
        touchEstimate = _touchDetector.update(
          hand: hand,
          mappedPoint: boardPoint,
          insideBoard: insideBoard,
          timestampSeconds: now,
          rgba: rgba,
          surface: _surfaceGeometry,
          interactionAllowed: interactionAllowed,
        );
      }
      final instFps = _lastFrameAt == 0 ? 0.0 : 1 / (now - _lastFrameAt).clamp(1e-3, 1.0);
      _lastFrameAt = now;
      _fps = _fps == 0 ? instFps : _fps * 0.9 + instFps * 0.1;
      if (_settings.tool != 'laser') _laserPoint = null;
      final handError = _handTracker.error;
      if (!mounted) return;
      setState(() {
        _markerRaw = mapped;
        _markerMapped = boardPoint;
        _confidence = confidence;
        if (touchEstimate != null) {
          _touchEstimate = touchEstimate;
          _touchState = touchEstimate.state;
          _touchConfidence = touchEstimate.confidence;
        } else {
          _touchEstimate = null;
          _touchState = TouchState.lost;
          _touchConfidence = 0;
        }
        if (_useFinger && _handError != handError) _handError = handError;
        if (_useFinger && _activeStroke != null && (hand == null || boardPoint == null || _handIntent != HandIntent.interact)) _activeStroke = null;
        if (_useFinger && _settings.mode == 'Draw' && _settings.tool == 'laser' && (hand == null || boardPoint == null || _handIntent != HandIntent.interact)) _laserPoint = null;
        _revision++;
      });
      final canMovePointer = _useFinger && _touchState != TouchState.lost;
      if (canMovePointer && hand != null && boardPoint != null && _settings.livePointer && !_calibrating) {
        if (now - _fingerLastPointerSent >= 0.016) {
          _fingerLastPointerSent = now;
          unawaited(_moveFingerPointer(boardPoint));
        }
      } else {
        _fingerLastPointerSent = 0;
      }
      _handleFingerGestures(hand, boardPoint, now, insideBoard);
      if (boardPoint != null) _handleMode(boardPoint);
      _updateDwell(boardPoint);
    } finally {
      stopwatch.stop();
      _processMs = stopwatch.elapsedMicroseconds / 1000;
      _busy = false;
    }
  }

  void _handleMode(Offset point) {
    if (_calibrating) return;
    final mode = _settings.mode;
    if (_useFinger && (mode == 'Draw' || mode == 'Erase') && _handIntent != HandIntent.interact) {
      if (_activeStroke != null || _laserPoint != null) {
        setState(() {
          _activeStroke = null;
          _laserPoint = null;
          _revision++;
        });
      }
      return;
    }
    if (mode == 'Draw') {
      final size = _boardSize();
      final scaled = Offset(point.dx * size.width, point.dy * size.height);
      final tool = _settings.tool;
      if (tool == 'laser') {
        setState(() {
          _laserPoint = scaled;
          _revision++;
        });
        return;
      }
      final shape = tool == 'line' || tool == 'rect' || tool == 'ellipse' || tool == 'arrow';
      final active = _activeStroke;
      if (active == null) {
        final stroke = Stroke(color: _inkColor, width: _inkWidth, points: <Offset>[scaled], tool: tool);
        _strokes.add(stroke);
        _activeStroke = stroke;
        _redo.clear();
      } else if (shape) {
        active.points.add(scaled);
        if (active.points.length > 2) active.points.removeAt(1);
      } else {
        if ((active.points.last - scaled).distance < 3) return;
        active.points.add(scaled);
      }
      setState(() => _revision++);
    } else if (mode == 'Erase') {
      final size = _boardSize();
      final scaled = Offset(point.dx * size.width, point.dy * size.height);
      final before = _strokes.length;
      _strokes = _strokes.where((stroke) => !stroke.points.any((p) => (p - scaled).distance < 24)).toList();
      if (_strokes.length != before) setState(() => _revision++);
    }
  }

  void _handleControlError(Object error) {
    if (_controlErrorShown || !mounted) return;
    _controlErrorShown = true;
    _snack('Device control failed: $error');
  }

  Future<void> _performScroll(int dy) async {
    try {
      await _control.invoke('pointer.scroll', <String, dynamic>{'dy': dy});
      _controlErrorShown = false;
      _lastInteraction = 'scroll ${dy > 0 ? '+' : ''}$dy';
    } catch (error) {
      _handleControlError(error);
    }
  }

  Future<void> _performClick(Offset point) async {
    try {
      await _control.invoke('pointer.move', <String, dynamic>{'x': point.dx, 'y': point.dy});
      await _control.invoke('pointer.click', <String, dynamic>{'button': 'left'});
      _controlErrorShown = false;
      _lastInteraction = 'click';
      if (_settings.clickSound) SystemSound.play(SystemSoundType.click);
    } catch (error) {
      _handleControlError(error);
    }
  }

  void _updateDwell(Offset? point) {
    if (_calibrating || point == null || (_settings.mode != 'Click' && _settings.mode != 'Scroll')) {
      _fingerTouchWasDown = false;
      _fingerScrollAnchor = null;
      _dwellAnchor = null;
      if (_dwellProgress != 0 && mounted) setState(() => _dwellProgress = 0);
      return;
    }
    final now = DateTime.now();
    if (_useFinger) {
      // Finger interaction uses index-only intent and motion, not dwell timers.
      // Click fires on the intent's rising edge; Scroll uses vertical movement.
      _dwellAnchor = null;
      if (_dwellProgress != 0 && mounted) setState(() => _dwellProgress = 0);
      if (_settings.mode == 'Click') {
        if (_handIntent == HandIntent.interact && !_fingerTouchWasDown) {
          _fingerTouchWasDown = true;
          unawaited(_performClick(point));
        } else if (_handIntent != HandIntent.interact) {
          _fingerTouchWasDown = false;
        }
        return;
      }
      if (_handIntent != HandIntent.interact) {
        _fingerScrollAnchor = null;
        return;
      }
      final anchor = _fingerScrollAnchor;
      if (anchor == null) {
        _fingerScrollAnchor = point;
        return;
      }
      final delta = point - anchor;
      if (delta.dy.abs() < 0.018 || now.millisecondsSinceEpoch / 1000 - _fingerLastScrollAt < 0.04) return;
      _fingerLastScrollAt = now.millisecondsSinceEpoch / 1000;
      _fingerScrollAnchor = point;
      unawaited(_performScroll(delta.dy < 0 ? _settings.scrollSpeed : -_settings.scrollSpeed));
      return;
    }
    if (_dwellAnchor == null || (_dwellAnchor! - point).distance > 0.02) {
      _dwellAnchor = point;
      _dwellSince = now;
    }
    if (_settings.mode == 'Scroll') {
      if (now.difference(_lastClick).inMilliseconds > 140) {
        _lastClick = now;
        final zone = _settings.scrollZone.clamp(0.05, 0.45).toDouble();
        final speed = _settings.scrollSpeed;
        if (point.dy < zone) {
          unawaited(_performScroll(speed));
        } else if (point.dy > 1 - zone) {
          unawaited(_performScroll(-speed));
        }
      }
      return;
    }
    final dwellMs = _settings.dwellMs.clamp(150, 4000).toInt();
    final elapsed = now.difference(_dwellSince).inMilliseconds;
    if (elapsed >= dwellMs && now.difference(_lastClick).inMilliseconds > 650) {
      _lastClick = now;
      _dwellSince = now;
      unawaited(_performClick(point));
    }
    final progress = (elapsed / dwellMs).clamp(0.0, 1.0).toDouble();
    if ((progress - _dwellProgress).abs() > 0.05 && mounted) {
      setState(() => _dwellProgress = progress);
    }
  }

  Size _boardSize() {
    final context = _boardKey.currentContext;
    if (context == null) return const Size(640, 480);
    final box = context.findRenderObject();
    if (box is RenderBox) return box.size;
    return const Size(640, 480);
  }

  Future<void> _detectBoard() async {
    if (_stream == null) {
      _snack('Start the camera first');
      return;
    }
    if (mounted) setState(() => _aiState = 'detecting…');
    try {
      final image = await _captureImage(scale: 1);
      if (image == null) return;
      _frameWidth = image.width;
      _frameHeight = image.height;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (png == null || rgba == null) return;
      List<Offset>? quad;
      var provider = 'builtin';
      if (_settings.nvidiaEnabled) {
        final nvidia = NvidiaAssistant(endpoint: _settings.nvidiaEndpoint, model: _settings.nvidiaModel);
        if (nvidia.configured) {
          final reply = await nvidia.diagnose(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes), prompt: BoardAiProvider.prompt(_frameWidth, _frameHeight));
          final nvidiaQuad = reply == null ? null : BoardAiProvider.parseQuad(reply, _frameWidth, _frameHeight);
          if (nvidiaQuad != null) {
            quad = nvidiaQuad;
            provider = 'nvidia';
          }
        }
      }
      if (quad == null && _settings.aiEnabled && await _ai.available()) {
        quad = await _ai.detectBoard(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes), _frameWidth, _frameHeight);
        if (quad != null) provider = 'ollama';
      }
      quad ??= _localDetector.detect(rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes), _frameWidth, _frameHeight);
      if (quad == null || quad.length != 4) {
        if (mounted) setState(() => _aiState = 'not found');
        _snack('Board not found — tap Calibrate to set corners');
        return;
      }
      if (!mounted) return;
      setState(() {
        _cornerPoints = quad!;
        _applyHomography();
        _aiState = '$provider ${(quadScore(quad) * 100).round()}%';
      });
      await _persist();
      _snack('Board detected ($provider)');
    } finally {
      if (mounted && _aiState == 'detecting…') setState(() => _aiState = 'idle');
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 2)));
  }

  void _setMode(String mode) {
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    _handFilterX.reset();
    _handFilterY.reset();
    setState(() {
      _settings.mode = mode;
      _activeStroke = null;
      if (mode != 'Draw') _laserPoint = null;
      _dwellProgress = 0;
      _dwellAnchor = null;
    });
    _persist();
    _notifyToolbar();
  }

  void _togglePause() {
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    _handFilterX.reset();
    _handFilterY.reset();
    setState(() {
      _settings.paused = !_settings.paused;
      _dwellProgress = 0;
      _dwellAnchor = null;
    });
    _persist();
    _notifyToolbar();
  }

  void _switchPage(int delta) {
    if (_pages.isEmpty) return;
    setState(() {
      _pages[_pageIndex] = _strokes;
      final next = (_pageIndex + delta) % _pages.length;
      _pageIndex = next < 0 ? _pages.length - 1 : next;
      _strokes = _pages[_pageIndex];
      _activeStroke = null;
      _revision++;
    });
    _persist();
    _notifyToolbar();
  }

  void _newPage() {
    setState(() {
      _pages[_pageIndex] = _strokes;
      _pages.add(<Stroke>[]);
      _pageIndex = _pages.length - 1;
      _strokes = _pages[_pageIndex];
      _activeStroke = null;
      _revision++;
    });
    _persist();
    _notifyToolbar();
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() {
      _redo.add(_strokes.removeLast());
      _activeStroke = null;
      _revision++;
    });
    _persist();
    _notifyToolbar();
  }

  void _redoStroke() {
    if (_redo.isEmpty) return;
    setState(() {
      _strokes.add(_redo.removeLast());
      _revision++;
    });
    _persist();
    _notifyToolbar();
  }

  void _clearStrokes() {
    if (_strokes.isEmpty) return;
    setState(() {
      _strokes = <Stroke>[];
      _redo = <Stroke>[];
      _activeStroke = null;
      _revision++;
    });
    _persist();
    _notifyToolbar();
  }

  Future<Directory> _downloadsDirectory() async {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.current.path;
    final directory = Directory('$home${Platform.pathSeparator}Downloads');
    try {
      if (!await directory.exists()) await directory.create(recursive: true);
      return directory;
    } catch (_) {
      return Directory.current;
    }
  }

  Future<void> _exportBoard() async {
    final context = _boardKey.currentContext;
    if (context == null) return;
    final boundary = context.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return;
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return;
    try {
      final directory = await _downloadsDirectory();
      final stamp = DateTime.now().toIso8601String().replaceAll(RegExp('[^0-9T]'), '').padRight(15, '0').substring(0, 15);
      final file = File('${directory.path}${Platform.pathSeparator}CamBoard-$stamp.png');
      await file.writeAsBytes(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), flush: true);
      _snack('Saved PNG: ${file.path}');
    } catch (error) {
      _snack('Save PNG failed: $error');
    }
  }

  Future<void> _learnColor() async {
    final rgba = _lastRgba;
    if (rgba == null || _lastFrameWidth == 0 || _lastFrameHeight == 0) {
      _snack('Start the camera and point it at the marker first');
      return;
    }
    final target = _markerRaw ?? const Offset(0.5, 0.5);
    final center = Offset(target.dx * _lastFrameWidth, target.dy * _lastFrameHeight);
    final radius = (_lastFrameWidth * 0.025).round().clamp(6, 48);
    final learned = _tracker.learnFrom(rgba, _lastFrameWidth, _lastFrameHeight, center, radius);
    setState(() => _settings.target = learned);
    _applyRuntimeSettings();
    await _persist();
    _snack('Target color learned: hue ${learned.hue.round()}°');
  }

  void _applyTargetPreset(String name) {
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    _handFilterX.reset();
    _handFilterY.reset();
    final target = name == 'custom'
        ? _settings.target
        : name == 'finger'
            ? MarkerTarget.finger
            : MarkerTarget.preset(name);
    setState(() {
      _settings.target = target;
      _tracker.target = target;
      _activeStroke = null;
    });
    _persist();
    if (name == 'finger') unawaited(_warmHandTracker());
  }

  String get _selectedTargetName {
    if (_settings.target.name == 'finger') return 'finger';
    return MarkerTarget.presets.any((target) => target.name == _settings.target.name) ? _settings.target.name : 'custom';
  }

  Future<void> _runControl(String action, [Map<String, dynamic>? args]) async {
    try {
      final result = await _control.invoke(action, args ?? <String, dynamic>{});
      _controlErrorShown = false;
      if (mounted && result is String && result.isNotEmpty) _snack(result);
    } catch (error) {
      _snack('Control: $error');
    }
  }

  Future<void> _windowAction(String method) async {
    try {
      await _windowChannel.invokeMethod<void>(method);
    } catch (_) {}
  }

  Future<void> _onBoardTap(TapDownDetails details, Size size) async {
    if (!_calibrating) return;
    final point = Offset(
      (details.localPosition.dx / size.width).clamp(0.0, 1.0).toDouble(),
      (details.localPosition.dy / size.height).clamp(0.0, 1.0).toDouble(),
    );
    var completed = false;
    setState(() {
      _cornerPoints.add(point);
      if (_cornerPoints.length == 4) {
        _applyHomography();
        _calibrating = false;
        completed = true;
      }
    });
    if (completed) {
      await _persist();
      _snack('Calibration saved');
    }
  }

  void _toggleCalibration() {
    _resetFingerGestures(release: true);
    _resetTouchTracking();
    if (_calibrating) {
      setState(() {
        _calibrating = false;
        _cornerPoints = List<Offset>.from(_settings.calibration);
        _applyHomography();
      });
      return;
    }
    setState(() {
      _calibrating = true;
      _cornerPoints = <Offset>[];
      _homography = null;
    });
    _snack('Tap the four corners: top-left, top-right, bottom-right, bottom-left');
  }

  void _clearCalibration() {
    _resetTouchTracking();
    _settings.calibrationProfiles = Map<String, CalibrationProfile>.from(_settings.calibrationProfiles)..remove(_settings.surfaceMode);
    setState(() {
      _cornerPoints = <Offset>[];
      _homography = null;
      _calibrating = false;
    });
    _persist();
  }

  Widget _trackingPreview() => RepaintBoundary(
        key: _previewKey,
        child: Container(
          color: const Color(0xFF101828),
          child: _stream != null
              ? RTCVideoView(
                  _renderer,
                  mirror: _settings.mirror,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                )
              : const SizedBox.expand(),
        ),
      );

  Widget _previewThumb() => AspectRatio(
        aspectRatio: 16 / 9,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            color: const Color(0xFF101828),
            child: _stream != null
                ? RTCVideoView(
                    _renderer,
                    mirror: _settings.mirror,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                : const Center(child: Icon(Icons.videocam_off_outlined, size: 42, color: Colors.white54)),
          ),
        ),
      );

  Widget _shortcuts(Widget child) => CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoStroke,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _exportBoard,
          const SingleActivator(LogicalKeyboardKey.digit1): () => _setMode('Track'),
          const SingleActivator(LogicalKeyboardKey.digit2): () => _setMode('Draw'),
          const SingleActivator(LogicalKeyboardKey.digit3): () => _setMode('Erase'),
          const SingleActivator(LogicalKeyboardKey.digit4): () => _setMode('Click'),
          const SingleActivator(LogicalKeyboardKey.digit5): () => _setMode('Scroll'),
          const SingleActivator(LogicalKeyboardKey.keyP): _togglePause,
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_fullscreen) setState(() => _fullscreen = false);
            if (_calibrating) _toggleCalibration();
          },
        },
        child: Focus(autofocus: true, child: child),
      );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1040;
        return _shortcuts(
          Scaffold(
            appBar: _appBar(context),
            body: Column(
              children: <Widget>[
                if (!_fullscreen && _updateMessage != null) _updateBanner(),
                Expanded(child: _desktopBody(context, wide)),
              ],
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar(BuildContext context) => AppBar(
        titleSpacing: 14,
        title: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: const Color(0xFF2457D6), borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.videocam_outlined, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Text('CamBoard', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
                Text('Native interactive projector', style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
              ],
            ),
          ],
        ),
        actions: <Widget>[
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: const Color(0xFFEAF0FF), borderRadius: BorderRadius.circular(20)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(_stream == null ? Icons.videocam_off_outlined : Icons.circle, size: 11, color: _stream == null ? Colors.grey : const Color(0xFF16A34A)),
                  const SizedBox(width: 6),
                  Text(_status, style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
          IconButton(tooltip: 'Help', icon: const Icon(Icons.help_outline), onPressed: _openHelp),
          IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: _openSettings),
          IconButton(
            tooltip: 'Minimize to floating toolbar',
            icon: const Icon(Icons.minimize),
            onPressed: () => _windowAction('minimize'),
          ),
          const SizedBox(width: 6),
        ],
      );

  Widget _desktopBody(BuildContext context, bool wide) {
    if (_fullscreen) {
      return Stack(
        children: <Widget>[
          Positioned.fill(child: _boardArea(context, fullscreen: true)),
          Positioned(
            top: 12,
            right: 12,
            child: FloatingActionButton.small(
              tooltip: 'Exit fullscreen',
              onPressed: () => setState(() => _fullscreen = false),
              child: const Icon(Icons.fullscreen_exit),
            ),
          ),
        ],
      );
    }
    return Row(
      children: <Widget>[
        _modeRail(context),
        Expanded(child: _boardArea(context, fullscreen: false)),
        if (wide) SizedBox(width: 330, child: _sidebar(context)),
      ],
    );
  }

  Widget _modeRail(BuildContext context) {
    return Container(
      width: 76,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: Color(0xFFDDE5F0))),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          children: <Widget>[
            for (final mode in _modes) _railButton(mode),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Divider(height: 1),
            ),
            _railAction(Icons.undo, 'Undo', _undo),
            _railAction(Icons.redo, 'Redo', _redoStroke),
            _railAction(Icons.auto_fix_normal, 'Clear page', _clearStrokes),
            _railAction(Icons.image_outlined, 'Save PNG', _exportBoard),
            _railAction(Icons.pause, 'Pause tracking', _togglePause),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Divider(height: 1),
            ),
            _railAction(Icons.chevron_left, 'Previous page', () => _switchPage(-1)),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('${_pageIndex + 1}/${_pages.length}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            ),
            _railAction(Icons.chevron_right, 'Next page', () => _switchPage(1)),
            _railAction(Icons.add_box_outlined, 'New page', _newPage),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Divider(height: 1),
            ),
            _railAction(
              _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
              _fullscreen ? 'Exit fullscreen' : 'Fullscreen board',
              () => setState(() => _fullscreen = !_fullscreen),
            ),
          ],
        ),
      ),
    );
  }

  Widget _railButton(String mode) {
    final selected = _settings.mode == mode;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Tooltip(
        message: '$mode mode',
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _setMode(mode),
          child: Container(
            width: 60,
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFF2457D6) : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: <Widget>[
                Icon(_modeIcon(mode), size: 20, color: selected ? Colors.white : const Color(0xFF475467)),
                const SizedBox(height: 4),
                Text(mode, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: selected ? Colors.white : const Color(0xFF475467))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  IconData _modeIcon(String mode) {
    switch (mode) {
      case 'Draw':
        return Icons.brush_outlined;
      case 'Erase':
        return Icons.auto_fix_normal;
      case 'Click':
        return Icons.touch_app_outlined;
      case 'Scroll':
        return Icons.swap_vert;
      default:
        return Icons.track_changes;
    }
  }

  Widget _railAction(IconData icon, String tooltip, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: IconButton(tooltip: tooltip, icon: Icon(icon, size: 20), onPressed: onTap),
      );

  Widget _boardArea(BuildContext context, {required bool fullscreen}) {
    return Padding(
      padding: EdgeInsets.all(fullscreen ? 10 : 16),
      child: Column(
        children: <Widget>[
          if (!fullscreen) _boardHeader(context),
          if (!fullscreen) const SizedBox(height: 10),
          Expanded(child: _boardSurface(context)),
          if (_settings.showHud) _hud(),
        ],
      ),
    );
  }

  Widget _boardHeader(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text('${_settings.mode} mode', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            if (_settings.paused) const Chip(avatar: Icon(Icons.pause, size: 16), label: Text('Paused')),
            if (_useFinger) _touchBadge(compact: true),
            FilledButton.icon(
              onPressed: _detectBoard,
              icon: const Icon(Icons.auto_awesome, size: 18),
              label: const Text('Detect board'),
            ),
            OutlinedButton.icon(
              onPressed: _toggleCalibration,
              icon: const Icon(Icons.center_focus_strong, size: 18),
              label: Text(_calibrating ? 'Cancel' : 'Calibrate'),
            ),
            if (_cornerPoints.isNotEmpty)
              TextButton.icon(
                onPressed: _clearCalibration,
                icon: const Icon(Icons.layers_clear_outlined, size: 18),
                label: const Text('Clear corners'),
              ),
            IconButton(
              tooltip: 'Fullscreen board',
              icon: const Icon(Icons.fullscreen),
              onPressed: () => setState(() => _fullscreen = true),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final tool in _tools)
              ChoiceChip(
                label: Text(_toolLabel(tool)),
                selected: _settings.tool == tool,
                onSelected: (_) {
                  setState(() {
                    _settings.tool = tool;
                    _activeStroke = null;
                    if (tool != 'laser') _laserPoint = null;
                  });
                  _persist();
                },
              ),
            PopupMenuButton<Color>(
              tooltip: 'Ink colour',
              onSelected: (color) {
                setState(() => _inkColor = color);
                _persist();
              },
              itemBuilder: (context) => <PopupMenuEntry<Color>>[
                for (final color in _colors)
                  PopupMenuItem<Color>(
                    value: color,
                    child: Row(
                      children: <Widget>[
                        Container(width: 18, height: 18, decoration: BoxDecoration(color: color, shape: BoxShape.circle, border: Border.all(color: const Color(0xFFD0D5DD)))),
                        const SizedBox(width: 10),
                        const Text('Ink colour'),
                      ],
                    ),
                  ),
              ],
              child: Container(
                width: 38,
                height: 30,
                decoration: BoxDecoration(color: _inkColor, borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFD0D5DD))),
              ),
            ),
            SizedBox(
              width: 150,
              child: Slider(
                value: _inkWidth.clamp(1, 24).toDouble(),
                min: 1,
                max: 24,
                divisions: 23,
                label: _inkWidth.round().toString(),
                onChanged: (value) {
                  setState(() => _inkWidth = value);
                },
                onChangeEnd: (_) => _persist(),
              ),
            ),
            FilterChip(
              label: const Text('Grid'),
              selected: _settings.grid,
              onSelected: (value) {
                setState(() => _settings.grid = value);
                _persist();
              },
            ),
            FilterChip(
              label: const Text('Snap'),
              selected: _settings.snap,
              onSelected: (value) {
                setState(() => _settings.snap = value);
                _persist();
              },
            ),
          ],
        ),
      ],
    );
  }

  String _toolLabel(String tool) {
    switch (tool) {
      case 'highlighter':
        return 'Marker';
      case 'line':
        return 'Line';
      case 'rect':
        return 'Rect';
      case 'ellipse':
        return 'Ellipse';
      case 'arrow':
        return 'Arrow';
      case 'laser':
        return 'Laser';
      default:
        return 'Pen';
    }
  }

  Widget _boardSurface(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _calibrating ? (details) => _onBoardTap(details, size) : null,
          child: RepaintBoundary(
            key: _boardKey,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFFBFCFE),
                  border: Border.all(color: const Color(0xFFDDE5F0), width: 2),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Opacity(
                      opacity: _settings.underlay ? 0.42 : 0.01,
                      child: _trackingPreview(),
                    ),
                    Container(
                      color: _settings.underlay ? Colors.white.withValues(alpha: 0.58) : const Color(0xFFFBFCFE),
                    ),
                    CustomPaint(
                      painter: InkPainter(
                        strokes: _strokes,
                        active: _activeStroke,
                        revision: _revision,
                        laser: _laserPoint,
                      ),
                    ),
                    CustomPaint(
                      painter: BoardOverlayPainter(
                        quad: _cornerPoints.length == 4 ? _cornerPoints : null,
                        cornerPoints: _cornerPoints,
                        marker: _markerMapped,
                        mapped: _markerMapped,
                        calibrating: _calibrating,
                        dwellProgress: _dwellProgress,
                        showQuad: _settings.showQuad,
                        showGrid: _settings.grid,
                        gridSize: _settings.gridSize,
                        touchState: _useFinger ? _touchState : null,
                      ),
                    ),
                    if (_cornerPoints.isEmpty && !_calibrating)
                      Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.88), borderRadius: BorderRadius.circular(12)),
                          child: Text(
                            _stream == null ? 'Start the camera to detect the board' : 'Detect the board or calibrate four corners',
                            style: const TextStyle(color: Color(0xFF667085)),
                          ),
                        ),
                      ),
                    if (_calibrating)
                      Positioned(
                        top: 12,
                        left: 12,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(color: const Color(0xEE2457D6), borderRadius: BorderRadius.circular(10)),
                          child: Text(
                            'Calibration: tap corner ${_cornerPoints.length + 1} of 4',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    if (_settings.grid)
                      Positioned(
                        left: 12,
                        bottom: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.82), borderRadius: BorderRadius.circular(8)),
                          child: Text('Grid ${(_settings.gridSize * 100).round()}%', style: const TextStyle(fontSize: 11, color: Color(0xFF475467))),
                        ),
                      ),
                    if (_useFinger)
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: _touchBadge(),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Color _touchStateColor(TouchState state) {
    switch (state) {
      case TouchState.touch:
        return const Color(0xFF16A34A);
      case TouchState.hover:
        return const Color(0xFF2457D6);
      case TouchState.release:
        return const Color(0xFFF59E0B);
      case TouchState.lost:
        return const Color(0xFFB42318);
    }
  }

  IconData _touchStateIcon(TouchState state) {
    switch (state) {
      case TouchState.touch:
        return Icons.touch_app;
      case TouchState.hover:
        return Icons.pan_tool_alt_outlined;
      case TouchState.release:
        return Icons.arrow_circle_up_outlined;
      case TouchState.lost:
        return Icons.sensors_off_outlined;
    }
  }

  Widget _touchBadge({bool compact = false}) {
    final color = _touchStateColor(_touchState);
    final label = _touchState == TouchState.touch ? 'TOUCH' : (_touchState == TouchState.release ? 'RELEASE' : (_touchState == TouchState.hover ? 'HOVER' : 'LOST'));
    final confidence = _touchState == TouchState.lost ? '' : ' · ${(_touchConfidence * 100).round()}%';
    return Tooltip(
      message: 'Single-camera touch estimate. HOVER is preferred whenever confidence is insufficient.',
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: compact ? 4 : 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.55)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(_touchStateIcon(_touchState), size: compact ? 15 : 16, color: color),
            const SizedBox(width: 6),
            Text('$label$confidence', style: TextStyle(fontSize: compact ? 11 : 12, fontWeight: FontWeight.w700, color: color)),
          ],
        ),
      ),
    );
  }

  Widget _hud() => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFDDE5F0))),
        child: Text(
          'Page ${_pageIndex + 1}/${_pages.length} · ${_fps.toStringAsFixed(1)} fps · frame ${_processMs.toStringAsFixed(1)} ms · conf ${(_confidence * 100).round()}% · comp ${_settings.latencyMs.round()} ms · snap ${_settings.snap ? 'on' : 'off'}${_markerMapped == null ? '' : ' · point ${(_markerMapped!.dx * 100).toStringAsFixed(1)}%, ${(_markerMapped!.dy * 100).toStringAsFixed(1)}%'}${_useFinger ? ' · touch ${_touchState.name.toUpperCase()} ${(_touchConfidence * 100).round()}%' : ''}${_useFinger && _touchEstimate != null ? ' · bend ${_touchEstimate!.bendDegrees.round()}° · dir ${_touchEstimate!.orientationDegrees.round()}°' : ''}',
          style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: Color(0xFF475467)),
          overflow: TextOverflow.ellipsis,
        ),
      );

  Widget _sidebar(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFF7F9FC),
        border: Border(left: BorderSide(color: Color(0xFFDDE5F0))),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 20),
        children: <Widget>[
          _cameraCard(context),
          const SizedBox(height: 12),
          _detectCard(context),
          if (_settings.showDebug) ...<Widget>[
            const SizedBox(height: 12),
            _mciDebugCard(context),
          ],
          const SizedBox(height: 12),
          _controlCard(context),
        ],
      ),
    );
  }

  Widget _card({required String title, required IconData icon, required List<Widget> children}) => Card(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFDDE5F0))),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(icon, size: 18, color: const Color(0xFF2457D6)),
                  const SizedBox(width: 8),
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
      );

  Widget _mciDebugCard(BuildContext context) {
    final estimate = _touchEstimate;
    String pct(double value) => '${(value * 100).round()}%';
    return _card(
      title: 'MCI debug',
      icon: Icons.science_outlined,
      children: <Widget>[
        Text('State: ${_touchState.name.toUpperCase()} · confidence ${pct(_touchConfidence)} · frame ${_processMs.toStringAsFixed(1)} ms'),
        Text('Last interaction: $_lastInteraction'),
        Text(
            'Hand intent: ${_handIntent.name.toUpperCase()} (${_handIntent == HandIntent.track ? 'open hand = track only' : _handIntent == HandIntent.interact ? 'index-dominant = interact' : 'neutral'})'),
        if (_handPose != null)
          Text(
              'Fingers: ${_handPose!.valid ? 'thumb ${_handPose!.thumb ? 'up' : 'down'} ${(_handPose!.thumbExtension * 100).round()}% · index ${_handPose!.index ? 'up' : 'down'} ${(_handPose!.indexExtension * 100).round()}% · middle ${(_handPose!.middle ? 'up' : 'down')} ${(_handPose!.middleExtension * 100).round()}% · ring ${(_handPose!.ring ? 'up' : 'down')} ${(_handPose!.ringExtension * 100).round()}% · pinky ${(_handPose!.pinky ? 'up' : 'down')} ${(_handPose!.pinkyExtension * 100).round()}%' : 'invalid landmarks'}'),
        if (_lastHand != null) Text('Hand confidence ${(_lastHand!.confidence * 100).round()}% · ${_lastHand!.width}x${_lastHand!.height}'),
        Text('Surface: ${surfaceModeLabel(surfaceModeFromName(_settings.surfaceMode))} · ${surfaceTypeLabel(surfaceTypeFromName(_settings.surfaceType))}'),
        Text('Calibration: ${_cornerPoints.length == 4 ? pct(calibrationQuality(_cornerPoints)) : 'not calibrated'}'),
        if (estimate == null)
          const Text('No hand estimate yet.')
        else ...<Widget>[
          Text('Score ${pct(estimate.score)} · pose ${estimate.indexExtended ? 'extended' : 'bent'} ${estimate.bendDegrees.round()}°'),
          Text('Depth ${pct(estimate.depthCue)} · motion ${pct(estimate.motionCue)} · speed ${estimate.motionSpeed.toStringAsFixed(2)}'),
          Text('Visual ${pct(estimate.visualCue)} · silhouette ${pct(estimate.silhouetteCue)} · blanch ${pct(estimate.blanchCue)} · dir ${estimate.orientationDegrees.round()}°'),
          Text(
              'Tip ${estimate.tipPoint == null ? '—' : '${(estimate.tipPoint!.dx * 100).toStringAsFixed(1)}%, ${(estimate.tipPoint!.dy * 100).toStringAsFixed(1)}%'} · inside ${estimate.insideBoard}'),
          if (estimate.jump) const Text('Tracking jump rejected; touch held in HOVER.'),
        ],
        const SizedBox(height: 6),
        Text('Thresholds: act ${pct(_settings.touchConfig.effectiveActivateThreshold)} / rel ${pct(_settings.touchConfig.effectiveReleaseThreshold)}',
            style: const TextStyle(fontSize: 12, color: Color(0xFF667085))),
        const Text('Single-camera estimate; HOVER is preferred when evidence is weak.', style: TextStyle(fontSize: 11, color: Color(0xFF667085))),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: _exportBoard,
          icon: const Icon(Icons.image_outlined, size: 18),
          label: const Text('Save debug PNG'),
        ),
      ],
    );
  }

  Widget _cameraCard(BuildContext context) {
    final ids = <String>['', ..._devices.map((device) => device.deviceId)];
    final selected = ids.contains(_settings.cameraId) ? _settings.cameraId : '';
    final targetNames = <String>['finger', 'custom', ...MarkerTarget.presets.map((target) => target.name)];
    return _card(
      title: 'Camera',
      icon: Icons.videocam_outlined,
      children: <Widget>[
        _previewThumb(),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: FilledButton.icon(
                onPressed: _stream == null ? _startCamera : _stopCamera,
                icon: Icon(_stream == null ? Icons.play_arrow : Icons.stop, size: 18),
                label: Text(_stream == null ? 'Start camera' : 'Stop camera'),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(tooltip: 'Refresh cameras', icon: const Icon(Icons.refresh), onPressed: _refreshDevices),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                value: selected,
                underline: const SizedBox.shrink(),
                items: <DropdownMenuItem<String>>[
                  const DropdownMenuItem<String>(value: '', child: Text('Default camera', overflow: TextOverflow.ellipsis)),
                  for (final device in _devices)
                    DropdownMenuItem<String>(
                      value: device.deviceId,
                      child: Text(device.label.isEmpty ? device.deviceId : device.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (value) => _selectCamera(value ?? ''),
              ),
            ),
            IconButton(tooltip: 'Switch camera', icon: const Icon(Icons.cameraswitch_outlined), onPressed: _switchCamera),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 2,
          children: <Widget>[
            FilterChip(
              label: const Text('Mirror'),
              selected: _settings.mirror,
              onSelected: (value) {
                setState(() => _settings.mirror = value);
                _persist();
              },
            ),
            FilterChip(
              label: const Text('Underlay'),
              selected: _settings.underlay,
              onSelected: (value) {
                setState(() => _settings.underlay = value);
                _persist();
              },
            ),
            FilterChip(
              label: const Text('Click sound'),
              selected: _settings.clickSound,
              onSelected: (value) {
                setState(() => _settings.clickSound = value);
                _persist();
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text('Marker target', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475467))),
        Row(
          children: <Widget>[
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                value: _selectedTargetName,
                underline: const SizedBox.shrink(),
                items: <DropdownMenuItem<String>>[
                  for (final name in targetNames)
                    DropdownMenuItem<String>(
                      value: name,
                      child: Text(name == 'custom'
                          ? 'Custom (hue ${_settings.target.hue.round()}°)'
                          : name == 'finger'
                              ? 'Finger (AI hand)'
                              : name),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) _applyTargetPreset(value);
                },
              ),
            ),
            OutlinedButton(onPressed: _useFinger ? null : _learnColor, child: const Text('Learn color')),
          ],
        ),
        if (_useFinger)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _handError != null
                  ? 'Hand model error: $_handError'
                  : _handLoading
                      ? 'Loading hand model…'
                      : _handTracker.ready
                          ? (_touchState == TouchState.lost ? 'Hand model ready · show your hand' : 'Hand model ready · ${_touchState.name.toUpperCase()} ${(_touchConfidence * 100).round()}%')
                          : 'Hand model starts with the camera',
              style: TextStyle(fontSize: 11, color: _handError != null ? const Color(0xFFB42318) : const Color(0xFF475467)),
            ),
          ),
      ],
    );
  }

  Widget _detectCard(BuildContext context) => _card(
        title: 'Board',
        icon: Icons.crop_free,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  onPressed: _detectBoard,
                  icon: const Icon(Icons.auto_awesome, size: 18),
                  label: const Text('Detect'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _toggleCalibration,
                  icon: const Icon(Icons.center_focus_strong, size: 18),
                  label: Text(_calibrating ? 'Cancel' : 'Calibrate'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Detection: $_aiState', style: const TextStyle(fontSize: 12, color: Color(0xFF475467))),
          if (_cornerPoints.length == 4) ...<Widget>[
            const SizedBox(height: 4),
            Text(
                'Calibration: ${(calibrationQuality(_cornerPoints) * 100).round()}% · ${surfaceModeLabel(surfaceModeFromName(_settings.surfaceMode))} · ${surfaceTypeLabel(surfaceTypeFromName(_settings.surfaceType))}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF475467))),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(calibrationGuidance(surfaceModeFromName(_settings.surfaceMode), _cornerPoints), style: const TextStyle(fontSize: 11, color: Color(0xFF667085))),
            ),
          ],
          if (_settings.nvidiaEnabled) ...<Widget>[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _runNvidiaDiagnosis,
              icon: const Icon(Icons.auto_awesome, size: 18),
              label: const Text('NVIDIA diagnose'),
            ),
            Text(NvidiaAssistant(endpoint: _settings.nvidiaEndpoint, model: _settings.nvidiaModel).status, style: const TextStyle(fontSize: 11, color: Color(0xFF667085))),
          ],
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto-detect on start'),
            value: _settings.autoDetect,
            onChanged: (value) {
              setState(() => _settings.autoDetect = value);
              _persist();
            },
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Use local Ollama AI'),
            subtitle: const Text('Optional, keyless localhost only'),
            value: _settings.aiEnabled,
            onChanged: (value) {
              setState(() => _settings.aiEnabled = value);
              _persist();
            },
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Show board outline'),
            value: _settings.showQuad,
            onChanged: (value) {
              setState(() => _settings.showQuad = value);
              _persist();
            },
          ),
          if (_cornerPoints.length == 4)
            OutlinedButton.icon(
              onPressed: _clearCalibration,
              icon: const Icon(Icons.layers_clear_outlined, size: 18),
              label: const Text('Clear calibration'),
            ),
        ],
      );

  Widget _controlCard(BuildContext context) => _card(
        title: 'Device control',
        icon: Icons.mouse_outlined,
        children: <Widget>[
          const Text('Built-in Windows control, fully local.', style: TextStyle(fontSize: 12, color: Color(0xFF475467))),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              _controlButton('Screenshot', () => _runControl('screenshot')),
              _controlButton('Lock', () => _runControl('lock')),
              _controlButton('Play/Pause', () => _runControl('media.playpause')),
              _controlButton('Next', () => _runControl('media.next')),
              _controlButton('Prev', () => _runControl('media.prev')),
              _controlButton('Vol +', () => _runControl('volume.up')),
              _controlButton('Vol −', () => _runControl('volume.down')),
              _controlButton('Mute', () => _runControl('volume.mute')),
              _controlButton('Bright −', () => _runControl('brightness.down')),
              _controlButton('Bright +', () => _runControl('brightness.up')),
              _controlButton('Notepad', () => _runControl('launch', <String, dynamic>{'app': 'notepad'})),
              _controlButton('Calculator', () => _runControl('launch', <String, dynamic>{'app': 'calculator'})),
            ],
          ),
          const SizedBox(height: 10),
          const Text('Presentation', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475467))),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              _controlButton('Start slides', () => _runControl('present.start')),
              _controlButton('End slides', () => _runControl('present.end')),
              _controlButton('Prev slide', () => _runControl('present.prev')),
              _controlButton('Next slide', () => _runControl('present.next')),
              _controlButton('Black screen', () => _runControl('present.black')),
            ],
          ),
          const SizedBox(height: 10),
          const Text('Window', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475467))),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              _controlButton('Minimize', () => _runControl('window.minimize')),
              _controlButton('Maximize', () => _runControl('window.maximize')),
              _controlButton('Task switch', () => _runControl('window.focus')),
            ],
          ),
        ],
      );

  Widget _controlButton(String label, VoidCallback onPressed) => OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 32),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      );

  Future<void> _runNvidiaDiagnosis() async {
    if (_stream == null) {
      _snack('Start the camera first');
      return;
    }
    final assistant = NvidiaAssistant(endpoint: _settings.nvidiaEndpoint, model: _settings.nvidiaModel);
    if (!assistant.configured) {
      _snack(assistant.status);
      return;
    }
    final image = await _captureImage(scale: 1);
    if (image == null) {
      _snack('Could not capture a diagnostic frame');
      return;
    }
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) {
      _snack('Could not encode a diagnostic frame');
      return;
    }
    _snack('Requesting NVIDIA diagnostics…');
    final reply = await assistant.diagnose(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
    if (!mounted) return;
    if (reply == null) {
      _snack('NVIDIA unavailable; local touch engine is unaffected');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('NVIDIA diagnostics'),
        content: SizedBox(width: 560, child: SingleChildScrollView(child: SelectableText(reply))),
        actions: <Widget>[FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  Future<void> _openHelp() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('CamBoard help'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const <Widget>[
                Text('Modes', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text(
                    'Track follows the marker. Draw paints with the selected tool. Erase removes nearby strokes. For the finger target, Click fires on a new TOUCH (tap/press), and Scroll uses vertical TOUCH movement instead of dwelling in one place.'),
                SizedBox(height: 12),
                Text('Shortcuts', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text('1-5: Track, Draw, Erase, Click, Scroll\nP: pause/resume tracking\nCtrl+Z / Ctrl+Y: undo/redo\nCtrl+S: save board PNG\nEsc: exit fullscreen or cancel calibration'),
                SizedBox(height: 12),
                Text('Calibration', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text('Use Detect board for automatic detection, or Calibrate and tap the four corners in order. The marker is mapped from camera space into the calibrated board rectangle.'),
                SizedBox(height: 12),
                Text('Offline', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text('Camera, tracking, drawing, calibration and Windows device control all run locally. Optional AI detection talks only to the local Ollama URL configured in Settings.'),
                SizedBox(height: 12),
                Text('Finger target', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text(
                    'Uses the bundled MediaPipe hand model with all 21 landmarks. A fully open hand is TRACK ONLY (cursor tracking, no drawing); index extended while the other three fingers are closed is INTERACT (touch/draw/erase); an optional setting also requires an open thumb. Track mode moves the Windows cursor with your index fingertip; pinch index+middle to click (hold to drag), thumb+index for right click, open palm scrolls up and closed fist scrolls down. For the finger target, holding the INTERACT pose draws/erases continuously; returning to an open hand ends the stroke immediately. A two-finger index+middle pinch clears the current page in Draw/Erase mode. TOUCH/HOVER/RELEASE remain available for diagnostics.'),
                SizedBox(height: 12),
                Text('Touch estimation', style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text(
                    'Contact is estimated locally from finger pose/bending, depth and foreshortening, local image contrast and frame-to-frame stability, with activation/release hysteresis and consecutive-frame validation. A single camera cannot measure physical surface contact exactly; low confidence always prefers HOVER. Tune sensitivity and thresholds, surface mode/type and debug diagnostics in Settings. Each vertical/horizontal profile keeps its own calibration.'),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }

  Future<void> _checkForUpdates() async {
    try {
      final result = await UpdateManager.checkAndDownload(
        onStatus: (message) {
          if (mounted) setState(() => _updateMessage = message);
        },
      );
      if (!mounted) return;
      if (result != null) {
        final kb = (result.totalBytes / 1024).round();
        setState(() {
          _pendingUpdate = result;
          _updateMessage = 'Update ready: ${result.changedFiles} changed file(s), $kb KB. Restart to finish.';
        });
      } else if (_pendingUpdate == null) {
        setState(() => _updateMessage = null);
      }
    } catch (_) {
      if (mounted && _pendingUpdate == null) setState(() => _updateMessage = null);
    }
  }

  Future<void> _restartForUpdate() async {
    final update = _pendingUpdate;
    if (update == null || _restartingUpdate) return;
    setState(() => _restartingUpdate = true);
    try {
      await UpdateManager.restartAndApply(update);
    } catch (error) {
      if (!mounted) return;
      setState(() => _restartingUpdate = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Update restart failed: $error')));
    }
  }

  Widget _updateBanner() => Material(
        color: const Color(0xFFEAF0FF),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: <Widget>[
              const Icon(Icons.system_update_alt, color: Color(0xFF2457D6)),
              const SizedBox(width: 10),
              Expanded(child: Text(_updateMessage ?? '')),
              if (_pendingUpdate != null)
                FilledButton(
                  onPressed: _restartingUpdate ? null : _restartForUpdate,
                  child: Text(_restartingUpdate ? 'Restarting…' : 'Restart & update'),
                ),
            ],
          ),
        ),
      );

  Future<void> _openSettings() async {
    final draft = AppSettings.fromJson(Map<String, dynamic>.from(_settings.toJson()));
    final baseController = TextEditingController(text: draft.ollamaBase);
    final modelController = TextEditingController(text: draft.ollamaModel);
    final nvidiaEndpointController = TextEditingController(text: draft.nvidiaEndpoint);
    final nvidiaModelController = TextEditingController(text: draft.nvidiaModel);
    final saved = await showDialog<AppSettings>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final cameraIds = <String>['', ..._devices.map((device) => device.deviceId)];
          final cameraValue = cameraIds.contains(draft.cameraId) ? draft.cameraId : '';
          final releaseMax = (draft.touchActivation.clamp(0.35, 0.95) - 0.04).clamp(0.15, 0.90).toDouble();
          final weightItems = <({String label, double value, ValueChanged<double> onChanged})>[
            (label: 'Surface geometry', value: draft.weightGeometry, onChanged: (v) => setDialogState(() => draft.weightGeometry = v)),
            (label: 'Fingertip localization', value: draft.weightLocalization, onChanged: (v) => setDialogState(() => draft.weightLocalization = v)),
            (label: 'Pose + depth contact', value: draft.weightPose, onChanged: (v) => setDialogState(() => draft.weightPose = v)),
            (label: 'Visual silhouette', value: draft.weightVisual, onChanged: (v) => setDialogState(() => draft.weightVisual = v)),
            (label: 'Temporal consistency', value: draft.weightTemporal, onChanged: (v) => setDialogState(() => draft.weightTemporal = v)),
            (label: 'Motion evidence', value: draft.weightMotion, onChanged: (v) => setDialogState(() => draft.weightMotion = v)),
            (label: 'Fingertip blanching', value: draft.weightBlanch, onChanged: (v) => setDialogState(() => draft.weightBlanch = v)),
          ];
          return AlertDialog(
            title: const Text('Settings'),
            content: SizedBox(
              width: 560,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: cameraValue,
                            decoration: const InputDecoration(labelText: 'Camera'),
                            items: <DropdownMenuItem<String>>[
                              const DropdownMenuItem<String>(value: '', child: Text('Default camera')),
                              for (final device in _devices)
                                DropdownMenuItem<String>(
                                  value: device.deviceId,
                                  child: Text(device.label.isEmpty ? device.deviceId : device.label, overflow: TextOverflow.ellipsis),
                                ),
                              if (draft.cameraId.isNotEmpty && !_devices.any((device) => device.deviceId == draft.cameraId))
                                DropdownMenuItem<String>(value: draft.cameraId, child: const Text('Current camera')),
                            ],
                            onChanged: (value) => setDialogState(() => draft.cameraId = value ?? ''),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Refresh cameras',
                          icon: const Icon(Icons.refresh),
                          onPressed: () async {
                            await _refreshDevices();
                            if (context.mounted) setDialogState(() {});
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: draft.surfaceMode,
                            decoration: const InputDecoration(labelText: 'Surface mode'),
                            items: const <DropdownMenuItem<String>>[
                              DropdownMenuItem<String>(value: 'verticalBoard', child: Text('Vertical board')),
                              DropdownMenuItem<String>(value: 'horizontalTable', child: Text('Horizontal table')),
                            ],
                            onChanged: (value) => setDialogState(() => draft.surfaceMode = value ?? 'verticalBoard'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: draft.surfaceType,
                            decoration: const InputDecoration(labelText: 'Surface type'),
                            items: const <DropdownMenuItem<String>>[
                              DropdownMenuItem<String>(value: 'white', child: Text('White')),
                              DropdownMenuItem<String>(value: 'black', child: Text('Black')),
                              DropdownMenuItem<String>(value: 'projected', child: Text('Projected')),
                              DropdownMenuItem<String>(value: 'unknown', child: Text('Other / unknown')),
                            ],
                            onChanged: (value) => setDialogState(() => draft.surfaceType = value ?? 'unknown'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      value: '${draft.cameraWidth}x${draft.cameraHeight}',
                      decoration: const InputDecoration(labelText: 'Camera resolution'),
                      items: <DropdownMenuItem<String>>[
                        for (final resolution in <String>['640x480', '1280x720', '1920x1080']) DropdownMenuItem<String>(value: resolution, child: Text(resolution)),
                        if (!<String>['640x480', '1280x720', '1920x1080'].contains('${draft.cameraWidth}x${draft.cameraHeight}'))
                          DropdownMenuItem<String>(value: '${draft.cameraWidth}x${draft.cameraHeight}', child: Text('${draft.cameraWidth}x${draft.cameraHeight}')),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        final parts = value.split('x');
                        if (parts.length != 2) return;
                        setDialogState(() {
                          draft.cameraWidth = int.tryParse(parts[0]) ?? draft.cameraWidth;
                          draft.cameraHeight = int.tryParse(parts[1]) ?? draft.cameraHeight;
                        });
                      },
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Start camera on launch'),
                      value: draft.autoStart,
                      onChanged: (value) => setDialogState(() => draft.autoStart = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto-detect board'),
                      value: draft.autoDetect,
                      onChanged: (value) => setDialogState(() => draft.autoDetect = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mirror preview'),
                      value: draft.mirror,
                      onChanged: (value) => setDialogState(() => draft.mirror = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Camera underlay'),
                      value: draft.underlay,
                      onChanged: (value) => setDialogState(() => draft.underlay = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show HUD'),
                      value: draft.showHud,
                      onChanged: (value) => setDialogState(() => draft.showHud = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show board outline'),
                      value: draft.showQuad,
                      onChanged: (value) => setDialogState(() => draft.showQuad = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Click sound'),
                      value: draft.clickSound,
                      onChanged: (value) => setDialogState(() => draft.clickSound = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Snap marker to grid'),
                      value: draft.snap,
                      onChanged: (value) => setDialogState(() => draft.snap = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show grid'),
                      value: draft.grid,
                      onChanged: (value) => setDialogState(() => draft.grid = value),
                    ),
                    const SizedBox(height: 8),
                    Text('Tracking FPS: ${draft.fps}'),
                    Slider(
                      value: draft.fps.clamp(10, 60).toDouble(),
                      min: 10,
                      max: 60,
                      divisions: 50,
                      label: '${draft.fps} fps',
                      onChanged: (value) => setDialogState(() => draft.fps = value.round()),
                    ),
                    Text('Smoothing: ${draft.smoothing.toStringAsFixed(2)}'),
                    Slider(
                      value: draft.smoothing.clamp(0.02, 0.6).toDouble(),
                      min: 0.02,
                      max: 0.6,
                      divisions: 29,
                      label: draft.smoothing.toStringAsFixed(2),
                      onChanged: (value) => setDialogState(() => draft.smoothing = value),
                    ),
                    Text('Minimum marker blob: ${draft.minBlob}'),
                    Slider(
                      value: draft.minBlob.clamp(1, 40).toDouble(),
                      min: 1,
                      max: 40,
                      divisions: 39,
                      label: '${draft.minBlob}',
                      onChanged: (value) => setDialogState(() => draft.minBlob = value.round()),
                    ),
                    Text('Dwell click: ${draft.dwellMs} ms'),
                    Slider(
                      value: draft.dwellMs.clamp(200, 3000).toDouble(),
                      min: 200,
                      max: 3000,
                      divisions: 28,
                      label: '${draft.dwellMs} ms',
                      onChanged: (value) => setDialogState(() => draft.dwellMs = (value / 100).round() * 100),
                    ),
                    Text('Scroll speed: ${draft.scrollSpeed}'),
                    Slider(
                      value: draft.scrollSpeed.clamp(60, 600).toDouble(),
                      min: 60,
                      max: 600,
                      divisions: 18,
                      label: '${draft.scrollSpeed}',
                      onChanged: (value) => setDialogState(() => draft.scrollSpeed = (value / 10).round() * 10),
                    ),
                    Text('Scroll edge zone: ${(draft.scrollZone * 100).round()}%'),
                    Slider(
                      value: draft.scrollZone.clamp(0.05, 0.45).toDouble(),
                      min: 0.05,
                      max: 0.45,
                      divisions: 8,
                      label: '${(draft.scrollZone * 100).round()}%',
                      onChanged: (value) => setDialogState(() => draft.scrollZone = value),
                    ),
                    Text('Latency compensation: ${draft.latencyMs.round()} ms'),
                    Slider(
                      value: draft.latencyMs.clamp(0, 120).toDouble(),
                      min: 0,
                      max: 120,
                      divisions: 24,
                      label: '${draft.latencyMs.round()} ms',
                      onChanged: (value) => setDialogState(() => draft.latencyMs = value),
                    ),
                    Text('Grid size: ${(draft.gridSize * 100).round()}%'),
                    Slider(
                      value: draft.gridSize.clamp(0.01, 0.2).toDouble(),
                      min: 0.01,
                      max: 0.2,
                      divisions: 19,
                      label: '${(draft.gridSize * 100).round()}%',
                      onChanged: (value) => setDialogState(() => draft.gridSize = (value * 100).round() / 100),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Move cursor with finger target'),
                      subtitle: const Text('Track mode: pinch click/drag, palm/fist scroll'),
                      value: draft.livePointer,
                      onChanged: (value) => setDialogState(() => draft.livePointer = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Require thumb for interact'),
                      subtitle: const Text('Off is more reliable: MediaPipe often reports a tucked thumb as straight'),
                      value: draft.interactRequiresThumb,
                      onChanged: (value) => setDialogState(() => draft.interactRequiresThumb = value),
                    ),
                    const SizedBox(height: 8),
                    const Text('Touch detection (finger target)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF475467))),
                    const SizedBox(height: 2),
                    const Text(
                      'Single-camera estimate using landmark pose, depth/foreshortening, local image contrast and temporal stability. HOVER is used whenever confidence is insufficient; physical contact cannot be measured exactly without a depth sensor.',
                      style: TextStyle(fontSize: 11, color: Color(0xFF667085)),
                    ),
                    Text('Touch sensitivity: ${(draft.touchSensitivity * 100).round()}%'),
                    Slider(
                      value: draft.touchSensitivity.clamp(0.0, 1.0).toDouble(),
                      min: 0,
                      max: 1,
                      divisions: 20,
                      label: '${(draft.touchSensitivity * 100).round()}%',
                      onChanged: (value) => setDialogState(() => draft.touchSensitivity = value),
                    ),
                    Text('Touch activation threshold: ${(draft.touchActivation * 100).round()}%'),
                    Slider(
                      value: draft.touchActivation.clamp(0.35, 0.95).toDouble(),
                      min: 0.35,
                      max: 0.95,
                      divisions: 24,
                      label: '${(draft.touchActivation * 100).round()}%',
                      onChanged: (value) => setDialogState(() {
                        draft.touchActivation = value;
                        if (draft.touchRelease > value - 0.04) draft.touchRelease = (value - 0.04).clamp(0.15, 0.95).toDouble();
                      }),
                    ),
                    Text('Touch release threshold: ${(draft.touchRelease * 100).round()}%'),
                    Slider(
                      value: draft.touchRelease.clamp(0.15, releaseMax).toDouble(),
                      min: 0.15,
                      max: releaseMax,
                      divisions: ((releaseMax - 0.15) * 100).round().clamp(1, 80),
                      label: '${(draft.touchRelease * 100).round()}%',
                      onChanged: (value) => setDialogState(() => draft.touchRelease = value),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show MCI debug panel'),
                      subtitle: const Text('Realtime cues, thresholds and calibration diagnostics'),
                      value: draft.showDebug,
                      onChanged: (value) => setDialogState(() => draft.showDebug = value),
                    ),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(left: 8, right: 8, bottom: 8),
                      title: const Text('MCI confidence weights'),
                      subtitle: const Text('Normalized automatically. Each signal contributes independently; pose alone cannot force TOUCH.'),
                      children: <Widget>[
                        for (final item in weightItems) ...<Widget>[
                          Text('${item.label}: ${(item.value * 100).round()}%'),
                          Slider(
                            value: item.value.clamp(0.0, 1.0).toDouble(),
                            min: 0,
                            max: 1,
                            divisions: 20,
                            label: '${(item.value * 100).round()}%',
                            onChanged: (value) => item.onChanged(value),
                          ),
                        ],
                      ],
                    ),
                    const Divider(height: 28),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Use local Ollama AI detection'),
                      subtitle: const Text('Optional, uses only the local URL below'),
                      value: draft.aiEnabled,
                      onChanged: (value) => setDialogState(() => draft.aiEnabled = value),
                    ),
                    TextField(
                      controller: baseController,
                      decoration: const InputDecoration(labelText: 'Ollama base URL'),
                    ),
                    TextField(
                      controller: modelController,
                      decoration: const InputDecoration(labelText: 'Ollama vision model'),
                    ),
                    const Divider(height: 28),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Optional NVIDIA vision assistant'),
                      subtitle: const Text('Diagnostics only; never used for realtime touch decisions. Requires NVIDIA_API_KEY in the launch environment or a secure proxy.'),
                      value: draft.nvidiaEnabled,
                      onChanged: (value) => setDialogState(() => draft.nvidiaEnabled = value),
                    ),
                    TextField(
                      controller: nvidiaEndpointController,
                      decoration: const InputDecoration(labelText: 'NVIDIA endpoint or secure proxy'),
                    ),
                    TextField(
                      controller: nvidiaModelController,
                      decoration: const InputDecoration(labelText: 'NVIDIA model'),
                    ),
                    Text(NvidiaAssistant(endpoint: draft.nvidiaEndpoint, model: draft.nvidiaModel).status, style: const TextStyle(fontSize: 11, color: Color(0xFF667085))),
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  draft.ollamaBase = baseController.text.trim();
                  draft.ollamaModel = modelController.text.trim();
                  draft.nvidiaEndpoint = nvidiaEndpointController.text.trim();
                  draft.nvidiaModel = nvidiaModelController.text.trim();
                  Navigator.pop(dialogContext, draft);
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
    baseController.dispose();
    modelController.dispose();
    nvidiaEndpointController.dispose();
    nvidiaModelController.dispose();
    if (saved != null) await _commitSettings(saved);
  }

  @override
  void dispose() {
    _windowChannel.setMethodCallHandler(null);
    _resetFingerGestures(release: true);
    _touchDetector.reset();
    unawaited(_handTracker.dispose());
    _pipeline?.cancel();
    _cameraRetry?.cancel();
    _stream?.getTracks().forEach((track) => track.stop());
    _stream?.dispose();
    _renderer.dispose();
    super.dispose();
  }
}
