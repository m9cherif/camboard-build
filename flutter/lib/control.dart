import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Bridges pen gestures to full host control through the CamBoard Python agent.
class DeviceBridge {
  DeviceBridge();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  int _seq = 0;
  final Map<int, Completer<dynamic>> _pending = <int, Completer<dynamic>>{};

  bool get connected => _channel != null;
  String status = 'offline';
  String deviceLabel = '';

  final StreamController<String> _statusController = StreamController<String>.broadcast();
  Stream<String> get statusStream => _statusController.stream;

  void _emit(String message) {
    status = message;
    if (!_statusController.isClosed) _statusController.add(message);
  }

  Future<void> connect(String url, String token) async {
    disconnect();
    _emit('connecting');
    try {
      final channel = WebSocketChannel.connect(Uri.parse(url));
      await channel.ready.timeout(const Duration(seconds: 6));
      _channel = channel;
      _subscription = channel.stream.listen(_onMessage, onDone: () => _emit('offline'), onError: (_) => _emit('error'));
      _sendRaw(<String, dynamic>{'type': 'hello', 'token': token, 'client': 'flutter'});
    } catch (error) {
      _emit('error');
      rethrow;
    }
  }

  void disconnect() {
    _subscription?.cancel();
    _subscription = null;
    _channel?.sink.close();
    _channel = null;
    _emit('offline');
  }

  void _onMessage(dynamic message) {
    final Map<String, dynamic> data = jsonDecode(message as String) as Map<String, dynamic>;
    switch (data['type']) {
      case 'welcome':
        final device = data['device'] as Map<String, dynamic>? ?? <String, dynamic>{};
        deviceLabel = '${device['host'] ?? 'device'}';
        _emit('linked');
        break;
      case 'ack':
      case 'error':
        final id = data['id'] as int?;
        if (id != null && _pending.containsKey(id)) {
          final completer = _pending.remove(id)!;
          if (data['type'] == 'ack') {
            completer.complete(data['result']);
          } else {
            completer.completeError(data['message'] ?? 'command failed');
          }
        }
        break;
    }
  }

  void _sendRaw(Map<String, dynamic> payload) {
    _channel?.sink.add(jsonEncode(payload));
  }

  Future<dynamic> send(String action, [Map<String, dynamic> args = const <String, dynamic>{}]) {
    if (_channel == null) return Future<dynamic>.error('Bridge offline');
    final id = ++_seq;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    _sendRaw(<String, dynamic>{'type': 'cmd', 'id': id, 'action': action, 'args': args});
    return completer.future.timeout(const Duration(seconds: 6), onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('control timeout');
    });
  }

  Future<void> move(double x, double y) => send('pointer.move', <String, dynamic>{'x': x, 'y': y});
  Future<void> click({String button = 'left'}) => send('pointer.click', <String, dynamic>{'button': button});
  Future<void> scroll(int dy) => send('pointer.scroll', <String, dynamic>{'dy': dy});
  Future<void> typeText(String text) => send('key.type', <String, dynamic>{'text': text});
  Future<void> media(String command) => send('media.$command');
  Future<void> volume(String command) => send('volume.$command');
  Future<void> brightness(String command) => send('brightness.$command');
  Future<void> screenshot() => send('screenshot');
  Future<void> lock() => send('lock');
  Future<void> launch(String app) => send('launch', <String, dynamic>{'app': app});

  void dispose() {
    disconnect();
    _statusController.close();
  }
}
