import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_windows/webview_windows.dart';

import 'updater.dart';

const String _siteUrl = 'https://camboard.chrif.net/';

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
  final WebviewController _webview = WebviewController();
  bool _ready = false;
  String? _error;
  String? _updateMessage;
  UpdateResult? _pendingUpdate;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    _initWebView();
    Future<void>.delayed(const Duration(milliseconds: 700), _checkForUpdates);
  }

  @override
  void dispose() {
    _webview.dispose();
    super.dispose();
  }

  Future<void> _initWebView() async {
    try {
      await _webview.initialize();
      await _webview.setBackgroundColor(Colors.white);
      await _webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await _webview.loadUrl(_siteUrl);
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
    final host = Uri.tryParse(url)?.host.toLowerCase();
    if (host != 'camboard.chrif.net' && host != 'www.camboard.chrif.net') {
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
    try {
      await UpdateManager.restartAndApply();
    } catch (error) {
      if (!mounted) return;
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
              FilledButton(onPressed: _restartForUpdate, child: const Text('Restart & update')),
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
