import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/brand.dart';

/// The emoji tab of the message-box panel: categories on top, one long grid that scrolls through
/// all of them (the category bar follows the scroll), and a delete key.
///
/// "Recently used" is the first section. It stays as it was when the panel opened, so tapping the
/// same emoji several times quickly always hits that emoji (a list that re-sorted on every tap put
/// another emoji under the finger). It is refreshed the next time the panel opens.
class EmojiTab extends StatefulWidget {
  const EmojiTab({super.key, required this.controller, required this.bottomSpace, required this.deleteBottom});
  final TextEditingController controller;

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

  static final _wanted = ValueNotifier<int>(0);

  /// The keyboard is about to open (the box was tapped). Some phones don't move the app along with
  /// the keyboard as it slides up — they move it once at the end, so the box sat under the keyboard
  /// for a moment. On those phones (learnt from how the keyboard opened before) the box goes up at
  /// once by the keyboard's (remembered) height and the keyboard slides into that space. Phones that
  /// move the app along with the keyboard frame by frame don't get this: there the box already
  /// follows the keyboard, and jumping ahead of it only made the box hop up and settle back.
  static void expectKeyboard() => _wanted.value++;

  @override
  State<KeyboardPanelSlot> createState() => _KeyboardPanelSlotState();
}

class _KeyboardPanelSlotState extends State<KeyboardPanelSlot> with WidgetsBindingObserver {
  static const _prefKey = 'keyboard_height_v1';
  static const _jumpKey = 'keyboard_jumps_v1';
  static double _keyboardH = 0; // the last full keyboard height (kept between app starts)
  /// This phone moves the app only once the keyboard is fully up (null: not seen yet).
  static bool? _jumps;
  static bool _loaded = false;
  double _peak = 0; // highest the keyboard got this time it was open
  double _last = 0; // the keyboard's height at the previous change
  double _first = 0; // its first height above zero this time it opened
  bool _holding = false;
  DateTime _holdUntil = DateTime(0);
  bool _waiting = false; // space kept for a keyboard that is on its way
  Timer? _waitEnd;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    KeyboardPanelSlot._wanted.addListener(_onWanted);
    if (!_loaded) {
      _loaded = true;
      SharedPreferences.getInstance().then((p) {
        final h = p.getDouble(_prefKey) ?? 0;
        if (_keyboardH < 150 && h > 150) _keyboardH = h;
        _jumps ??= p.getBool(_jumpKey);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    KeyboardPanelSlot._wanted.removeListener(_onWanted);
    _waitEnd?.cancel();
    super.dispose();
  }

  void _onWanted() {
    if (!mounted || widget.open || _holding || _keyboardH < 150 || _jumps != true) return;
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
    final insets = _insets(View.of(context));
    if (_last < 1 && insets >= 1) _first = insets; // the keyboard starts to come up
    _last = insets;
    if (insets > 150) _peak = math.max(_peak, insets);
    if (insets == 0 && _peak > 0) {
      if ((_peak - _keyboardH).abs() > 1) _save(_peak);
      _keyboardH = _peak;
      // its first step was (nearly) the whole keyboard: this phone doesn't slide the app along
      final jumps = _first >= _peak * 0.8;
      if (jumps != _jumps) {
        _jumps = jumps;
        SharedPreferences.getInstance().then((p) => p.setBool(_jumpKey, jumps));
      }
      _peak = 0;
      _first = 0;
    }
    // the keyboard is up (it came in one step on these phones): the kept space isn't needed any more.
    // Letting go in this same frame means the box never sits too high or too low for a moment when
    // the keyboard turns out a little taller or shorter than the remembered one.
    if (_waiting && insets > 150) {
      if (insets >= math.max(_keyboardH, _peak) * 0.8) {
        _waitEnd?.cancel();
        _waiting = false;
      } else {
        _endWaitIn(const Duration(milliseconds: 120)); // still sliding after all: let go once it stops
      }
    }
    setState(() {}); // only this slot redraws
  }

  @override
  void didUpdateWidget(covariant KeyboardPanelSlot old) {
    super.didUpdateWidget(old);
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

  double _insets(FlutterView v) => v.viewInsets.bottom / v.devicePixelRatio;

  @override
  Widget build(BuildContext context) {
    final v = View.of(context);
    final insets = _insets(v);
    final safe = v.viewPadding.bottom / v.devicePixelRatio;
    // nothing open: just keep clear of the phone's bottom bar (the keyboard covers it when it's up)
    final idle = SizedBox(height: math.max(0.0, safe - insets));
    final known = math.max(_keyboardH, _peak);
    if (_waiting && !widget.open && !_holding) {
      // an empty space the keyboard slides into (the box is already where it will end up)
      return SizedBox(height: math.max(math.max(0.0, safe - insets), known - insets));
    }
    if (!widget.open && !_holding) return idle;
    final screenH = v.physicalSize.height / v.devicePixelRatio;
    final double panelH = (known > 150 ? known : screenH * 0.38 + safe).clamp(260.0, math.max(260.0, screenH * 0.55)).toDouble();
    // the space the keyboard doesn't cover yet
    final double reserve = (panelH - insets).clamp(0.0, panelH).toDouble();
    if (!widget.open && reserve <= safe) {
      _holding = false;
      return idle;
    }
    return SizedBox(
      height: reserve,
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
}
