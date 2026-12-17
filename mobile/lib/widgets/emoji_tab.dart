import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView, FrameTiming;

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/crash_reporter.dart';
import '../core/keyboard_watch.dart';
import '../theme/brand.dart';

/// The emoji tab of the message-box panel: categories on top, one long grid that scrolls through
/// all of them (the category bar follows the scroll), and a delete key.
///
/// "Recently used" is the first section. It stays as it was when the panel opened, so tapping the
/// same emoji several times quickly always hits that emoji (a list that re-sorted on every tap put
/// another emoji under the finger). It is refreshed the next time the panel opens.
class EmojiTab extends StatefulWidget {
  const EmojiTab({super.key, required this.controller, required this.bottomSpace, required this.deleteBottom, this.onTyping});
  final TextEditingController controller;

  /// An emoji went into the box (the chat shows "typing…" to the other side).
  final VoidCallback? onTyping;

  /// Room kept free under the grid (the floating tabs, the phone's own bar).
  final double bottomSpace;

  /// Where the delete key sits, from the bottom.
  final double deleteBottom;

  @override
  State<EmojiTab> createState() => _EmojiTabState();

  /// Gets the emoji list ready ahead of time (when a chat opens), so the panel shows at once.
  static void warmUp() => _EmojiTabState._loading ??= _EmojiTabState._load();

  /// Tests: use the whole emoji list without asking the phone.
  @visibleForTesting
  static void useAllEmoji() => _EmojiTabState._sets = defaultEmojiSet;
}

class _Section {
  _Section(this.icon, this.title, this.emoji);
  final IconData icon;
  final String title;
  final List<String> emoji;
}

class _EmojiTabState extends State<EmojiTab> {
  static const _key = 'emoji_recent_v2';
  static const _headerH = 32.0;
  static const _pad = 8.0;
  static List<String>? _saved; // shared by every chat in this app session
  static List<CategoryEmoji>? _sets; // the emoji this phone can draw
  static Future<void>? _loading;

  static const _meta = <Category, (IconData, String)>{
    Category.SMILEYS: (Icons.emoji_emotions_outlined, 'Smileys & people'),
    Category.ANIMALS: (Icons.pets_outlined, 'Animals & nature'),
    Category.FOODS: (Icons.lunch_dining_outlined, 'Food & drink'),
    Category.ACTIVITIES: (Icons.sports_soccer_outlined, 'Activities'),
    Category.TRAVEL: (Icons.directions_car_outlined, 'Travel & places'),
    Category.OBJECTS: (Icons.lightbulb_outline_rounded, 'Objects'),
    Category.SYMBOLS: (Icons.emoji_symbols_outlined, 'Symbols'),
    Category.FLAGS: (Icons.flag_outlined, 'Flags'),
  };

