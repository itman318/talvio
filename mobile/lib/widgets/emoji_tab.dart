import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/brand.dart';
import 'emoji_bar.dart';

/// The emoji tab of the message-box panel.
///
/// Recently used emoji sit in one row on top and stay where they are while the panel is open, so
/// tapping the same emoji several times quickly always hits that emoji (a list that re-sorts on
/// every tap put another emoji under the finger). The row is refreshed the next time the panel opens.
/// The picker itself is built once and kept, so typing or the screen redrawing doesn't reload it.
class EmojiTab extends StatefulWidget {
  const EmojiTab({super.key, required this.controller, required this.background, required this.columns});
  final TextEditingController controller;
  final Color background;
  final int columns;

  @override
  State<EmojiTab> createState() => _EmojiTabState();
}

class _EmojiTabState extends State<EmojiTab> {
  static const _key = 'emoji_recent_v2';
  static const _rowH = 46.0;
  static List<String>? _saved; // shared by every chat in this app session

  List<String> _row = const []; // what the row shows (frozen while the panel is open)
  Widget? _picker;
  String _pickerKey = '';

  @override
  void initState() {
    super.initState();
    if (_saved != null) {
      _row = _saved!.take(widget.columns).toList();
    } else {
      SharedPreferences.getInstance().then((p) {
        _saved ??= p.getStringList(_key) ?? <String>[];
        if (mounted) setState(() => _row = _saved!.take(widget.columns).toList());
      });
    }
  }

  void _remember(String e) {
    final list = [e, ...(_saved ?? const <String>[]).where((x) => x != e)].take(40).toList();
    _saved = list;
    SharedPreferences.getInstance().then((p) => p.setStringList(_key, list));
  }

  void _insert(String e) {
    final c = widget.controller;
    final v = c.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final start = math.min(sel.start, sel.end).clamp(0, v.text.length);
    final end = math.max(sel.start, sel.end).clamp(0, v.text.length);
    final text = v.text.replaceRange(start, end, e);
    if (text.length > 4096) return;
    c.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: start + e.length));
    _remember(e);
  }

  Widget _buildPicker(double height) => EmojiPicker(
        textEditingController: widget.controller,
        onEmojiSelected: (_, emoji) => _remember(emoji.emoji),
        onBackspacePressed: () {}, // the picker deletes from the box itself; this keeps its ⌫ button on
        config: Config(
          height: height,
          checkPlatformCompatibility: true,
          emojiViewConfig: EmojiViewConfig(
            backgroundColor: widget.background,
            columns: widget.columns,
            emojiSizeMax: 32,
            verticalSpacing: 4,
            horizontalSpacing: 2,
            buttonMode: ButtonMode.MATERIAL,
            gridPadding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          ),
          categoryViewConfig: CategoryViewConfig(
            // our own row above keeps recent emoji still; the picker's own "recent" tab re-sorted on every tap
            recentTabBehavior: RecentTabBehavior.NONE,
            initCategory: Category.SMILEYS,
            backgroundColor: widget.background,
            indicatorColor: Brand.primary,
            iconColorSelected: Brand.primary,
            iconColor: Brand.muted,
            dividerColor: Colors.transparent,
            extraTab: CategoryExtraTab.BACKSPACE,
            backspaceColor: Brand.muted,
            customCategoryView: (config, state, tab, page) => PremiumEmojiCategoryBar(config, state, tab, page),
          ),
          skinToneConfig: SkinToneConfig(dialogBackgroundColor: widget.background, indicatorColor: Brand.muted),
          bottomActionBarConfig: BottomActionBarConfig(
            enabled: false,
            showBackspaceButton: false,
            backgroundColor: widget.background,
            buttonColor: widget.background,
            buttonIconColor: Brand.muted,
          ),
          searchViewConfig: SearchViewConfig(backgroundColor: widget.background, buttonIconColor: Brand.muted),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final row = _row;
      final pickerH = math.max(120.0, box.maxHeight - (row.isEmpty ? 0 : _rowH));
      final key = '${pickerH.round()}|${widget.background.hashCode}|${widget.columns}';
      if (_picker == null || key != _pickerKey) {
        _pickerKey = key;
        _picker = _buildPicker(pickerH);
      }
      return Column(mainAxisSize: MainAxisSize.min, children: [
        if (row.isNotEmpty)
          SizedBox(
            key: const ValueKey('recent'),
            height: _rowH,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(children: [
                for (final e in row)
                  Expanded(
                    child: InkResponse(
                      radius: 22,
                      onTap: () => _insert(e),
                      child: Center(child: Text(e, style: const TextStyle(fontSize: 27))),
                    ),
                  ),
                for (var i = row.length; i < widget.columns; i++) const Expanded(child: SizedBox()),
              ]),
            ),
          ),
        SizedBox(key: const ValueKey('picker'), height: pickerH, child: _picker),
      ]);
    });
  }
}

/// Keeps the message box at the same height while switching between the keyboard and the
/// emoji panel (it used to drop down and jump back up): the panel takes the keyboard's height and
/// fills exactly the space the keyboard leaves while it slides in or out.
class KeyboardPanelSlot extends StatefulWidget {
  const KeyboardPanelSlot({super.key, required this.open, required this.toKeyboard, required this.builder});

  /// The panel is wanted.
  final bool open;

  /// The panel was closed to open the keyboard: keep its space until the keyboard is up.
  final bool toKeyboard;
  final Widget Function(double height) builder;

  @override
  State<KeyboardPanelSlot> createState() => _KeyboardPanelSlotState();
}

class _KeyboardPanelSlotState extends State<KeyboardPanelSlot> with WidgetsBindingObserver {
  static double _keyboardH = 0; // the last full keyboard height, for the whole app
  double _peak = 0; // highest the keyboard got this time it was open
  bool _holding = false;
  DateTime _holdUntil = DateTime(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final insets = _insets(View.of(context));
    if (insets > 150) _peak = math.max(_peak, insets);
    if (insets == 0 && _peak > 0) {
      _keyboardH = _peak;
      _peak = 0;
    }
    if (widget.open || _holding) setState(() {});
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
    }
  }

  double _insets(FlutterView v) => v.viewInsets.bottom / v.devicePixelRatio;

  @override
  Widget build(BuildContext context) {
    if (!widget.open && !_holding) return const SizedBox.shrink();
    final v = View.of(context);
    final insets = _insets(v);
    final safe = v.viewPadding.bottom / v.devicePixelRatio;
    final screenH = v.physicalSize.height / v.devicePixelRatio;
    final known = math.max(_keyboardH, _peak);
    final double panelH = (known > 150 ? known - safe : screenH * 0.36).clamp(240.0, math.max(240.0, screenH * 0.5)).toDouble();
    // the space the keyboard doesn't cover yet
    final double reserve = (safe + panelH - math.max(insets, safe)).clamp(0.0, panelH).toDouble();
    if (!widget.open && reserve < 1) {
      _holding = false;
      return const SizedBox.shrink();
    }
    return SizedBox(
      height: reserve,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: panelH,
          maxHeight: panelH,
          child: widget.builder(panelH),
        ),
      ),
    );
  }
}
