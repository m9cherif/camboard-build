import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

typedef _GetSystemMetricsNative = Int32 Function(Int32 index);
typedef _GetSystemMetricsDart = int Function(int index);

typedef _SetCursorPosNative = Int32 Function(Int32 x, Int32 y);
typedef _SetCursorPosDart = int Function(int x, int y);

typedef _MouseEventNative = Void Function(Uint32 flags, Uint32 dx, Uint32 dy, Uint32 data, UintPtr extraInfo);

typedef _MouseEventDart = void Function(int flags, int dx, int dy, int data, int extraInfo);

typedef _KeybdEventNative = Void Function(Uint8 vk, Uint8 scan, Uint32 flags, UintPtr extraInfo);

typedef _KeybdEventDart = void Function(int vk, int scan, int flags, int extraInfo);

typedef _VkKeyScanNative = Int16 Function(Uint16 ch);
typedef _VkKeyScanDart = int Function(int ch);

typedef _OpenClipboardNative = Int32 Function(Pointer<Void> owner);
typedef _OpenClipboardDart = int Function(Pointer<Void> owner);

typedef _EmptyClipboardNative = Int32 Function();
typedef _EmptyClipboardDart = int Function();

typedef _GlobalAllocNative = Pointer<Void> Function(Uint32 flags, IntPtr bytes);
typedef _GlobalAllocDart = Pointer<Void> Function(int flags, int bytes);

typedef _GlobalLockNative = Pointer<Void> Function(Pointer<Void> memory);
typedef _GlobalLockDart = Pointer<Void> Function(Pointer<Void> memory);

typedef _GlobalUnlockNative = Int32 Function(Pointer<Void> memory);
typedef _GlobalUnlockDart = int Function(Pointer<Void> memory);

typedef _GlobalFreeNative = Pointer<Void> Function(Pointer<Void> memory);
typedef _GlobalFreeDart = Pointer<Void> Function(Pointer<Void> memory);

typedef _SetClipboardDataNative = Pointer<Void> Function(Uint32 format, Pointer<Void> memory);
typedef _SetClipboardDataDart = Pointer<Void> Function(int format, Pointer<Void> memory);

typedef _CloseClipboardNative = Int32 Function();
typedef _CloseClipboardDart = int Function();

class NativeControlBridge {
  NativeControlBridge(this._post);

  final Future<void> Function(Map<String, dynamic> message) _post;

  static const List<String> _allowlist = <String>[
    'notepad',
    'calculator',
    'calc',
    'firefox',
    'chrome',
    'code',
    'vlc',
  ];

  static const Map<String, int> _vkKeys = <String, int>{
    'enter': 0x0D,
    'return': 0x0D,
    'esc': 0x1B,
    'escape': 0x1B,
    'tab': 0x09,
    'space': 0x20,
    'backspace': 0x08,
    'delete': 0x2E,
    'del': 0x2E,
    'left': 0x25,
    'up': 0x26,
    'right': 0x27,
    'down': 0x28,
    'home': 0x24,
    'end': 0x23,
    'pageup': 0x21,
    'pagedown': 0x22,
    'shift': 0x10,
    'ctrl': 0x11,
    'control': 0x11,
    'alt': 0x12,
    'win': 0x5B,
    'f5': 0x74,
    'volumeup': 0xAF,
    'volumedown': 0xAE,
    'volumemute': 0xAD,
    'playpause': 0xB3,
    'nexttrack': 0xB0,
    'prevtrack': 0xB1,
    'stop': 0xB2,
  };

  bool get isSupported => Platform.isWindows;

  late final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');

  late final _GetSystemMetricsDart _getSystemMetrics = _user32.lookupFunction<_GetSystemMetricsNative, _GetSystemMetricsDart>('GetSystemMetrics');
  late final _SetCursorPosDart _setCursorPos = _user32.lookupFunction<_SetCursorPosNative, _SetCursorPosDart>('SetCursorPos');
  late final _MouseEventDart _mouseEvent = _user32.lookupFunction<_MouseEventNative, _MouseEventDart>('mouse_event');
  late final _KeybdEventDart _keybdEvent = _user32.lookupFunction<_KeybdEventNative, _KeybdEventDart>('keybd_event');
  late final _VkKeyScanDart _vkKeyScan = _user32.lookupFunction<_VkKeyScanNative, _VkKeyScanDart>('VkKeyScanW');
  late final _OpenClipboardDart _openClipboard = _user32.lookupFunction<_OpenClipboardNative, _OpenClipboardDart>('OpenClipboard');
  late final _EmptyClipboardDart _emptyClipboard = _user32.lookupFunction<_EmptyClipboardNative, _EmptyClipboardDart>('EmptyClipboard');
  late final _GlobalAllocDart _globalAlloc = _user32.lookupFunction<_GlobalAllocNative, _GlobalAllocDart>('GlobalAlloc');
  late final _GlobalLockDart _globalLock = _user32.lookupFunction<_GlobalLockNative, _GlobalLockDart>('GlobalLock');
  late final _GlobalUnlockDart _globalUnlock = _user32.lookupFunction<_GlobalUnlockNative, _GlobalUnlockDart>('GlobalUnlock');
  late final _GlobalFreeDart _globalFree = _user32.lookupFunction<_GlobalFreeNative, _GlobalFreeDart>('GlobalFree');
  late final _SetClipboardDataDart _setClipboardData = _user32.lookupFunction<_SetClipboardDataNative, _SetClipboardDataDart>('SetClipboardData');
  late final _CloseClipboardDart _closeClipboard = _user32.lookupFunction<_CloseClipboardNative, _CloseClipboardDart>('CloseClipboard');