  final _scroll = ScrollController();
  final _active = ValueNotifier<int>(0);
  List<String> _recent = const [];
  List<double> _offsets = const [];
  Timer? _repeat;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_follow);
    if (_saved != null) {
      _recent = List.of(_saved!.take(32));
    } else {
      SharedPreferences.getInstance().then((p) {
        _saved ??= p.getStringList(_key) ?? <String>[];
        if (mounted) setState(() => _recent = List.of(_saved!.take(32)));
      });
    }
    if (_sets == null) {
      (_loading ??= _load()).then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _repeat?.cancel();
    _scroll.dispose();
    _active.dispose();
    super.dispose();
  }

  /// Leaves out emoji this phone can't draw yet (older Android versions show empty boxes for them).
  static Future<void> _load() async {
    var sets = defaultEmojiSet;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        const ch = MethodChannel('emoji_picker_flutter');
        final out = <CategoryEmoji>[];
        for (final c in sets) {
          final ok = await ch.invokeListMethod<bool>('getSupportedEmojis', {'source': [for (final e in c.emoji) e.emoji]});
          if (ok == null || ok.length != c.emoji.length) {
            out.add(c);
          } else {
            out.add(CategoryEmoji(c.category, [for (var i = 0; i < c.emoji.length; i++) if (ok[i]) c.emoji[i]]));
          }
        }
        sets = out;
      } catch (_) {}
    }
    _sets = sets;
  }

  List<_Section> _sections() {
    final out = <_Section>[
      if (_recent.isNotEmpty) _Section(Icons.schedule_rounded, 'Recently used', _recent),
    ];
    for (final c in _sets ?? const <CategoryEmoji>[]) {
      final m = _meta[c.category];
      if (m == null || c.emoji.isEmpty) continue;
      out.add(_Section(m.$1, m.$2, [for (final e in c.emoji) e.emoji]));
    }
    return out;
  }

  void _follow() {
    final y = _scroll.offset + 4;
    var i = 0;
    for (var k = 0; k < _offsets.length; k++) {
      if (_offsets[k] <= y) i = k;
    }
    if (_active.value != i) _active.value = i;
  }

  void _goTo(int i) {
    if (i >= _offsets.length || !_scroll.hasClients) return;
    final to = math.min(_offsets[i], _scroll.position.maxScrollExtent);
    _active.value = i;
    if ((to - _scroll.offset).abs() > 2500) {
      _scroll.jumpTo(to);
    } else {
      _scroll.animateTo(to, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    }
  }

  /// Emoji by name ("heart", "laugh", "fire"…), in a sheet with its own box (the keyboard is needed
  /// to type, and it would cover the panel). Tapping one puts it in the message, the sheet stays.
  Future<void> _search() async {
    final all = <(String, String)>[
      for (final c in _sets ?? defaultEmojiSet)
        for (final e in c.emoji) (e.emoji, e.name.toLowerCase()),
    ];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _EmojiSearch(all: all, onPick: _insert),
    );
    // back to the emoji panel: the message box got its focus back when the sheet closed, which
    // brought the keyboard up over the open panel
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusManager.instance.primaryFocus?.unfocus();
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    });
  }

  void _remember(String e) {
    final list = [e, ...(_saved ?? const <String>[]).where((x) => x != e)].take(40).toList();
    _saved = list;
    SharedPreferences.getInstance().then((p) => p.setStringList(_key, list));
  }

  TextSelection _sel(TextEditingValue v) {
    final s = v.selection;
    if (!s.isValid) return TextSelection.collapsed(offset: v.text.length);
    return TextSelection(baseOffset: s.start.clamp(0, v.text.length), extentOffset: s.end.clamp(0, v.text.length));
  }

  void _insert(String e) {
    final c = widget.controller;
    final v = c.value;
    final sel = _sel(v);
    final text = v.text.replaceRange(sel.start, sel.end, e);
    if (text.length > 4096) return;
    c.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: sel.start + e.length));
    _remember(e);
    widget.onTyping?.call();
  }

  /// Deletes the character (or the whole emoji) before the cursor, or the selected text.
  void _backspace() {
    final c = widget.controller;
    final v = c.value;
    final sel = _sel(v);
    if (!sel.isCollapsed) {
      c.value = TextEditingValue(text: v.text.replaceRange(sel.start, sel.end, ''), selection: TextSelection.collapsed(offset: sel.start));
      return;
    }
    if (sel.start == 0) return;
    final before = v.text.substring(0, sel.start).characters.skipLast(1).toString();
    c.value = TextEditingValue(text: before + v.text.substring(sel.start), selection: TextSelection.collapsed(offset: before.length));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sections = _sections();
    return LayoutBuilder(builder: (context, box) {
      final cols = ((box.maxWidth - _pad * 2) / 44).floor().clamp(7, 14);
      final cell = (box.maxWidth - _pad * 2) / cols;
      // where each section starts, for the category bar
      final offsets = <double>[];
      var y = 0.0;
      for (final s in sections) {
        offsets.add(y);
        y += _headerH + (s.emoji.length / cols).ceil() * cell;
      }
      _offsets = offsets;
      final emojiStyle = TextStyle(fontSize: (cell * 0.66).clamp(24.0, 34.0), height: 1.0); // drawn like emoji in messages
      final headStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Brand.muted);

      Widget grid(List<String> list) => SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisExtent: cell),
            delegate: SliverChildBuilderDelegate(
              (_, i) => _EmojiCell(emoji: list[i], style: emojiStyle, onTap: () => _insert(list[i])),
              childCount: list.length,
              addAutomaticKeepAlives: false,
            ),
          );

      return Column(children: [
        // the categories
        SizedBox(
          height: 46,
          child: ValueListenableBuilder<int>(
            valueListenable: _active,
            builder: (_, active, __) => ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
              children: [
                // search by name
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: InkResponse(
                    radius: 20,
                    onTap: _search,
                    child: SizedBox(width: 38, height: 38, child: Icon(Icons.search_rounded, size: 23, color: Brand.muted)),
                  ),
                ),
                for (var i = 0; i < sections.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: InkResponse(
                      radius: 20,
                      onTap: () => _goTo(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i == active ? Brand.primary.withValues(alpha: dark ? 0.24 : 0.12) : Colors.transparent,
                        ),
                        child: Icon(sections[i].icon, size: 22, color: i == active ? Brand.primary : Brand.muted),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Stack(children: [
            if (_sets == null)
              const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)))
            else
              CustomScrollView(
                controller: _scroll,
                slivers: [
                  for (final s in sections) ...[
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: _headerH,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                          child: Text(s.title, style: headStyle),
                        ),
                      ),
                    ),
                    SliverPadding(padding: const EdgeInsets.symmetric(horizontal: _pad), sliver: grid(s.emoji)),
                  ],
                  SliverToBoxAdapter(child: SizedBox(height: widget.bottomSpace)),
                ],
              ),
            // the delete key (hold it to keep deleting)
            Positioned(
              right: 12,
              bottom: widget.deleteBottom,
              child: GestureDetector(
                onLongPressStart: (_) {
                  HapticFeedback.selectionClick();
                  _repeat?.cancel();
                  _repeat = Timer.periodic(const Duration(milliseconds: 70), (_) => _backspace());
                },
                onLongPressEnd: (_) => _repeat?.cancel(),
                onLongPressCancel: () => _repeat?.cancel(),
                child: Material(
                  color: dark ? const Color(0xFF262B45) : Colors.white,
                  elevation: 4,
                  shadowColor: Colors.black.withValues(alpha: 0.25),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: _backspace,
                    child: SizedBox(
                      width: 46,
                      height: 46,
                      child: Icon(Icons.backspace_outlined, size: 21, color: dark ? Colors.white70 : const Color(0xFF4A5068)),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ]);
    });
  }
}

