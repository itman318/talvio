import 'bot_invoice_sheet.dart';
import 'login_consent_sheet.dart';
import '../screens/global_search_screen.dart';
import 'dart:async';
import '../theme/chat_theme.dart';
import 'tali_emoji.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import '../state/chat_store.dart';
import '../core/prefs.dart';
import 'package:provider/provider.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';
import '../theme/brand.dart';
import '../core/chat_links.dart';
import '../screens/live_map_screen.dart';
import '../screens/calls_screen.dart' show callCodeFromLink, openCallLink;

/// Colours that follow light / dark mode for chat surfaces.
class ChatColors {
  ChatColors._(this.background, this.mine, this.other, this.bar, this.meta);

  final Color background;
  final Color mine;
  final Color other;
  final Color bar;
  final Color meta;

  static ChatColors of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final look = ChatThemeScope.maybeOf(context);
    // my bubbles take the theme's colour (light text); other people's sit on clean cards
    final d = (look ?? const ChatAppearance()).def;
    return dark
        ? ChatColors._(d.dark.first, d.mineDark.last, const Color(0xFF1B1F34), const Color(0xFF131628), Colors.white70)
        : ChatColors._(d.light.first, d.mine.last, Colors.white, Colors.white, const Color(0xFF636A82));
  }
}

final _mentionRe = RegExp(r'(@[A-Za-z][A-Za-z0-9_]{3,31}|@all\b)|(https?://\S+)|(#[\p{L}\p{N}_]{2,32})|((?<![\w/:.])/[A-Za-z][A-Za-z0-9_]{0,31}(?:@[A-Za-z][A-Za-z0-9_]{2,31})?(?![\w/]))', unicode: true);

/// Message text: formatting, highlighted @mentions / #tags, tappable links, Tali emoji, spoilers.
class MessageText extends StatefulWidget {
  const MessageText(this.text, {super.key, this.style, this.onCommand, this.trailing, this.preview = false});
  final String text;
  final TextStyle? style;

  /// Review renders the post's formatting and reveals spoilers without opening links.
  final bool preview;

  /// Added after the last word (the bubble keeps room there for the time and ticks).
  final InlineSpan? trailing;

  /// Bot commands (/start, /help@some_bot) become tappable and are sent again when tapped.
  final void Function(String command)? onCommand;

  @override
  State<MessageText> createState() => _MessageTextState();
}

class _MessageTextState extends State<MessageText> {
  final Set<int> _shown = {}; // spoilers revealed (by position)
  final List<TapGestureRecognizer> _taps = [];

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  TapGestureRecognizer _tap(VoidCallback f) {
    final r = TapGestureRecognizer()..onTap = f;
    _taps.add(r);
    return r;
  }

