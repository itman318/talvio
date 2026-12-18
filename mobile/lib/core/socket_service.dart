import 'dart:io' as dartio;
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config.dart';
import 'api_client.dart';
import 'crash_reporter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Thin wrapper around Socket.IO: authenticates with the current access token,
/// refreshes it on auth errors, and exposes events as a broadcast stream.
class SocketService {
  SocketService(this.api);

  final ApiClient api;
  io.Socket? _socket;
  final _events = StreamController<SocketEvent>.broadcast();
  final _connected = StreamController<bool>.broadcast();
  bool isConnected = false;
  bool _wantConnected = false;

  Stream<SocketEvent> get events => _events.stream;
  Stream<bool> get connectionChanges => _connected.stream;

  static const _serverEvents = [
    'message:new',
    'message:edited',
    'message:played',
    'vc:update',
    'vc:speaking',
    'vc:signal',
    'security:alert',
    'bookmarks:changed',
    'message:deleted',
    'receipt:read',
    'receipt:delivered',
    'chat:updated',
    'chat:cleared',
    'notice:new',
    'chat:removed',
    'typing',
    'presence',
    'user:updated',
    'message:reactions',
    'message:poll',
    'support:updated',
    'session:revoked',
    'session:new',
    'draft:updated',
    'call:incoming',
    'call:accepted',
    'call:signal',
    'call:ended',
    'secret:request',
    'secret:accepted',
    'secret:taken',
    'secret:closed',
    'secret:message',
    'secret:delivered',
    'secret:read',
    'secret:typing',
    'secret:deleted',
    'secret:notify',
    'bot:callback_answer',
    'payment:updated',
  ];

  bool get wanted => _wantConnected;
  int _recheck = 0;
  StreamSubscription<List<ConnectivityResult>>? _netSub;
  Future<void>? _verifying;

