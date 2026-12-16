import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const CamBoardApp());

class CamBoardApp extends StatelessWidget {
  const CamBoardApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CamBoard',
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xff2457d6)),
        home: const CamBoardPage(),
      );
}

class CamBoardPage extends StatefulWidget {
  const CamBoardPage({super.key});
  @override
  State<CamBoardPage> createState() => _CamBoardPageState();
}

class _CamBoardPageState extends State<CamBoardPage> {
  final renderer = RTCVideoRenderer();
  MediaStream? stream;
  bool live = false, paused = false, calibrating = false;
  int corner = 0;
  String mode = 'Track';
  final points = <Offset>[];

  @override
  void initState() {
    super.initState();
    renderer.initialize();
  }

  Future<void> _startCamera({bool facingUser = false}) async {
    try {
      await _stopCamera();
      final media = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          'facingMode': facingUser ? 'user' : 'environment',
          'width': {'ideal': 1280},
          'height': {'ideal': 720},
        },
      });
      stream = media;
      renderer.srcObject = media;
      if (mounted) setState(() => live = true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Camera unavailable: $error')),
        );
      }
    }
  }

  Future<void> _stopCamera() async {
    stream?.getTracks().forEach((track) => track.stop());
    await stream?.dispose();
    stream = null;
    renderer.srcObject = null;
    if (mounted) setState(() => live = false);
  }

  @override
  void dispose() {
    renderer.dispose();
    stream?.dispose();
    super.dispose();
  }

  void _recalibrate() {
    setState(() {
      calibrating = true;
      corner = 0;
      points.clear();
    });
  }

  Future<void> _saveCalibration() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('calibration', points.map((p) => '${p.dx},${p.dy}').join(';'));
    if (mounted) setState(() => calibrating = false);
  }

  void _tapBoard(TapDownDetails details, BoxConstraints box) {
    if (!calibrating) return;
    points.add(Offset(
      (details.localPosition.dx / box.maxWidth).clamp(0, 1),
      (details.localPosition.dy / box.maxHeight).clamp(0, 1),
    ));
    if (points.length == 4) {
      _saveCalibration();
    } else {
      setState(() => corner = points.length);
    }
  }

  Widget _cameraPanel() => SizedBox(
        width: 260,
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Expanded(
                child: live
                    ? RTCVideoView(renderer, mirror: true)
                    : const Center(child: Icon(Icons.videocam_off_outlined, size: 54)),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: live ? _stopCamera : () => _startCamera(),
                      child: Text(live ? 'Stop camera' : 'Start camera'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () => _startCamera(facingUser: true),
                      child: const Text('Switch camera'),
                    ),
                    const SizedBox(height: 12),
                    Text(live ? 'Camera connected' : 'Camera idle',
                        style: TextStyle(color: live ? Colors.green : Colors.grey)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text('CamBoard'), Text('Interactive projector', style: TextStyle(fontSize: 12))],
          ),
          actions: [Padding(padding: const EdgeInsets.all(16), child: Text(live ? 'CAMERA LIVE' : 'CAMERA IDLE'))],
        ),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    _cameraPanel(),
                    const SizedBox(width: 18),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) => GestureDetector(
                          onTapDown: (details) => _tapBoard(details, box),
                          child: Container(
                            decoration: BoxDecoration(
                              color: const Color(0xfff4f7fb),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: const Color(0xffdfe5ee)),
                            ),
                            child: Stack(
                              children: [
                                const Center(child: Text('Projected surface', style: TextStyle(fontSize: 25))),
                                if (calibrating)
                                  Center(
                                    child: Text('Touch corner ${corner + 1} of 4',
                                        style: const TextStyle(color: Color(0xff2457d6), fontWeight: FontWeight.bold)),
                                  ),
                                for (final point in points)
                                  Positioned(
                                    left: point.dx * box.maxWidth - 12,
                                    top: point.dy * box.maxHeight - 12,
                                    child: const Icon(Icons.gps_fixed, color: Color(0xff2457d6), size: 24),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(onPressed: _recalibrate, icon: const Icon(Icons.center_focus_strong), label: const Text('Recalibrate')),
                  OutlinedButton.icon(
                    onPressed: () => setState(() => paused = !paused),
                    icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                    label: Text(paused ? 'Resume' : 'Pause'),
                  ),
                  for (final candidate in ['Track', 'Draw', 'Click'])
                    ChoiceChip(
                      label: Text(candidate),
                      selected: mode == candidate,
                      onSelected: (_) => setState(() => mode = candidate),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
}