  List<InlineSpan> _linked(String text, TextStyle style, Color accent) {
    if (widget.preview) return taliSpans(text, style);
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _mentionRe.allMatches(text)) {
      if (m.start > last) spans.addAll(taliSpans(text.substring(last, m.start), style));
      final token = m.group(0)!;
      if (m.group(4) != null) {
        final send = widget.onCommand;
        spans.add(TextSpan(
          text: token,
          style: send == null ? style : style.copyWith(color: accent, fontWeight: FontWeight.w600),
          recognizer: send == null ? null : _tap(() => send(token)),
        ));
        last = m.end;
        continue;
      }
      if (m.group(2) != null) {
        spans.add(TextSpan(
          text: token,
          style: style.copyWith(color: accent, decoration: TextDecoration.underline, decorationColor: accent),
          recognizer: _tap(() {
            final call = callCodeFromLink(token);
            if (call != null) {
              openCallLink(context, call); // Hushavia call link: start the call right here
            } else if (parseChatLink(token) != null || invoiceIdFromLink(token) != null || loginRequestFromLink(token) != null) {
              openChatLink(context, token); // Hushavia group / channel link (or a bot's invoice): open it in the app
            } else {
              launchUrl(Uri.parse(token), mode: LaunchMode.externalApplication);
            }
          }),
        ));
      } else {
        // @mention or #hashtag: tap to search for it
        final isTag = token.startsWith('#');
        spans.add(TextSpan(
          text: token,
          style: style.copyWith(color: accent, fontWeight: FontWeight.w600),
          recognizer: token == '@all'
              ? null
              : _tap(() => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => GlobalSearchScreen(initialQuery: isTag ? token : token.substring(1), initialFilter: isTag ? 'messages' : 'all')),
                  )),
        ));
      }
      last = m.end;
    }
    if (last < text.length) spans.addAll(taliSpans(text.substring(last), style));
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final base = widget.style ?? DefaultTextStyle.of(context).style;
    if (isOnlyTali(text)) {
      // 1–3 Tali emoji alone: show them big
      return Text.rich(TextSpan(children: taliSpans(text.trim(), base.copyWith(fontSize: 44), scale: 1.0)));
    }
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
    final accent = Theme.of(context).brightness == Brightness.dark ? Brand.primaryLight : Brand.primaryDeep;
    final fg = base.color ?? Theme.of(context).colorScheme.onSurface;
    final spans = <InlineSpan>[];
    if (!hasMarkupBlocks(text)) {
      spans.addAll(_inline(text, base, accent, fg, 0));
    } else {
      // blank lines around a quote / code box: the box's own margin spaces it
      final blocks = [
        for (final bl in markupBlocks(text))
          if (bl.kind != 'text') bl else if (bl.text.replaceAll('\n', '').trim().isNotEmpty) MarkupBlock('text', bl.text.replaceAll(RegExp(r'^\n+|\n+$'), ''), bl.start),
      ];
      for (var i = 0; i < blocks.length; i++) {
        final bl = blocks[i];
        if (i > 0) spans.add(TextSpan(text: '\n', style: base));
        if (bl.kind == 'text') {
          spans.addAll(_inline(bl.text, base, accent, fg, bl.start));
        } else if (bl.kind == 'quote') {
          spans.add(WidgetSpan(child: _quote(bl, base, accent, fg)));
        } else {
          spans.add(WidgetSpan(child: _code(bl.text, base, fg)));
        }
      }
    }
    if (widget.trailing != null) spans.add(widget.trailing!);
    return Text.rich(TextSpan(style: base, children: spans));
  }

  /// Inline marks; bold / italic / strike / underline hold other marks inside them.
  List<InlineSpan> _inline(String text, TextStyle base, Color accent, Color fg, int off) {
    final spans = <InlineSpan>[];
    var last = 0;
    TextStyle deco(TextStyle st, TextDecoration d) =>
        st.copyWith(decoration: st.decoration == null || st.decoration == TextDecoration.none ? d : TextDecoration.combine([st.decoration!, d]), decorationColor: st.color ?? fg);
    for (final m in formatRe.allMatches(text)) {
      if (m.start > last) spans.addAll(_linked(text.substring(last, m.start), base, accent));
      if (m.group(1) != null) {
        spans.addAll(_inline(m.group(1)!, base.copyWith(fontWeight: FontWeight.w800), accent, fg, off + m.start + 2));
      } else if (m.group(2) != null) {
        spans.addAll(_inline(m.group(2)!, base.copyWith(fontStyle: FontStyle.italic), accent, fg, off + m.start + 1));
      } else if (m.group(3) != null) {
        spans.addAll(_inline(m.group(3)!, deco(base, TextDecoration.lineThrough), accent, fg, off + m.start + 1));
      } else if (m.group(6) != null) {
        spans.addAll(_inline(m.group(6)!, deco(base, TextDecoration.underline), accent, fg, off + m.start + 2));
      } else if (m.group(4) != null) {
        spans.add(TextSpan(
          text: m.group(4),
          style: base.copyWith(fontFamily: 'monospace', fontSize: (base.fontSize ?? 15) * 0.92, backgroundColor: fg.withValues(alpha: 0.1)),
        ));
      } else if (m.group(7) != null) {
        final url = m.group(8)!;
        spans.add(TextSpan(
          text: stripFormatting(m.group(7)!),
          style: base.copyWith(color: accent, decoration: TextDecoration.underline, decorationColor: accent),
          recognizer: widget.preview ? null : _tap(() => _openTextLink(url)),
        ));
      } else {
        final at = off + m.start;
        final shown = widget.preview || _shown.contains(at);
        spans.add(TextSpan(
          text: m.group(5),
          style: shown
              ? base
              : base.copyWith(
                  color: Colors.transparent,
                  background: Paint()
                    ..color = fg.withValues(alpha: 0.22)
                    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
                ),
          recognizer: shown ? null : _tap(() => setState(() => _shown.add(at))),
        ));
      }
      last = m.end;
    }
    if (last < text.length) spans.addAll(_linked(text.substring(last), base, accent));
    return spans;
  }

  /// A link behind other words: the address is shown first, so a harmless-looking word can't hide
  /// where it really goes. Hushavia links open in the app.
  Future<void> _openTextLink(String url) async {
    final call = callCodeFromLink(url);
    if (call != null) {
      openCallLink(context, call);
      return;
    }
    if (parseChatLink(url) != null || invoiceIdFromLink(url) != null || loginRequestFromLink(url) != null) {
      openChatLink(context, url);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Open this link?'),
        content: SelectableText(url),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open')),
        ],
      ),
    );
    if (ok == true && mounted) await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// Lines starting with ">": a box with a bar on the left and a quote mark; long quotes fold to 6 lines.
  Widget _quote(MarkupBlock b, TextStyle base, Color accent, Color fg) {
    final lightText = fg.computeLuminance() > 0.55;
    final bar = lightText ? fg.withValues(alpha: 0.85) : accent;
    final long = '\n'.allMatches(b.text).length >= 6 || b.text.length > 420;
    final open = widget.preview || _shown.contains(-1 - b.start);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(color: bar.withValues(alpha: lightText ? 0.16 : 0.09), borderRadius: BorderRadius.circular(8)),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(11, 6, 24, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text.rich(TextSpan(style: base, children: _inline(b.text, base, accent, fg, b.start)), maxLines: long && !open ? 6 : null, overflow: long && !open ? TextOverflow.ellipsis : null),
            if (long)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => open ? _shown.remove(-1 - b.start) : _shown.add(-1 - b.start)),
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(open ? 'Show less' : 'Show more', style: base.copyWith(color: bar, fontWeight: FontWeight.w700, fontSize: (base.fontSize ?? 15) * 0.85)),
                ),
              ),
          ]),
        ),
        Positioned(left: 0, top: 0, bottom: 0, child: Container(width: 3, color: bar)),
        Positioned(top: 4, right: 5, child: Icon(Icons.format_quote_rounded, size: 15, color: bar)),
      ]),
    );
  }

  /// ``` fenced lines: monospace box that scrolls sideways, with a copy button.
  Widget _code(String code, TextStyle base, Color fg) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(color: fg.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8)),
      child: Stack(children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(10, 8, 34, 8),
          child: Text(code, style: base.copyWith(fontFamily: 'monospace', fontSize: (base.fontSize ?? 15) * 0.88, height: 1.35)),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            tooltip: 'Copy code',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: Icon(Icons.copy_rounded, color: fg.withValues(alpha: 0.6)),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Code copied'), duration: Duration(seconds: 1)));
            },
          ),
        ),
      ]),
    );
  }
}