class _EmojiCell extends StatelessWidget {
  const _EmojiCell({required this.emoji, required this.style, required this.onTap});
  final String emoji;
  final TextStyle style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: 24,
      child: Center(child: Text(emoji, style: style, textScaler: TextScaler.noScaling)),
    );
  }
}

/// Holds the space under the message box: the phone's own bottom bar, the keyboard, or the emoji
/// panel. The panel takes the keyboard's height and fills exactly the space the keyboard leaves
/// while it slides in or out, so the message box doesn't drop and jump back when switching.
class KeyboardPanelSlot extends StatefulWidget {
  const KeyboardPanelSlot({super.key, required this.open, required this.toKeyboard, required this.builder});

  /// The panel is wanted.
  final bool open;

  /// The panel was closed to open the keyboard: keep its space until the keyboard is up.
  final bool toKeyboard;

  /// Builds the panel: its full height, and the part of it at the bottom behind the phone's bar.
  final Widget Function(double height, double bottomSafe) builder;

  // Compute in Flutter coordinates and account for space already taken by
  // the navigation bar or by a parent below this slot. Never retain a peak.
  static double settledHeight({
    required double keyboardTop,
    required double surfaceBottom,
    required double scale,
    required double spaceBelow,
  }) => math.max(0.0, (keyboardTop - surfaceBottom) / scale - spaceBelow);

  static final _wanted = ValueNotifier<int>(0);

  /// The keyboard is about to open (the box was tapped). Some phones don't move the app along with
  /// the keyboard as it slides up — they move it once at the end, so the box sat under the keyboard
  /// for a moment. So the box goes up at once by the keyboard's (remembered) height and the keyboard
  /// slides into that space.
  static void expectKeyboard() => _wanted.value++;

