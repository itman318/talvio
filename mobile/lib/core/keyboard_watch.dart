import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  /// How much Flutter's keyboard height is short of the keyboard's real top on this phone (the
  /// buttons bar under the keyboard, on phones where Flutter leaves it out); learnt when the keyboard
  /// stops, kept between app starts. Null until known.
  static double? gap;
  static const _gapKey = 'keyboard_gap_v1';
  static bool _moving = false; // between Android's start and end of a keyboard slide
  static double _lastIme = 0; // Android's last keyboard top

  /// What Flutter's keyboard height [flutterIns] is short of on this phone. Measured whenever the
  /// keyboard is still (Flutter's number can count the buttons bar or not depending on the screen —
  /// a sheet over the chat, for one); during a slide the last measured value is used, so the box
  /// moves with Flutter's per-frame number only.
  static double? gapFor(double flutterIns) {
    if (!_moving && flutterIns > 150 && _lastIme > 150) {
      final g = (_lastIme - flutterIns).clamp(0.0, 80.0).toDouble();
      if (gap == null || (g - gap!).abs() > 0.5) {
        gap = g;
        SharedPreferences.getInstance().then((p) => p.setDouble(_gapKey, g));
      }
    }
    return gap;
  }

  static StreamSubscription<dynamic>? _sub;
  static Timer? _noSteps;
  static bool _steps = false;

  static void start() {
    if (_sub != null || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    SharedPreferences.getInstance().then((p) => gap ??= p.getDouble(_gapKey));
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
    _lastIme = ime;
    onEvent?.call(kind, ime, nav);
    switch (kind) {
      case 'start':
        _moving = true;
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
        _moving = false;
        break;
    }
  }
}
