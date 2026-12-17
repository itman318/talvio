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
  static final gapN = ValueNotifier<double?>(null);
  static double? get gap => gapN.value;
  static set gap(double? v) => gapN.value = v;

  /// Flutter's keyboard height made right: plus what it is short of on this phone. The whole app
  /// uses this (main.dart), so every screen with a box at the bottom sits on the keyboard.
  ///
  /// Flutter's number isn't steady on some phones: the same open keyboard came as 288 (buttons bar
  /// left out) and, a moment later, as 328 (counted). A learnt gap added to the second gave a box
  /// floating a bar's height above the keyboard. So once the keyboard is still, Android's own number
  /// is used as it is (it is always right), and during a slide the result never goes past it.
  static double corrected(double raw) {
    if (raw <= 0) return 0;
    // the keyboard's top inside the app's own view (some phones shrink the view by the buttons bar)
    final target = math.max(0.0, _lastIme - _lastVb - fix);
    if (!_moving && target > 150) return target;
    final v = raw + (gap ?? 0) - fix;
    return math.max(0.0, _lastIme > 0 ? math.min(v, math.max(raw, target)) : v);
  }

  /// What the message box was seen off by, measured on the screen itself once the keyboard stops
  /// (KeyboardPanelSlot: where the box really ends vs. where Android says the keyboard starts).
  /// Whatever the reason a phone places it differently, the next frame puts it right — and the
  /// phone keeps the correction for next time.
  static double fix = 0;
  static const _fixKey = 'keyboard_fix_v1';
  static void addFix(double err) {
    fix = (fix + err).clamp(-120.0, 120.0).toDouble();
    SharedPreferences.getInstance().then((p) => p.setDouble(_fixKey, fix));
    settled.value++;
  }

  /// Ticks when a keyboard slide ends: screens that size themselves with [corrected] redraw then
  /// (Flutter may not send another frame of its own).
  static final settled = ValueNotifier<int>(0);
  static const _gapKey = 'keyboard_gap_v1';
  static bool _moving = false; // between Android's start and end of a keyboard slide
  static bool get moving => _moving;

  // ---- the slide in progress, as Android announced it: the box is placed where the keyboard is in
  // the same frame (a little ahead, for the frame Flutter shows next), not a frame behind it
  static _Slide? _slide;
  static const _lead = 16.0; // ms: Flutter's frame reaches the screen about one frame later
  /// The keyboard's top above the screen's edge right now (dp), while a slide is under way; null otherwise.
  /// Ticks when a keyboard slide begins.
  static final slide = ValueNotifier<int>(0);
  static double? get predicted => _moving && _slide != null && !_slide!.done ? _slide!.at(_lead) : null;
  /// Android's keyboard top above the screen's edge, buttons bar included (0 when closed).
  static double get ime => _lastIme;
  static double _lastIme = 0; // Android's last keyboard top
  static double _lastNav = 0; // and the buttons bar under it
  static double _lastVb = 0; // how far above the screen's bottom the app's own view ends
  static double get viewBottom => _lastVb;
  /// Where the app's drawing surface really is on the phone's screen (Android's numbers, dp):
  /// its top, its height, and the screen's height. 0 when unknown.
  static double viewTop = 0, viewH = 0, screenH = 0;

  /// What Flutter's keyboard height [flutterIns] is short of on this phone. Measured whenever the
  /// keyboard is still (Flutter's number can count the buttons bar or not depending on the screen —
  /// a sheet over the chat, for one); during a slide the last measured value is used, so the box
  /// moves with Flutter's per-frame number only.
  static double? measure(double flutterIns) {
    if (!_moving && flutterIns > 150 && _lastIme > 150) {
      // Flutter's number either counts the buttons bar or leaves it out: anything else is a moment
      // where one of the two numbers is on its way (ignored)
      final d = _lastIme - _lastVb - flutterIns;
      final double g;
      if ((d - _lastNav).abs() < 2) {
        g = _lastNav;
      } else if (d.abs() < 2) {
        g = 0;
      } else {
        return gap;
      }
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
    SharedPreferences.getInstance().then((p) {
      gap ??= p.getDouble(_gapKey);
      p.remove(_fixKey); // corrections from 1.1.563–566 aren't used any more
    });
    try {
      _sub = _ch.receiveBroadcastStream().listen(_on, onError: (_) {});
    } catch (_) {}
  }

  @visibleForTesting
  static void simulateInsets(Map<String, Object> event) => _on(event);

  static void _on(dynamic e) {
    if (e is! Map) return;
    final kind = '${e['e']}';
    final ime = (e['h'] as num?)?.toDouble() ?? 0;
    final nav = (e['nav'] as num?)?.toDouble() ?? 0;
    final h = math.max(0.0, ime - nav);
    final geometryChanged = _lastIme != ime || _lastVb != ((e['vb'] as num?)?.toDouble() ?? 0);
    final from = _lastIme;
    _lastIme = ime;
    _lastNav = nav;
    _lastVb = (e['vb'] as num?)?.toDouble() ?? 0;
    viewTop = (e['vt'] as num?)?.toDouble() ?? 0;
    viewH = (e['vh'] as num?)?.toDouble() ?? 0;
    screenH = (e['sh'] as num?)?.toDouble() ?? 0;
    onEvent?.call(kind, ime, nav);
    switch (kind) {
      case 'start':
        _moving = true;
        _slide = null;
        final dur = (e['dur'] as num?)?.toDouble() ?? 0;
        final curve = (e['curve'] as List?)?.whereType<num>().map((n) => n.toDouble()).toList();
        if (dur > 30 && curve != null && curve.length >= 2 && (ime - from).abs() > 1) {
          _slide = _Slide(from, ime, dur, curve);
        }
        slide.value++;
        _steps = false;
        _noSteps?.cancel();
        // if the phone sends no steps of the slide, go to where the keyboard will stop
        _noSteps = Timer(const Duration(milliseconds: 40), () {
          if (!_steps) height.value = h;
        });
        break;
      case 'progress':
        _steps = true;
        // the slide doesn't go the way Android announced (some keyboards drive it themselves):
        // follow its steps instead
        final s = _slide;
        if (s != null && s.checked < 3) {
          s.checked++;
          final was = s.at(0); // where it was predicted for the frame Android just drew
          if ((was - ime).abs() > 24) _slide = null;
        }
        final unchanged = height.value == h;
        height.value = h;
        // Navigation bar and view offsets can change while ime - nav is constant.
        if (unchanged && geometryChanged) settled.value++;
        break;
      case 'end':
        _noSteps?.cancel();
        _slide = null;
        height.value = h;
        _moving = false;
        settled.value++;
        break;
    }
  }
}


class _Slide {
  _Slide(this.from, this.to, this.dur, this.curve) : clock = (Stopwatch()..start());
  final double from, to, dur;
  final List<double> curve;
  final Stopwatch clock;
  int checked = 0;
  bool get done => clock.elapsedMilliseconds > dur + 120;

  /// The keyboard's place [leadMs] after now.
  double at(double leadMs) {
    final t = ((clock.elapsedMicroseconds / 1000 + leadMs) / dur).clamp(0.0, 1.0);
    final x = t * (curve.length - 1);
    final i = x.floor().clamp(0, curve.length - 2);
    final f = curve[i] + (curve[i + 1] - curve[i]) * (x - i);
    return from + (to - from) * f;
  }
}