  @override
  State<KeyboardPanelSlot> createState() => _KeyboardPanelSlotState();
}

class _KeyboardPanelSlotState extends State<KeyboardPanelSlot> with WidgetsBindingObserver {
  static const _prefKey = 'keyboard_height_v1';
  static double _keyboardH = 0; // the last full keyboard height (kept between app starts)
  static bool _loaded = false;
  double _peak = 0; // highest the keyboard got this time it was open
  bool _holding = false;
  DateTime _holdUntil = DateTime(0);
  bool _waiting = false; // space kept for a keyboard that is on its way
  Timer? _waitEnd;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    KeyboardPanelSlot._wanted.addListener(_onWanted);
    KeyboardWatch.start();
    KeyboardWatch.height.addListener(_onNative);
    KeyboardWatch.settled.addListener(_onNative); // the slide ended: settle on Android's final number
    KeyboardWatch.onEvent = (kind, h, nav) {
      // Android's own number when the keyboard stops: the emoji panel takes exactly this height
      // (from the screen's edge, as the panel shows with nothing under it)
      if (kind == 'end' && h > 150 && (h - _keyboardH).abs() > 0.5) {
        _keyboardH = h;
        _save(h);
      }
      final t = _trace;
      if (t != null) _traceLines.add('${t.elapsedMilliseconds}ms android $kind ${h.toStringAsFixed(0)} (buttons bar ${nav.toStringAsFixed(0)}, app ends ${KeyboardWatch.viewBottom.toStringAsFixed(0)} above the edge)');
    };
    if (!_loaded) {
      _loaded = true;
      SharedPreferences.getInstance().then((p) {
        final h = p.getDouble(_prefKey) ?? 0;
        if (_keyboardH < 150 && h > 150) _keyboardH = h;
        _tracesSent ??= p.getInt(_traceKey) ?? 0;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    KeyboardPanelSlot._wanted.removeListener(_onWanted);
    KeyboardWatch.height.removeListener(_onNative);
    KeyboardWatch.settled.removeListener(_onNative);
    if (_trace != null) SchedulerBinding.instance.removeTimingsCallback(_onFrames);
    _waitEnd?.cancel();
    super.dispose();
  }

  // ---- keyboard timing report: how this phone moves the app while the keyboard opens (the first 3
  // times only, to Admin → App crashes as "Keyboard timing", not a crash). It shows whether the phone
  // slides the app along with the keyboard and how long the app's frames take meanwhile.
  static const _traceKey = 'keyboard_trace_sent_v8';
  static int? _tracesSent;
  Stopwatch? _trace;
  final _traceLines = <String>[];
  final _frames = <FrameTiming>[];

  void _startTrace() {
    if (_trace != null || (_tracesSent ?? 0) >= 3) return;
    final v = View.of(context);
    _trace = Stopwatch()..start();
    _traceLines
      ..clear()
      ..add('tap: insets=${_insets(v).toStringAsFixed(0)} safe=${(v.viewPadding.bottom / v.devicePixelRatio).toStringAsFixed(0)} '
          'remembered=${_keyboardH.toStringAsFixed(0)} screen=${(v.physicalSize.height / v.devicePixelRatio).toStringAsFixed(0)} dpr=${v.devicePixelRatio}');
    _frames.clear();
    SchedulerBinding.instance.addTimingsCallback(_onFrames);
    Timer(const Duration(milliseconds: 1500), _endTrace);
  }

  void _onFrames(List<FrameTiming> t) => _frames.addAll(t);

  void _traceMetric(double insets) {
    final t = _trace;
    if (t == null) return;
    _traceLines.add('${t.elapsedMilliseconds}ms insets=${insets.toStringAsFixed(0)} used=${KeyboardWatch.corrected(insets).toStringAsFixed(0)}'
        ' gap=${KeyboardWatch.gap?.toStringAsFixed(0) ?? '-'}${_waiting ? ' (space kept)' : ''}');
  }

  void _endTrace() {
    final t = _trace;
    if (t == null) return;
    _trace = null;
    SchedulerBinding.instance.removeTimingsCallback(_onFrames);
    final build = _frames.map((f) => f.buildDuration.inMilliseconds).fold<int>(0, math.max);
    final raster = _frames.map((f) => f.rasterDuration.inMilliseconds).fold<int>(0, math.max);
    final slow = _frames.where((f) => f.totalSpan.inMilliseconds > 20).length;
    _traceLines.add('frames=${_frames.length} slow(>20ms)=$slow max build=${build}ms max raster=${raster}ms');
    if (_placement != null) _traceLines.add(_placement!);
    final n = (_tracesSent ?? 0) + 1;
    _tracesSent = n;
    SharedPreferences.getInstance().then((p) => p.setInt(_traceKey, n));
    CrashReporter.note('Keyboard timing (diagnostic, not a crash) #$n', _traceLines.join('\n'));
  }

  // ---- checking the box's real place once the keyboard stops: the slot sits right under the box,
  // so its top is where the box ends. It should end exactly where Android says the keyboard starts.
  String? _placement;
  static int _placementSent = 0;
  double? _aligned;
  bool _checkPending = false;

  void _checkPlacementSoon() {
    if (_checkPending) return;
    _checkPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPending = false;
      _checkPlacement();
    });
  }