  Future<void> handle(dynamic raw) async {
    final Map<String, dynamic> message = _stringMap(raw is String ? _decode(raw) : raw);
    final String type = '${message['type'] ?? ''}';
    if (type == 'hello') {
      await _send(<String, dynamic>{
        'type': 'welcome',
        'device': <String, dynamic>{
          'host': Platform.localHostname,
          'platform': 'Windows',
          'backend': 'native-windows',
          'screen': <String, dynamic>{
            'width': _screenWidth,
            'height': _screenHeight,
          },
          'allowlist': _allowlist,
        },
      });
    } else if (type == 'cmd') {
      final int? id = message['id'] is num ? (message['id'] as num).toInt() : null;
      final String action = '${message['action'] ?? ''}';
      final Map<String, dynamic> args = _stringMap(message['args']);
      try {
        final Object? result = await _execute(action, args);
        if (id != null) {
          await _send(<String, dynamic>{'type': 'ack', 'id': id, 'result': result});
        }
      } catch (error) {
        if (id != null) {
          await _send(<String, dynamic>{'type': 'error', 'id': id, 'message': '$error'});
        }
      }
    }
  }

  Future<Object?> invoke(String action, [Map<String, dynamic> args = const <String, dynamic>{}]) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Built-in device control is only available on Windows');
    }
    return _execute(action, args);
  }

  Future<Map<String, int>> screenSize() async {
    final Object? info = await invoke('screen.info');
    if (info is Map) {
      return <String, int>{
        'width': _intValue(info['width'], 1920),
        'height': _intValue(info['height'], 1080),
      };
    }
    return <String, int>{'width': _screenWidth, 'height': _screenHeight};
  }

  Future<void> _send(Map<String, dynamic> message) async {
    try {
      await _post(message);
    } catch (_) {
    }
  }

  Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _stringMap(Object? value) {
    if (value is Map) {
      return value.map((dynamic key, dynamic item) => MapEntry<String, dynamic>('$key', item));
    }
    return <String, dynamic>{};
  }

  int get _screenWidth {
    final int width = _getSystemMetrics(0);
    return width > 0 ? width : 1920;
  }

  int get _screenHeight {
    final int height = _getSystemMetrics(1);
    return height > 0 ? height : 1080;
  }

  double _number(Object? value, [double fallback = 0]) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  int _intValue(Object? value, [int fallback = 0]) {
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  int _u32(int value) => value & 0xFFFFFFFF;

  Future<Object?> _execute(String action, Map<String, dynamic> args) async {
    switch (action) {
      case 'pointer.move':
        return _move(args['x'], args['y']);
      case 'pointer.click':
        await _clickButton('${args['button'] ?? 'left'}');
        return true;
      case 'pointer.doubleclick':
        await _clickButton('left');
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await _clickButton('left');
        return true;
      case 'pointer.down':
        _mouseButton('${args['button'] ?? 'left'}', true);
        return true;
      case 'pointer.up':
        _mouseButton('${args['button'] ?? 'left'}', false);
        return true;
      case 'pointer.scroll':
        _scroll(_intValue(args['dy']), _intValue(args['dx']));
        return true;
      case 'pointer.drag':
        return _drag(args);
      case 'key.tap':
        return _keyTap('${args['key'] ?? ''}');
      case 'key.combo':
        return _keyCombo(args['keys']);
      case 'key.type':
        return _typeText('${args['text'] ?? ''}');
      case 'media.playpause':
        return _keyTap('playpause');
      case 'media.next':
        return _keyTap('nexttrack');
      case 'media.prev':
        return _keyTap('prevtrack');
      case 'media.stop':
        return _keyTap('stop');
      case 'volume.up':
        return _keyTap('volumeup');
      case 'volume.down':
        return _keyTap('volumedown');
      case 'volume.mute':
        return _keyTap('volumemute');
      case 'volume.set':
        throw StateError('volume.set is not supported by built-in Windows control; use volume.up/down/mute');
      case 'brightness.set':
        await _brightness('set', _intValue(args['value'], 70));
        return true;
      case 'brightness.up':
        await _brightness('up', 10);
        return true;
      case 'brightness.down':
        await _brightness('down', -10);
        return true;
      case 'screenshot':
        return _screenshot();
      case 'launch':
        return _launch('${args['app'] ?? ''}');
      case 'lock':
        await Process.start('rundll32.exe', <String>['user32.dll,LockWorkStation'], mode: ProcessStartMode.detached);
        return true;
      case 'notify':
        return true;
      case 'clipboard.set':
        if (!_setClipboard('${args['text'] ?? ''}')) {
          throw StateError('Could not open the Windows clipboard');
        }
        return true;
      case 'window.minimize':
        return _keyCombo(<dynamic>['win', 'down']);
      case 'window.maximize':
        return _keyCombo(<dynamic>['win', 'up']);
      case 'window.focus':
        return _keyCombo(<dynamic>['alt', 'tab']);
      case 'present.start':
        return _keyTap('f5');
      case 'present.end':
        return _keyTap('escape');
      case 'present.next':
        return _keyTap('right');
      case 'present.prev':
        return _keyTap('left');
      case 'present.black':
        return _keyTap('b');
      case 'screen.info':
        return <String, dynamic>{
          'width': _screenWidth,
          'height': _screenHeight,
          'platform': 'Windows',
          'host': Platform.localHostname,
          'backend': 'native-windows',
          'allowlist': _allowlist,
        };
      case 'ping':
        return 'pong';
      default:
        throw ArgumentError('Unknown control action: $action');
    }
  }

  bool _move(Object? rawX, Object? rawY) {
    final double x = _number(rawX).clamp(0.0, 1.0).toDouble();
    final double y = _number(rawY).clamp(0.0, 1.0).toDouble();
    final int px = (x * _screenWidth).round().clamp(0, _screenWidth - 1).toInt();
    final int py = (y * _screenHeight).round().clamp(0, _screenHeight - 1).toInt();
    if (_setCursorPos(px, py) == 0) {
      throw StateError('Could not move the Windows cursor');
    }
    return true;
  }

  int _buttonFlag(String button, bool down) {
    switch (button.toLowerCase()) {
      case 'left':
        return down ? 0x0002 : 0x0004;
      case 'right':
        return down ? 0x0008 : 0x0010;
      case 'middle':
        return down ? 0x0020 : 0x0040;
      default:
        throw ArgumentError('Unknown mouse button: $button');
    }
  }

  void _mouseButton(String button, bool down) {
    _mouseEvent(_buttonFlag(button, down), 0, 0, 0, 0);
  }

  Future<void> _clickButton(String button) async {
    _mouseButton(button, true);
    _mouseButton(button, false);
    await Future<void>.delayed(const Duration(milliseconds: 12));
  }

  void _scroll(int dy, int dx) {
    if (dy != 0) {
      final int clicks = dy.abs() >= 120 ? dy ~/ 120 : (dy > 0 ? 1 : -1);
      _mouseEvent(0x0800, 0, 0, _u32(clicks * 120), 0);
    }
    if (dx != 0) {
      final int clicks = dx.abs() >= 120 ? dx ~/ 120 : (dx > 0 ? 1 : -1);
      _mouseEvent(0x01000, 0, 0, _u32(clicks * 120), 0);
    }
  }

  Future<bool> _drag(Map<String, dynamic> args) async {
    final double x1 = _number(args['x1'] ?? args['x']);
    final double y1 = _number(args['y1'] ?? args['y']);
    final double x2 = _number(args['x2']);
    final double y2 = _number(args['y2']);
    _move(x1, y1);
    final String button = '${args['button'] ?? 'left'}';
    _mouseButton(button, true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      _move(x2, y2);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    } finally {
      _mouseButton(button, false);
    }
    return true;
  }

  int? _vk(String key) {
    final String name = key.toLowerCase();
    final int? named = _vkKeys[name];
    if (named != null) return named;
    if (name.length == 1) {
      final int code = name.codeUnitAt(0);
      if (code >= 97 && code <= 122) return code - 32;
      if (code >= 48 && code <= 57) return code;
      final int scanned = _vkKeyScan(code) & 0xFF;
      if (scanned != 0xFF && scanned != 0) return scanned;
    }
    return null;
  }

  void _keyDown(int vk) => _keybdEvent(vk, 0, 0, 0);

  void _keyUp(int vk) => _keybdEvent(vk, 0, 2, 0);

  Future<bool> _keyTap(String key) async {
    if (key.isEmpty) return false;
    final int? vk = _vk(key);
    if (vk == null) return false;
    _keyDown(vk);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    } finally {
      _keyUp(vk);
    }
    return true;
  }

  Future<bool> _keyCombo(Object? rawKeys) async {
    if (rawKeys is! List) return false;
    final List<int> vks = <int>[];
    for (final dynamic item in rawKeys) {
      final int? vk = _vk('$item');
      if (vk != null) vks.add(vk);
    }
    if (vks.isEmpty) return false;
    int released = 0;
    try {
      for (final int vk in vks) {
        _keyDown(vk);
        released++;
      }
      await Future<void>.delayed(const Duration(milliseconds: 15));
    } finally {
      for (int i = released - 1; i >= 0; i--) {
        _keyUp(vks[i]);
      }
    }
    return true;
  }

  Future<bool> _typeText(String text) async {
    if (text.isEmpty) return true;
    if (!_setClipboard(text)) {
      throw StateError('Could not open the Windows clipboard for typing');
    }
    await _keyCombo(<dynamic>['ctrl', 'v']);
    return true;
  }

  bool _setClipboard(String text) {
    if (_openClipboard(nullptr) == 0) return false;
    try {
      if (_emptyClipboard() == 0) return false;
      final Uint16List units = Uint16List.fromList(<int>[...text.codeUnits, 0]);
      final Pointer<Void> handle = _globalAlloc(0x0042, units.length * 2);
      if (handle == nullptr) return false;
      final Pointer<Void> memory = _globalLock(handle);
      if (memory == nullptr) {
        _globalFree(handle);
        return false;
      }
      try {
        memory.cast<Uint16>().asTypedList(units.length).setAll(0, units);
      } finally {
        _globalUnlock(handle);
      }
      if (_setClipboardData(13, handle) == nullptr) {
        _globalFree(handle);
        return false;
      }
      return true;
    } finally {
      _closeClipboard();
    }
  }

  Future<String> _runPowerShell(String script, {Duration timeout = const Duration(seconds: 8)}) async {
    final ProcessResult result = await Process.run(
      'powershell.exe',
      <String>[
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-EncodedCommand',
        _encodePowerShell(script),
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(timeout);
    final String output = '${result.stdout ?? ''}'.trim();
    if (result.exitCode != 0) {
      final String error = '${result.stderr ?? ''}'.trim();
      throw StateError(error.isEmpty ? (output.isEmpty ? 'Windows command failed' : output) : error.split('\n').first.trim());
    }
    return output;
  }

  String _encodePowerShell(String script) {
    final List<int> units = script.codeUnits;
    final Uint8List bytes = Uint8List(units.length * 2);
    final ByteData data = ByteData.sublistView(bytes);
    for (int i = 0; i < units.length; i++) {
      data.setUint16(i * 2, units[i], Endian.little);
    }
    return base64.encode(bytes);
  }

  Future<void> _brightness(String command, int value) async {
    final int clamped = value.clamp(0, 100).toInt();
    final String valueLine = command == 'up' || command == 'down'
        ? '''\$current = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness | Select-Object -First 1
if (-not \$current) { throw 'No adjustable display brightness' }
\$value = [Math]::Min(100, [Math]::Max(0, [int]\$current.CurrentBrightness + $clamped))'''
        : '\$value = $clamped';
    final String script = '''
\$ErrorActionPreference = 'Stop'
$valueLine
\$methods = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods
if (-not \$methods) { throw 'No adjustable display brightness' }
foreach (\$method in \$methods) {
  \$null = Invoke-CimMethod -InputObject \$method -MethodName WmiSetBrightness -Arguments @{ Timeout = [uint32]1; Brightness = [byte]\$value }
}
Write-Output \$value
''';
    await _runPowerShell(script);
  }

  Future<String> _screenshot() async {
    const String script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
try {
  $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $directory = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'CamBoard'
  New-Item -ItemType Directory -Force -Path $directory | Out-Null
  $path = Join-Path $directory ('camboard-shot-' + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + '.png')
  $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  Write-Output $path
} finally {
  $graphics.Dispose()
  $bitmap.Dispose()
}
''';
    return _runPowerShell(script, timeout: const Duration(seconds: 12));
  }

  Future<bool> _launch(String app) async {
    final String base = app.trim().split(RegExp(r'[\\/]')).last.toLowerCase();
    if (base.isEmpty || !_allowlist.contains(base)) {
      throw ArgumentError('App is not allowlisted');
    }
    String executable;
    switch (base) {
      case 'notepad':
        executable = 'notepad.exe';
        break;
      case 'calculator':
      case 'calc':
        executable = 'calc.exe';
        break;
      case 'code':
        executable = 'code';
        break;
      default:
        executable = base;
        break;
    }
    await Process.start(executable, <String>[], mode: ProcessStartMode.detached, runInShell: true);
    return true;
  }
}
