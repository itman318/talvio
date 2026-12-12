import 'package:flutter/material.dart';

/// Hushavia custom emoji ("Tali the Fox" faces). Each is one Private Use Area character
/// (U+E900 + index), so it takes exactly one character in text and in the input field.
/// Other apps / notifications show it as 🦊.
const taliNames = [
  'hello', 'love', 'laugh', 'thanks', 'like', 'wow', 'cry', 'angry', 'sleepy', 'cool',
  'party', 'think', 'coffee', 'kiss', 'shy', 'starstruck', 'gift', 'please', 'busy', 'king',
];

const _base = 0xE900;

String taliChar(int i) => String.fromCharCode(_base + i);
bool isTaliRune(int r) => r >= _base && r < _base + taliNames.length;
String taliAsset(int rune) => 'assets/emoji/tali/${taliNames[rune - _base]}.png';

final _taliRe = RegExp('[-]');
bool hasTali(String s) => _taliRe.hasMatch(s);

/// Replaces custom emoji with 🦊 (chat list previews, notifications, copy).
String taliToPlain(String s) => s.replaceAll(_taliRe, '🦊');

/// True when the text is just 1–3 custom emoji (shown big, without a bubble look).
bool isOnlyTali(String s) {
  final t = s.replaceAll(RegExp(r'\s'), '');
  if (t.isEmpty || t.runes.length > 3) return false;
  return t.runes.every(isTaliRune);
}

/// Splits [text] into spans, turning custom emoji into inline images sized to the text.
List<InlineSpan> taliSpans(String text, TextStyle? style, {double scale = 1.3}) {
  if (!hasTali(text)) return [TextSpan(text: text, style: style)];
  final size = (style?.fontSize ?? 15) * scale;
  final out = <InlineSpan>[];
  final buf = StringBuffer();
  for (final r in text.runes) {
    if (isTaliRune(r)) {
      if (buf.isNotEmpty) {
        out.add(TextSpan(text: buf.toString(), style: style));
        buf.clear();
      }
      out.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Image.asset(taliAsset(r), width: size, height: size, filterQuality: FilterQuality.medium),
      ));
    } else {
      buf.writeCharCode(r);
    }
  }
  if (buf.isNotEmpty) out.add(TextSpan(text: buf.toString(), style: style));
  return out;
}

/// The message field: shows custom emoji as pictures while typing.
class EmojiTextController extends TextEditingController {
  EmojiTextController({super.text});

  /// **bold**, _italic_, ~strike~, ++underline++, `code`, ||spoiler||, [text](link), "> " quotes and
  /// ``` code fences: what you see in the box is already formatted — the marks are kept (that's how
  /// the message is sent) but drawn invisible (a link's address and the quote / fence marks stay faint).
  static final _fmt = RegExp(r'(\*\*)([^\n]+?)(\*\*)|(\|\|)([^\n]+?)(\|\|)|(`)([^`\n]+?)(`)|(?<![\w~])(~)([^~\n]+?)(~)(?![\w~])|(?<![\w_\\])(_)([^_\n]+?)(_)(?![\w_])|(?<![\w+])(\+\+)(?=[^\s+])([^\n]*?[^\s+])(\+\+)(?![\w+])|(\[)([^\]\n]+)(\]\(https?://[^\s)]+\))');
  static bool _marked(String t) => _fmt.hasMatch(t) || t.startsWith('>') || t.contains('\n>') || t.contains('```');

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final hasFmt = _marked(text);
    if (!hasFmt && !hasTali(text)) return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    if (!hasFmt) return TextSpan(style: style, children: taliSpans(text, style, scale: 1.25));
    final base = style ?? const TextStyle();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hidden = base.copyWith(color: Colors.transparent, fontSize: 0.1, letterSpacing: 0);
    final faint = base.copyWith(color: (base.color ?? (dark ? Colors.white : Colors.black)).withValues(alpha: 0.35));
    final accent = dark ? const Color(0xFFB5A3FF) : const Color(0xFF5232E0);
    TextStyle deco(TextStyle st, TextDecoration d) =>
        st.copyWith(decoration: st.decoration == null || st.decoration == TextDecoration.none ? d : TextDecoration.combine([st.decoration!, d]));

    List<InlineSpan> inline(String t, TextStyle st) {
      final spans = <InlineSpan>[];
      var last = 0;
      for (final m in _fmt.allMatches(t)) {
        if (m.start > last) spans.add(TextSpan(text: t.substring(last, m.start), style: st));
        int g;
        for (g = 1; m[g] == null; g += 3) {}
        final open = m[g]!, body = m[g + 1]!, close = m[g + 2]!;
        spans.add(TextSpan(text: open, style: hidden));
        switch (g) {
          case 1:
            spans.addAll(inline(body, st.copyWith(fontWeight: FontWeight.w800)));
          case 4:
            spans.add(TextSpan(text: body, style: st.copyWith(backgroundColor: dark ? Colors.white24 : const Color(0x332B2F45))));
          case 7:
            spans.add(TextSpan(text: body, style: st.copyWith(fontFamily: 'monospace', backgroundColor: dark ? Colors.white12 : const Color(0x14000000))));
          case 10:
            spans.addAll(inline(body, deco(st, TextDecoration.lineThrough)));
          case 13:
            spans.addAll(inline(body, st.copyWith(fontStyle: FontStyle.italic)));
          case 16:
            spans.addAll(inline(body, deco(st, TextDecoration.underline)));
          default:
            spans.add(TextSpan(text: body, style: st.copyWith(color: accent, decoration: TextDecoration.underline, decorationColor: accent)));
        }
        spans.add(TextSpan(text: close, style: g == 19 ? faint.copyWith(fontSize: (base.fontSize ?? 16) * 0.7) : hidden));
        last = m.end;
      }
      if (last < t.length) spans.add(TextSpan(text: t.substring(last), style: st));
      return spans;
    }

    final spans = <InlineSpan>[];
    final lines = text.split('\n');
    var inCode = false;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (i > 0) spans.add(TextSpan(text: '\n', style: base));
      if (line.trimLeft().startsWith('```')) {
        spans.add(TextSpan(text: line, style: faint));
        inCode = !inCode;
      } else if (inCode) {
        spans.add(TextSpan(text: line, style: base.copyWith(fontFamily: 'monospace')));
      } else if (line.startsWith('>')) {
        final cut = line.startsWith('> ') ? 2 : 1;
        spans.add(TextSpan(text: line.substring(0, cut), style: faint.copyWith(color: accent)));
        spans.addAll(inline(line.substring(cut), base.copyWith(color: accent.withValues(alpha: 0.95))));
      } else {
        spans.addAll(inline(line, base));
      }
    }
    return TextSpan(style: base, children: spans);
  }

  /// Inserts [s] at the cursor (or at the end).
  void insert(String s) {
    final sel = selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    value = TextEditingValue(
      text: text.replaceRange(start, end, s),
      selection: TextSelection.collapsed(offset: start + s.length),
    );
  }
}

/// Row of Tali emoji above the normal emoji keyboard.
class TaliEmojiStrip extends StatelessWidget {
  const TaliEmojiStrip({super.key, required this.onPick});
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 54,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: taliNames.length,
        itemBuilder: (_, i) => InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => onPick(taliChar(i)),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Image.asset('assets/emoji/tali/${taliNames[i]}.png', width: 40, height: 40),
          ),
        ),
      ),
    );
  }
}