  void _checkPlacement() {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false || widget.open || _holding || _waiting) return;
    if (KeyboardWatch.height.value == null || KeyboardWatch.moving) return;
    final kb = KeyboardWatch.ime - KeyboardWatch.viewBottom; // keyboard top above the view's edge
    if (kb < 150) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final v = View.of(context);
    final flutterH = v.physicalSize.height / v.devicePixelRatio;
    final slot = box.size.height;
    final top = box.localToGlobal(Offset.zero).dy; // the slot's top = the message box's bottom, in the app
    // on the phone's screen: Android says where the app's surface really is (it can be moved or
    // shrunk while the keyboard is up — then the app's own numbers alone look right but aren't)
    final sh = KeyboardWatch.screenH, vt = KeyboardWatch.viewTop, vh = KeyboardWatch.viewH;
    final onScreen = sh > 0 && vh > 0;
    final boxEnds = onScreen ? sh - (vt + top * (vh / flutterH)) : flutterH - top;
    final kbTop = onScreen ? KeyboardWatch.ime : kb; // Android's keyboard top above the screen's edge
    final err = boxEnds - kbTop;
    _placement = 'box ends ${boxEnds.toStringAsFixed(1)} above the screen edge, keyboard top ${kbTop.toStringAsFixed(1)}, '
        'slot ${slot.toStringAsFixed(1)}, fix ${KeyboardWatch.fix.toStringAsFixed(1)} · app surface top ${vt.toStringAsFixed(1)} '
        'height ${vh.toStringAsFixed(1)} (app thinks ${flutterH.toStringAsFixed(1)}), screen ${sh.toStringAsFixed(1)}';
    if (err.abs() > 1.5 && err.abs() < 120 && slot > 0 && onScreen && flutterH > 0) {
      final target = KeyboardPanelSlot.settledHeight(
        keyboardTop: kbTop, surfaceBottom: sh - vt - vh,
        scale: vh / flutterH, spaceBelow: flutterH - top - slot,
      );
      if (target < 100 || (target - slot).abs() > 120 || (_aligned != null && (_aligned! - target).abs() < 1)) return;
      setState(() => _aligned = target);
      _placement = '$_placement → off by ${err.toStringAsFixed(1)}, corrected';
      if (_placementSent < 2) {
        _placementSent++;
        CrashReporter.note('Keyboard placement (diagnostic, not a crash)', _placement!);
      }
    }
  }

  void _onNative() {
    if (!mounted) return;
    _aligned = null;
    if (!KeyboardWatch.moving) _checkPlacementSoon();
    _track(_kbTop(View.of(context)));
    setState(() {});
  }

  /// The keyboard's top above the screen's bottom edge: Android's number where we have it (it counts
  /// the system buttons bar under the keyboard, Flutter's doesn't on some phones), else Flutter's.
  double _kbTop(FlutterView v) {
    final raw = _raw(v);
    final flutterIns = _insets(v);
    final native = KeyboardWatch.height.value;
    if (native == null) return flutterIns;
    final safe = v.viewPadding.bottom / v.devicePixelRatio;
    KeyboardWatch.measure(raw);
    // While Flutter's number moves it comes with each frame; Android's comes a moment before or
    // after the frame, so following it made the box lag a frame now and then (a small judder).
    // So: Flutter's number plus what it is short of on this phone (learnt), and Android's only
    // while Flutter hasn't moved yet (phones that move the app at the end of the slide).
    // Android's number is from the screen's edge; the app's view may end above it (see viewBottom)
    final nativeIn = math.max(0.0, native + safe - KeyboardWatch.viewBottom);
    if (raw > 0) return KeyboardWatch.gap != null ? flutterIns : math.max(flutterIns, nativeIn);
    return native > 0 ? nativeIn : 0;
  }

  /// Remembers how tall the keyboard gets (the emoji panel takes that height).
  void _track(double top) {
    if (KeyboardWatch.height.value != null) return; // Android tells it (onEvent 'end')
    // kept from the screen's edge: the emoji panel is shown with the app's view reaching the edge
    if (top > 150) _peak = math.max(_peak, top + KeyboardWatch.viewBottom);
    if (top < 50 && _peak > 0) {
      if ((_peak - _keyboardH).abs() > 1) _save(_peak);
      _keyboardH = _peak;
      _peak = 0;
    }
  }

  void _onWanted() {
    if (mounted && !widget.open) _startTrace();
    // with Android's own report the box already moves the moment the keyboard starts
    if (!mounted || widget.open || _holding || _keyboardH < 150 || KeyboardWatch.height.value != null) return;
    if (_insets(View.of(context)) > 50) return; // it's already up
    _waiting = true;
    _endWaitIn(const Duration(milliseconds: 900)); // no keyboard came (a hardware one…): let go
    setState(() {});
  }

  void _endWaitIn(Duration d) {
    _waitEnd?.cancel();
    _waitEnd = Timer(d, () {
      if (mounted && _waiting) setState(() => _waiting = false);
    });
  }

  static void _save(double h) {
    SharedPreferences.getInstance().then((p) => p.setDouble(_prefKey, h));
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final insets = _raw(View.of(context));
    _aligned = null;
    _traceMetric(insets);
    _track(_kbTop(View.of(context)));
    // the keyboard is coming in: once it stops moving, the kept space isn't needed any more
    if (_waiting && insets > 150) _endWaitIn(const Duration(milliseconds: 120));
    setState(() {}); // only this slot redraws
  }

  @override
  void didUpdateWidget(covariant KeyboardPanelSlot old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) _aligned = null;
    if (old.open && !widget.open && widget.toKeyboard) {
      _holding = true;
      _holdUntil = DateTime.now().add(const Duration(milliseconds: 650));
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted && _holding && DateTime.now().isAfter(_holdUntil)) setState(() => _holding = false);
      });
    } else if (widget.open) {
      _holding = false;
      _waiting = false;
    }
  }

  double _raw(FlutterView v) => v.viewInsets.bottom / v.devicePixelRatio;

  /// How far the app is already moved up by the keyboard (Flutter's number, made right for this
  /// phone — main.dart gives the whole app the same one).
  double _insets(FlutterView v) => KeyboardWatch.corrected(_raw(v));

  @override
  Widget build(BuildContext context) {
    final v = View.of(context);
    // Flutter's own keyboard height (the app is already moved up by this much) and Android's
    // (KeyboardWatch: on some phones Flutter's comes only once the keyboard has stopped)
    // The chat screen isn't resized by the keyboard (resizeToAvoidBottomInset off): this slot alone
    // makes the room under the box. Its height is the keyboard's top above the screen's edge — from
    // Android itself whenever it reports (every frame of the slide, and the final place), else
    // Flutter's number made right for this phone.
    const flutterIns = 0.0;
    final nativeOn = KeyboardWatch.height.value != null;
    final insets = nativeOn ? math.max(0.0, KeyboardWatch.ime - KeyboardWatch.viewBottom) : _kbTop(v);
    final safe = v.viewPadding.bottom / v.devicePixelRatio;
    // nothing kept or held once Android says the keyboard has stopped: exactly its height (or the
    // buttons bar when it's closed) — no leftover band, no box behind the keyboard
    if (!widget.open && nativeOn && !KeyboardWatch.moving) {
      _waiting = false;
      _holding = false;
      if (insets > 150) _checkPlacementSoon();
      return SizedBox(height: math.max(safe, insets > 150 ? (_aligned ?? insets) : insets));
    }
    final known = KeyboardWatch.height.value != null && _keyboardH > 150 ? _keyboardH : math.max(_keyboardH, _peak);
    // how far above the screen's bottom edge the message box should sit
    double above;
    if (_waiting && !widget.open && !_holding) {
      above = math.max(math.max(safe, insets), known); // an empty space the keyboard slides into
    } else if (!widget.open && !_holding) {
      above = math.max(safe, insets); // the phone's bottom bar, or the keyboard
    } else {
      final screenH = v.physicalSize.height / v.devicePixelRatio;
      final double panelH = (known > 150 ? known : screenH * 0.38 + safe).clamp(260.0, math.max(260.0, screenH * 0.55)).toDouble();
      if (!widget.open && panelH - insets <= safe) {
        _holding = false;
        return SizedBox(height: math.max(0.0, math.max(safe, insets) - flutterIns));
      }
      final double h = math.max(0.0, math.max(panelH, insets) - flutterIns);
      return SizedBox(
        height: h,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: panelH,
            maxHeight: panelH,
            child: widget.builder(panelH, safe),
          ),
        ),
      );
    }
    return SizedBox(height: math.max(0.0, above - flutterIns));
  }
}

