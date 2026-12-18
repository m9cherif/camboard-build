import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai.dart';
import 'board_painter.dart';
import 'precision.dart';
import 'control.dart';
import 'homography.dart';
import 'settings.dart';
import 'updater.dart';
import 'tracker.dart';

void main() => runApp(const CamBoardApp());

class CamBoardApp extends StatelessWidget {
  const CamBoardApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CamBoard',
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF2457D6),
          scaffoldBackgroundColor: const Color(0xFFEEF2F8),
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
  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  final GlobalKey _previewKey = GlobalKey();
  final GlobalKey _boardKey = GlobalKey();
  final DeviceBridge _bridge = DeviceBridge();
  final MarkerTracker _tracker = MarkerTracker();
  final BoardAiProvider _ai = BoardAiProvider();
  final LocalBoardDetector _localDetector = LocalBoardDetector();

  AppSettings _settings = AppSettings();
  MediaStream? _stream;
  Homography? _homography;
  Timer? _pipeline;
  Timer? _dwellTimer;
  int _frameWidth = 1280;
  int _frameHeight = 720;
  bool _busy = false;
  bool _calibrating = false;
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
  double _lastFrameAt = 0;
  int _revision = 0;
  double _confidence = 0;
  double _dwellProgress = 0;
  Offset? _dwellAnchor;
  DateTime _dwellSince = DateTime.now();
  DateTime _lastClick = DateTime.fromMillisecondsSinceEpoch(0);
  String _aiState = 'idle';
  String? _updateMessage;
  UpdateResult? _pendingUpdate;
  bool _checkingUpdate = false;

  Color _inkColor = const Color(0xFFE11D48);
  double _inkWidth = 4;

  static const List<String> _modes = <String>['Track', 'Draw', 'Erase', 'Click', 'Scroll'];
  static const List<String> _tools = <String>['pen', 'highlighter', 'line', 'rect', 'ellipse', 'arrow', 'laser'];

  @override
  void initState() {
    super.initState();
    _renderer.initialize();
    _loadState();
    _bridge.statusStream.listen((status) {
      if (mounted) setState(() => _status = _bridge.connected ? 'Bridge: ${_bridge.deviceLabel}' : 'Camera ${_stream == null ? 'idle' : 'live'}');
    });
    Future<void>.delayed(const Duration(milliseconds: 700), _checkForUpdates);
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    _checkingUpdate = true;
    try {
      final result = await UpdateManager.checkAndDownload(
        onStatus: (message) {
          if (mounted) setState(() => _updateMessage = message);
        },
      );
      if (!mounted) return;
      if (result != null) {
        setState(() {
          _pendingUpdate = result;
          final kb = (result.totalBytes / 1024).round();
          _updateMessage = 'Update ready: ${result.changedFiles} changed file(s), $kb KB. Restart to finish.';
        });
      } else if (_pendingUpdate == null) {
        setState(() => _updateMessage = null);
      }
    } catch (_) {
      if (mounted && _pendingUpdate == null) setState(() => _updateMessage = null);
    } finally {
      _checkingUpdate = false;
    }
  }

  Future<void> _restartForUpdate() async {
    try {
      await UpdateManager.restartAndApply();
    } catch (error) {
      if (mounted) _snack('Update restart failed: $error');
    }
  }

  Widget _updateBanner() {
    return Material(
      color: const Color(0xFFEAF0FF),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            const Icon(Icons.system_update_alt, color: Color(0xFF2457D6)),
            const SizedBox(width: 10),
            Expanded(child: Text(_updateMessage ?? '')),
            if (_pendingUpdate != null)
              FilledButton(onPressed: _restartForUpdate, child: const Text('Restart & update')),
          ],
        ),
      ),
    );
  }

  Future<void> _loadState() async {
    final settings = await AppSettings.load();
    final prefs = await SharedPreferences.getInstance();
    final strokesRaw = prefs.getString('camboard.ink.v2');
    final pagesRaw = prefs.getString('camboard.pages.v1');
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _tracker.target = settings.target;
      _tracker.minBlob = settings.minBlob;
      _tracker.kalman.measurementNoise = settings.smoothing;
      _tracker.kalman.processNoise = settings.smoothing / 2;
      _cornerPoints = List<Offset>.from(settings.calibration);
      _applyHomography();
      _ai.baseUrl = settings.ollamaBase;
      _ai.model = settings.ollamaModel;
      try {
        if (pagesRaw != null) {
          _pages = (jsonDecode(pagesRaw) as List<dynamic>)
              .map((page) => (page as List<dynamic>)
                  .map((s) => Stroke.fromJson(s as Map<String, dynamic>))
                  .toList())
              .toList();
        } else if (strokesRaw != null) {
          _pages = <List<Stroke>>[
            (jsonDecode(strokesRaw) as List<dynamic>)
                .map((s) => Stroke.fromJson(s as Map<String, dynamic>))
                .toList()
          ];
        }
      } catch (_) {
        _pages = <List<Stroke>>[<Stroke>[]];
      }
      if (_pages.isEmpty) _pages = <List<Stroke>>[<Stroke>[]];
      _pageIndex = _pageIndex.clamp(0, _pages.length - 1);
      _strokes = _pages[_pageIndex];
      _tracker.filter.fx.minCutoff = (2.2 - settings.smoothing * 7).clamp(0.35, 2.2);
      _tracker.filter.fy.minCutoff = _tracker.filter.fx.minCutoff;
      _revision++;
    });
    if (settings.paused) return;
  }

  Future<void> _persist() async {
    _settings.calibration = _cornerPoints;
    _settings.target = _tracker.target;
    await _settings.save();
    final prefs = await SharedPreferences.getInstance();
    _pages[_pageIndex] = _strokes;
    await prefs.setString('camboard.ink.v2', jsonEncode(_strokes.map((s) => s.toJson()).toList()));
    await prefs.setString('camboard.pages.v1', jsonEncode(_pages.map((page) => page.map((s) => s.toJson()).toList()).toList()));
  }

  void _applyHomography() {
    _homography = _cornerPoints.length == 4
        ? Homography.fromQuads(_cornerPoints, <Offset>[
            const Offset(0, 0),
            const Offset(1, 0),
            const Offset(1, 1),
            const Offset(0, 1),
          ])
        : null;
  }

  Future<void> _startCamera({bool facingUser = false}) async {
    try {
      await _stopCamera();
      final media = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': false,
        'video': <String, dynamic>{
          'facingMode': facingUser ? 'user' : 'environment',
          'width': <String, dynamic>{'ideal': 1280},
          'height': <String, dynamic>{'ideal': 720},
        },
      });
      _stream = media;
      _renderer.srcObject = media;
      if (!mounted) return;
      setState(() => _status = 'Camera connected');
      _pipeline?.cancel();
      _pipeline = Timer.periodic(const Duration(milliseconds: 90), (_) => _processFrame());
      if (_settings.aiEnabled && _cornerPoints.length != 4) {
        Future<void>.delayed(const Duration(milliseconds: 900), _detectBoard);
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Camera error: $error');
    }
  }

  Future<void> _stopCamera() async {
    _pipeline?.cancel();
    _pipeline = null;
    _stream?.getTracks().forEach((track) => track.stop());
    await _stream?.dispose();
    _stream = null;
    _renderer.srcObject = null;
    if (mounted) setState(() => _status = 'Camera idle');
  }

  Future<ui.Image?> _captureImage({double scale = 0.7}) async {
    final context = _previewKey.currentContext;
    if (context == null) return null;
    final boundary = context.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    return boundary.toImage(pixelRatio: scale);
  }

  Future<void> _processFrame() async {
    if (_busy || _settings.paused || _stream == null) return;
    _busy = true;
    try {
      final image = await _captureImage();
      if (image == null) return;
      _frameWidth = image.width;
      _frameHeight = image.height;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (bytes == null) return;
      final rgba = bytes.buffer.asUint8List();
      final roi = _tracker.gate.lost ? null : _tracker.gate.roi();
      final result = _tracker.detect(rgba, _frameWidth, _frameHeight, roi: roi);
      var mapped = result == null
          ? null
          : Offset(result.point.dx / _frameWidth, result.point.dy / _frameHeight);
      if (mapped != null && result != null && _settings.latencyMs > 0) {
        final velocity = Offset(result.velocity.dx / _frameWidth, result.velocity.dy / _frameHeight);
        mapped = predictPoint(mapped, velocity, _settings.latencyMs);
        mapped = Offset(mapped.dx.clamp(0.0, 1.0), mapped.dy.clamp(0.0, 1.0));
      }
      Offset? boardPoint;
      if (mapped != null) {
        boardPoint = _homography == null ? mapped : _homography!.apply(mapped);
        if (_settings.snap) {
          boardPoint = snapPoint(boardPoint, _settings.gridSize);
        }
      }
      final now = DateTime.now().millisecondsSinceEpoch / 1000;
      final instFps = _lastFrameAt == 0 ? 0.0 : 1 / (now - _lastFrameAt).clamp(1e-3, 1.0);
      _lastFrameAt = now;
      _fps = _fps == 0 ? instFps : _fps * 0.9 + instFps * 0.1;
      if (_settings.tool != 'laser') _laserPoint = null;
      if (!mounted) return;
      setState(() {
        _markerRaw = mapped;
        _markerMapped = boardPoint;
        _confidence = result?.confidence ?? 0;
      });
      if (boardPoint != null) _handleMode(boardPoint);
      _updateDwell(boardPoint);
    } finally {
      _busy = false;
    }
  }

  void _handleMode(Offset point) {
    if (_calibrating) return;
    final mode = _settings.mode;
    if (mode == 'Draw') {
      final size = _boardSize();
      final scaled = Offset(point.dx * size.width, point.dy * size.height);
      final tool = _settings.tool;
      if (tool == 'laser') {
        _laserPoint = scaled;
        if (mounted) setState(() => _revision++);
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

  void _updateDwell(Offset? point) {
    if (point == null || (_settings.mode != 'Click' && _settings.mode != 'Scroll')) {
      _dwellAnchor = null;
      if (_dwellProgress != 0 && mounted) setState(() => _dwellProgress = 0);
      return;
    }
    final now = DateTime.now();
    if (_dwellAnchor == null || (_dwellAnchor! - point).distance > 0.02) {
      _dwellAnchor = point;
      _dwellSince = now;
    }
    if (_settings.mode == 'Scroll') {
      if (now.difference(_lastClick).inMilliseconds > 140) {
        _lastClick = now;
        if (point.dy < 0.18) {
          _bridge.scroll(_settings.scrollSpeed).catchError((_) {});
        } else if (point.dy > 0.82) {
          _bridge.scroll(-_settings.scrollSpeed).catchError((_) {});
        }
      }
      return;
    }
    final elapsed = now.difference(_dwellSince).inMilliseconds;
    if (elapsed >= _settings.dwellMs && now.difference(_lastClick).inMilliseconds > 700) {
      _lastClick = now;
      _dwellSince = now;
      _bridge.move(point.dx, point.dy).then((_) => _bridge.click()).catchError((_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Connect the device bridge to click')));
      });
    }
    final progress = (elapsed / _settings.dwellMs).clamp(0.0, 1.0);
    if ((progress - _dwellProgress).abs() > 0.05 && mounted) setState(() => _dwellProgress = progress);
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
    setState(() => _aiState = 'detecting…');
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
      if (_settings.aiEnabled) {
        quad = await _ai.detectBoard(png.buffer.asUint8List(), _frameWidth, _frameHeight);
        if (quad != null) provider = 'ollama';
      }
      quad ??= _localDetector.detect(rgba.buffer.asUint8List(), _frameWidth, _frameHeight);
      if (quad == null || quad.length != 4) {
        setState(() => _aiState = 'not found');
        _snack('Board not found — tap Calibrate to set corners');
        return;
      }
      setState(() {
        _cornerPoints = quad!;
        _applyHomography();
        _aiState = '$provider ${(quadScore(quad) * 100).round()}%';
      });
      await _persist();
      _snack('Board detected ($provider)');
    } finally {
      if (mounted) setState(() => _aiState = _aiState.contains('detecting') ? 'idle' : _aiState);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _switchPage(int delta) {
    if (_pages.isEmpty) return;
    final next = (_pageIndex + delta) % _pages.length;
    setState(() {
      _pages[_pageIndex] = _strokes;
      _pageIndex = next < 0 ? _pages.length - 1 : next;
      _strokes = _pages[_pageIndex];
      _activeStroke = null;
      _revision++;
    });
    _persist();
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
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() {
      _redo.add(_strokes.removeLast());
      _revision++;
    });
    _persist();
  }

  void _redoStroke() {
    if (_redo.isEmpty) return;
    setState(() {
      _strokes.add(_redo.removeLast());
      _revision++;
    });
    _persist();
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
    _snack('Board captured (${bytes.lengthInBytes} bytes PNG)');
  }

  Widget _cameraPanel() => SizedBox(
        width: 280,
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: <Widget>[
              Expanded(
                child: RepaintBoundary(
                  key: _previewKey,
                  child: Container(
                    color: const Color(0xFF101828),
                    child: _stream != null
                        ? RTCVideoView(_renderer, mirror: _settings.mirror, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
                        : const Center(child: Icon(Icons.videocam_off_outlined, size: 54, color: Colors.white54)),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    FilledButton(
                      onPressed: _stream == null ? () => _startCamera() : _stopCamera,
                      child: Text(_stream == null ? 'Start camera' : 'Stop camera'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(onPressed: () => _startCamera(facingUser: true), child: const Text('Switch camera')),
                    const SizedBox(height: 10),
                    Text('AI providers: $_aiState', style: const TextStyle(fontSize: 12)),
                    Text('Marker: ${(_confidence * 100).round()}%', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  Widget _toolStrip() => Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final mode in _modes)
            ChoiceChip(
              label: Text(mode),
              selected: _settings.mode == mode,
              onSelected: (_) => setState(() {
                _settings.mode = mode;
                _activeStroke = null;
              }),
            ),
          DropdownButton<String>(
            value: _settings.tool,
            onChanged: (value) => setState(() {
              _settings.tool = value ?? 'pen';
              _activeStroke = null;
              _persist();
            }),
            items: _tools.map((t) => DropdownMenuItem<String>(value: t, child: Text(t))).toList(),
          ),
          ColorPickerButton(
            color: _inkColor,
            onChanged: (color) => setState(() => _inkColor = color),
          ),
          SizedBox(
            width: 150,
            child: Slider(
              value: _inkWidth,
              min: 1,
              max: 24,
              label: _inkWidth.round().toString(),
              onChanged: (value) => setState(() => _inkWidth = value),
            ),
          ),
          FilterChip(
            label: const Text('Show outline'),
            selected: true,
            onSelected: (_) {},
          ),
          FilterChip(
            label: const Text('Grid'),
            selected: _settings.grid,
            onSelected: (value) => setState(() {
              _settings.grid = value;
              _persist();
            }),
          ),
          FilterChip(
            label: const Text('Snap'),
            selected: _settings.snap,
            onSelected: (value) => setState(() {
              _settings.snap = value;
              _persist();
            }),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('CamBoard'),
            Text('AI interactive projector', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: <Widget>[
          Padding(padding: const EdgeInsets.all(12), child: Center(child: Text(_status))),
          IconButton(icon: const Icon(Icons.settings), tooltip: 'Settings', onPressed: _openSettings),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (_updateMessage != null) _updateBanner(),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
          children: <Widget>[
            _cameraPanel(),
            const SizedBox(width: 16),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(child: Text('${_settings.mode} mode', style: Theme.of(context).textTheme.titleLarge)),
                          FilledButton.icon(onPressed: _detectBoard, icon: const Icon(Icons.auto_awesome), label: const Text('Detect board')),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () => setState(() {
                              _calibrating = !_calibrating;
                              if (_calibrating) {
                                _cornerPoints = <Offset>[];
                                _snack('Tap the four corners: top-left, top-right, bottom-right, bottom-left');
                              }
                            }),
                            icon: const Icon(Icons.center_focus_strong),
                            label: Text(_calibrating ? 'Cancel' : 'Calibrate'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _toolStrip(),
                      const SizedBox(height: 10),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) => GestureDetector(
                            onTapDown: _calibrating
                                ? (details) {
                                    setState(() {
                                      _cornerPoints.add(Offset(
                                        (details.localPosition.dx / constraints.maxWidth).clamp(0, 1),
                                        (details.localPosition.dy / constraints.maxHeight).clamp(0, 1),
                                      ));
                                      if (_cornerPoints.length == 4) {
                                        _applyHomography();
                                        _calibrating = false;
                                        _persist();
                                        _snack('Calibration saved');
                                      }
                                    });
                                  }
                                : null,
                            child: RepaintBoundary(
                              key: _boardKey,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFBFCFE),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: const Color(0xFFE2E8F0), width: 2),
                                ),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    CustomPaint(painter: InkPainter(strokes: _strokes, active: _activeStroke, revision: _revision, laser: _laserPoint)),
                                    CustomPaint(
                                      painter: BoardOverlayPainter(
                                        quad: _cornerPoints.length == 4 ? _cornerPoints : null,
                                        cornerPoints: _cornerPoints,
                                        marker: _markerRaw,
                                        mapped: _markerMapped,
                                        calibrating: _calibrating,
                                        dwellProgress: _dwellProgress,
                                        showQuad: true,
                                        showGrid: _settings.grid,
                                        gridSize: _settings.gridSize,
                                      ),
                                    ),
                                    if (_cornerPoints.isEmpty && !_calibrating)
                                      const Center(child: Text('Detect the board or calibrate four corners', style: TextStyle(color: Colors.black45))),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: <Widget>[
                          OutlinedButton.icon(onPressed: _undo, icon: const Icon(Icons.undo), label: const Text('Undo')),
                          OutlinedButton.icon(onPressed: _redoStroke, icon: const Icon(Icons.redo), label: const Text('Redo')),
                          OutlinedButton.icon(
                            onPressed: () {
                              setState(() {
                                _strokes = <Stroke>[];
                                _redo = <Stroke>[];
                                _revision++;
                              });
                              _persist();
                            },
                            icon: const Icon(Icons.clear),
                            label: const Text('Clear'),
                          ),
                          OutlinedButton.icon(onPressed: _exportBoard, icon: const Icon(Icons.image), label: const Text('Save PNG')),
                          OutlinedButton.icon(
                            onPressed: () => setState(() => _settings.paused = !_settings.paused),
                            icon: Icon(_settings.paused ? Icons.play_arrow : Icons.pause),
                            label: Text(_settings.paused ? 'Resume' : 'Pause'),
                          ),
                          OutlinedButton(onPressed: () => _switchPage(-1), child: const Text('Prev page')),
                          OutlinedButton(onPressed: () => _switchPage(1), child: const Text('Next page')),
                          OutlinedButton(onPressed: _newPage, child: const Text('New page')),
                          OutlinedButton(onPressed: () => _bridge.send('present:prev').catchError((_) {}), child: const Text('Slide -')),
                          OutlinedButton(onPressed: () => _bridge.send('present:next').catchError((_) {}), child: const Text('Slide +')),
                          OutlinedButton(onPressed: () => _bridge.send('present:black').catchError((_) {}), child: const Text('Black')),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Page ${_pageIndex + 1}/${_pages.length} · ${_fps.toStringAsFixed(1)} fps · conf ${(_confidence * 100).round()}% · comp ${_settings.latencyMs.round()} ms · snap ${_settings.snap ? 'on' : 'off'}${_markerMapped == null ? '' : ' · point ${(_markerMapped!.dx * 100).toStringAsFixed(1)}%, ${(_markerMapped!.dy * 100).toStringAsFixed(1)}%'}',
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
        ],
      ),
    );
  }

  Future<void> _openSettings() async {
    final urlController = TextEditingController(text: _settings.bridgeUrl);
    final tokenController = TextEditingController(text: _settings.bridgeToken);
    final baseController = TextEditingController(text: _settings.ollamaBase);
    final modelController = TextEditingController(text: _settings.ollamaModel);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom, left: 20, right: 20, top: 20),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text('Settings', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              SwitchListTile(
                title: const Text('Use AI board detection (keyless)'),
                value: _settings.aiEnabled,
                onChanged: (value) => setState(() => _settings.aiEnabled = value),
              ),
              TextField(controller: baseController, decoration: const InputDecoration(labelText: 'Ollama base URL')),
              TextField(controller: modelController, decoration: const InputDecoration(labelText: 'Ollama vision model')),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  const Text('Latency comp (ms)'),
                  Expanded(
                    child: Slider(
                      value: _settings.latencyMs.clamp(0, 120),
                      max: 120,
                      divisions: 24,
                      label: _settings.latencyMs.round().toString(),
                      onChanged: (value) => setState(() => _settings.latencyMs = value),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                title: const Text('Snap board point to grid'),
                value: _settings.snap,
                onChanged: (value) => setState(() => _settings.snap = value),
              ),
              SwitchListTile(
                title: const Text('Show grid'),
                value: _settings.grid,
                onChanged: (value) => setState(() => _settings.grid = value),
              ),
              const Divider(height: 30),
              TextField(controller: urlController, decoration: const InputDecoration(labelText: 'Device bridge WebSocket URL')),
              TextField(controller: tokenController, decoration: const InputDecoration(labelText: 'Pairing token')),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  FilledButton(
                    onPressed: () async {
                      _settings.bridgeUrl = urlController.text.trim();
                      _settings.bridgeToken = tokenController.text;
                      _settings.ollamaBase = baseController.text.trim();
                      _settings.ollamaModel = modelController.text.trim();
                      _ai.baseUrl = _settings.ollamaBase;
                      _ai.model = _settings.ollamaModel;
                      if (_settings.bridgeUrl.isNotEmpty) {
                        try {
                          await _bridge.connect(_settings.bridgeUrl, _settings.bridgeToken);
                        } catch (error) {
                          _snack('Bridge: $error');
                        }
                      }
                      await _persist();
                    },
                    child: const Text('Save and connect'),
                  ),
                  OutlinedButton(onPressed: () => _bridge.disconnect(), child: const Text('Disconnect')),
                  OutlinedButton(onPressed: () => _bridge.screenshot().catchError((_) {}), child: const Text('Screenshot')),
                  OutlinedButton(onPressed: () => _bridge.media('playpause').catchError((_) {}), child: const Text('Play/Pause')),
                  OutlinedButton(onPressed: () => _bridge.volume('up').catchError((_) {}), child: const Text('Volume +')),
                  OutlinedButton(onPressed: () => _bridge.volume('down').catchError((_) {}), child: const Text('Volume −')),
                  OutlinedButton(onPressed: () => _bridge.lock().catchError((_) {}), child: const Text('Lock')),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
    urlController.dispose();
    tokenController.dispose();
    baseController.dispose();
    modelController.dispose();
  }

  @override
  void dispose() {
    _pipeline?.cancel();
    _dwellTimer?.cancel();
    _bridge.dispose();
    _renderer.dispose();
    _stream?.dispose();
    super.dispose();
  }
}

class ColorPickerButton extends StatelessWidget {
  const ColorPickerButton({super.key, required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color> onChanged;

  static const List<Color> _choices = <Color>[
    Color(0xFFE11D48),
    Color(0xFFF97316),
    Color(0xFFFACC15),
    Color(0xFF16A34A),
    Color(0xFF2457D6),
    Color(0xFF111827),
  ];

  @override
  Widget build(BuildContext context) => PopupMenuButton<Color>(
        tooltip: 'Ink colour',
        onSelected: onChanged,
        itemBuilder: (context) => _choices
            .map((choice) => PopupMenuItem<Color>(
                  value: choice,
                  child: Row(
                    children: <Widget>[
                      Container(width: 18, height: 18, decoration: BoxDecoration(color: choice, shape: BoxShape.circle)),
                      const SizedBox(width: 10),
                      const Text('Ink'),
                    ],
                  ),
                ))
            .toList(),
        child: Container(
          width: 34,
          height: 30,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFDFE5EE))),
        ),
      );
}
