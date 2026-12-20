import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:webview_windows/webview_windows.dart';

import 'device_bridge.dart';
import 'updater.dart';

const bool _offlineBuild = bool.fromEnvironment('CAMBOARD_OFFLINE', defaultValue: true);
const String _remoteSiteUrl = 'https://camboard.chrif.net/';
const String _offlineHost = 'camboard.local';
const String _desktopBridgeScript = '''
window.__camboardDesktop = true;
''';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CamBoardApp());
}

class CamBoardApp extends StatelessWidget {
  const CamBoardApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CamBoard',
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF2457D6),
          scaffoldBackgroundColor: Colors.white,
        ),
        home: const CamBoardWebPage(),
      );
}

class CamBoardWebPage extends StatefulWidget {
  const CamBoardWebPage({super.key});

  @override
  State<CamBoardWebPage> createState() => _CamBoardWebPageState();
}

class _CamBoardWebPageState extends State<CamBoardWebPage> {
  static const MethodChannel _windowChannel = MethodChannel('camboard/window');

  final WebviewController _webview = WebviewController();
  late final NativeControlBridge _nativeBridge = NativeControlBridge(_postNativeMessage);
  StreamSubscription<String>? _urlSubscription;
  StreamSubscription<dynamic>? _messageSubscription;
  String _currentUrl = '';
  bool _ready = false;
  String? _error;
  String? _updateMessage;
  UpdateResult? _pendingUpdate;
  bool _checkingUpdate = false;
  bool _restartingUpdate = false;

  @override
  void initState() {
    super.initState();
    _initWebView();
    if (!_offlineBuild) {
      Future<void>.delayed(const Duration(milliseconds: 700), _checkForUpdates);
    }
  }

  @override
  void dispose() {
    _urlSubscription?.cancel();
    _messageSubscription?.cancel();
    _webview.dispose();
    super.dispose();
  }

  bool _isTrustedHost(String? host) {
    final String normalized = (host ?? '').toLowerCase();
    return normalized == _offlineHost ||
        normalized == 'camboard.chrif.net' ||
        normalized == 'www.camboard.chrif.net';
  }

  bool _isTrustedUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && _isTrustedHost(uri.host);
  }

  Map<String, dynamic>? _messageMap(dynamic message) {
    try {
      final dynamic decoded = message is String ? jsonDecode(message) : message;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Future<void> _postNativeMessage(Map<String, dynamic> message) async {
    await _webview.postWebMessage(jsonEncode(message));
  }

  Future<void> _restoreWindow() async {
    try {
      await _windowChannel.invokeMethod<void>('restore');
    } catch (_) {}
  }

  void _onWebMessage(dynamic message) {
    if (!_isTrustedUrl(_currentUrl)) return;
    final Map<String, dynamic>? map = _messageMap(message);
    if (map != null && map['type'] == 'window') {
      if (map['action'] == 'restore') unawaited(_restoreWindow());
      return;
    }
    unawaited(_nativeBridge.handle(message));
  }

  Directory? _findWebRoot() {
    final List<String> candidates = <String>[
      p.join(File(Platform.resolvedExecutable).parent.path, 'webroot'),
      p.join(Directory.current.path, 'webroot'),
      Directory.current.path,
      p.normalize(p.join(Directory.current.path, '..')),
    ];
    for (final String candidate in candidates) {
      final String index = p.join(candidate, 'index.html');
      final String mainJs = p.join(candidate, 'web', 'js', 'main.js');
      if (File(index).existsSync() && File(mainJs).existsSync()) {
        return Directory(candidate);
      }
    }
    return null;
  }

  Future<void> _initWebView() async {
    try {
      await _webview.initialize();
      _urlSubscription = _webview.url.listen((String url) => _currentUrl = url);
      _messageSubscription = _webview.webMessage.listen(_onWebMessage);
      await _webview.addScriptToExecuteOnDocumentCreated(_desktopBridgeScript);
      await _webview.setBackgroundColor(Colors.white);
      await _webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      try {
        await _webview.clearCache();
      } catch (_) {}
      try {
        await _webview.setCacheDisabled(true);
      } catch (_) {}

      String baseUrl = _remoteSiteUrl;
      if (_offlineBuild) {
        final Directory? webRoot = _findWebRoot();
        if (webRoot == null) {
          throw StateError('Offline web files are missing. Reinstall CamBoard.');
        }
        await _webview.addVirtualHostNameMapping(
          _offlineHost,
          webRoot.path,
          WebviewHostResourceAccessKind.allow,
        );
        baseUrl = 'https://$_offlineHost/index.html';
      }

      final Map<String, String> query = <String, String>{
        'launch': DateTime.now().millisecondsSinceEpoch.toString(),
        if (_offlineBuild) 'offline': '1',
      };
      final Uri launchUrl = Uri.parse(baseUrl).replace(queryParameters: query);
      await _webview.loadUrl(launchUrl.toString());
      if (mounted) setState(() => _ready = true);
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = 'WebView2 could not start: ${error.message ?? error.code}');
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not open CamBoard: $error');
    }
  }

  Future<WebviewPermissionDecision> _onPermissionRequested(
    String url,
    WebviewPermissionKind kind,
    bool isUserInitiated,
  ) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || !_isTrustedHost(uri.host)) {
      return WebviewPermissionDecision.deny;
    }
    if (kind == WebviewPermissionKind.camera || kind == WebviewPermissionKind.microphone) {
      return WebviewPermissionDecision.allow;
    }
    return isUserInitiated ? WebviewPermissionDecision.allow : WebviewPermissionDecision.none;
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
              FilledButton(
                onPressed: _restartingUpdate ? null : _restartForUpdate,
                child: Text(_restartingUpdate ? 'Restarting…' : 'Restart & update'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _errorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 48, color: Color(0xFFE11D48)),
            const SizedBox(height: 16),
            const Text('CamBoard could not open', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(_error ?? 'Unknown error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            const SelectableText(
              'CamBoard uses Microsoft Edge WebView2. If it is missing, install the WebView2 Runtime from https://developer.microsoft.com/microsoft-edge/webview2/ and reopen the app.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: <Widget>[
          if (_updateMessage != null) _updateBanner() else const SizedBox.shrink(),
          Expanded(
            child: _error != null
                ? _errorView()
                : !_ready
                    ? const Center(child: CircularProgressIndicator())
                    : Webview(
                        _webview,
                        permissionRequested: _onPermissionRequested,
                      ),
          ),
        ],
      ),
    );
  }
}