class _EmojiSearch extends StatefulWidget {
  const _EmojiSearch({required this.all, required this.onPick});
  final List<(String, String)> all; // emoji, its name in lower case
  final void Function(String) onPick;

  @override
  State<_EmojiSearch> createState() => _EmojiSearchState();
}

class _EmojiSearchState extends State<_EmojiSearch> {
  final _q = TextEditingController();
  List<String> _found = const [];

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _run(String q) {
    final words = q.toLowerCase().trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) {
      setState(() => _found = const []);
      return;
    }
    final starts = <String>[];
    final inside = <String>[];
    for (final (e, name) in widget.all) {
      final parts = name.split(RegExp(r'[\s_:-]+'));
      if (!words.every((w) => parts.any((p) => p.startsWith(w)) || name.contains(w))) continue;
      // names that begin with what was typed come first
      (parts.isNotEmpty && parts.first.startsWith(words.first) ? starts : inside).add(e);
    }
    setState(() => _found = [...starts, ...inside].take(120).toList());
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.viewInsetsOf(context).bottom;
    final width = MediaQuery.sizeOf(context).width;
    final cols = ((width - 16) / 48).floor().clamp(6, 12);
    return Padding(
      padding: EdgeInsets.only(bottom: insets),
      child: SizedBox(
        height: 300,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _q,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _run,
              decoration: InputDecoration(
                hintText: 'Search emoji (heart, laugh, fire…)',
                prefixIcon: const Icon(Icons.search_rounded),
                isDense: true,
                filled: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
            ),
          ),
          Expanded(
            child: _q.text.trim().isEmpty
                ? Center(child: Text('Type a word to find an emoji', style: TextStyle(fontSize: 14, color: Brand.muted)))
                : _found.isEmpty
                    ? Center(child: Text('No emoji found', style: TextStyle(fontSize: 14, color: Brand.muted)))
                    : GridView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols),
                        itemCount: _found.length,
                        itemBuilder: (_, i) => InkResponse(
                          radius: 24,
                          onTap: () => widget.onPick(_found[i]),
                          child: Center(child: Text(_found[i], style: const TextStyle(fontSize: 28, height: 1.0), textScaler: TextScaler.noScaling)),
                        ),
                      ),
          ),
        ]),
      ),
    );
  }
}
