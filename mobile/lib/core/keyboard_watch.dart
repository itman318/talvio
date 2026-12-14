import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The keyboard as Android itself reports it (see MainActivity: the same system Telegram uses).
///
/// On some phones Flutter learns the keyboard's height only once it has finished sliding up, so the
/// message box sat under the keyboard for a moment. Android tells us more: the moment the keyboard
/// starts to open, where it will stop, and then every step of its slide. [height] is that value
/// while the keyboard is moving (and a little after); null when Flutter's own value is enough.
class KeyboardWatch {
  KeyboardWatch._();

  static const _ch = EventChannel('hushavia/keyboard');
  static const _deltaKey = 'keyboard_native_delta_v1';

  /// The keyboard's height (logical pixels, as Flutter counts it) while it is moving; null at rest.
  static final height = ValueNotifier<double?>(null);

  /// Each event, for the keyboard timing report.
  static void Function(String kind, double h)? onEvent;

  static StreamSubscription<dynamic>? _sub;
  static double _delta = 0; // Android's number minus Flutter's for the same keyboard (some phones count the bottom bar in)
  static Timer? _settle;
  static Timer? _noSteps;
  static bool _steps = false;

  static void start() {
    if (_sub != null || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    SharedPreferences.getInstance().then((p) => _delta = p.getDouble(_deltaKey) ?? 0);
    try {
      _sub = _ch.receiveBroadcastStream().listen(_on, onError: (_) {});
    } catch (_) {}
  }

  static double _flutterInsets() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return 0;
    final v = views.first;
    return v.viewInsets.bottom / v.devicePixelRatio;
  }

  static void _on(dynamic e) {
    if (e is! Map) return;
    final kind = '${e['e']}';
    final raw = (e['h'] as num?)?.toDouble() ?? 0;
    final h = math.max(0.0, raw - (raw > 0 ? _delta : 0));
    onEvent?.call(kind, raw);
    _settle?.cancel();
    switch (kind) {
      case 'start':
        _steps = false;
        _noSteps?.cancel();
        if (h > 0) {
          // opening: if the phone sends no steps of the slide, go to where it will stop at once
          _noSteps = Timer(const Duration(milliseconds: 40), () {
            if (!_steps) height.value = h;
          });
        } else {
          height.value = null; // closing: Flutter's own value follows it down
        }
        break;
      case 'progress':
        _steps = true;
        if (height.value != null || h > _flutterInsets()) height.value = h;
        break;
      case 'end':
        _noSteps?.cancel();
        if (height.value != null) height.value = h;
        // once Flutter has caught up, its own value is enough again (and tells us the difference)
        _settle = Timer(const Duration(milliseconds: 400), () {
          final f = _flutterInsets();
          if (raw > 150 && f > 150) {
            final d = (raw - f).clamp(-80.0, 80.0).toDouble();
            if ((d - _delta).abs() > 0.5) {
              _delta = d;
              SharedPreferences.getInstance().then((p) => p.setDouble(_deltaKey, d));
            }
          }
          height.value = null;
        });
        break;
    }
  }
}