  /// Is the connection really alive? A socket can look connected for ~35 s after the phone switched
  /// Wi-Fi/mobile data or slept (until the server's ping is missed) — messages don't arrive then.
  Future<bool> probe({Duration timeout = const Duration(milliseconds: 2500)}) async {
    if (_socket == null || !isConnected) return false;
    try {
      await request('hb', const {}, timeout: timeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Checks the connection and, if it is dead, starts a fresh one right away (instead of waiting
  /// for it to time out). One check at a time.
  Future<void> verify({Duration timeout = const Duration(milliseconds: 2500)}) {
    if (!_wantConnected) return Future.value();
    return _verifying ??= () async {
      try {
        if (!isConnected) {
          ensureConnected();
        } else if (!await probe(timeout: timeout)) {
          if (_wantConnected) connect();
        }
      } finally {
        _verifying = null;
      }
    }();
  }

  /// The phone changed network (or got one back): check the connection at once.
  void _watchNetwork() {
    _netSub ??= Connectivity().onConnectivityChanged.listen((r) {
      if (!_wantConnected || r.every((x) => x == ConnectivityResult.none)) return;
      // give the new network a moment to come up, then check
      Future.delayed(const Duration(milliseconds: 600), verify);
    });
  }

  void connect() {
    _wantConnected = true;
    _watchNetwork();
    final token = api.accessToken;
    if (token == null) return;
    _socket?.dispose();
    // tells the server in the handshake if the app is hidden, so a background reconnect doesn't show "online"
    final auth = <String, dynamic>{'token': token, 'active': _foreground};
    _auth = auth;
    final s = io.io(
      AppConfig.serverUrl,
      io.OptionBuilder()
          .setTransports(['websocket'])
          // a fresh HttpClient per connection, so a proxy switched on/off in Settings applies right away
          // ignore: deprecated_member_use
          .setHttpClientAdapter(_FreshClientAdapter())
          .setAuth(auth)
          // a brand-new connection every time: a cached one would keep the token of an earlier (logged-out) session
          .enableForceNew()
          .disableAutoConnect()
          .enableReconnection()
          // back quickly after a network switch (default waits 1–5 s between tries)
          .setReconnectionDelay(300)
          .setReconnectionDelayMax(3000)
          // a try that hangs (a stale network right after the phone wakes) is given up after 7 s and
          // tried again, instead of 15–20 s of "Connecting…"
          .setTimeout(7000)
          .build(),
    );
    s.onConnect((_) {
      if (!_wantConnected || s != _socket) return;
      _setConnected(true);
      _recheck = 0;
      if (!_foreground) s.emit('app:state', {'active': false}); // reconnected while hidden: keep pushes coming
    });
    s.onDisconnect((_) {
      if (s == _socket) _setConnected(false);
    });
    s.onConnectError((err) async {
      if (!_wantConnected || s != _socket) return;
      _setConnected(false);
      final text = '$err';
      if (text.contains('invalid_token')) {
        // Access token expired while offline → refresh, then reconnect with the new token.
        try {
          await api.refreshTokens();
        } catch (_) {
          return;
        }
        if (_wantConnected && s == _socket) connect();
      } else if (text.contains('session_revoked') || text.contains('account_banned') || text.contains('account_deleted')) {
        // Double-check with the server before logging out: the socket may have tried a token from before a re-login.
        if (s != _socket || token != api.accessToken) {
          if (_wantConnected && s == _socket) connect();
          return;
        }
        try {
          await api.get('/me');
          if (_wantConnected && s == _socket && _recheck++ < 3) connect(); // the session is fine
        } catch (e) {
          if (_wantConnected && s == _socket && token == api.accessToken &&
              e is ApiException && (e.status == 401 || e.status == 403)) {
            _events.add(SocketEvent('session:revoked', {'reason': text}));
          }
        }
      }
    });
    for (final name in _serverEvents) {
      s.on(name, (data) {
        if (s == _socket && data is Map) _events.add(SocketEvent(name, Map<String, dynamic>.from(data)));
      });
    }
    _socket = s;
    _startWatch(s);
    s.connect();
  }

  // ---- how long connecting takes on real phones (a diagnostic, sent at most 3 times): when it is
  // slow, which step was slow and what went wrong on the way
  final _connWatch = Stopwatch();
  final List<String> _connLog = [];

  void _startWatch(io.Socket s) {
    _connWatch
      ..reset()
      ..start();
    _connLog
      ..clear()
      ..add('0ms ${_foreground ? 'on screen' : 'hidden'}');
    s.onConnectError((e) => _connLog.add('${_connWatch.elapsedMilliseconds}ms error ${'$e'.split('\n').first}'));
    s.onReconnectAttempt((n) => _connLog.add('${_connWatch.elapsedMilliseconds}ms try $n'));
    s.onConnect((_) {
      if (!_connWatch.isRunning) return;
      _connWatch.stop();
      final ms = _connWatch.elapsedMilliseconds;
      if (ms > 2500) unawaited(_reportSlow(ms, List.of(_connLog)));
    });
  }

  static Future<void> _reportSlow(int ms, List<String> log) async {
    try {
      final p = await SharedPreferences.getInstance();
      const key = 'connect_trace_v2'; // new key: three more reports, now with hidden / on-screen steps
      final n = p.getInt(key) ?? 0;
      if (n >= 3) return;
      await p.setInt(key, n + 1);
      final net = (await Connectivity().checkConnectivity()).map((r) => r.name).join('+');
      await CrashReporter.note('Slow connecting (diagnostic, not a crash)', 'connected after ${ms}ms · network=$net\n${log.join('\n')}');
    } catch (_) {}
  }

  /// Back on screen: wake the existing connection instead of tearing it down and starting over
  /// (a rebuild on every app open showed "Connecting…" each time). An expired token is handled
  /// by the connect-error handler (refresh, then reconnect).
  void ensureConnected() {
    _wantConnected = true;
    final s = _socket;
    if (s == null) {
      connect();
    } else if (!isConnected) {
      s.connect();
    }
  }

  /// Called after a token refresh. The token is only checked during the handshake,
  /// so a live connection keeps working; a dropped one is rebuilt with the new token.
  void updateToken(String token) {
    if (_wantConnected && !isConnected) connect();
  }

  void disconnect() {
    _wantConnected = false;
    _netSub?.cancel();
    _netSub = null;
    _socket?.dispose();
    _socket = null;
    _setConnected(false);
  }

  void _setConnected(bool v) {
    if (isConnected == v) return;
    isConnected = v;
    _connected.add(v);
  }

  bool _foreground = true;
  Map<String, dynamic>? _auth;

  /// Tells the server whether the app is on screen; while it's hidden, messages also arrive as notifications.
  void setForeground(bool on) {
    // a slow "connecting" while the app was hidden is the phone pausing it, not the network: note it
    if (_connWatch.isRunning && on != _foreground) _connLog.add('${_connWatch.elapsedMilliseconds}ms ${on ? 'back on screen' : 'hidden'}');
    _foreground = on;
    _auth?['active'] = on; // used again by automatic reconnects
    emit('app:state', {'active': on});
  }

  void emit(String event, Map<String, dynamic> data) {
    if (isConnected) _socket?.emit(event, data);
  }

  /// Emits with an acknowledgement; throws ApiException-like error map on failure.
  Future<Map<String, dynamic>> request(String event, Map<String, dynamic> data, {Duration timeout = const Duration(seconds: 20)}) {
    final s = _socket;
    if (s == null || !isConnected) {
      return Future.error(ApiException(0, 'network', 'Not connected'));
    }
    final c = Completer<Map<String, dynamic>>();
    s.emitWithAck(event, data, ack: (resp) {
      if (c.isCompleted) return;
      final m = resp is Map ? Map<String, dynamic>.from(resp) : <String, dynamic>{};
      if (m['ok'] == true) {
        c.complete(m);
      } else {
        final code = m['error'] as String? ?? 'error';
        // Older servers send only the error code in acknowledgements.
        final status = m['status'] as int? ?? switch (code) {
          'server_error' => 500,
          'rate_limited' => 429,
          _ => 400,
        };
        c.completeError(ApiException(status, code, (m['message'] ?? 'Something went wrong') as String, m));
      }
    });
    return c.future.timeout(timeout, onTimeout: () => throw ApiException(0, 'network', 'The server did not respond'));
  }
}

class SocketEvent {
  final String name;
  final Map<String, dynamic> data;
  SocketEvent(this.name, this.data);
}


/// dart:io caches one HttpClient for all WebSockets (made at the first connection), which would keep using the
/// old proxy setting. This opens each connection with a new client, so the current proxy is used.
class _FreshClientAdapter implements io.HttpClientAdapter {
  @override
  Future<dynamic> connect(String uri, {Map<String, dynamic>? headers}) => dartio.WebSocket.connect(
        uri,
        headers: headers,
        customClient: dartio.HttpClient()..connectionTimeout = const Duration(seconds: 6),
      );
}