/// Location card; tap opens the maps app.
class LocationView extends StatefulWidget {
  const LocationView({super.key, required this.message, required this.accent});
  final Message message;
  final Color accent;

  @override
  State<LocationView> createState() => _LocationViewState();
}

/// A location (or live location) in a chat: a small map, the place, and "Open in Maps".
class _LocationViewState extends State<LocationView> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // refresh "updated … ago" / "ends in …" while a live location is running
    if (_liveUntil != null) _tick = Timer.periodic(const Duration(seconds: 30), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  DateTime? get _liveUntil => DateTime.tryParse('${(widget.message.meta?['live'] as Map?)?['until'] ?? ''}')?.toLocal();

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final loc = m.location ?? const {};
    final lat = (loc['lat'] as num?)?.toDouble() ?? 0;
    final lng = (loc['lng'] as num?)?.toDouble() ?? 0;
    final title = '${loc['title'] ?? ''}';
    final liveMeta = m.meta?['live'] as Map?;
    final until = _liveUntil;
    final live = until != null && until.isAfter(DateTime.now()) && liveMeta?['stopped'] != true;
    final updated = DateTime.tryParse('${liveMeta?['updated_at'] ?? ''}')?.toLocal();
    final saver = context.select<AppPrefs, bool>((p) => p.dataSaver);
    final store = context.read<ChatStore>();
    final mine = m.senderId == store.myId;
    final point = LatLng(lat, lng);
    return SizedBox(
      width: 250,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (!saver)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 140,
              child: IgnorePointer(
                child: FlutterMap(
                  key: ValueKey('$lat,$lng'),
                  options: MapOptions(initialCenter: point, initialZoom: 15, interactionOptions: const InteractionOptions(flags: InteractiveFlag.none)),
                  children: [
                    TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.hushavia.app'),
                    MarkerLayer(markers: [
                      Marker(
                        point: point,
                        width: 44,
                        height: 44,
                        child: Container(
                          decoration: BoxDecoration(
                            color: live ? Brand.primary : widget.accent,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 6)],
                          ),
                          child: Icon(live ? Icons.navigation_rounded : Icons.location_on, color: Colors.white, size: 22),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: 6),
        InkWell(
          onTap: () {
            final chat = store.chatById(m.chatId);
            if (live && chat != null) {
              // live: everyone sharing in this chat, on one map
              Navigator.push(context, MaterialPageRoute(builder: (_) => LiveMapScreen(chat: chat)));
            } else {
              launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng'), mode: LaunchMode.externalApplication);
            }
          },
          child: Row(children: [
            Icon(live ? Icons.share_location_rounded : Icons.location_on_outlined, color: live ? Brand.primary : widget.accent, size: 20),
            const SizedBox(width: 6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(live ? 'Live location' : (until != null ? 'Live location ended' : (title.isEmpty ? 'Location' : title)),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(
                  live
                      ? 'Updated ${updated == null ? 'just now' : _ago(updated)} · ends ${_inTime(until)}'
                      : '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)} · Open in Maps',
                  style: TextStyle(fontSize: 12, color: widget.accent),
                ),
              ]),
            ),
          ]),
        ),
        if (live && mine && !m.isLocal)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => store.live.stop(m.id),
              child: const Text('Stop sharing'),
            ),
          ),
      ]),
    );
  }

  static String _ago(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    if (s < 60) return 'just now';
    if (s < 3600) return '${s ~/ 60} min ago';
    return '${s ~/ 3600} h ago';
  }

  static String _inTime(DateTime t) {
    final m = t.difference(DateTime.now()).inMinutes;
    if (m < 1) return 'soon';
    if (m < 60) return 'in $m min';
    return 'in ${(m / 60).round()} h';
  }
}
