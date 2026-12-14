import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The keyboard as Android itself reports it (see MainActivity: the same system Telegram uses).
///
/// Flutter's own number was wrong on some phones in two ways: it came only once the keyboard had
/// finished sliding, and on phones with the three system buttons it left out the buttons bar under
/// the keyboard (the app is drawn behind that bar), so the message box stayed that much too low —
/// partly under the keyboard. Android tells us the keyboard's real top, the moment it starts to
/// open and at every step of its slide.
class KeyboardWatch {
  KeyboardWatch._();

  static const _ch = EventChannel('hushavia/keyboard');

  /// The keyboard's height above the system buttons bar (logical pixels); 0 when it's closed;
  /// null until Android has told us anything (older Android, other platforms).
  static final height = ValueNotifier<double?>(null);

  /// Each event, for the keyboard timing report.
  static void Function(String kind, double h, double nav)? onEvent;

  static StreamSubscription<dynamic>? _sub;
  static Timer? _noSteps;
  static bool _steps = false;

  static void start() {
    if (_sub != null || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      _sub = _ch.receiveBroadcastStream().listen(_on, onError: (_) {});
    } catch (_) {}
  }

  static void _on(dynamic e) {
    if (e is! Map) return;
    final kind = '${e['e']}';
    final ime = (e['h'] as num?)?.toDouble() ?? 0;
    final nav = (e['nav'] as num?)?.toDouble() ?? 0;
    final h = math.max(0.0, ime - nav);
    onEvent?.call(kind, ime, nav);
    switch (kind) {
      case 'start':
        _steps = false;
        _noSteps?.cancel();
        // if the phone sends no steps of the slide, go to where the keyboard will stop
        _noSteps = Timer(const Duration(milliseconds: 40), () {
          if (!_steps) height.value = h;
        });
        break;
      case 'progress':
        _steps = true;
        height.value = h;
        break;
      case 'end':
        _noSteps?.cancel();
        height.value = h;
        break;
    }
  }
}
