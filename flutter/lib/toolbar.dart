import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class CamBoardToolbarApp extends StatelessWidget {
  const CamBoardToolbarApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CamBoard Toolbar',
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2457D6)),
          scaffoldBackgroundColor: const Color(0xFFF7F9FC),
          visualDensity: VisualDensity.compact,
        ),
        home: const ToolbarPage(),
      );
}

class ToolbarPage extends StatefulWidget {
  const ToolbarPage({super.key});

  @override
  State<ToolbarPage> createState() => _ToolbarPageState();
}

class _ToolbarPageState extends State<ToolbarPage> {
  static const MethodChannel _channel = MethodChannel('camboard/window');
  static const List<String> _modes = <String>['Track', 'Draw', 'Erase', 'Click', 'Scroll'];

  Map<String, dynamic> _state = <String, dynamic>{
    'mode': 'Track',
    'paused': false,
    'page': 1,
    'pages': 1,
    'canUndo': false,
    'canRedo': false,
  };

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_handleCall);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_invoke('toolbarReady'));
    });
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method == 'state' && call.arguments is Map) {
      if (!mounted) return null;
      setState(() {
        _state = Map<String, dynamic>.from(call.arguments as Map);
      });
    }
    return null;
  }

  Future<void> _invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (_) {}
  }

  void _command(String action, [Map<String, dynamic>? extra]) {
    unawaited(_invoke('command', <String, dynamic>{'action': action, ...?extra}));
  }

  IconData _modeIcon(String mode) {
    switch (mode) {
      case 'Draw':
        return Icons.edit_outlined;
      case 'Erase':
        return Icons.auto_fix_normal;
      case 'Click':
        return Icons.touch_app_outlined;
      case 'Scroll':
        return Icons.swap_vert;
      default:
        return Icons.gps_fixed;
    }
  }

  Widget _modeButton(String mode) {
    final selected = _state['mode'] == mode;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      child: Tooltip(
        message: '$mode mode',
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _command('setMode', <String, dynamic>{'mode': mode}),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFF2457D6) : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: <Widget>[
                Icon(_modeIcon(mode), size: 17, color: selected ? Colors.white : const Color(0xFF475467)),
                const SizedBox(height: 2),
                Text(
                  mode,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : const Color(0xFF475467),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(IconData icon, String tooltip, VoidCallback onTap, {bool enabled = true, Color? color}) => IconButton(
        tooltip: tooltip,
        onPressed: enabled ? onTap : null,
        icon: Icon(icon, size: 18, color: enabled ? (color ?? const Color(0xFF475467)) : const Color(0xFF98A2B3)),
        padding: const EdgeInsets.all(5),
        constraints: const BoxConstraints(minWidth: 34, minHeight: 32),
      );

  Widget _divider() => const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        child: Divider(height: 1),
      );

  @override
  Widget build(BuildContext context) {
    final page = (_state['page'] as num?)?.toInt() ?? 1;
    final pages = (_state['pages'] as num?)?.toInt() ?? 1;
    final paused = _state['paused'] == true;
    final canUndo = _state['canUndo'] == true;
    final canRedo = _state['canRedo'] == true;
    return Material(
      color: const Color(0xFFF7F9FC),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(
            children: <Widget>[
              _action(Icons.open_in_full, 'Restore CamBoard', () => _command('restoreMain'), color: const Color(0xFF2457D6)),
              _action(Icons.minimize, 'Minimize CamBoard', () => _command('minimizeMain')),
              _divider(),
              for (final mode in _modes) _modeButton(mode),
              _divider(),
              _action(Icons.undo, 'Undo', () => _command('undo'), enabled: canUndo),
              _action(Icons.redo, 'Redo', () => _command('redo'), enabled: canRedo),
              _action(Icons.auto_fix_normal, 'Clear page', () => _command('clear'), enabled: canUndo),
              _action(Icons.image_outlined, 'Save PNG', () => _command('save')),
              _divider(),
              _action(Icons.chevron_left, 'Previous page', () => _command('prevPage'), enabled: pages > 1),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Text('$page/$pages', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF344054))),
              ),
              _action(Icons.chevron_right, 'Next page', () => _command('nextPage'), enabled: pages > 1),
              _action(Icons.add_box_outlined, 'New page', () => _command('newPage')),
              _divider(),
              _action(paused ? Icons.play_arrow : Icons.pause, paused ? 'Resume tracking' : 'Pause tracking', () => _command('togglePause'), color: paused ? const Color(0xFF16A34A) : null),
              _action(Icons.settings_outlined, 'Settings', () => _command('settings')),
            ],
          ),
        ),
      ),
    );
  }
}
