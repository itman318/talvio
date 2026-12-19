import 'voice_chat_screen.dart';
import 'wallet_screen.dart' show walletSendForChat, walletRequestForChat;
import '../state/voice_chat_manager.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:geolocator/geolocator.dart';
import '../widgets/coin_cards.dart';
import 'ads_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../widgets/undo_bar.dart';
import '../widgets/mascot.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shared_media_screen.dart';
import 'business_screen.dart' show QuickReplies, BusinessBotState;
import 'chat_theme_screen.dart';
import '../theme/chat_theme.dart';
import '../widgets/video_note.dart';
import '../widgets/tali_emoji.dart';
import '../core/crash_reporter.dart';
import '../widgets/emoji_tab.dart';
import '../widgets/message_menu.dart';
import 'global_search_screen.dart';
import '../core/chat_links.dart';
import '../widgets/premium.dart';
import '../widgets/voice_mini_player.dart';
import '../widgets/message_effects.dart';
import '../widgets/message_extras.dart';
import '../core/message_notifications.dart';
import '../core/voice_playback.dart';
import '../core/chat_lock.dart';
import '../core/screen_guard.dart';
import '../core/chat_passcode.dart';
import '../core/scam_guard.dart';
import '../core/prefs.dart';
import '../core/services.dart';
import '../models/models.dart';
import '../state/auth_state.dart';
import '../state/chat_store.dart';
import '../utils/format.dart';
import '../widgets/avatar.dart';
import '../widgets/extras.dart';
import '../widgets/message_bubble.dart';
import '../widgets/report_dialog.dart';
import '../widgets/profile_tags.dart';
import 'calls_screen.dart';
import 'home_screen.dart' show activityIcon;
import 'premium_screens.dart';
import 'image_editor_screen.dart';
import 'album_send_screen.dart';
import 'video_send_screen.dart';
import 'live_map_screen.dart';
import '../widgets/swipe_reply.dart';
import '../widgets/sponsored_card.dart';
import '../widgets/media_widgets.dart' show VoiceWavePainter, resampleBars, saveToGallery;
import '../widgets/album_view.dart';
import 'thread_screen.dart';
import '../widgets/bot_widgets.dart';
import 'package:url_launcher/url_launcher.dart';
import 'secret_screens.dart';
import 'channel_screens.dart';
import 'forward_screen.dart';
import 'organizer_screen.dart';
import 'group_info_screen.dart';
import 'group_admin_screens.dart';
import 'user_profile_screen.dart';
import '../theme/brand.dart';
import '../core/chat_export.dart';
import '../widgets/sticker_widgets.dart';
import '../widgets/contact_card.dart';
import '../widgets/emoji_status.dart';
import '../widgets/signal_card.dart';
import '../widgets/skeleton.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.chatId, this.initial, this.quote, this.jumpTo, this.inlineDraft});

  final String? inlineDraft;

  static Future<void> switchInline(BuildContext context, String query, {required bool current}) async {
    final state = context.findAncestorStateOfType<_ChatScreenState>();
    if (state == null) return;
    if (current) {
      await state._insertInline(query);
      return;
    }
    final target = await Navigator.push<Chat>(context, MaterialPageRoute<Chat>(
      builder: (_) => ForwardScreen(fromChatId: state.widget.chatId, messageIds: const [], pickOne: true),
    ));
    if (!state.mounted || target == null) return;
    if (target.id == state.widget.chatId) {
      await state._insertInline(query);
    } else {
      await Navigator.push<void>(state.context, MaterialPageRoute<void>(
        builder: (_) => ChatScreen(chatId: target.id, initial: target, inlineDraft: query),
      ));
    }
  }

  /// Open the chat at this message (a search result, a pinned message).
  final int? jumpTo;

  final int chatId;
  final Chat? initial;

  /// Private reply: a group message to answer in this private chat.
  final Message? quote;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatStore _store;
  late final AppPrefs _prefs;
  Chat? _chat;
  bool _loading = true;
  bool _slow = false; // the spinner shows only when loading really takes a while (no flash on a quick open)
  bool _placing = false; // jumping to the first unread message: the list stays hidden until it's there
  String? _error;

  final _text = EmojiTextController();
  final _focus = FocusNode();
  bool _emojiOpen = false;
  bool _panelToKeyboard = false; // the panel closed to open the keyboard (its space is kept meanwhile)
  final _msgKeys = <Object, GlobalKey>{}; // by ChatStore.keyOf: stays the same from "sending" to "sent"
  GlobalKey? _keyForId(int id) {
    for (final m in _store.messagesOf(chatId)) {
      if (m.id == id) return (m.albumId == null ? null : _msgKeys['album-${m.albumId}']) ?? _msgKeys[_store.keyOf(m)];
    }
    return null;
  }
  int? _flashId; // briefly highlighted after jumping to it
  String? _flashAlbum;
  String? _draftBeforeEdit; // what was typed before "Edit" replaced it
  bool _slashShown = false; // quick replies panel was showing

  /// Tap on a reply: scroll to the original message (loading older ones if needed) and light it up.
  Future<void> _jumpToMessage(int id, {String missing = 'The original message is no longer available'}) async {
    var list = _store.messagesOf(chatId);
    var tries = 0;
    while (!list.any((x) => x.id == id) && _store.hasMore(chatId) && tries < 15) {
      tries++;
      await _store.loadMore(chatId);
      list = _store.messagesOf(chatId);
    }
    if (!mounted) return;
    final index = list.indexWhere((x) => x.id == id);
    if (index < 0) {
      showInfo(context, missing);
      return;
    }
    // the list is built lazily: move towards it until it is on screen, then centre it
    for (var step = 0; step < 60 && _keyForId(id)?.currentContext == null; step++) {
      if (!_scroll.hasClients) break;
      final pos = _scroll.position;
      final target = (pos.pixels + pos.viewportDimension * 0.9).clamp(0.0, pos.maxScrollExtent);
      if (target == pos.pixels) break;
      _scroll.jumpTo(target);
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    final ctx = _keyForId(id)?.currentContext;
    if (ctx == null || !ctx.mounted) return;
    await Scrollable.ensureVisible(ctx, alignment: 0.5, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    if (!mounted) return;
    final hit = list[index];
    setState(() {
      _flashId = id;
      _flashAlbum = hit.albumId;
    });
    HapticFeedback.selectionClick();
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && _flashId == id) {
        setState(() {
          _flashId = null;
          _flashAlbum = null;
        });
      }
    });
  }
  String? _emojiOnly; // the message box holds exactly one emoji
  bool _unlocked = ChatLock.isOpen; // locked chats: fingerprint first
  final Set<int> _selected = {}; // multi-select (message ids)
  final Set<int> _vanishing = {}; // messages shrinking away (deleted)
  Message? _quote; // private reply
  StreamSubscription<String>? _noticeSub;
  int _panelTab = 0; // emoji panel: 0 emoji · 1 stickers · 2 GIFs
  String? _tag; // My Notes tag filter
  final _scroll = ScrollController();
  Message? _replyTo;
  Message? _editing;

  final _recorder = AudioRecorder();
  bool _recording = false;
  bool _recPaused = false;
  int _recSeconds = 0;
  StreamSubscription<Amplitude>? _ampSub;
  // voice review (listen before sending)
  String? _reviewPath;
  int _reviewSeconds = 0;
  List<int>? _reviewWave;
  bool _reviewOnce = false;
  final _preview = AudioPlayer();
  StreamSubscription<(int, String)>? _fxSub;
  final List<double> _levels = []; // loudness 0..1, ~every 100 ms (live bars + the waveform we send)
  Timer? _recTimer;

  int get chatId => widget.chatId;

  Map<String, dynamic>? _ad; // sponsored message under a channel
  bool _adSeen = false;

  bool _guarded = false;
  bool _protectedOn = false;

  // floating glass header & message bar: their heights pad the message list
  static const double _headerH = 66;
  double _topH = 0;
  /// The message bar's height (it changes while the keyboard or the emoji panel slides). Only the
  /// pieces that depend on it listen — the space under the newest message and the jump-down button —
  /// so the chat itself isn't redrawn on every frame of a slide (that made the keyboard stutter).
  final _bottomN = ValueNotifier<double>(72);

  void _onBottomHeight(double h) {
    if ((h - _bottomN.value).abs() > 0.5) _bottomN.value = h;
  }


  /// Header: one frosted capsule — back, avatar + name, actions.
  PreferredSizeWidget _glassHeader({required Widget title, required List<Widget> actions}) {
    return PreferredSize(
      preferredSize: const Size.fromHeight(_headerH),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
          child: GlassPanel(
            radius: 26,
            child: SizedBox(
              height: 54,
              child: IconTheme.merge(
                data: IconThemeData(color: Theme.of(context).colorScheme.onSurface),
                child: Row(children: [
                  IconButton(
                    tooltip: 'Back',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  Expanded(child: DefaultTextStyle.merge(style: TextStyle(color: Theme.of(context).colorScheme.onSurface), child: title)),
                  ...actions,
                  const SizedBox(width: 2),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // "jump to the newest message" button, with how many came in while scrolled up
  bool _showDown = false;
  int _newBelow = 0;
  int? _newestSeen;
  String? _lastSent;

  int? _online; // groups: members online now
  bool _formatOpen = false; // the B / I / S / code / spoiler bar above the message box

  // ---- bot inline mode: "@goldprice_bot 24k" → the bot's results above the message box
  static final _inlineRe = RegExp(r'^@([A-Za-z][A-Za-z0-9_]{1,30}bot) (.*)$', caseSensitive: false, dotAll: true);
  Timer? _inlineDebounce;
  String? _inlineKey; // "<bot>|<query>" of the last request
  Map<String, dynamic>? _inline; // {bot, query_id, results}
  bool _inlineLoading = false;

  Widget _quickRepliesPanel() {
    final list = QuickReplies.match(_text.text);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1C2036) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.3 : 0.08), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 4), children: [
        for (final r in list)
          ListTile(
            dense: true,
            leading: const CircleAvatar(radius: 16, backgroundColor: Color(0x1F6D4AFF), child: Icon(Icons.bolt_rounded, size: 18, color: Brand.primary)),
            title: Text('/${r['shortcut']}', style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text('${r['text']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () {
              final t = '${r['text']}';
              _text.value = TextEditingValue(text: t, selection: TextSelection.collapsed(offset: t.length));
              setState(() {});
            },
          ),
      ]),
    );
  }

  Future<void> _insertInline(String query) async {
    if (_editing != null) {
      showInfo(context, 'Finish editing before using an inline bot.');
      return;
    }
    if (_text.text.isNotEmpty && _text.text != query) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace your draft?'),
          content: Text(query),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep draft')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace')),
          ],
        ),
      );
      if (!mounted || replace != true) return;
    }
    _text.value = TextEditingValue(text: query, selection: TextSelection.collapsed(offset: query.length));
    _focus.requestFocus();
  }

  void _onInlineText() {
    final m = _inlineRe.firstMatch(_text.text);
    if (m == null || _editing != null) {
      _inlineDebounce?.cancel();
      if (_inline != null || _inlineLoading) setState(() {
        _inline = null;
        _inlineLoading = false;
        _inlineKey = null;
      });
      return;
    }
    final key = '${m.group(1)!.toLowerCase()}|${m.group(2)!.trim()}';
    _inlineDebounce?.cancel();
    if (key == _inlineKey) return;
    _inlineKey = null;
    _inlineDebounce = Timer(const Duration(milliseconds: 450), () async {
      _inlineKey = key;
      if (mounted) setState(() => _inlineLoading = true);
      try {
        final r = Map<String, dynamic>.from(await context.read<AppServices>().api.get('/bots/inline', query: {'username': m.group(1)!, 'q': m.group(2)!.trim()}) as Map);
        if (!mounted || _inlineKey != key) return;
        setState(() {
          _inline = r['bot'] == null ? null : r;
          _inlineLoading = false;
        });
      } catch (_) {
        if (mounted && _inlineKey == key) setState(() => _inlineLoading = false);
      }
    });
  }

  Future<void> _sendInline(Map<String, dynamic> result) async {
    final inline = _inline;
    if (inline == null) return;
    final draft = _text.value;
    final reply = _replyTo;
    setState(() {
      _inline = null;
      _inlineKey = null;
      _replyTo = null;
      _text.clear();
    });
    try {
      await context.read<AppServices>().api.post('/bots/inline/send', {
        'query_id': inline['query_id'],
        'result_id': result['id'],
        'chat_id': chatId,
        if (reply != null) 'reply_to_id': reply.id,
      });
    } catch (e) {
      if (!mounted) return;
      if (_text.text.isEmpty && _editing == null && _replyTo == null) {
        setState(() {
          _replyTo = reply;
          _text.value = draft;
        });
      }
      showError(context, e);
    }
  }

  Widget _inlinePanel() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final inline = _inline;
    final results = ((inline?['results'] as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final bot = inline?['bot'] as Map?;
    return Container(
      margin: const EdgeInsets.fromLTRB(4, 0, 4, 6),
      constraints: const BoxConstraints(maxHeight: 280),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1A1F35).withValues(alpha: 0.98) : Colors.white.withValues(alpha: 0.98),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(children: [
            const Icon(Icons.smart_toy_rounded, size: 16, color: Brand.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                bot == null ? 'Asking the bot…' : '@${bot['username']}${(bot['placeholder'] ?? '').toString().isNotEmpty ? ' · ${bot['placeholder']}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Brand.muted),
              ),
            ),
            if (_inlineLoading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
        ),
        if (!_inlineLoading && results.isEmpty)
          Padding(padding: EdgeInsets.fromLTRB(14, 4, 14, 14), child: Text('No results', style: TextStyle(color: Brand.muted))),
        Flexible(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 6), children: [
            for (final r in results)
              ListTile(
                dense: true,
                leading: r['thumb_url'] != null
                    ? ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network('${r['thumb_url']}', width: 40, height: 40, cacheWidth: 120, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.article_outlined)))
                    : Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(12)),
                        child: const Icon(Icons.article_rounded, color: Colors.white, size: 20),
                      ),
                title: Text('${r['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                subtitle: '${r['description'] ?? ''}'.isEmpty ? null : Text('${r['description']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => _sendInline(r),
              ),
          ]),
        ),
      ]),
    );
  }

  /// Puts [mark] around the selected text (or removes it when it's already there).
  void _wrapSelection(String mark) {
    final sel = _text.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final t = _text.text;
    final before = sel.textBefore(t);
    final inner = sel.textInside(t);
    final after = sel.textAfter(t);
    if (before.endsWith(mark) && after.startsWith(mark)) {
      final b = before.substring(0, before.length - mark.length);
      _text.value = TextEditingValue(
        text: '$b$inner${after.substring(mark.length)}',
        selection: TextSelection(baseOffset: b.length, extentOffset: b.length + inner.length),
      );
    } else {
      _text.value = TextEditingValue(
        text: '$before$mark$inner$mark$after',
        selection: TextSelection(baseOffset: before.length + mark.length, extentOffset: before.length + mark.length + inner.length),
      );
    }
    HapticFeedback.selectionClick();
    setState(() {});
  }

  /// Quote: puts "> " before each selected line (or takes it off when they all have it).
  void _quoteSelection() {
    final sel = _text.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final t = _text.text;
    final from = t.lastIndexOf('\n', sel.start - 1) + 1;
    var to = t.indexOf('\n', sel.end);
    if (to < 0) to = t.length;
    final lines = t.substring(from, to).split('\n');
    final all = lines.every((l) => l.startsWith('>'));
    final out = lines.map((l) => all ? l.substring(l.startsWith('> ') ? 2 : 1) : '> $l').join('\n');
    _text.value = TextEditingValue(text: t.replaceRange(from, to, out), selection: TextSelection(baseOffset: from, extentOffset: from + out.length));
    HapticFeedback.selectionClick();
    setState(() {});
  }

  /// Code block: the selection between ``` lines.
  void _codeBlockSelection() {
    final sel = _text.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final t = _text.text;
    final before = sel.textBefore(t), inner = sel.textInside(t), after = sel.textAfter(t);
    final pre = before.isEmpty || before.endsWith('\n') ? '```\n' : '\n```\n';
    final post = after.isEmpty || after.startsWith('\n') ? '\n```' : '\n```\n';
    _text.value = TextEditingValue(
      text: '$before$pre$inner$post$after',
      selection: TextSelection(baseOffset: before.length + pre.length, extentOffset: before.length + pre.length + inner.length),
    );
    HapticFeedback.selectionClick();
    setState(() {});
  }

  /// Link: the selected words open an address (asked for here).
  Future<void> _linkSelection() async {
    final sel = _text.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final t = _text.text;
    final inner = sel.textInside(t).replaceAll('\n', ' ');
    final ctl = TextEditingController(text: 'https://');
    final url = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Add link'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(inner, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          TextField(controller: ctl, autofocus: true, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Link address')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    // the dialog is still animating closed with its text field: let go of the controller after that
    Future.delayed(const Duration(milliseconds: 500), ctl.dispose);
    if (url == null || !mounted) return;
    var u = url;
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'https://$u';
    if (Uri.tryParse(u)?.host.contains('.') != true || u.contains(' ') || u.contains(')')) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That link address doesn’t look right')));
      return;
    }
    final before = sel.textBefore(t), after = sel.textAfter(t);
    final link = '[$inner]($u)';
    _text.value = TextEditingValue(text: '$before$link$after', selection: TextSelection.collapsed(offset: before.length + link.length));
    setState(() => _formatOpen = false);
  }

  Widget _formatBar() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget b(String tip, Widget child, String mark) => Tooltip(
          message: tip,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _wrapSelection(mark),
            child: SizedBox(width: 44, height: 38, child: Center(child: child)),
          ),
        );
    Widget act(String tip, Widget child, VoidCallback onTap) => Tooltip(
          message: tip,
          child: InkWell(borderRadius: BorderRadius.circular(12), onTap: onTap, child: SizedBox(width: 44, height: 38, child: Center(child: child))),
        );
    return Container(
      margin: const EdgeInsets.fromLTRB(4, 0, 4, 6),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1A1F35).withValues(alpha: 0.97) : Colors.white.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              b('Bold', const Text('B', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)), '**'),
              b('Italic', const Text('I', style: TextStyle(fontSize: 18, fontStyle: FontStyle.italic, fontWeight: FontWeight.w600)), '_'),
              b('Underline', const Text('U', style: TextStyle(fontSize: 18, decoration: TextDecoration.underline, fontWeight: FontWeight.w600)), '++'),
              b('Strikethrough', const Text('S', style: TextStyle(fontSize: 18, decoration: TextDecoration.lineThrough, fontWeight: FontWeight.w600)), '~'),
              act('Quote', const Icon(Icons.format_quote_rounded, size: 21), _quoteSelection),
              act('Link', const Icon(Icons.link_rounded, size: 21), _linkSelection),
              b('Monospace', const Text('</>', style: TextStyle(fontSize: 14, fontFamily: 'monospace', fontWeight: FontWeight.w700)), '`'),
              act('Code block', const Icon(Icons.data_object_rounded, size: 20), _codeBlockSelection),
              b('Spoiler', const Icon(Icons.blur_on_rounded, size: 20), '||'),
            ]),
          ),
        ),
        IconButton(
          tooltip: 'Close',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => setState(() => _formatOpen = false),
        ),
      ]),
    );
  }

  Future<void> _loadOnline() async {
    try {
      final r = await context.read<AppServices>().api.get('/chats/$chatId/online') as Map;
      if (mounted) setState(() => _online = (r['online'] as num?)?.toInt());
    } catch (_) {}
  }

  // ---- opening timing report (the first 3 chats opened on this version that are slow to show):
  // how long until the messages are on screen and how long the frames take meanwhile.
  // Sent to Admin → App crashes as "Chat opening (diagnostic, not a crash)".
  final _openWatch = Stopwatch()..start();
  // while the screen slides in only the messages that show are built (the report from the phone:
  // first frames took up to 48 ms to build with a screen's worth of older ones built ahead too)
  bool _opening = true;
  int? _openShownMs;
  final _openFrames = <ui.FrameTiming>[];
  void _onOpenFrames(List<ui.FrameTiming> t) => _openFrames.addAll(t);

  Future<void> _endOpenTrace() async {
    SchedulerBinding.instance.removeTimingsCallback(_onOpenFrames);
    final slow = _openFrames.where((f) => f.totalSpan.inMilliseconds > 24).length;
    final shown = _openShownMs;
    if ((shown ?? 9999) < 350 && slow < 4) return; // quick enough
    try {
      final sp = await SharedPreferences.getInstance();
      const key = 'open_trace_v2';
      final n = (sp.getInt(key) ?? 0) + 1;
      if (n > 3) return;
      await sp.setInt(key, n);
      final c = _store.chatById(chatId) ?? _chat;
      final build = _openFrames.map((f) => f.buildDuration.inMilliseconds).fold<int>(0, math.max);
      final raster = _openFrames.map((f) => f.rasterDuration.inMilliseconds).fold<int>(0, math.max);
      CrashReporter.note(
        'Chat opening (diagnostic, not a crash) #$n',
        'kind=${c == null ? '?' : c.isChannel ? 'channel' : c.isGroup ? 'group' : 'private'} messages=${_store.messagesOf(chatId).length}\n'
            'messages on screen after ${shown ?? -1} ms (-1 = not within 2 s)\n'
            'frames=${_openFrames.length} slow(>24ms)=$slow max build=${build}ms max raster=${raster}ms',
      );
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    // extras wait until the screen has slid in, so the opening animation has every frame to itself
    SchedulerBinding.instance.addTimingsCallback(_onOpenFrames);
    Timer(const Duration(milliseconds: 450), () {
      if (mounted && _opening) setState(() => _opening = false);
    });
    Timer(const Duration(milliseconds: 2000), () => _endOpenTrace());
    Timer(const Duration(milliseconds: 260), () {
      if (mounted && ((_store.chatById(chatId) ?? _chat)?.isGroup ?? false)) {
        _loadOnline();
      }
    });
    Timer(const Duration(milliseconds: 450), () {
      if (mounted && _loading) setState(() => _slow = true);
    });
    _store = context.read<ChatStore>();
    _prefs = context.read<AppPrefs>();
    _chat = widget.initial;
    _text.text = _prefs.draft(widget.chatId) ?? '';
    _text.addListener(_onInlineText);
    final inlineDraft = widget.inlineDraft;
    if (inlineDraft != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _insertInline(inlineDraft);
      });
    }
    // the box gets focus another way (starting a reply…): the keyboard is coming
    _focus.addListener(() {
      if (_focus.hasFocus && !_emojiOpen) KeyboardPanelSlot.expectKeyboard();
      // typing takes the place of a bot's button menu (the keyboard button brings it back)
      // and comes back when typing ends, unless it was hidden by hand
      if (_focus.hasFocus && !_kbHidden && mounted) {
        setState(() => _kbHidden = _kbHiddenByTyping = true);
      } else if (!_focus.hasFocus && _kbHiddenByTyping && mounted) {
        setState(() => _kbHidden = _kbHiddenByTyping = false);
      }
    });
    final services = context.read<AppServices>();
    Timer(const Duration(milliseconds: 300), () => QuickReplies.load(services));
    Timer(const Duration(milliseconds: 600), EmojiTab.warmUp); // the emoji panel then opens at once
    _text.addListener(() {
      final t = _text.text.trim();
      final one = t.isNotEmpty && t.length <= 16 && bigEmojiCount(t) == 1 ? t : null;
      if (one != _emojiOnly && mounted) setState(() => _emojiOnly = one);
      final slash = _text.text.startsWith('/') && QuickReplies.list.isNotEmpty;
      if (slash != _slashShown && mounted) setState(() => _slashShown = slash); // the list itself follows the text on its own
      if (_formatOpen && (!_text.selection.isValid || _text.selection.isCollapsed) && mounted) setState(() => _formatOpen = false);
    });
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels >= _scroll.position.maxScrollExtent - 400) {
        _store.loadMore(chatId).catchError((_) {});
      }
      final down = _scroll.hasClients && _scroll.position.pixels > 600;
      if (down != _showDown) {
        setState(() {
          _showDown = down;
          if (!down) _newBelow = 0;
        });
      }
    });
    _open();
    MessageNotifications.clearChat(widget.chatId);
    _quote = widget.quote;
    _noticeSub = _store.notices.stream.listen((t) {
      if (mounted) showInfo(context, t);
    });
    _fxSub = _store.effects.stream.listen((e) {
      if (e.$1 == chatId && mounted) playMessageEffect(context, e.$2);
    });
    _preview.playerStateStream.listen((st) {
      if (st.processingState == ProcessingState.completed) {
        _preview.pause();
        _preview.seek(Duration.zero);
      }
    });
  }

  Future<void> _open() async {
    try {
      _chat = await _store.getChat(chatId);
      final unread = _chat!.unreadCount;
      // the sponsored post is asked for together with the messages, so it's usually there from the start
      if (_chat!.isChannel && _chat!.isPublic && mounted) _loadAd();
      await _store.openChat(chatId);
      _placeUnreadMarker(unread);
      if (_chat!.isGroup) {
        Timer(const Duration(milliseconds: 300), () => _store.loadMembers(chatId).catchError((_) => <GroupMember>[]));
      }
      if (mounted) Timer(const Duration(milliseconds: 350), () { if (mounted) _maybeShowRules(); });
      final at = widget.jumpTo;
      if (at != null && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _jumpToMessage(at, missing: 'That message is no longer in this chat');
        });
      }
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// Groups with rules: shown once (again when the rules change) with "I agree".
  Future<void> _maybeShowRules() async {
    final chat = _store.chatById(chatId) ?? _chat;
    if (chat == null || !chat.isMulti || chat.rules.trim().isEmpty || chat.isAdmin || !mounted) return;
    final key = 'rules_ok_${chat.id}_${chat.rules.hashCode}';
    final sp = await SharedPreferences.getInstance();
    if (sp.getBool(key) == true || !mounted) return;
    await showModalBottomSheet<void>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const GradientIcon(Icons.gavel_rounded, color: Brand.violet, size: 40),
                const SizedBox(width: 12),
                Expanded(child: Text('${chat.title} rules', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
              ]),
              const SizedBox(height: 14),
              Flexible(child: SingleChildScrollView(child: MessageText(chat.rules, style: const TextStyle(fontSize: 15, height: 1.45)))),
              const SizedBox(height: 16),
              AuroraButton(label: 'I agree', icon: Icons.check_rounded, onPressed: () => Navigator.pop(ctx)),
            ]),
          ),
        ),
      ),
    );
    await sp.setBool(key, true);
  }

  @override
  void dispose() {
    _bottomN.dispose();
    _inlineDebounce?.cancel();
    if (_guarded) ScreenGuard.release();
    if (_protectedOn) ScreenGuard.protectedOpen--;
    final draft = _editing == null ? _text.text : (_draftBeforeEdit ?? '');
    if (draft != (_prefs.draft(chatId) ?? '')) _store.syncDraft(chatId, draft);
    _prefs.setDraft(chatId, draft);
    _store.closeChat(chatId);
    _recTimer?.cancel();
    _ampSub?.cancel();
    _fxSub?.cancel();
    _noticeSub?.cancel();
    _preview.dispose();
    _recorder.dispose();
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadAd() async {
    try {
      final r = await context.read<AppServices>().api.get('/chats/$chatId/sponsored') as Map;
      if (mounted && r['ad'] != null) setState(() => _ad = Map<String, dynamic>.from(r['ad'] as Map));
    } catch (_) {}
  }

  Widget _adCard() {
    final ad = _ad!;
    final api = context.read<AppServices>().api;
    if (!_adSeen) {
      _adSeen = true;
      api.post('/ads/${ad['id']}/view', {'chat_id': chatId}).catchError((_) => null);
    }
    final auth = context.read<AuthState>();
    return SponsoredCard(
      ad: ad,
      onOpen: () async {
        try {
          final r = await api.post('/ads/${ad['id']}/click') as Map;
          var link = '${r['url'] ?? ad['url'] ?? ''}'.trim();
          if (RegExp(r'^@[A-Za-z0-9_]{3,64}$').hasMatch(link)) link = publicChatLink(link.substring(1));
          // a channel, group or bot of ours opens right here in the app
          if (context.mounted && await openChatLink(context, link)) return;
          final uri = Uri.tryParse(link);
          if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) launchUrl(uri, mode: LaunchMode.externalApplication);
        } catch (_) {}
      },
      onAdvertise: auth.feature('coins') ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AdsScreen())) : null,
      onNoAds: auth.plusAvailable ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PremiumScreen())) : null,
    );
  }

  // ------------------------------------------------------------------ sending
  Future<void> _send({bool silent = false, String? effect, bool asDraft = false}) async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    if (_editing != null) {
      final m = _editing!;
      if (text == m.text.trim()) {
        _endEdit(); // nothing changed
        return;
      }
      final before = _draftBeforeEdit;
      _endEdit();
      try {
        await _store.editMessage(m, text);
      } catch (e) {
        if (!mounted) return;
        showError(context, e);
        // not saved: put the text back so nothing typed is lost
        if (_editing == null && _text.text == (before ?? '')) {
          setState(() {
            _draftBeforeEdit = before;
            _editing = m;
            _replyTo = null;
            _text.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
          });
        }
      }
      return;
    }
    final c = _store.chatById(chatId) ?? _chat;
    if (!asDraft && c != null && _isStranger(c) && ScamGuard.looksLikeCode(text)) {
      final ok = await confirm(context, 'Is this a login or bank code?',
          '${c.title} is not in your contacts. ${ScamGuard.tip(ScamKind.code)}', ok: 'Send anyway', danger: true);
      if (!ok || !mounted) return;
    }
    final reply = _replyTo;
    setState(() {
      _replyTo = null;
      _unreadMarkerId = null; // I answered: the "unread" line has done its job
    });
    _text.clear();
    final fx = asDraft ? null : (effect ?? autoEffectFor(text));
    if (fx != null) playMessageEffect(context, fx);
    final quote = _quote;
    if (quote != null) setState(() => _quote = null);
    await _store.sendText(chatId, text, replyTo: reply, silent: silent, effect: effect, quote: quote, asDraft: asDraft);
  }

  /// Leaves "Edit message": what was typed before comes back into the box.
  void _endEdit() {
    final back = _draftBeforeEdit ?? '';
    setState(() {
      _editing = null;
      _draftBeforeEdit = null;
      _text.value = TextEditingValue(text: back, selection: TextSelection.collapsed(offset: back.length));
    });
  }

  /// Long-press on send: send silently or schedule.
  Future<void> _sendOptions() async {
    if (_text.text.trim().isEmpty) return;
    final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.notifications_off_outlined), title: const Text('Send without sound'), onTap: () => Navigator.pop(ctx, 'silent')),
          ListTile(leading: const Icon(Icons.schedule), title: const Text('Schedule message'), onTap: () => Navigator.pop(ctx, 'schedule')),
          if ((_store.chatById(chatId) ?? _chat)?.isChannel == true)
            ListTile(
              leading: const Icon(Icons.drafts_outlined),
              title: const Text('Save as draft'),
              subtitle: const Text('Other admins can review and publish it'),
              onTap: () => Navigator.pop(ctx, 'draft'),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Send with effect', style: TextStyle(fontWeight: FontWeight.w700, color: Brand.muted, fontSize: 13)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: Row(children: [
              for (final (id, emoji, label) in messageEffects)
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => Navigator.pop(ctx, 'fx:$id'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(children: [
                        Container(
                          width: 50,
                          height: 50,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(gradient: Brand.auroraSoft(Theme.of(ctx).brightness == Brightness.dark), shape: BoxShape.circle),
                          child: Text(emoji, style: const TextStyle(fontSize: 26)),
                        ),
                        const SizedBox(height: 5),
                        Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
    if (a != null && a.startsWith('fx:')) await _send(effect: a.substring(3));
    if (a == 'silent') await _send(silent: true);
    if (a == 'draft') await _send(asDraft: true);
    if (a == 'schedule') await _scheduleCurrent();
  }

  bool _kbHidden = false;
  bool _kbHiddenByTyping = false;

  /// The newest bot message that set or removed a reply keyboard → its keyboard (or null).
  Message? _botKeyboard(Chat chat) {
    if (!chat.isBot && !chat.isGroup) return null;
    final msgs = _store.messagesOf(chatId);
    for (var i = 0; i < msgs.length; i++) {
      final m = msgs[i]; // newest first (a menu stays until the bot removes it, however much is said after)
      if (m.removesKeyboard) return null;
      if (m.replyKeyboard != null) return m;
    }
    return null;
  }

  /// A bot's "share my phone number" button: after a yes, sends the person's own card. The server
  /// puts the account's number on it, so the bot can trust it.
  Future<void> _shareMyNumber(Chat chat) async {
    final me = context.read<AuthState>().me;
    if (me == null) return;
    final ok = await confirm(context, 'Share your phone number?', '${chat.title} will see your phone number${me.phone != null ? ' (${me.phone})' : ''}.', ok: 'Share');
    if (!ok || !mounted) return;
    try {
      await _store.sendSpecial(chatId, 'contact', {
        'contact': {'name': me.name, 'phone': me.phone, 'user_id': me.id},
      }, meta: {
        'contact': {'name': me.name, 'phone': me.phone, 'user_id': me.id},
      }, text: me.name);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _shareLocation() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        if (mounted) showInfo(context, 'Allow location access to share your location');
        return;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) showInfo(context, 'Turn on location (GPS) first');
        return;
      }
      if (!mounted) return;
      final liveOk = context.read<AuthState>().feature('live_location');
      final choice = await showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(leading: const Icon(Icons.my_location_rounded), title: const Text('Send my current location'), onTap: () => Navigator.pop(ctx, 0)),
            if (liveOk) ...[
              const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: Align(alignment: Alignment.centerLeft, child: Text('Share live location', style: TextStyle(fontWeight: FontWeight.w700)))),
              ListTile(leading: const Icon(Icons.share_location_rounded), title: const Text('For 15 minutes'), onTap: () => Navigator.pop(ctx, 15)),
              ListTile(leading: const Icon(Icons.share_location_rounded), title: const Text('For 1 hour'), onTap: () => Navigator.pop(ctx, 60)),
              ListTile(leading: const Icon(Icons.share_location_rounded), title: const Text('For 8 hours'), onTap: () => Navigator.pop(ctx, 480)),
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text('Your location updates while Hushavia is open. You can stop sharing any time.', style: TextStyle(fontSize: 12, color: Brand.muted)),
              ),
            ],
          ]),
        ),
      );
      if (choice == null || !mounted) return;
      showInfo(context, 'Getting your location…');
      final pos = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high));
      if (!mounted) return;
      if (choice == 0) {
        await _store.sendLocation(chatId, pos.latitude, pos.longitude, title: 'My location');
      } else {
        await _store.sendLiveLocation(chatId, pos.latitude, pos.longitude, choice);
      }
    } catch (e) {
      if (mounted) showInfo(context, 'Could not get your location');
    }
  }

  /// Pick a date & time and schedule the typed text.
  Future<void> _scheduleCurrent() async {
    final draft = _text.text;
    final text = draft.trim();
    if (text.isEmpty) return;
    final at = await pickScheduleTime(context);
    if (at == null || !mounted) return;
    try {
      await _store.scheduleText(chatId, text, at);
      if (!mounted) return;
      if (_editing == null && _text.text == draft) _text.clear();
      showInfo(context, 'Scheduled for ${chatListTime(at)} ${messageTime(at)}');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  bool _checkSize(String path) {
    final maxMb = (context.read<AuthState>().appConfig['max_upload_mb'] as num?)?.toInt() ?? 50;
    if (File(path).lengthSync() > maxMb * 1024 * 1024) {
      showInfo(context, 'File is larger than $maxMb MB');
      return false;
    }
    return true;
  }

  Future<void> _sendFile(String path, {required String type, String? name, int? duration, String? albumId, List<int>? waveform, bool viewOnce = false, String? photoCaption, String? originalDraft}) async {
    if (!_checkSize(path)) return;
    int? w;
    int? h;
    if (type == 'image') {
      try {
        final buffer = await ui.ImmutableBuffer.fromFilePath(path);
        try {
          final descriptor = await ui.ImageDescriptor.encoded(buffer);
          try {
            w = descriptor.width;
            h = descriptor.height;
          } finally {
            descriptor.dispose();
          }
        } finally {
          buffer.dispose();
        }
      } catch (_) {}
    }
    if (!mounted) return; // the chat was closed while the photo was being read
    final caption = (photoCaption ?? _text.text).trim();
    final noCaption = type == 'voice' || type == 'video_note';
    if (!noCaption && (originalDraft == null ? caption.isNotEmpty : _text.text == originalDraft)) _text.clear();
    final reply = _replyTo;
    setState(() {
      _replyTo = null;
      _unreadMarkerId = null;
    });
    await _store.sendMedia(
      chatId,
      path,
      type: type,
      caption: noCaption ? '' : caption,
      mime: type == 'voice' ? 'audio/mp4' : type == 'video_note' ? 'video/mp4' : lookupMimeType(name ?? path) ?? lookupMimeType(path),
      name: name,
      duration: duration,
      width: w,
      height: h,
      albumId: albumId,
      replyTo: reply,
      waveform: waveform,
      viewOnce: viewOnce,
    );
  }

  /// A person (not a bot, not Saved Messages) who can receive a gift.
  bool _giftable(Chat? c) => c != null && c.type == 'private' && c.peer != null && !c.peer!.isBot && c.peer!.id != _store.myId && !c.peer!.deleted;

  Future<void> _attach([String? preset]) async {
    final auth = context.read<AuthState>();
    final multi = _store.chatById(chatId)?.isMulti ?? _chat?.isMulti ?? false;
    final items = <(String, IconData, String, List<Color>)>[
      ('photo', Icons.photo_library_rounded, 'Gallery', const [Color(0xFF8E7CF8), Color(0xFF6C5BE3)]),
      ('camera', Icons.photo_camera_rounded, 'Camera', const [Color(0xFFFF7A9C), Color(0xFFE0417A)]),
      ('video', Icons.videocam_rounded, 'Video', const [Color(0xFFFF9A6E), Color(0xFF6D4AFF)]),
      ('audio', Icons.headphones_rounded, 'Audio', const [Color(0xFFAD92F8), Color(0xFF7851D6)]),
      ('file', Icons.insert_drive_file_rounded, 'File', const [Color(0xFF6FB6F7), Color(0xFF3C83DE)]),
      if (auth.feature('voice_messages')) ('videonote', Icons.radio_button_checked_rounded, 'Round video', const [Color(0xFF9AA3C8), Color(0xFF59628F)]),
      if (auth.feature('location')) ('location', Icons.location_on_rounded, 'Location', const [Color(0xFF4FD8A6), Color(0xFF10B37A)]),
      ('contact', Icons.person_rounded, 'Contact', const [Color(0xFF5FD0E6), Color(0xFF1597B8)]),
      ('checklist', Icons.checklist_rounded, 'Checklist', const [Color(0xFF6FCB8C), Color(0xFF2F9D5A)]),
      if (!(_store.chatById(chatId)?.isChannel ?? false) || (_store.chatById(chatId)?.isAdmin ?? false))
        ('signal', Icons.candlestick_chart_rounded, 'Signal', const [Color(0xFF3CCB86), Color(0xFF17A061)]),
      if (multi && auth.feature('polls')) ('poll', Icons.bar_chart_rounded, 'Poll', const [Color(0xFFF7D27E), Color(0xFFE0A43A)]),
      if (auth.feature('wallet') && !(_store.chatById(chatId)?.isChannel ?? false))
        ('crypto', Icons.account_balance_wallet_rounded, 'Crypto', const [Color(0xFF3FD8C0), Color(0xFF12B89C)]),
      if (!multi && auth.feature('coins') && _giftable(_store.chatById(chatId) ?? _chat))
        ('gift', Icons.card_giftcard_rounded, 'Gift', const [Color(0xFFFFB347), Color(0xFFFF6FA0)]),
      if (multi && auth.feature('coins') && (_store.chatById(chatId)?.isAdmin ?? false))
        ('giveaway', Icons.celebration_rounded, 'Giveaway', const [Color(0xFF9A7BFF), Color(0xFF4A2FD8)]),
    ];
    final choice = preset ??
        await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text('Share', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              // Two compact rows; narrow screens can scroll sideways rather than clipping labels.
              LayoutBuilder(builder: (ctx2, box) {
                final columns = (items.length + 1) ~/ 2;
                final width = box.maxWidth < columns * 48.0 ? columns * 48.0 : box.maxWidth;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: width,
                    height: 144,
                  child: GridView(
                    padding: EdgeInsets.zero,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns, mainAxisSpacing: 4, crossAxisSpacing: 2, mainAxisExtent: 70),
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      for (final (key, icon, label, colors) in items)
                        InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            Navigator.pop(ctx, key);
                          },
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
                                boxShadow: [BoxShadow(color: colors.last.withValues(alpha: 0.19), blurRadius: 5, offset: const Offset(0, 2))],
                              ),
                              child: Icon(icon, color: Colors.white, size: 21),
                            ),
                            const SizedBox(height: 4),
                            Text(label,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textScaler: MediaQuery.textScalerOf(ctx).clamp(maxScaleFactor: 1.1),
                                style: const TextStyle(fontSize: 10, height: 1.05, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                    ],
                  ),
                  ),
                );
              }),
              ]),
            ),
          ),
        );
    if (choice == null || !mounted) return;
    if (choice == 'checklist') {
      if (!mounted) return;
      final text = await buildChecklist(context);
      if (text != null && text.isNotEmpty) await _store.sendText(chatId, text);
      return;
    }
    if (choice == 'videonote') {
      await _recordVideoNote();
      return;
    }
    if (choice == 'location') {
      await _shareLocation();
      return;
    }
    if (choice == 'gift') {
      if (!mounted) return;
      final c = _store.chatById(chatId) ?? _chat;
      await sendGiftFlow(context, chatId, c?.peer?.firstName ?? 'your friend');
      return;
    }
    if (choice == 'signal') {
      if (!mounted) return;
      await composeSignal(context, chatId);
      return;
    }
    if (choice == 'giveaway') {
      if (!mounted) return;
      await giveawayFlow(context, chatId);
      return;
    }
    if (choice == 'crypto') {
      if (!mounted) return;
      final what = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.arrow_upward_rounded),
              title: const Text('Send crypto'),
              subtitle: const Text('From your wallet, confirmed with your fingerprint'),
              onTap: () => Navigator.pop(ctx, 'send'),
            ),
            ListTile(
              leading: const Icon(Icons.request_page_rounded),
              title: const Text('Ask for crypto'),
              subtitle: const Text('They pay with one tap'),
              onTap: () => Navigator.pop(ctx, 'request'),
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long_rounded),
              title: const Text('Send an invoice'),
              subtitle: const Text('A bill with items — it shows Paid once they pay'),
              onTap: () => Navigator.pop(ctx, 'invoice'),
            ),
          ]),
        ),
      );
      if (what == null || !mounted) return;
      final chat = _store.chatById(chatId);
      final card = what == 'send'
          ? await walletSendForChat(context, peerUserId: chat?.isMulti == false ? chat?.peer?.id : null, peerName: chat?.isMulti == false ? chat?.peer?.firstName : null)
          : await walletRequestForChat(context, invoice: what == 'invoice');
      if (card == null) return;
      try {
        await _store.sendSpecial(chatId, 'crypto', {'crypto': card}, meta: {'crypto': card});
      } catch (e) {
        if (mounted) showError(context, e);
      }
      return;
    }
    if (choice == 'contact') {
      if (mounted) await pickAndShareContact(context, chatId);
      return;
    }
    if (choice == 'poll') {
      if (!mounted) return;
      final poll = await Navigator.push<Map<String, dynamic>>(context, MaterialPageRoute(builder: (_) => const CreatePollScreen()));
      if (poll == null) return;
      try {
        await _store.sendPoll(chatId, poll);
      } catch (e) {
        if (mounted) showError(context, e);
      }
      return;
    }
    try {
      final picker = ImagePicker();
      switch (choice) {
        case 'photo':
          final picked = await picker.pickMultiImage(imageQuality: _prefs.uploadQuality, maxWidth: _prefs.uploadMaxSide, maxHeight: _prefs.uploadMaxSide, limit: 10);
          if (picked.isEmpty) break;
          if (picked.length == 1) {
            await _editAndSend(picked.first.path, picked.first.name);
          } else {
            // several photos: look through, edit, remove, add more, caption → one album
            if (!mounted) break;
            final r = await Navigator.push<AlbumSendResult>(
              context,
              MaterialPageRoute(
                builder: (_) => AlbumSendScreen(
                  paths: picked.take(10).map((x) => x.path).toList(),
                  caption: _text.text.trim(),
                  imageQuality: _prefs.uploadQuality,
                  maxSide: _prefs.uploadMaxSide,
                ),
              ),
            );
            if (r == null || r.paths.isEmpty) break;
            _text.text = r.caption; // goes with the first photo
            if (r.paths.length == 1) {
              await _sendFile(r.paths.first, type: 'image', name: 'photo.jpg');
              break;
            }
            final albumId = 'a${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}-${r.paths.length}';
            for (final p in r.paths) {
              await _sendFile(p, type: 'image', name: p.split('/').last, albumId: albumId);
            }
          }
          break;
        case 'camera':
          final x = await picker.pickImage(source: ImageSource.camera, imageQuality: _prefs.uploadQuality, maxWidth: _prefs.uploadMaxSide, maxHeight: _prefs.uploadMaxSide);
          if (x != null) await _editAndSend(x.path, x.name);
          break;
        case 'video':
          final x = await picker.pickVideo(source: ImageSource.gallery);
          if (x != null && mounted) {
            final chat = _store.chatById(chatId) ?? _chat;
            final r = await Navigator.push<VideoSendResult>(
              context,
              MaterialPageRoute(
                builder: (_) => VideoSendScreen(path: x.path, allowViewOnce: !((chat?.isChannel ?? false) || (chat?.isSavedMessages ?? false))),
              ),
            );
            if (r != null) await _sendFile(r.path, type: 'video', name: r.path == x.path ? x.name : 'video.mp4', duration: r.seconds, viewOnce: r.viewOnce);
          }
          break;
        case 'audio':
        case 'file':
          final r = await FilePicker.platform.pickFiles(type: choice == 'audio' ? FileType.audio : FileType.any);
          final f = r?.files.single;
          if (f?.path != null) await _sendFile(f!.path!, type: 'file', name: f.name);
          break;
      }
    } catch (e) {
      if (mounted) showInfo(context, 'Could not attach: $e');
    }
  }

  Future<void> _recordVideoNote() async {
    // the other side sees "recording a video message…" while the camera is open
    _store.sendTyping(chatId, action: 'recording_video');
    final pulse = Timer.periodic(const Duration(seconds: 3), (_) => _store.sendTyping(chatId, action: 'recording_video'));
    final r = await Navigator.push<VideoNoteResult>(
      context,
      PageRouteBuilder(opaque: false, pageBuilder: (_, __, ___) => const VideoNoteRecorder()),
    );
    pulse.cancel();
    if (r == null) _store.sendTyping(chatId, action: 'cancel');
    if (r == null || !mounted) return;
    await _sendFile(r.path, type: 'video_note', name: 'video_message.mp4', duration: r.seconds);
  }

  /// Opens the photo editor (crop, rotate, draw, text) before sending one photo.
  Future<void> _editAndSend(String path, String name) async {
    if (!mounted) return;
    final chat = _store.chatById(chatId) ?? _chat;
    final once = (chat?.isChannel ?? false) || (chat?.isSavedMessages ?? false) ? null : ValueNotifier(false);
    final draft = _text.text;
    var caption = draft;
    final edited = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => ImageEditorScreen(
      path: path, viewOnce: once, initialCaption: draft, onCaptionChanged: (value) => caption = value,
    )));
    if (edited == null || !mounted) return;
    await _sendFile(edited, type: 'image', name: edited == path ? name : 'photo.jpg', viewOnce: once?.value ?? false, photoCaption: caption, originalDraft: draft);
  }

  // ------------------------------------------------------------------ voice notes
  Future<void> _startRecording() async {
    try {
      if (!await _recorder.hasPermission()) {
        if (mounted) showInfo(context, 'Allow microphone access to record voice messages');
        return;
      }
      if (!mounted) return;
      final vp = context.read<VoicePlayback>();
      if (vp.playing) await vp.pause();
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100), path: path);
      if (!mounted) {
        await _recorder.cancel();
        return;
      }
      HapticFeedback.mediumImpact();
      _levels.clear();
      _ampSub?.cancel();
      _ampSub = _recorder.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((a) {
        if (_recPaused || !mounted) return;
        // dBFS (-60 quiet … 0 loud) → 0..1
        setState(() => _levels.add(((a.current + 55) / 55).clamp(0.0, 1.0)));
      });
      setState(() {
        _recording = true;
        _recPaused = false;
        _recSeconds = 0;
      });
      _store.sendTyping(chatId, action: 'recording_voice');
      _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _recPaused) return;
        setState(() => _recSeconds++);
        if (_recSeconds % 3 == 0) _store.sendTyping(chatId, action: 'recording_voice');
        if (_recSeconds >= 15 * 60) _stopRecording(send: true);
      });
    } catch (e) {
      if (mounted) showInfo(context, 'Could not start recording');
    }
  }

  /// Pause / continue the same voice message.
  Future<void> _togglePause() async {
    try {
      if (_recPaused) {
        await _recorder.resume();
        HapticFeedback.selectionClick();
        _store.sendTyping(chatId, action: 'recording_voice');
      } else {
        await _recorder.pause();
        HapticFeedback.selectionClick();
        _store.sendTyping(chatId, action: 'cancel');
      }
      if (mounted) setState(() => _recPaused = !_recPaused);
    } catch (_) {
      if (mounted) showInfo(context, 'Pause is not supported on this phone');
    }
  }

  /// The loudness bars sent with the voice message (up to 64 values, 0–31).
  List<int> _waveformFromLevels() {
    if (_levels.isEmpty) return const [];
    const n = 64;
    final out = <int>[];
    for (var i = 0; i < n; i++) {
      final a = (i * _levels.length / n).floor();
      final b = (((i + 1) * _levels.length) / n).ceil().clamp(a + 1, _levels.length);
      var peak = 0.0;
      for (var k = a; k < b; k++) {
        if (_levels[k] > peak) peak = _levels[k];
      }
      out.add((peak * 31).round());
    }
    return out;
  }

  /// Stop and listen before sending (the recording can't be continued after this).
  Future<void> _stopForReview() async {
    _recTimer?.cancel();
    await _ampSub?.cancel();
    _ampSub = null;
    final seconds = _recSeconds;
    final wave = _waveformFromLevels();
    _store.sendTyping(chatId, action: 'cancel');
    final path = await _recorder.stop();
    if (!mounted) return;
    setState(() {
      _recording = false;
      _recPaused = false;
    });
    if (path == null || seconds < 1) {
      showInfo(context, 'Hold on a bit longer — the voice message is too short');
      return;
    }
    try {
      await _preview.setFilePath(path);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _reviewPath = path;
      _reviewSeconds = seconds;
      _reviewWave = wave.length >= 8 ? wave : null;
      _reviewOnce = false;
    });
  }

  Future<void> _finishReview({required bool send}) async {
    final path = _reviewPath;
    if (path == null) return;
    await _preview.stop();
    if (!mounted) return;
    final seconds = _reviewSeconds;
    final wave = _reviewWave;
    final once = _reviewOnce;
    setState(() => _reviewPath = null);
    if (send) {
      await _sendFile(path, type: 'voice', duration: seconds, name: 'voice.m4a', waveform: wave, viewOnce: once);
    } else {
      File(path).delete().catchError((_) => File(path));
    }
  }

  Widget _reviewBar(Chat chat) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bars = resampleBars((_reviewWave ?? const <int>[]).map((e) => e / 31).toList(), 40);
    final canOnce = !chat.isChannel && !chat.isSavedMessages;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 0, 2),
      child: Row(children: [
        Expanded(
          child: Container(
            height: 46,
            padding: const EdgeInsets.only(right: 6),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF1C2033) : Colors.white,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Brand.primary.withValues(alpha: 0.25)),
            ),
            child: Row(children: [
              IconButton(
                tooltip: 'Delete recording',
                icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE5484D)),
                onPressed: () => _finishReview(send: false),
              ),
              StreamBuilder<PlayerState>(
                stream: _preview.playerStateStream,
                builder: (_, snap) {
                  final st = snap.data;
                  final playing = st?.playing == true && st?.processingState != ProcessingState.completed;
                  return GestureDetector(
                    onTap: () => playing ? _preview.pause() : _preview.play(),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle),
                      child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 22),
                    ),
                  );
                },
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StreamBuilder<Duration>(
                  stream: _preview.positionStream,
                  builder: (_, snap) {
                    final total = _preview.duration?.inMilliseconds ?? _reviewSeconds * 1000;
                    final pos = snap.data ?? Duration.zero;
                    final f = total > 0 ? (pos.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
                    return Row(children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (_, box) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (d) => _preview.seek(Duration(milliseconds: (total * (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0)).round())),
                            child: SizedBox(
                              height: 28,
                              child: CustomPaint(
                                size: Size(box.maxWidth, 28),
                                painter: VoiceWavePainter(bars, f, played: Brand.primary, rest: Brand.primary.withValues(alpha: 0.28)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(duration(pos > Duration.zero ? pos.inSeconds : _reviewSeconds),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
                    ]);
                  },
                ),
              ),
              if (canOnce)
                IconButton(
                  tooltip: _reviewOnce ? 'View once: on' : 'View once',
                  onPressed: () {
                    setState(() => _reviewOnce = !_reviewOnce);
                    showInfo(context, _reviewOnce ? 'View once: it can be played only one time' : 'View once is off');
                  },
                  icon: ViewOnceIcon(on: _reviewOnce, size: 24, color: Brand.muted),
                ),
            ]),
          ),
        ),
        const SizedBox(width: 6),
        _roundAction(icon: Icons.send_rounded, tooltip: 'Send voice message', onTap: () => _finishReview(send: true)),
      ]),
    );
  }

  Future<void> _stopRecording({required bool send}) async {
    _recTimer?.cancel();
    await _ampSub?.cancel();
    _ampSub = null;
    final seconds = _recSeconds;
    final wave = _waveformFromLevels();
    if (mounted) {
      setState(() {
        _recording = false;
        _recPaused = false;
      });
    }
    _store.sendTyping(chatId, action: 'cancel');
    if (!send) {
      await _recorder.cancel();
      HapticFeedback.lightImpact();
      return;
    }
    final path = await _recorder.stop();
    if (path == null || seconds < 1) {
      if (mounted && seconds < 1) showInfo(context, 'Hold on a bit longer — the voice message is too short');
      return;
    }
    await _sendFile(path, type: 'voice', duration: seconds, name: 'voice.m4a', waveform: wave.length >= 8 ? wave : null);
  }

  /// Clear history: null = cancelled, false = only me, true = for everyone too.
  Future<bool?> _askClearHistory(Chat chat) {
    final canBoth = chat.type == 'private' && !chat.isSavedMessages && chat.peer != null && !chat.isBot;
    final canAll = chat.isMulti && chat.can('delete_messages');
    // in a channel the admins' own copy is the channel: clearing it only for yourself just hides the
    // posts from you while subscribers still see them, so "for everyone" is ticked from the start
    var both = chat.isChannel && canAll;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          icon: const Icon(Icons.cleaning_services_rounded, color: Color(0xFFE5484D)),
          title: const Text('Clear history?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(both
                ? (canBoth
                    ? 'All messages will be removed for you and ${chat.peer!.name}.'
                    : chat.isChannel
                        ? 'All posts will be deleted for every subscriber, including people who join later.'
                        : 'All messages will be removed for every member.')
                : chat.isChannel && canAll
                    ? 'Posts will be hidden for you only — subscribers will still see them.'
                    : 'All messages will be removed for you only.'),
            if (canBoth || canAll) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: both,
                onChanged: (v) => setD(() => both = v == true),
                title: Text(canBoth ? 'Also clear for ${chat.peer!.name}' : chat.isChannel ? 'Delete for all subscribers' : 'Clear for all members'),
              ),
            ],
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFE5484D)),
              onPressed: () => Navigator.pop(ctx, both),
              child: const Text('Clear'),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ message menu
  /// What is drawn of a message inside its row (the row spans the screen width): the bubble, or
  /// the picture/sticker and its time chip — the boxes that paint something (a background, a
  /// rounded clip, an image), put together. Empty spacers beside a bubble don't count.
  Rect? _bubbleRect(RenderBox row) {
    Rect? out;
    final queue = <RenderObject>[row];
    var seen = 0;
    while (queue.isNotEmpty && seen++ < 500) {
      final o = queue.removeAt(0);
      if (o != row && o is RenderBox && o.hasSize && o.size.height >= 16 && o.size.width < row.size.width - 24) {
        final paints = (o is RenderDecoratedBox && o.decoration is BoxDecoration && ((o.decoration as BoxDecoration).color?.a ?? 0) > 0.05) ||
            o is RenderClipRRect ||
            o is RenderPhysicalShape ||
            o is RenderImage;
        if (paints) {
          final r = o.localToGlobal(Offset.zero) & o.size;
          out = out == null ? r : out.expandToInclude(r);
          continue; // what's inside it is inside the rect already
        }
      }
      o.visitChildren(queue.add);
    }
    return out;
  }

  Future<void> _messageMenu(Message m, Chat chat, [BuildContext? anchorCtx]) async {
    final mine = m.senderId == _store.myId && !chat.isChannel;
    final channelAdmin = chat.isChannel && chat.can('post_messages');
    if (m.isLocal) {
      if (m.sendState != SendState.failed) return;
      final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
        context: context,
        builder: (ctx) => SafeArea(
          child: Wrap(children: [
            ListTile(leading: const Icon(Icons.refresh), title: const Text('Try again'), onTap: () => Navigator.pop(ctx, 'retry')),
            ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete'), onTap: () => Navigator.pop(ctx, 'discard')),
          ]),
        ),
      );
      if (a == 'retry') _store.retry(m);
      if (a == 'discard') _store.discard(m);
      return;
    }
    if (m.isSystem) return;
    final canEdit = (mine || channelAdmin) && m.forwardedFromName == null && m.type != 'poll' && !m.viewOnce && (m.type == 'text' || m.text.isNotEmpty);
    final poll = m.poll;
    final canClosePoll = poll != null && !poll.isClosed && (mine || chat.isAdmin);
    final publicLink = (chat.isChannel || chat.isGroup) && (chat.username ?? '').isNotEmpty ? publicPostLink(chat.username!, m.id) : null;
    final items = <MessageMenuItem>[
      if (chat.canPost) const MessageMenuItem('reply', Icons.reply_rounded, 'Reply'),
      // reply with just the part that matters, shown as a quote in my message
      if (m.text.isNotEmpty && !chat.noForwards) const MessageMenuItem('copy', Icons.copy_rounded, 'Copy'),
      if (publicLink != null && !chat.noForwards) const MessageMenuItem('copy_link', Icons.link_rounded, 'Copy link'),
      if ((m.type == 'image' || m.type == 'video') && m.media != null && !m.viewOnce && !chat.noForwards)
        const MessageMenuItem('save', Icons.download_rounded, 'Save to gallery'),
      if (m.type != 'poll' && m.type != 'call' && m.type != 'gift' && m.type != 'giveaway' && !m.viewOnce && !chat.noForwards) const MessageMenuItem('forward', Icons.shortcut_rounded, 'Forward'),
      if (chat.isChannel && chat.monetized && !chat.isOwner && !m.isLocal && context.read<AuthState>().feature('coins')) const MessageMenuItem('tip', Icons.monetization_on_rounded, 'Tip coins'),
      if (chat.type == 'private' || chat.can('pin_messages'))
        MessageMenuItem(chat.pinnedMessage?.id == m.id ? 'unpin' : 'pin', Icons.push_pin_outlined, chat.pinnedMessage?.id == m.id ? 'Unpin' : 'Pin'),
      if (canEdit) const MessageMenuItem('edit', Icons.edit_outlined, 'Edit'),
      if (chat.isGroup && !mine && m.senderId != null && m.sender?.deleted != true && !chat.protectedContent)
        const MessageMenuItem('private_reply', Icons.reply_all_rounded, 'Reply privately'),
      if (canClosePoll) const MessageMenuItem('close_poll', Icons.stop_circle_outlined, 'Stop poll'),
      const MessageMenuItem('remind', Icons.alarm_add_rounded, 'Remind me'),
      // "Read later" left the menu (Remind me does the job); a message already saved can still be taken out
      if (_store.bookmarked.contains(m.id)) const MessageMenuItem('unbookmark', Icons.bookmark_remove_outlined, 'Remove from Read later'),
      if (m.editedAt != null) const MessageMenuItem('history', Icons.history_rounded, 'Edit history'),
      if (!mine && !chat.isAdmin) const MessageMenuItem('report', Icons.flag_outlined, 'Report'),
      const MessageMenuItem('delete', Icons.delete_outline_rounded, 'Delete', danger: true),
    ];
    Rect anchor = Rect.fromLTWH(12, MediaQuery.of(context).size.height / 2 - 40, MediaQuery.of(context).size.width - 24, 80);
    final box = anchorCtx?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) anchor = _bubbleRect(box) ?? (box.localToGlobal(Offset.zero) & box.size);
    final when = m.editedAt ?? m.createdAt;
    final verb = m.editedAt != null ? 'Edited' : (chat.isChannel ? 'Posted' : (mine ? 'Sent' : 'Received'));
    final views = chat.isChannel && m.views > 0 ? ' · ${compactNumber(m.views)} view${m.views == 1 ? '' : 's'}' : '';
    final header = '$verb ${chatListTime(when) == messageTime(when) ? 'today' : chatListTime(when)} at ${messageTime(when)}$views';
    if (!mounted) return;
    final a = await showMessageMenu(
      context,
      anchor: anchor,
      alignRight: mine,
      reactions: ChatStore.reactionEmojis.where((e) => chat.allowedReactions == null || chat.allowedReactions!.contains(e)).toList(),
      myReaction: m.myReaction,
      header: header,
      items: items,
    );
    if (!mounted || a == null) return;
    if (a == 'react_more') {
      // every reaction this chat allows, in a sheet
      final allowed = ChatStore.reactionEmojis.where((e) => chat.allowedReactions == null || chat.allowedReactions!.contains(e)).toList();
      final e = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)),
        builder: (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Wrap(alignment: WrapAlignment.center, children: [
              for (final r in allowed)
                InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () => Navigator.pop(ctx, r),
                  child: Container(
                    width: 52,
                    height: 52,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: r == m.myReaction ? Brand.primary.withValues(alpha: 0.16) : null),
                    child: Text(r, style: const TextStyle(fontSize: 28)),
                  ),
                ),
            ]),
          ),
        ),
      );
      if (e == null || !mounted) return;
      if (m.myReaction != e) showReactionBurst(context, e);
      _store.react(m, e).catchError((err) {
        if (mounted) showError(context, err);
      });
      return;
    }
    if (a.startsWith('react:')) {
      final e = a.substring(6);
      if (m.myReaction != e) showReactionBurst(context, e);
      _store.react(m, e).catchError((err) {
        if (mounted) showError(context, err);
      });
      return;
    }
    switch (a) {
      case 'pin':
      case 'unpin':
        try {
          if (a == 'pin') {
            await _store.pin(chatId, m.id);
          } else {
            await _store.unpin(chatId, m.id);
          }
        } catch (e) {
          if (mounted) showError(context, e);
        }
        break;
      case 'close_poll':
        if (await confirm(context, 'Stop poll?', 'Nobody will be able to vote after this. Results become final.', ok: 'Stop poll')) {
          try {
            await _store.closePoll(m);
          } catch (e) {
            if (mounted) showError(context, e);
          }
        }
        break;
      case 'reply':
        _startReply(m);
        break;
      case 'quote_part':
        await _quotePart(m);
        break;
      case 'copy':
        await Clipboard.setData(ClipboardData(text: m.text));
        if (mounted) showInfo(context, 'Copied');
        break;
      case 'save':
        try {
          if (mounted) showInfo(context, 'Saving…');
          final file = await context.read<AppServices>().media.get(m.media!);
          final msg = await saveToGallery(file, video: m.type == 'video');
          if (mounted) showInfo(context, msg);
        } catch (e) {
          if (mounted) showError(context, e);
        }
        break;
      case 'bookmark':
      case 'unbookmark':
        try {
          await _store.setBookmark(m, a == 'bookmark');
          if (mounted) showInfo(context, a == 'bookmark' ? 'Saved to Read later' : 'Removed from Read later');
        } catch (e) {
          if (mounted) showError(context, e);
        }
        break;
      case 'copy_link':
        await Clipboard.setData(ClipboardData(text: publicPostLink(chat.username!, m.id)));
        if (mounted) showInfo(context, 'Link copied');
        break;
      case 'edit':
        setState(() {
          if (_editing == null) _draftBeforeEdit = _text.text;
          _editing = m;
          _replyTo = null;
          if (_emojiOpen) _panelToKeyboard = true;
          _emojiOpen = false;
          _text.value = TextEditingValue(text: m.text, selection: TextSelection.collapsed(offset: m.text.length));
        });
        _focus.requestFocus();
        break;
      case 'forward':
        Navigator.push(context, MaterialPageRoute(builder: (_) => ForwardScreen(fromChatId: chatId, messageIds: [m.id])));
        break;
      case 'tip':
        await tipFlow(context, m);
        if (mounted) setState(() {});
        break;
      case 'delete':
        await _delete(m, chat, mine || (chat.isChannel && chat.can('delete_messages')));
        break;
      case 'report':
        await showReportDialog(context, targetType: 'message', targetId: m.id);
        break;
      case 'history':
        await showEditHistory(context, m);
        break;
      case 'remind':
        await pickReminder(context, chat, m);
        break;
      case 'select':
        if (mounted) setState(() => _selected.add(m.id));
        break;
      case 'info':
        await showMessageInfo(context, m);
        break;
      case 'private_reply':
        try {
          final pc = await _store.openPrivateWith(m.senderId!);
          if (!mounted) return;
          Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: pc.id, initial: pc, quote: m)));
        } catch (e) {
          if (mounted) showError(context, e);
        }
        break;
    }
  }

  // ------------------------------------------------------------------ multi-select
  Future<void> _selectionAction(String action, Chat chat) async {
    final list = _store.messagesOf(chatId).where((m) => _selected.contains(m.id)).toList()..sort((a, b) => a.id.compareTo(b.id));
    if (list.isEmpty) return;
    switch (action) {
      case 'reply':
        setState(_selected.clear);
        _startReply(list.first);
        return;
      case 'copy':
        final text = list.where((m) => m.text.isNotEmpty).map((m) => list.length > 1 && chat.isGroup ? '${m.sender?.name ?? ''}: ${m.text}' : m.text).join('\n\n');
        if (text.isEmpty) {
          if (mounted) showInfo(context, 'There is no text to copy');
          break;
        }
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) showInfo(context, list.length == 1 ? 'Copied' : '${list.length} messages copied');
        break;
      case 'forward':
        final ids = list.where((m) => !m.viewOnce && !const ['poll', 'call', 'gift', 'giveaway'].contains(m.type)).map((m) => m.id).toList();
        if (ids.isEmpty) {
          showInfo(context, 'These messages can’t be forwarded');
          return;
        }
        await Navigator.push(context, MaterialPageRoute(builder: (_) => ForwardScreen(fromChatId: chatId, messageIds: ids)));
        break;
      case 'delete':
        await _deleteWithUndo(chat, list);
        return;
    }
    if (mounted) setState(_selected.clear);
  }

  PreferredSizeWidget _selectionBar(Chat chat) {
    final noFwd = chat.noForwards;
    return AppBar(
      leading: IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close_rounded), onPressed: () => setState(_selected.clear)),
      titleSpacing: 0,
      title: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        transitionBuilder: (c, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(a), child: c)),
        child: Text('${_selected.length}', key: ValueKey(_selected.length), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
      ),
      actions: [
        if (_selected.length == 1 && chat.canPost && !chat.isChannel)
          IconButton(tooltip: 'Reply', icon: const Icon(Icons.reply_rounded), onPressed: () => _selectionAction('reply', chat)),
        if (!noFwd) IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy_rounded), onPressed: () => _selectionAction('copy', chat)),
        if (!noFwd) IconButton(tooltip: 'Forward', icon: const Icon(Icons.shortcut_rounded), onPressed: () => _selectionAction('forward', chat)),
        if (!chat.isChannel || chat.can('delete_messages'))
          IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _selectionAction('delete', chat)),
        const SizedBox(width: 4),
      ],
    );
  }

  Future<void> _delete(Message m, Chat chat, bool mine) => _deleteWithUndo(chat, [m]);

  /// Long-press on a service line ("Channel name changed …"): admins can delete it for everyone.
  Future<void> _systemMenu(Message m, Chat chat) async {
    HapticFeedback.selectionClick();
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE5484D)),
          title: const Text('Delete', style: TextStyle(color: Color(0xFFE5484D))),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ),
    );
    if (pick == 'delete' && mounted) await _deleteWithUndo(chat, [m]);
  }

  /// Ask once (with "Also delete for …" in private chats), the messages shrink away
  /// at once, and an Undo bar counts down 5 s before the server is asked.
  Future<void> _deleteWithUndo(Chat chat, List<Message> list) async {
    if (list.isEmpty) return;
    final choice = await _askDelete(chat, list);
    if (choice == null || !mounted) return;
    final ids = list.map((m) => m.id).toList();
    final store = _store;
    final cid = chatId;
    HapticFeedback.mediumImpact();
    setState(() {
      _vanishing.addAll(ids);
      _selected.clear();
    });
    await Future<void>.delayed(const Duration(milliseconds: 230));
    store.hideMessages(cid, ids);
    if (mounted) setState(() => _vanishing.removeAll(ids));
    if (!mounted) {
      await store.commitDeleteMessages(cid, ids, forEveryone: choice == 'all');
      return;
    }
    final n = ids.length;
    showUndoBar(
      context,
      text: '${n == 1 ? 'Message' : '$n messages'} deleted${choice == 'all' && !chat.isSavedMessages ? ' for everyone' : ''}',
      commit: () => store.commitDeleteMessages(cid, ids, forEveryone: choice == 'all'),
      undo: () => store.unhideMessages(cid, ids),
    );
  }

  /// null = cancelled, 'me' = only for me, 'all' = for everyone.
  Future<String?> _askDelete(Chat chat, List<Message> list) async {
    final myId = _store.myId;
    final n = list.length;
    final what = n == 1 ? 'this message' : '$n messages';
    final allMine = list.every((m) => m.senderId == myId);
    if (chat.isSavedMessages) {
      return await confirm(context, 'Delete $what?', 'You can undo it for a few seconds.', ok: 'Delete', danger: true) ? 'me' : null;
    }
    final canAll = (allMine && !chat.isChannel) || chat.type == 'private' || chat.can('delete_messages');
    if (chat.isMulti) {
      if (canAll) {
        return await confirm(context, 'Delete $what?', n == 1 ? 'It will be removed for everyone in “${chat.title}”.' : 'They will be removed for everyone in “${chat.title}”.', ok: 'Delete', danger: true) ? 'all' : null;
      }
      return await confirm(context, 'Delete $what?', 'It will be removed for you only.', ok: 'Delete', danger: true) ? 'me' : null;
    }
    final peer = chat.peer;
    var both = false;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE5484D)),
          title: Text('Delete $what?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(both && peer != null ? 'It will be removed for you and ${peer.name}.' : 'It will be removed for you.'),
            if (canAll && peer != null && !chat.isBot) ...[
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: both,
                onChanged: (v) => setD(() => both = v == true),
                title: Text('Also delete for ${peer.name}'),
              ),
            ],
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFE5484D)),
              onPressed: () => Navigator.pop(ctx, both ? 'all' : 'me'),
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ chat menu
  Future<void> _chatMenu(String action, Chat chat) async {
    try {
      switch (action) {
        case 'video':
          if (chat.peer != null) startCall(context, chat.peer!, video: true);
          break;
        case 'organizer':
          final message = await Navigator.push<int>(context, MaterialPageRoute(builder: (_) => OrganizerScreen(chatId: chat.id, saved: chat.isSavedMessages)));
          if (message != null && mounted) await _jumpToMessage(message);
          break;
        case 'search':
          final found = await Navigator.push<int>(context, MaterialPageRoute(builder: (_) => GlobalSearchScreen(chatId: chat.id)));
          if (found != null && mounted) await _jumpToMessage(found, missing: 'That message is no longer in this chat');
          break;
        case 'voice_chat':
          await openVoiceChat(context, chat, start: chat.voiceChat == null);
          break;
        case 'passcode':
          await _passcodeMenu(chat);
          break;
        case 'live':
          Navigator.push(context, MaterialPageRoute(builder: (_) => LiveMapScreen(chat: chat)));
          break;
        case 'lock':
          // one place for both kinds of lock: fingerprint/screen lock, or a passcode just for this chat
          final how = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
            context: context,
            showDragHandle: true,
            builder: (ctx) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                  leading: const Icon(Icons.fingerprint_rounded),
                  title: Text(chat.isLocked ? 'Turn off fingerprint lock' : 'Lock with fingerprint'),
                  subtitle: const Text('The chat moves to “Locked chats”'),
                  onTap: () => Navigator.pop(ctx, 'bio'),
                ),
                ListTile(
                  leading: const Icon(Icons.pin_rounded),
                  title: Text(ChatPasscode.has(chat.id) ? 'Passcode settings' : 'Lock with a passcode'),
                  subtitle: const Text('A PIN only for this chat'),
                  onTap: () => Navigator.pop(ctx, 'pin'),
                ),
              ]),
            ),
          );
          if (how == 'pin') {
            await _passcodeMenu(chat);
            break;
          }
          if (how != 'bio' || !mounted) break;
          if (!await ChatLock.unlock(context, reason: chat.isLocked ? 'Unlock this chat' : 'Lock this chat')) return;
          await _store.setLocked(chat.id, !chat.isLocked);
          if (mounted) showInfo(context, chat.isLocked ? 'Chat unlocked' : 'Chat locked — it now lives in “Locked chats”');
          break;
        case 'disappearing':
          final secs = await showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
            context: context,
            builder: (ctx) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('New messages in this chat will delete themselves after:', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                for (final o in const [0, 3600, 86400, 604800, 7776000])
                  RadioListTile<int>(
                    value: o,
                    groupValue: chat.disappearAfterSec,
                    title: Text(o == 0 ? 'Off' : disappearLabel(o)),
                    onChanged: (v) => Navigator.pop(ctx, v),
                  ),
              ]),
            ),
          );
          if (secs != null && secs != chat.disappearAfterSec) await _store.setDisappearing(chatId, secs);
          break;
        case 'more':
          final pick = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
            context: context,
            showDragHandle: true,
            builder: (ctx) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (!chat.isChannel && !chat.isSavedMessages)
                  ListTile(leading: const Icon(Icons.share_location_rounded), title: const Text('Live locations'), onTap: () => Navigator.pop(ctx, 'live')),
                if (chat.canPost)
                  ListTile(leading: const Icon(Icons.schedule_send_outlined), title: const Text('Scheduled messages'), onTap: () => Navigator.pop(ctx, 'scheduled')),
                ListTile(
                    leading: const Icon(Icons.ios_share_rounded),
                    title: const Text('Export chat'),
                    subtitle: const Text('Save the messages as a text file'),
                    onTap: () => Navigator.pop(ctx, 'export')),
                const SizedBox(height: 8),
              ]),
            ),
          );
          if (pick != null && mounted) await _chatMenu(pick, chat);
          break;
        case 'export':
          await exportChat(context, chat);
          break;
        case 'media':
          await Navigator.push(context, MaterialPageRoute(builder: (_) => SharedMediaScreen(chat: chat)));
          break;
        case 'theme':
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatThemeScreen(chatId: chat.id, title: chat.title)));
          break;
        case 'secret':
          await startSecretChat(context, chat.peer!);
          break;
        case 'mute':
          await _store.updateChatSettings(chatId, {'muted_until': chat.isMuted ? null : 'forever'});
          break;
        case 'clear':
          final r = await _askClearHistory(chat);
          if (r != null && mounted) {
            final store = _store;
            final cid = chatId;
            HapticFeedback.mediumImpact();
            final snap = store.hideHistory(cid);
            showUndoBar(
              context,
              icon: Icons.cleaning_services_outlined,
              text: r ? 'History cleared for everyone' : 'History cleared',
              commit: () async {
                try {
                  await store.commitClearHistory(cid, forEveryone: r);
                } catch (_) {
                  store.unhideHistory(cid, snap); // didn't work: show the messages again
                  rethrow;
                }
              },
              undo: () => store.unhideHistory(cid, snap),
            );
          }
          break;
        case 'block':
          final peer = chat.peer!;
          final api = context.read<AppServices>().api;
          if (peer.blocked) {
            await api.delete('/blocks/${peer.id}');
          } else if (await confirm(context, 'Block ${peer.name}?', 'They won’t be able to message you.', ok: 'Block', danger: true)) {
            await api.post('/blocks/${peer.id}');
          }
          await _store.refreshChat(chatId);
          _chat = await _store.getChat(chatId);
          if (mounted) setState(() {});
          break;
        case 'report':
          await showReportDialog(
            context,
            targetType: chat.isMulti ? 'chat' : 'user',
            targetId: chat.isMulti ? chat.id : chat.peer!.id,
          );
          break;
        case 'scheduled':
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ScheduledScreen(chatId: chatId, channel: chat.isChannel)));
          break;
        case 'stats':
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatStatsScreen(chat: chat)));
          break;
        case 'leave':
          final what = chat.isChannel ? 'channel' : 'group';
          final ok = await confirm(
            context,
            chat.isMulti ? 'Leave $what?' : 'Delete chat?',
            chat.isMulti ? 'You will stop receiving messages from this $what.' : 'The chat history will be removed for you.',
            ok: chat.isMulti ? 'Leave' : 'Delete',
            danger: true,
          );
          if (ok && mounted) {
            final store = _store;
            final hidden = store.hideChat(chatId) ?? chat;
            showUndoBar(
              context,
              icon: chat.isMulti ? Icons.logout_rounded : Icons.delete_outline_rounded,
              text: chat.isMulti ? 'You left “${chat.title}”' : 'Chat with ${chat.title} deleted',
              commit: () => store.commitLeaveOrDelete(hidden),
              undo: () => store.unhideChat(hidden),
            );
            Navigator.pop(context);
          }
          break;
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _openInfo(Chat chat) {
    if (chat.isMulti) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => GroupInfoScreen(chatId: chat.id)));
    } else if (chat.peer != null) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => UserProfileScreen(userId: chat.peer!.id)));
    }
  }

  // ------------------------------------------------------------------ UI
  @override
  Widget build(BuildContext context) {
    // redraw only when THIS chat (or something global) changed — not for every event in other chats
    context.select<ChatStore, int>((s) => s.revFor(chatId));
    final store = context.read<ChatStore>();
    final chat = store.chatById(chatId) ?? _chat;
    if (chat == null) {
      return Scaffold(
        appBar: AppBar(),
        body: _error != null ? Center(child: Text(_error!)) : const MessagesSkeleton(),
      );
    }
    // locked & protected chats: no screenshots
    final guard = chat.isLocked || chat.protectedContent || ChatPasscode.has(chat.id);
    if (chat.protectedContent != _protectedOn) {
      _protectedOn = chat.protectedContent;
      ScreenGuard.protectedOpen += _protectedOn ? 1 : -1;
    }
    if (guard != _guarded) {
      _guarded = guard;
      guard ? ScreenGuard.acquire() : ScreenGuard.release();
    }
    if (chat.isLocked && !_unlocked) return _lockGate(chat);
    if (ChatPasscode.needsCode(chat.id)) return _passcodeGate(chat);
    if (chat.isForum) return TopicsScreen(chat: chat);
    final all = store.messagesOf(chatId);
    // My Notes: #tags to filter notes
    final tags = (chat.isSavedMessages) ? tagsIn(all) : const <String>[];
    if (_tag != null && !tags.contains(_tag)) _tag = null;
    final messages = _tag == null ? all : all.where((m) => messageHasTag(m, _tag!)).toList();
    final typing = store.typingText(chat);
    final auth = context.watch<AuthState>();
    String subtitle;
    if (chat.isBot) {
      subtitle = 'bot';
    } else if (typing != null) {
      subtitle = typing;
    } else if (chat.countHidden) {
      subtitle = 'official channel';
    } else if (chat.isMulti) {
      final n = NumberFormat.decimalPattern().format(chat.memberCount);
      subtitle = chat.isChannel
          ? '$n subscriber${chat.memberCount == 1 ? '' : 's'}'
          : '$n member${chat.memberCount == 1 ? '' : 's'}${(_online ?? 0) > 1 ? ', ${_online!} online' : ''}';
    } else if (chat.peer != null) {
      subtitle = lastSeenText(chat.peer!);
    } else {
      subtitle = '';
    }

    final look = context.watch<AppPrefs>().chatAppearance(chatId);
    final bar = _bottomBar(chat); // tells whether the space under the box is needed (_slotUnder)
    return PopScope(
      canPop: !_emojiOpen && _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selected.isNotEmpty) {
          setState(_selected.clear);
        } else if (_emojiOpen) {
          setState(() {
            _emojiOpen = false;
            _panelToKeyboard = false;
          });
        }
      },
      child: ChatThemeScope(
      appearance: look,
      child: Scaffold(
      backgroundColor: ChatColors.of(context).background,
      // with the message box, the slot under it makes all the room for the keyboard (one number,
      // Android's own) — the screen isn't also resized by Flutter's, which on some phones differs
      resizeToAvoidBottomInset: !_slotUnder,
      extendBodyBehindAppBar: true,
      appBar: _selected.isNotEmpty ? _selectionBar(chat) : _glassHeader(
        title: InkWell(
          onTap: () => _openInfo(chat),
          child: Row(
            children: [
              Stack(clipBehavior: Clip.none, children: [
                Avatar(id: chat.id, name: chat.title, url: chat.avatarAbsolute, size: 38, icon: chat.isSavedMessages ? Icons.bookmark_rounded : null),
                if (chat.peer?.online == true && !chat.isSavedMessages && !chat.isBot)
                  Positioned(
                    right: -1,
                    bottom: -1,
                    child: Container(
                      width: 13,
                      height: 13,
                      decoration: BoxDecoration(
                        color: Brand.accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Theme.of(context).appBarTheme.backgroundColor ?? Theme.of(context).scaffoldBackgroundColor, width: 2),
                      ),
                    ),
                  ),
              ]),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [
                      Flexible(child: Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: -0.2))),
                      if (chat.isVerified) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.verified_rounded, size: 16, color: Brand.sky)),
                      if (chat.peer?.statusEmoji != null)
                        EmojiStatusBadge(chat.peer, size: 16)
                      else if (chat.peer?.isPremium == true)
                        const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.star_rounded, size: 18, color: Brand.premium)),
                    ]),
                    if (typing != null)
                      Row(children: [
                        if (activityIcon(store.typingAction(chat)) != null)
                          Padding(padding: const EdgeInsets.only(right: 3), child: Icon(activityIcon(store.typingAction(chat)), size: 14, color: Brand.primary)),
                        Flexible(
                          child: Text(typing.replaceAll('…', ''),
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Brand.primary)),
                        ),
                        const SizedBox(width: 4),
                        const TypingDots(size: 4),
                      ])
                    else if (subtitle.isNotEmpty)
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: typing != null || chat.peer?.online == true ? FontWeight.w600 : FontWeight.w500,
                              color: typing != null ? Brand.primary : (chat.peer?.online == true ? Brand.accent : Brand.muted))),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (chat.peer != null && !chat.isSavedMessages && !chat.peer!.deleted && !chat.isBot && auth.feature('calls')) ...[
            IconButton(
              tooltip: 'Call',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.call_outlined),
              onPressed: () => startCall(context, chat.peer!, video: false),
            ),
          ],
          // groups: a group call (voice + up to 8 cameras) straight from the header
          if (chat.isGroup && auth.feature('calls') && (chat.voiceChat != null || chat.can('manage_voice_chats')))
            IconButton(
              tooltip: chat.voiceChat != null ? 'Join group call' : 'Start group call',
              visualDensity: VisualDensity.compact,
              icon: Icon(chat.voiceChat != null ? Icons.phone_in_talk_rounded : Icons.add_call, color: chat.voiceChat != null ? Brand.accent : null),
              onPressed: () => _chatMenu('voice_chat', chat),
            ),
          PopupMenuButton<String>(popUpAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 150), reverseDuration: Duration(milliseconds: 100)), 
            onSelected: (a) => _chatMenu(a, chat),
            itemBuilder: (_) => [
              if (chat.peer != null && !chat.isSavedMessages && !chat.peer!.deleted && !chat.isBot && auth.feature('calls') && auth.feature('video_calls'))
                _mi('video', Icons.videocam_outlined, 'Video call'),
              if (chat.isChannel || chat.isSavedMessages)
                _mi('organizer', Icons.inbox_outlined, chat.isChannel ? (chat.isAdmin ? 'Channel inbox' : 'Message channel') : 'Browse by source'),
              _mi('search', Icons.search_rounded, 'Search messages'),
              if (chat.isMulti && (chat.voiceChat != null || chat.can('manage_voice_chats')))
                _mi('voice_chat', Icons.graphic_eq_rounded, chat.isGroup ? (chat.voiceChat != null ? 'Join group call' : 'Start group call') : (chat.voiceChat != null ? 'Join voice chat' : 'Start voice chat')),
              _mi('mute', chat.isMuted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined, chat.isMuted ? 'Unmute' : 'Mute'),
              _mi('media', Icons.perm_media_outlined, 'Shared media'),
              _mi('theme', Icons.palette_outlined, 'Theme & wallpaper'),
              const PopupMenuDivider(),
              if (!chat.isRequest)
                _mi('lock', chat.isLocked || ChatPasscode.has(chat.id) ? Icons.lock_rounded : Icons.lock_outline_rounded,
                    chat.isLocked || ChatPasscode.has(chat.id) ? 'Chat lock' : 'Lock chat'),
              if (auth.feature('disappearing') && !chat.isChannel && (chat.peer != null || chat.isAdmin) && !chat.isSavedMessages)
                _mi('disappearing', Icons.timer_outlined, chat.disappearAfterSec > 0 ? 'Disappearing: ${disappearLabel(chat.disappearAfterSec)}' : 'Disappearing messages'),
              if (chat.peer != null && !chat.isSavedMessages && !chat.peer!.deleted && !chat.isBot && auth.feature('secret_chats'))
                _mi('secret', Icons.enhanced_encryption_outlined, 'Start vault chat'),
              // used less often: one tap away, so the menu stays short
              _mi('more', Icons.more_horiz_rounded, 'More…'),
              const PopupMenuDivider(),
              // in groups and channels only admins who may delete messages see this
              if (!chat.isMulti || chat.can('delete_messages')) _mi('clear', Icons.cleaning_services_outlined, 'Clear history'),
              if (chat.peer != null) _mi('block', Icons.block_rounded, chat.peer!.blocked ? 'Unblock user' : 'Block user', danger: !chat.peer!.blocked),
              if (!chat.isSavedMessages) _mi('report', Icons.flag_outlined, 'Report'),
              _mi('leave', Icons.logout_rounded, chat.isChannel ? 'Leave channel' : (chat.isGroup ? 'Leave group' : 'Delete chat'), danger: true),
            ],
          ),
        ],
      ),
      body: ChatBackground(
        appearance: look,
        screenHeight: true,
        // the message list runs under the floating header and message bar (they're frosted glass).
        // The space under the message bar (the phone's buttons bar, the keyboard, the emoji panel) is
        // laid out below all of it, in the same pass as the keyboard moves: when it sat inside the
        // measured message bar, the space under the newest message followed one frame late and the
        // messages shook up and down while switching between the keyboard and the emoji panel.
        child: Column(children: [
        Expanded(
        child: Stack(children: [
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: _placing ? 0 : 1,
              duration: Duration(milliseconds: _placing ? 0 : 140),
              child: _messageList(chat, messages, store),
            ),
          ),
          // messages scrolling up under the status bar and the floating header fade out instead of
          // showing through behind the clock and the frosted capsule (like the message bar below)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: (_topH > MediaQuery.viewPaddingOf(context).top + _headerH ? _topH : MediaQuery.viewPaddingOf(context).top + _headerH) + 18,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, 0.78, 1],
                    colors: [
                      ChatColors.of(context).background,
                      ChatColors.of(context).background.withValues(alpha: 0.92),
                      ChatColors.of(context).background.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: MeasureHeight(
              onHeight: (h) {
                if (mounted && (h - _topH).abs() > 0.5) setState(() => _topH = h);
              },
              child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(height: MediaQuery.viewPaddingOf(context).top + _headerH),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            child: store.connected
                ? const SizedBox(width: double.infinity)
                : Container(
                    margin: const EdgeInsets.fromLTRB(0, 6, 0, 2),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: Brand.amber.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.8, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF2C46B) : const Color(0xFF8A5A12))),
                      const SizedBox(width: 8),
                      Text('Connecting…', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF2C46B) : const Color(0xFF8A5A12))),
                    ]),
                  ),
          ),
          VoiceMiniPlayer(onOpen: (id) {
            if (id != chatId) Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: id)));
          }),
          if (chat.voiceChat != null && context.watch<VoiceChatManager>().chatId != chat.id) _voiceChatBar(chat),
          if (chat.type == 'private' && chat.peer != null && (_isStranger(chat) || chat.peer!.tags.any(const ['scam', 'fake', 'spam', 'harassment'].contains)))
            _TrustBanner(userId: chat.peer!.id),
          if (chat.type == 'private' && chat.peer != null && !chat.isBot && !chat.isSavedMessages) _BusinessBotBanner(key: ValueKey('biz${chat.id}'), chatId: chat.id),
          if (chat.pinnedMessage != null) _pinnedBar(chat),
          if (chat.isChannel && chat.isAdmin && chat.queueCount > 0)
            Material(
              color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF2A2412) : const Color(0xFFFFF4DC),
              child: InkWell(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostQueueScreen(chat: chat))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(children: [
                    const Icon(Icons.pending_actions_rounded, color: Color(0xFFB7791F), size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('${chat.queueCount} post${chat.queueCount == 1 ? '' : 's'} waiting for review',
                          style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFFB7791F))),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: Color(0xFFB7791F)),
                  ]),
                ),
              ),
            ),
          if (tags.isNotEmpty)
            SizedBox(
              height: 46,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                children: [
                  for (final t in [null, ...tags])
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: ChoiceChip(
                        label: Text(t == null ? 'All notes' : '#$t'),
                        selected: _tag == t,
                        onSelected: (_) => setState(() => _tag = t),
                      ),
                    ),
                ],
              ),
            ),
              ]),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MeasureHeight(
              onHeight: _onBottomHeight,
              // messages scrolling under the floating bar fade out instead of showing through around it
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, 0.45, 1],
                    colors: [
                      ChatColors.of(context).background.withValues(alpha: 0),
                      ChatColors.of(context).background.withValues(alpha: 0.85),
                      ChatColors.of(context).background,
                    ],
                  ),
                ),
                child: bar,
              ),
            ),
          ),
          ValueListenableBuilder<double>(
            valueListenable: _bottomN,
            child: _downButton(messages),
            builder: (_, b, child) => Positioned(right: 12, bottom: b + 10, child: child!),
          ),
        ]),
        ),
        if (_slotUnder)
          ColoredBox(
            color: ChatColors.of(context).background,
            child: KeyboardPanelSlot(
              open: _emojiOpen && !_recording && _reviewPath == null,
              toKeyboard: _panelToKeyboard,
              builder: _emojiPanel,
            ),
          ),
        ]),
      ),
    ),
    ),
    );
  }

  /// "N unread messages" line above the first message I haven't read; the chat opens there.
  int? _unreadMarkerId;
  int _unreadAtOpen = 0;
  final _unreadKey = GlobalKey();

  void _placeUnreadMarker(int unread) {
    if (unread <= 0) return;
    final msgs = _store.messagesOf(chatId);
    final myId = _store.myId;
    var n = 0;
    for (final m in msgs) {
      if (m.isLocal || m.senderId == myId) continue;
      n++;
      if (n == unread) {
        _unreadMarkerId = m.id;
        break;
      }
    }
    // more unread than loaded: mark the oldest one we have
    if (_unreadMarkerId == null && n > 0) _unreadMarkerId = msgs.lastWhere((m) => !m.isLocal && m.senderId != myId).id;
    _unreadAtOpen = unread;
    if (unread < 6 || _unreadMarkerId == null) return; // a few new ones fit on screen anyway
    if (mounted) setState(() => _placing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToUnread());
  }

  /// Opens straight at the first unread message (no visible scrolling): the list is hidden while it
  /// gets there, then fades in.
  Future<void> _scrollToUnread() async {
    try {
      for (var k = 0; k < 30 && mounted; k++) {
        final ctx = _unreadKey.currentContext;
        if (ctx != null && ctx.mounted) {
          await Scrollable.ensureVisible(ctx, alignment: 0.85);
          return;
        }
        if (!_scroll.hasClients) return;
        final max = _scroll.position.maxScrollExtent;
        if (_scroll.offset >= max) return;
        _scroll.jumpTo((_scroll.offset + 1500).clamp(0.0, max));
        await WidgetsBinding.instance.endOfFrame;
      }
    } finally {
      if (mounted && _placing) setState(() => _placing = false);
    }
  }

  /// A private chat with a real person who is not in my contacts (and isn't verified).
  bool _isStranger(Chat chat) {
    final p = chat.peer;
    return chat.type == 'private' && p != null && !p.isContact && !p.isBot && !p.isVerified && !chat.isVerified && !chat.isSavedMessages && !chat.isBot;
  }

  /// Under a risky message from a stranger: a short warning; a tap explains and offers Block / Report.
  Widget _scamNote(Chat chat, ScamKind kind) {
    const warn = Color(0xFFE08A1E);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 1, 60, 6),
        child: Material(
          color: warn.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _scamSheet(chat, kind),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.shield_rounded, size: 16, color: warn),
                const SizedBox(width: 6),
                Flexible(child: Text(ScamGuard.title(kind), style: const TextStyle(color: warn, fontWeight: FontWeight.w700, fontSize: 12))),
                const SizedBox(width: 2),
                const Icon(Icons.chevron_right_rounded, size: 16, color: warn),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  void _scamSheet(Chat chat, ScamKind kind) {
    final peer = chat.peer;
    showModalBottomSheet<void>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.shield_rounded, color: Color(0xFFE08A1E), size: 26),
              const SizedBox(width: 10),
              Expanded(child: Text(ScamGuard.title(kind), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            ]),
            const SizedBox(height: 10),
            Text(ScamGuard.tip(kind), style: const TextStyle(fontSize: 14, height: 1.4)),
            const SizedBox(height: 8),
            Text('${chat.title} is not in your contacts.', style: TextStyle(color: Brand.muted, fontSize: 13)),
            const SizedBox(height: 16),
            Row(children: [
              if (peer != null)
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.red, minimumSize: const Size.fromHeight(46)),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      final api = context.read<AppServices>().api;
                      try {
                        await api.post('/blocks/${peer.id}');
                        if (!mounted) return;
                        showInfo(context, '${chat.title} is blocked');
                        await showReportDialog(context, targetType: 'user', targetId: peer.id);
                        _store.refreshChat(chatId);
                      } catch (e) {
                        if (mounted) showError(context, e);
                      }
                    },
                    child: const Text('Block & report'),
                  ),
                ),
              if (peer != null) const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK, I’ll be careful'),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _unreadDivider() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      key: _unreadKey,
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.symmetric(vertical: 6),
      color: (dark ? Colors.white : Brand.ink).withAlpha(dark ? 16 : 12),
      alignment: Alignment.center,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.keyboard_double_arrow_down_rounded, size: 16, color: Brand.primary),
        const SizedBox(width: 6),
        Text(_unreadAtOpen > 99 ? '99+ unread messages' : '$_unreadAtOpen unread message${_unreadAtOpen == 1 ? '' : 's'}',
            style: const TextStyle(color: Brand.primary, fontWeight: FontWeight.w700, fontSize: 12)),
      ]),
    );
  }

  /// Pick the words to quote from a message; the reply starts with them as a "> " quote.
  Future<void> _quotePart(Message m) async {
    final plain = stripFormatting(m.text).trim();
    var picked = '';
    final out = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Quote', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('Select the words to quote, or quote it all.', style: TextStyle(color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.45),
                child: SingleChildScrollView(
                  child: SelectableText(
                    plain,
                    style: const TextStyle(fontSize: 16, height: 1.4),
                    onSelectionChanged: (sel, _) => set(() => picked = sel.isValid && !sel.isCollapsed ? sel.textInside(plain).trim() : ''),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(ctx, plain), child: const Text('Quote all'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, picked), child: const Text('Quote selected'))),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (out == null || out.isEmpty || !mounted) return;
    // long picks are cut so the quote stays a quote, not a copy of the message
    final words = out.length > 600 ? '${out.substring(0, 600)}…' : out;
    final quoted = '${words.split('\n').where((l) => l.trim().isNotEmpty).map((l) => '> $l').join('\n')}\n';
    final rest = _text.text;
    final rq = rest.isEmpty ? quoted : '$quoted$rest';
    _text.value = TextEditingValue(text: rq, selection: TextSelection.collapsed(offset: rq.length));
    _startReply(m);
  }

  void _startReply(Message m) {
    if (_editing != null) _endEdit();
    setState(() => _replyTo = m);
    _focus.requestFocus();
  }

  Widget _downButton(List<Message> messages) {
    final newest = messages.isEmpty ? null : messages.first.id;
    if (newest != null && _newestSeen != null && newest > _newestSeen! && _showDown && messages.first.senderId != _store.myId) {
      _newBelow += messages.takeWhile((x) => x.id > _newestSeen!).length;
    }
    _newestSeen = newest;
    // I just sent something while reading older messages: go back down to it
    final sentNow = messages.isNotEmpty && messages.first.isLocal ? messages.first.clientId : null;
    if (sentNow != null && sentNow != _lastSent) {
      _lastSent = sentNow;
      if (_showDown) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
        });
      }
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedScale(
      scale: _showDown ? 1 : 0,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutBack,
      child: Stack(clipBehavior: Clip.none, children: [
        Material(
          color: dark ? const Color(0xFF1E2238) : Colors.white,
          shape: const CircleBorder(),
          elevation: 3,
          shadowColor: Colors.black26,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              _scroll.animateTo(0, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
              setState(() => _newBelow = 0);
            },
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(Icons.keyboard_double_arrow_down_rounded, color: dark ? Colors.white70 : Brand.ink),
            ),
          ),
        ),
        if (_newBelow > 0)
          Positioned(
            top: -6,
            left: -4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              constraints: const BoxConstraints(minWidth: 20),
              decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(12)),
              child: Text(_newBelow > 99 ? '99+' : '$_newBelow',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
            ),
          ),
      ]),
    );
  }

  Widget _messageList(Chat chat, List<Message> messages, ChatStore store) {
    final top = (_topH > 0 ? _topH : MediaQuery.viewPaddingOf(context).top + _headerH) + 6;
    Widget padded(Widget w) => ValueListenableBuilder<double>(
          valueListenable: _bottomN,
          child: w,
          builder: (_, b, child) => Padding(padding: EdgeInsets.only(top: top, bottom: b + 6), child: child),
        );
    if (_loading && messages.isEmpty) return padded(_slow ? const MessagesSkeleton() : const SizedBox.shrink());
    if (messages.isNotEmpty && _openShownMs == null) _openShownMs = _openWatch.elapsedMilliseconds;
    if (messages.isEmpty && chat.isBot) {
      return padded(BotIntro(chat: chat, onStart: () => _store.sendText(chatId, '/start')));
    }
    if (messages.isEmpty) {
      if (_error != null) return padded(Center(child: SystemBubble(text: _error!)));
      return padded(Center(child: SingleChildScrollView(child: _emptyChat(chat))));
    }
    final hasMore = store.hasMore(chatId);
    if (chat.isChannel || chat.isGroup) {
      // Count views for the posts/messages on screen (server ignores repeats).
      WidgetsBinding.instance.addPostFrameCallback((_) => store.recordViews(chatId, messages.take(40)));
    } else {
      // private chats: only forwarded posts count (a view of the channel post they came from)
      final fwd = messages.take(40).where((m) => m.forwardedFromName != null).toList();
      if (fwd.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => store.recordViews(chatId, fwd));
    }
    final stranger = _isStranger(chat);
    // Flutter asks about mounted rows when the delegate changes. Index only as
    // far into history as those lookups require, once per delegate.
    final rowIndex = <Object, int>{};
    var nextRow = 0;
    int? indexFor(Object key) {
      final known = rowIndex[key];
      if (known != null) return known;
      while (nextRow < messages.length) {
        final i = nextRow++;
        final m = messages[i];
        final album = m.albumId;
        if (album != null && i > 0 && messages[i - 1].albumId == album) continue;
        final grouped = album != null && i + 1 < messages.length && messages[i + 1].albumId == album;
        final rowKey = grouped ? 'album-${album}' : store.keyOf(m);
        rowIndex[rowKey] = i;
        if (rowKey == key) return i;
      }
      return null;
    }
    final list = SliverChildBuilderDelegate(
      childCount: messages.length + (hasMore ? 1 : 0) + (_ad != null ? 1 : 0),
      // every row has its own identity: when a message arrives the rows above simply move up,
      // nothing is rebuilt or reloaded
      findChildIndexCallback: (key) {
        if (key is! ValueKey<Object>) return null;
        final i = indexFor(key.value);
        return i == null ? null : i + (_ad != null ? 1 : 0);
      },
      (ctx, idx) {
        if (_ad != null && idx == 0) return _SoftReveal(key: const ValueKey('sponsored'), child: _adCard());
        final i = _ad != null ? idx - 1 : idx;
        if (i == messages.length) {
          return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final m = messages[i];
        if (m.albumId != null && i > 0 && messages[i - 1].albumId == m.albumId) {
          return const SizedBox.shrink(); // drawn as part of the album below
        }
        // several photos sent together are one row: `items` oldest first, `m` is the newest
        var j = i;
        if (m.albumId != null) {
          while (j + 1 < messages.length && messages[j + 1].albumId == m.albumId) {
            j++;
          }
        }
        final isAlbum = j > i;
        final items = isAlbum ? messages.sublist(i, j + 1).reversed.toList() : const <Message>[];
        final ids = isAlbum ? [for (final x in items) x.id] : [m.id];
        final head = isAlbum ? items.first : m; // the oldest part: decides the day and the stack
        final older = j + 1 < messages.length ? messages[j + 1] : null;
        final newDay = older == null ||
            older.createdAt.year != head.createdAt.year ||
            older.createdAt.month != head.createdAt.month ||
            older.createdAt.day != head.createdAt.day;
        final mine = chat.isChannel ? m.isLocal : m.senderId == store.myId;
        // stacks: same sender, same day, less than 5 minutes apart
        bool joined(Message? a, Message b) =>
            a != null &&
            !a.isSystem &&
            !b.isSystem &&
            a.senderId == b.senderId &&
            a.createdAt.year == b.createdAt.year &&
            a.createdAt.month == b.createdAt.month &&
            a.createdAt.day == b.createdAt.day &&
            a.createdAt.difference(b.createdAt).inMinutes.abs() < 5;
        final newer = i > 0 ? messages[i - 1] : null;
        final first = newDay || !joined(older, head);
        final last = !joined(newer, m);
        final showSender = chat.isGroup && !mine && (older == null || older.senderId != m.senderId || older.isSystem || newDay);
        final selecting = _selected.isNotEmpty;
        final picked = ids.every(_selected.contains);
        final local = isAlbum ? items.any((x) => x.isLocal) : m.isLocal;
        final Object rowKey = isAlbum ? 'album-${m.albumId}' : store.keyOf(m);
        final flash = isAlbum ? _flashAlbum == m.albumId : _flashId == m.id;
        void pick() {
          HapticFeedback.mediumImpact();
          FocusManager.instance.primaryFocus?.unfocus();
          setState(() => _selected.addAll(ids));
        }

        return _Vanish(
          key: ValueKey<Object>(rowKey),
          on: ids.any(_vanishing.contains),
          fresh: store.isFresh(m),
          child: Column(
            children: [
              if (newDay) DateChip(date: head.createdAt),
              if (ids.contains(_unreadMarkerId)) _unreadDivider(),
              if (m.isSystem)
                // admins who can delete messages can remove service lines too ("name changed to …")
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPress: m.id > 0 && chat.isMulti && chat.can('delete_messages') ? () => _systemMenu(m, chat) : null,
                  child: SystemBubble(text: systemText(m, store)),
                )
              else
                _selectable(
                  selecting: selecting && !local,
                  picked: picked,
                  onTap: () => setState(() => picked ? _selected.removeAll(ids) : _selected.addAll(ids)),
                  child: SwipeReply(
                    onReply: selecting || local || !chat.canPost ? null : () => _startReply(isAlbum ? items.first : m),
                    onDoubleTap: null, // one tap opens the menu right away (❤️ is the first reaction there)
                    child: Builder(
                      builder: (bctx) => AnimatedContainer(
                        key: _msgKeys.putIfAbsent(rowKey, () => GlobalKey()),
                        duration: const Duration(milliseconds: 400),
                        color: flash ? Brand.primary.withValues(alpha: 0.16) : Colors.transparent,
                        child: isAlbum
                            ? AlbumBubble(
                                items: items,
                                chat: chat,
                                isMine: mine,
                                senderName: showSender ? (m.sender?.name ?? 'Deleted Account') : null,
                                sender: m.sender,
                                firstInGroup: first,
                                lastInGroup: last,
                                showAvatar: last && chat.isGroup && !mine,
                                // a long press picks the whole album; a tap beside the photos opens the menu of its caption
                                onLongPress: local ? null : pick,
                                onTap: selecting || local ? null : () => _messageMenu(items.firstWhere((x) => x.text.isNotEmpty, orElse: () => items.first), chat, bctx),
                              )
                            : MessageBubble(
                                onReplyTap: m.replyTo == null ? null : () => _jumpToMessage(m.replyTo!.id),
                                onCommand: (chat.isBot || chat.isGroup) && chat.canPost
                                    ? (c) {
                                        HapticFeedback.selectionClick();
                                        _store.sendText(chatId, c);
                                      }
                                    : null,
                                message: m,
                                chat: chat,
                                isMine: mine,
                                showSender: showSender,
                                firstInGroup: first,
                                lastInGroup: last,
                                showAvatar: last && chat.isGroup && !mine,
                                // a tap opens the message menu; a long press picks the message (Copy · Forward · Reply · Delete on top),
                                // and more messages can then be picked with a tap
                                onLongPress: m.isLocal ? null : pick,
                                onTap: selecting ? null : () => _messageMenu(m, chat, bctx),
                                onDiscuss: chat.isChannel && chat.linkedChat != null ? () => _openChat(chat.linkedChat!.id) : null,
                                onForward: chat.isChannel && !chat.noForwards && !selecting
                                    ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => ForwardScreen(fromChatId: chatId, messageIds: [m.id])))
                                    : null,
                              ),
                      ),
                    ),
                  ),
                ),
              if (stranger && !mine && !m.isSystem && !isAlbum && m.text.isNotEmpty)
                if (ScamGuard.check(m.text) case final kind?) _scamNote(chat, kind),
            ],
          ),
        );
      },
    );
    return CustomScrollView(
      controller: _scroll,
      reverse: true,
      // build a screen's worth of older messages ahead: scrolling up stays smooth
      cacheExtent: _opening ? 0 : 900,
      slivers: [
        // the space under the newest message follows the message bar's height on its own
        ValueListenableBuilder<double>(
          valueListenable: _bottomN,
          builder: (_, b, __) => SliverToBoxAdapter(child: SizedBox(height: b + 6)),
        ),
        SliverPadding(padding: EdgeInsets.only(top: top), sliver: SliverList(delegate: list)),
      ],
    );
  }

  /// The tapped message, drawn again above the blur while its menu is open.
  Widget _lockGate(Chat chat) {
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 96,
            height: 96,
            decoration: const BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle),
            child: const Icon(Icons.lock_rounded, color: Colors.white, size: 44),
          ),
          const SizedBox(height: 16),
          const Text('This chat is locked', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('Use your fingerprint or screen lock to open it.', style: TextStyle(color: Brand.muted)),
          const SizedBox(height: 20),
          SizedBox(
            width: 200,
            child: AuroraButton(
              label: 'Unlock',
              icon: Icons.fingerprint_rounded,
              onPressed: () async {
                if (await ChatLock.unlock(context, reason: 'Open ${chat.title}') && mounted) setState(() => _unlocked = true);
              },
            ),
          ),
        ]),
      ),
    );
  }

  bool _askedCode = false;

  Future<void> _enterCode(Chat chat) async {
    final code = await ChatPasscode.askCode(context, title: 'Enter passcode', subtitle: chat.title, verify: (c) => ChatPasscode.check(chat.id, c));
    if (code != null && mounted) setState(() {});
  }

  Widget _passcodeGate(Chat chat) {
    if (!_askedCode) {
      _askedCode = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _enterCode(chat);
      });
    }
    return Scaffold(
      appBar: AppBar(title: Text(chat.title)),
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 96,
            height: 96,
            decoration: const BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle),
            child: const Icon(Icons.pin_rounded, color: Colors.white, size: 44),
          ),
          const SizedBox(height: 16),
          const Text('This chat has a passcode', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 20),
          SizedBox(width: 220, child: AuroraButton(label: 'Enter passcode', icon: Icons.dialpad_rounded, onPressed: () => _enterCode(chat))),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () async {
              if (await ChatPasscode.resetWithDevice(context, chat.id) && mounted) {
                setState(() {});
                showInfo(context, 'Passcode removed');
              }
            },
            child: const Text('Forgot passcode?'),
          ),
        ]),
      ),
    );
  }

  /// Chat menu → Passcode: set, change or remove (removing asks for the current one).
  Future<void> _passcodeMenu(Chat chat) async {
    if (!ChatPasscode.has(chat.id)) {
      final code = await ChatPasscode.askNew(context);
      if (code == null) return;
      await ChatPasscode.set(chat.id, code);
      if (!mounted) return;
      showInfo(context, 'Passcode set — this chat now asks for it when opened');
      setState(() {});
      return;
    }
    final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.password_rounded), title: const Text('Change passcode'), onTap: () => Navigator.pop(ctx, 'change')),
          ListTile(leading: const Icon(Icons.no_encryption_gmailerrorred_rounded), title: const Text('Remove passcode'), onTap: () => Navigator.pop(ctx, 'remove')),
        ]),
      ),
    );
    if (a == null || !mounted) return;
    final current = await ChatPasscode.askCode(context, title: 'Current passcode', verify: (c) => ChatPasscode.check(chat.id, c));
    if (current == null || !mounted) return;
    if (a == 'remove') {
      await ChatPasscode.remove(chat.id);
      if (mounted) showInfo(context, 'Passcode removed');
    } else {
      final code = await ChatPasscode.askNew(context);
      if (code == null) return;
      await ChatPasscode.set(chat.id, code);
      if (mounted) showInfo(context, 'Passcode changed');
    }
    if (mounted) setState(() {});
  }

  void _openChat(int id) => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: id, initial: _store.chatById(id))));

  /// In selection mode a message row gets a round check on the left and a tint; taps toggle it.
  Widget _selectable({required bool selecting, required bool picked, required VoidCallback onTap, required Widget child}) {
    if (!selecting) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        color: picked ? Brand.primary.withValues(alpha: 0.10) : Colors.transparent,
        child: Row(children: [
          Padding(
            padding: const EdgeInsets.only(left: 10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: picked ? Brand.aurora : null,
                border: picked ? null : Border.all(color: Brand.muted, width: 1.6),
              ),
              child: picked ? const Icon(Icons.check_rounded, color: Colors.white, size: 15) : null,
            ),
          ),
          Expanded(child: IgnorePointer(child: child)),
        ]),
      ),
    );
  }

  /// A fresh chat: a friendly card with Tali and one-tap greetings.
  Widget _emptyChat(Chat chat) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cleared = _store.clearedBy(chat.id) ?? (_store.isHidingHistory(chat.id) ? _store.myId : null); // who cleared it (this session), or null
    final canSend = !chat.isChannel || chat.canPost;
    return SingleChildScrollView(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
        constraints: const BoxConstraints(maxWidth: 300),
        decoration: BoxDecoration(
          color: dark ? Colors.black.withValues(alpha: 0.35) : Colors.white.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(24),
          boxShadow: dark ? null : [BoxShadow(color: Brand.ink.withValues(alpha: 0.08), blurRadius: 24, offset: const Offset(0, 8))],
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          GestureDetector(
            onTap: canSend && !chat.isSavedMessages ? () => _store.sendTavi(chatId, TaviPose.wave.name, '👋') : null,
            child: AppMascot(pose: chat.isSavedMessages ? TaviPose.think : (chat.isBot ? TaviPose.coffee : TaviPose.wave), size: 130),
          ),
          if (canSend && !chat.isSavedMessages)
            Text('Tap Tavi to say hi', style: TextStyle(fontSize: 12, color: Brand.muted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          Text(cleared != null ? '🧹 Chat history cleared' : (chat.isSavedMessages ? 'Your notes' : 'No messages yet'),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            cleared != null
                ? (cleared == _store.myId
                    ? 'You cleared the messages in this chat. New messages will show up here.'
                    : '${_store.userName(cleared)} cleared the chat history for everyone.')
                : chat.isSavedMessages
                    ? 'Save notes, links and files here. Add #tags to find them later, or send a checklist.'
                    : (canSend ? 'Send a message or tap a greeting below.' : 'Nothing has been posted yet.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.35, fontSize: 14),
          ),
          if (canSend && !chat.isSavedMessages) ...[
            const SizedBox(height: 14),
            Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
              for (final g in ['👋 Hi!', 'Hello 🙂', 'Salam 🤝'])
                ActionChip(
                  label: Text.rich(TextSpan(children: taliSpans(g, const TextStyle(fontWeight: FontWeight.w700)))),
                  onPressed: () => _store.sendText(chatId, g),
                ),
            ]),
          ],
        ]),
      ),
    );
  }

  /// "Voice chat · 4 participants   [Join]" under the header while a voice chat is live here.
  Widget _voiceChatBar(Chat chat) {
    final vc = chat.voiceChat!;
    final n = (vc['count'] as num?)?.toInt() ?? 0;
    final title = '${vc['title'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => openVoiceChat(context, chat),
          child: Ink(
            padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
            decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(18)),
            child: Row(children: [
              const Icon(Icons.graphic_eq_rounded, color: Colors.white),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title.isEmpty ? 'Voice chat' : title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                  Text('$n ${n == 1 ? 'participant' : 'participants'} · live now', style: const TextStyle(color: Colors.white, fontSize: 12)),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                child: const Text('Join', style: TextStyle(color: Brand.primary, fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _pinnedBar(Chat chat) {
    final p = chat.pinnedMessage!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      child: GlassPanel(
      radius: 18,
      ring: false,
      child: Material(
      color: Colors.transparent,
      child: InkWell(
        // one pinned message: go straight to it; several: the list (each row jumps to its message)
        onTap: () => chat.pinnedCount > 1 ? _showPins(chat) : _jumpToMessage(p.id, missing: 'The pinned message is too far back — open “Search messages” to find it'),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
          child: Row(children: [
            Container(width: 3, height: 34, decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(chat.pinnedCount > 1 ? 'Pinned message (${chat.pinnedCount})' : 'Pinned message',
                    style: const TextStyle(color: Brand.primary, fontWeight: FontWeight.w600, fontSize: 13)),
                Text(taliToPlain(p.preview), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              ]),
            ),
            if (chat.type == 'private' || chat.can('pin_messages'))
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                tooltip: 'Unpin',
                onPressed: () => _store.unpin(chat.id, p.id).catchError((e) {
                  if (mounted) showError(context, e);
                }),
              ),
          ]),
        ),
      ),
      ),
      ),
    );
  }

  Future<void> _showPins(Chat chat) async {
    try {
      final pins = await _store.listPins(chat.id);
      if (!mounted) return;
      await showModalBottomSheet<void>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
            child: ListView(shrinkWrap: true, children: [
              ListTile(
                title: Text('${pins.length} pinned message${pins.length == 1 ? '' : 's'}', style: const TextStyle(fontWeight: FontWeight.w600)),
                trailing: (chat.type == 'private' || chat.can('pin_messages')) && pins.length > 1
                    ? TextButton(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _store.unpin(chat.id, 'all');
                        },
                        child: const Text('Unpin all'),
                      )
                    : null,
              ),
              ...pins.map((m) => ListTile(
                    leading: const Icon(Icons.push_pin_outlined),
                    title: Text(taliToPlain(m.preview), maxLines: 3, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${m.sender?.name ?? chat.title} · ${chatListTime(m.createdAt)}'),
                    trailing: Icon(Icons.north_east_rounded, size: 18, color: Brand.muted),
                    onTap: () {
                      Navigator.pop(ctx);
                      _jumpToMessage(m.id, missing: 'That message is too far back — open “Search messages” to find it');
                    },
                  )),
            ]),
          ),
        ),
      );
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _toggleEmoji() {
    if (_emojiOpen) {
      setState(() {
        _emojiOpen = false;
        _panelToKeyboard = true;
      });
      _focus.requestFocus();
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } else {
      // the panel opens at once, under the keyboard that slides away: the message box stays put
      _focus.unfocus();
      SystemChannels.textInput.invokeMethod('TextInput.hide');
      setState(() {
        _emojiOpen = true;
        _panelToKeyboard = false;
      });
    }
  }

  /// The rounded message field: emoji / text / attach / camera, like modern messengers.
  /// Opens the keyboard for the message box — also when the box already has focus but the keyboard
  /// was closed (Back, a scroll, a sheet): some phones don't reopen it on a plain tap then.
  void _openKeyboard() {
    if (!_emojiOpen) KeyboardPanelSlot.expectKeyboard(); // from the panel its own space is kept
    if (_emojiOpen) {
      setState(() {
        _emojiOpen = false;
        _panelToKeyboard = true;
      });
    }
    if (!_focus.hasFocus) _focus.requestFocus();
    SystemChannels.textInput.invokeMethod<void>('TextInput.show');
  }

  Widget _inputPill(Chat chat) {
    final colors = Theme.of(context).colorScheme;
    final iconColor = colors.onSurfaceVariant;
    // the whole pill opens the keyboard, not only the text line inside it
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openKeyboard,
      child: DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 50),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        SizedBox(
          width: 44,
          height: 50,
          child: IconButton(
            tooltip: _emojiOpen ? 'Keyboard' : 'Emoji, stickers & GIFs',
            padding: const EdgeInsets.only(left: 6),
            icon: Icon(_emojiOpen ? Icons.keyboard_rounded : Icons.sentiment_satisfied_alt_rounded, color: iconColor, size: 23),
            onPressed: _toggleEmoji,
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.zero,
            child: TextField(
              controller: _text,
              focusNode: _focus,
              enableIMEPersonalizedLearning: !context.watch<AppPrefs>().incognitoKeyboard,
              enableSuggestions: !context.watch<AppPrefs>().incognitoKeyboard,
              minLines: 1,
              maxLines: 8,
              maxLength: 4096,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(fontFamily: Brand.textFont, fontSize: 16, height: 1.3),
              // select text → Bold / Italic / Strike / Code / Spoiler
              // only our own menu: Cut · Copy · Paste · Select all (+ "Format" when text is selected) —
              // no "Ask …", "Translate", "WPS Memo"… entries other apps add to the system menu
              contextMenuBuilder: (ctx, state) {
                final items = state.contextMenuButtonItems.where((i) => i.type != ContextMenuButtonType.custom).toList();
                final sel = _text.selection;
                if (sel.isValid && !sel.isCollapsed) {
                  items.insert(0, ContextMenuButtonItem(label: 'Format', onPressed: () {
                    state.hideToolbar(false);
                    setState(() => _formatOpen = true);
                  }));
                }
                return AdaptiveTextSelectionToolbar.buttonItems(anchors: state.contextMenuAnchors, buttonItems: items);
              },
              onTap: _openKeyboard,
              decoration: InputDecoration(
                hintText: _editing != null
                    ? 'Edit message'
                    : _replyTo != null
                        ? 'Write a reply'
                        : chat.slowModeSec > 0 && !chat.isAdmin
                            ? 'Message (slow mode: ${chat.slowModeSec}s)'
                            // a bot's own hint for the box (e.g. "Enter the amount")
                            : (_botKeyboard(chat)?.replyKeyboard?['input_field_placeholder'] as String?) ?? 'Message',
                hintStyle: TextStyle(color: iconColor, fontSize: 16),
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.fromLTRB(2, 14.5, 2, 14.5),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                counterText: '',
              ),
              // only the parts that depend on the text redraw while typing (not the whole chat)
              onChanged: (v) {
                // typing… while there's text; the box emptied: stop showing it at once
                _store.sendTyping(chatId, action: v.trim().isNotEmpty ? 'typing' : 'cancel');
              },
            ),
          ),
        ),
        // a bot's button menu: shown/hidden from inside the box (it doesn't take a round button of its own)
        if (_editing == null && _botKeyboard(chat) != null)
          SizedBox(
            width: 42,
            height: 50,
            child: IconButton(
              tooltip: _kbHidden ? 'Show bot menu' : 'Hide bot menu',
              padding: EdgeInsets.zero,
              icon: Icon(_kbHidden ? Icons.grid_view_rounded : Icons.keyboard_arrow_down_rounded, color: _kbHidden ? Brand.primary : iconColor, size: _kbHidden ? 21 : 26),
              onPressed: () => setState(() {
                _kbHidden = !_kbHidden;
                _kbHiddenByTyping = false;
                if (!_kbHidden) {
                  FocusManager.instance.primaryFocus?.unfocus();
                  _emojiOpen = false;
                }
              }),
            ),
          ),
        if (_editing == null)
          SizedBox(
            width: 48,
            height: 50,
            child: IconButton(
              tooltip: 'Share media, audio and more',
              padding: EdgeInsets.zero,
              icon: Transform.rotate(angle: 0.78, child: Icon(Icons.attach_file_rounded, color: iconColor, size: 22)),
              onPressed: () => _attach(),
            ),
          ),
        // send / voice button sits inside the box, at its right end; long text adds "full screen" above it
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 4, 4, 4),
          child: ListenableBuilder(
            listenable: _text,
            builder: (_, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            if ('\n'.allMatches(_text.text).length >= 3 || _text.text.length > 220)
              SizedBox(
                width: 42,
                height: 40,
                child: IconButton(
                  tooltip: 'Write in full screen',
                  padding: EdgeInsets.zero,
                  icon: Icon(Icons.open_in_full_rounded, color: iconColor, size: 19),
                  onPressed: _openFullEditor,
                ),
              ),
            _sendOrMic(),
          ]),
          ),
        ),
      ]),
      ),
    ),
    );
  }

  /// Full-screen editor for long messages; the text comes back into the message box.
  Future<void> _openFullEditor() async {
    final ctrl = TextEditingController(text: _text.text)..selection = _text.selection;
    final send = await Navigator.of(context).push<bool>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => Scaffold(
        appBar: AppBar(
          title: const Text('Message'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Done')),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton.filled(tooltip: 'Send', onPressed: () => Navigator.pop(ctx, true), icon: const Icon(Icons.send_rounded)),
            ),
          ],
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: ctrl,
              autofocus: true,
              expands: true,
              maxLines: null,
              maxLength: 4096,
              textAlignVertical: TextAlignVertical.top,
              textCapitalization: TextCapitalization.sentences,
              enableIMEPersonalizedLearning: !context.read<AppPrefs>().incognitoKeyboard,
              style: const TextStyle(fontSize: 18, height: 1.45),
              decoration: const InputDecoration(border: InputBorder.none, filled: false, hintText: 'Write your message…'),
            ),
          ),
        ),
      ),
    ));
    if (!mounted) return;
    _text.value = TextEditingValue(text: ctrl.text, selection: TextSelection.collapsed(offset: ctrl.text.length));
    ctrl.dispose();
    setState(() {});
    if (send == true && _text.text.trim().isNotEmpty) await _send();
  }

  /// Send (when there is text) or record a voice message (hold: round video).
  Widget _sendOrMic() => AnimatedSwitcher(
        duration: const Duration(milliseconds: 160),
        transitionBuilder: (child, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: child)),
        child: _text.text.trim().isNotEmpty || _editing != null || !context.read<AuthState>().feature('voice_messages')
            ? GestureDetector(
                key: const ValueKey('send'),
                onLongPress: _editing == null ? _sendOptions : null,
                child: _roundAction(
                  icon: _editing != null ? Icons.check_rounded : Icons.arrow_upward_rounded,
                  tooltip: 'Send (hold to schedule)',
                  onTap: _send,
                  size: 42,
                ),
              )
            : GestureDetector(
                key: const ValueKey('mic'),
                onLongPress: _recordVideoNote,
                child: _roundAction(icon: Icons.mic_rounded, tooltip: 'Voice message (hold for video)', onTap: _startRecording, size: 42),
              ),
      );

  Widget _roundAction({required IconData icon, required String tooltip, required VoidCallback onTap, double size = 48}) => Tooltip(
        message: tooltip,
        child: Material(
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: Ink(
            width: size,
            height: size,
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.aurora),
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
              child: Icon(icon, color: Colors.white, size: size * 0.5),
            ),
          ),
        ),
      );

  Widget _emojiPanel(double height, double safe) {
    final auth = context.read<AuthState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF12152A) : Colors.white;
    final tabs = <(IconData, String, int)>[
      (Icons.emoji_emotions_rounded, 'Emoji', 0),
      if (auth.feature('gifs')) (Icons.gif_box_rounded, 'GIFs', 2),
      if (auth.feature('stickers')) (Icons.sticky_note_2_rounded, 'Stickers', 1),
    ];
    if (!tabs.any((t) => t.$3 == _panelTab)) _panelTab = 0;
    // the tabs float over the bottom of the panel, above the phone's own bar
    final tabsBottom = safe + 10;
    final room = tabs.length > 1 ? tabsBottom + 54 : safe + 12;
    final Widget body;
    switch (_panelTab) {
      case 1:
        body = Padding(padding: EdgeInsets.only(bottom: room), child: StickerPanel(chatId: chatId));
        break;
      case 2:
        body = Padding(
          padding: EdgeInsets.only(bottom: room),
          child: GifPanel(
            chatId: chatId,
            onSearchTap: () {
              setState(() {
                _emojiOpen = false;
                _panelToKeyboard = false;
              });
              showStickerGifSheet(context, chatId, openGifs: true);
            },
          ),
        );
        break;
      default:
        body = EmojiTab(
          controller: _text,
          bottomSpace: room,
          deleteBottom: tabs.length > 1 ? tabsBottom : safe + 10,
          onTyping: () => _store.sendTyping(chatId), // emoji from the panel count as typing too
        );
    }
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.35 : 0.07), blurRadius: 12, offset: const Offset(0, -2))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            child: KeyedSubtree(key: ValueKey(_panelTab), child: SizedBox.expand(child: body)),
          ),
        ),
        if (tabs.length > 1)
          Positioned(
            left: 0,
            right: 0,
            bottom: tabsBottom,
            child: Center(
              child: Material(
                color: dark ? const Color(0xFF262B45) : Colors.white,
                elevation: 6,
                shadowColor: Colors.black.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(23),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final t in tabs)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _panelTab = t.$3),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(19),
                            gradient: t.$3 == _panelTab ? Brand.aurora : null,
                          ),
                          child: Text(
                            t.$2,
                            textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.1),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: t.$3 == _panelTab ? Colors.white : Brand.muted,
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  PopupMenuItem<String> _mi(String value, IconData icon, String text, {bool danger = false}) => PopupMenuItem<String>(
        value: value,
        height: 44,
        child: Row(children: [
          Icon(icon, size: 20, color: danger ? Colors.red : Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 14),
          Flexible(child: Text(text, style: TextStyle(color: danger ? Colors.red : null))),
        ]),
      );

  Widget _requestBar(Chat chat) {
    Future<void> act(Future<void> Function() f, {bool close = true}) async {
      try {
        await f();
        if (close && mounted) Navigator.pop(context);
      } catch (e) {
        if (mounted) showError(context, e);
      }
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
        child: GlassPanel(
        radius: 24,
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${chat.title} is not in your contacts', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 2),
          Text('Accept to reply and get notifications from this chat.', textAlign: TextAlign.center, style: TextStyle(color: Brand.muted, fontSize: 13)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: Colors.red, minimumSize: const Size.fromHeight(46)),
                onPressed: () async {
                  final ok = await confirm(context, 'Block ${chat.title}?', 'They won\'t be able to message you, and the chat is reported as spam.', ok: 'Block & report', danger: true);
                  if (ok) await act(() => _store.declineRequest(chatId, block: true, report: true));
                },
                child: const Text('Block'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                onPressed: () => act(() => _store.declineRequest(chatId)),
                child: const Text('Delete'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Brand.primary, minimumSize: const Size.fromHeight(46)),
                onPressed: () => act(() => _store.acceptRequest(chatId), close: false),
                child: const Text('Accept'),
              ),
            ),
          ]),
        ]),
        ),
      ),
    );
  }

  /// The message box is showing (not a join / blocked / request bar): the space under it is laid
  /// out by build(), below the chat.
  bool _slotUnder = false;

  Widget _bottomBar(Chat chat) {
    _slotUnder = false;
    if (chat.isRequest) return _requestBar(chat);
    if (chat.needsCaptcha) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: GlassPanel(
            radius: 22,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('This group checks new members', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const SizedBox(height: 4),
              Text('Confirm you’re a person to start chatting. Unverified members are removed after 5 minutes.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Brand.muted)),
              const SizedBox(height: 12),
              AuroraButton(
                label: 'I’m not a robot',
                icon: Icons.verified_user_rounded,
                onPressed: () async {
                  try {
                    await _store.verifyHuman(chat.id);
                  } catch (e) {
                    if (mounted) showError(context, e);
                  }
                },
              ),
            ]),
          ),
        ),
      );
    }
    if (chat.isChannel && !chat.canPost && !chat.isSuspended && !_store.removedChats.contains(chat.id)) {
      // a subscriber can't write here: one wide button, like the message box it replaces
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
          child: GlassPanel(
            radius: 26,
            ring: false,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => _chatMenu('mute', chat),
                child: SizedBox(
                  height: 50,
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(chat.isMuted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined, size: 20, color: Brand.primary),
                    const SizedBox(width: 8),
                    Text(chat.isMuted ? 'Unmute' : 'Mute', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Brand.primary)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
    }
    String? blockedText;
    Widget? blockedAction;
    if (chat.isMulti && _store.removedChats.contains(chat.id)) {
      blockedText = 'You are no longer a member of this ${chat.isChannel ? 'channel' : 'group'}.';
    } else if (chat.isSuspended) {
      blockedText = 'This group has been suspended by the moderators.';
    } else if (chat.peer?.deleted == true) {
      blockedText = 'This account was deleted.';
    } else if (chat.isRestricted) {
      blockedText = 'An admin muted you in this group until ${chatListTime(chat.restrictedUntil!)} ${messageTime(chat.restrictedUntil!)}.';
    } else if (chat.peer?.blocked == true) {
      blockedText = 'You blocked ${chat.peer!.name}. They can’t message or call you.';
      blockedAction = TextButton(onPressed: () => _chatMenu('block', chat), child: const Text('Unblock'));
    } else if (chat.peer?.blockedMe == true) {
      blockedText = '${chat.peer!.name} has blocked you. You can’t send messages or call them.';
    }
    if (blockedText != null) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
          child: GlassPanel(
            radius: 22,
            ring: false,
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            child: Row(children: [
              Icon(chat.peer?.blockedMe == true || chat.peer?.blocked == true ? Icons.block_rounded : Icons.info_outline_rounded, color: Brand.muted, size: 22),
              const SizedBox(width: 10),
              Expanded(child: Text(blockedText, style: TextStyle(color: Brand.muted, fontSize: 14, height: 1.3))),
              if (blockedAction != null) blockedAction else const SizedBox(width: 6),
            ]),
          ),
        ),
      );
    }

    final banner = _editing ?? _replyTo;
    final quote = _quote;
    _slotUnder = true;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SafeArea(
      top: false,
      bottom: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (quote != null && banner == null)
              Container(
                margin: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF1A1F35).withValues(alpha: 0.96) : Colors.white.withValues(alpha: 0.96),
                  borderRadius: BorderRadius.circular(16),
                ),
                clipBehavior: Clip.antiAlias,
                child: IntrinsicHeight(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Container(width: 4, color: Brand.violet),
                    const SizedBox(width: 10),
                    const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Icon(Icons.reply_all_rounded, color: Brand.violet, size: 22)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Replying privately', style: TextStyle(color: Brand.violet, fontWeight: FontWeight.w700, fontSize: 13)),
                          Text(taliToPlain(quote.preview), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                        ]),
                      ),
                    ),
                    IconButton(tooltip: 'Cancel private reply', icon: const Icon(Icons.close_rounded, size: 20), onPressed: () => setState(() => _quote = null)),
                  ]),
                ),
              ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              child: banner == null
                  ? const SizedBox(width: double.infinity)
                  : Container(
                      margin: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                      padding: const EdgeInsets.fromLTRB(0, 0, 0, 0),
                      decoration: BoxDecoration(
                        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF1A1F35).withValues(alpha: 0.96) : Colors.white.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, 3))],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: IntrinsicHeight(
                        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Container(width: 4, decoration: const BoxDecoration(gradient: Brand.aurora)),
                          const SizedBox(width: 10),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Icon(_editing != null ? Icons.edit_rounded : Icons.reply_rounded, color: Brand.primary, size: 22),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 7),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                                Text(
                                  _editing != null ? 'Edit message' : 'Reply to ${banner.sender?.name ?? _store.userName(banner.senderId)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Brand.primary, fontWeight: FontWeight.w700, fontSize: 13),
                                ),
                                const SizedBox(height: 1),
                                Text(_editing != null ? taliToPlain(banner.preview) : replyLabel(banner.type, banner.text, media: banner.media),
                                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                              ]),
                            ),
                          ),
                          // the photo / video / sticker being answered, small, like in the chat
                          if (_editing == null && banner.media != null && !banner.viewOnce && const ['image', 'video', 'gif', 'sticker', 'video_note'].contains(banner.type))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: ReplyThumb(media: banner.media!, type: banner.type, size: 40),
                            ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 20),
                            tooltip: 'Cancel',
                            onPressed: () {
                              if (_editing != null) {
                                _endEdit();
                              } else {
                                setState(() => _replyTo = null);
                              }
                            },
                          ),
                        ]),
                      ),
                    ),
            ),
            if ((_inline != null || _inlineLoading) && !_recording && _reviewPath == null) _inlinePanel(),
            // quick replies: "/" + shortcut (not in bot chats — "/" there means a bot command)
            if (!_recording && _reviewPath == null && _editing == null && !chat.isBot && chat.canPost && _slashShown)
              ListenableBuilder(
                listenable: _text,
                builder: (_, __) => QuickReplies.match(_text.text).isNotEmpty ? _quickRepliesPanel() : const SizedBox.shrink(),
              ),
            if (_formatOpen && _text.selection.isValid && !_text.selection.isCollapsed && !_recording && _reviewPath == null) _formatBar(),
            // one emoji typed → matching stickers above the box
            if (!_recording && _reviewPath == null && _editing == null && _emojiOnly != null && chat.canPost)
              EmojiStickerSuggestions(
                key: ValueKey(_emojiOnly),
                chatId: chatId,
                emoji: _emojiOnly!,
                onSent: () => setState(() => _text.clear()),
              ),
            if (_reviewPath != null)
              _reviewBar(chat)
            else if (_recording)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 2, 0, 2),
                child: Row(children: [
                  Expanded(
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.only(left: 2, right: 4),
                      decoration: BoxDecoration(
                        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF1C2033) : Colors.white,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: (_recPaused ? Brand.amber : const Color(0xFFE5484D)).withValues(alpha: 0.3)),
                      ),
                      child: Row(children: [
                        IconButton(
                          tooltip: 'Delete recording',
                          icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFE5484D)),
                          onPressed: () => _stopRecording(send: false),
                        ),
                        if (_recPaused)
                          const Icon(Icons.pause_circle_filled_rounded, color: Brand.amber, size: 16)
                        else
                          const RecordingDot(),
                        const SizedBox(width: 8),
                        Text(duration(_recSeconds), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
                        const SizedBox(width: 10),
                        Expanded(child: LiveWave(levels: _levels, color: _recPaused ? Brand.muted : Brand.primary)),
                        IconButton(
                          tooltip: _recPaused ? 'Continue recording' : 'Pause',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(_recPaused ? Icons.mic_rounded : Icons.pause_rounded, color: _recPaused ? Brand.primary : Brand.muted),
                          onPressed: _togglePause,
                        ),
                        IconButton(
                          tooltip: 'Stop and listen',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.stop_circle_outlined, color: Brand.muted),
                          onPressed: _stopForReview,
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _roundAction(icon: Icons.send_rounded, tooltip: 'Send voice message', onTap: () => _stopRecording(send: true)),
                ]),
              )
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (_editing == null && chat.isBot && (chat.bot?.menuUrl != null || (chat.bot?.commands.isNotEmpty ?? false)))
                    Padding(
                      padding: const EdgeInsets.only(right: 6, bottom: 3),
                      child: BotMenuButton(
                        hasApp: chat.bot?.menuUrl != null,
                        onTap: () async {
                          if (chat.bot?.menuUrl != null) {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => MiniAppScreen(botId: chat.peer!.id, url: chat.bot!.menuUrl!, title: chat.title)),
                            );
                            return;
                          }
                          final c = await pickBotCommand(context, chat.bot!);
                          if (c != null) _store.sendText(chatId, c);
                        },
                        onLongPress: (chat.bot?.commands.isNotEmpty ?? false)
                            ? () async {
                                final c = await pickBotCommand(context, chat.bot!);
                                if (c != null) _store.sendText(chatId, c);
                              }
                            : null,
                      ),
                    ),
                  if (_editing != null) const SizedBox(width: 4),
                  Expanded(child: _inputPill(chat)),
                ],
              ),
            if (!_emojiOpen && !_kbHidden && !_recording && _reviewPath == null && _editing == null && _botKeyboard(chat) != null)
              BotReplyKeyboard(
                markup: _botKeyboard(chat)!.replyKeyboard!,
                onPressed: (b) async {
                  final one = _botKeyboard(chat)!.replyKeyboard!['one_time_keyboard'] == true;
                  if (b['request_location'] == true) {
                    await _shareLocation();
                  } else if (b['request_contact'] == true) {
                    await _shareMyNumber(chat);
                  } else {
                    _store.sendText(chatId, '${b['text']}');
                  }
                  if (one && mounted) setState(() => _kbHidden = true);
                },
              ),
          ],
        ),
      ),
      ),
    ]);
  }
}


/// One row of the chat. A message that just arrived (or was just sent) slides in — the rows above
/// glide up instead of jumping — and a deleted one folds away before it leaves the list.
class _Vanish extends StatefulWidget {
  const _Vanish({super.key, required this.on, required this.child, this.fresh = false});
  final bool on;
  final bool fresh;
  final Widget child;

  @override
  State<_Vanish> createState() => _VanishState();
}

class _VanishState extends State<_Vanish> with SingleTickerProviderStateMixin {
  final _childKey = GlobalKey(); // the row keeps its state when the animation wrapper comes and goes
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
    reverseDuration: const Duration(milliseconds: 220),
    value: widget.fresh && !widget.on ? 0 : (widget.on ? 0 : 1),
  );

  @override
  void initState() {
    super.initState();
    if (!widget.on) _c.forward();
  }

  @override
  void didUpdateWidget(covariant _Vanish old) {
    super.didUpdateWidget(old);
    if (widget.on != old.on) widget.on ? _c.reverse() : _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: KeyedSubtree(key: _childKey, child: widget.child),
        builder: (_, c) {
          final leaving = _c.status == AnimationStatus.reverse || widget.on;
          final v = (leaving ? Curves.easeInCubic : Curves.easeOutCubic).transform(_c.value);
          if (v >= 1) return c!;
          return ClipRect(
            child: Align(
              alignment: leaving ? Alignment.topCenter : Alignment.bottomCenter,
              heightFactor: v,
              child: Opacity(opacity: v, child: leaving ? Transform.scale(scale: 0.92 + 0.08 * v, child: c) : c),
            ),
          );
        },
      );
}


/// Top of a chat with a stranger: a red warning when many people blocked or reported this account,
/// or a soft note when the account is brand new. Asked once per person per app start.
class _TrustBanner extends StatefulWidget {
  const _TrustBanner({required this.userId});
  final int userId;

  @override
  State<_TrustBanner> createState() => _TrustBannerState();
}

class _TrustBannerState extends State<_TrustBanner> {
  static final Map<int, Map<String, dynamic>> _cache = {};
  late Map<String, dynamic>? _t = _cache[widget.userId];
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    if (_t == null) {
      context.read<AppServices>().api.get('/users/${widget.userId}/trust').then((r) {
        final m = Map<String, dynamic>.from(r as Map);
        _cache[widget.userId] = m;
        if (mounted) setState(() => _t = m);
      }).catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    if (t == null || _hidden) return const SizedBox.shrink();
    final tags = [for (final x in (t['tags'] as List? ?? const [])) '$x'];
    // a tag confirmed by Hushavia (scam, fake, spam, harassment) says more than the report count
    final confirmed = TagLook.sorted(tags).where((x) => const ['scam', 'fake', 'spam', 'harassment'].contains(x)).toList();
    final warn = t['warn'] == true || confirmed.isNotEmpty;
    final fresh = t['new_account'] == true;
    if (!warn && !fresh) return const SizedBox.shrink();
    final strong = confirmed.any((x) => TagLook.all[x]!.strong);
    final color = warn && (strong || t['warn'] == true) ? const Color(0xFFE5484D) : const Color(0xFFE08A1E);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: 0.35))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(warn ? Icons.gpp_maybe_rounded : Icons.fiber_new_rounded, color: color, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(confirmed.isNotEmpty ? TagLook.all[confirmed.first]!.label : (warn ? 'Many people reported this account' : 'This account is new'),
                style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 14)),
            const SizedBox(height: 2),
            Text(
              confirmed.isNotEmpty
                  ? TagLook.all[confirmed.first]!.about
                  : warn
                  ? 'Several Hushavia users blocked or reported it in the last 30 days. Don’t send money, codes or personal details.'
                  : 'It was made less than a week ago and isn’t in your contacts. Be careful with requests for money or codes.',
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
          ]),
        ),
        IconButton(
          tooltip: 'Hide',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => setState(() => _hidden = true),
        ),
      ]),
    );
  }
}


/// Grows from nothing to its full height (used for the sponsored post, so the messages above glide up).
class _SoftReveal extends StatelessWidget {
  const _SoftReveal({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (_, v, c) => ClipRect(child: Align(alignment: Alignment.topCenter, heightFactor: v, child: Opacity(opacity: v, child: c))),
      );
}

/// "@bot answers this chat for you · Pause" — in your private chats that your business chatbot handles.
class _BusinessBotBanner extends StatefulWidget {
  const _BusinessBotBanner({super.key, required this.chatId});
  final int chatId;

  @override
  State<_BusinessBotBanner> createState() => _BusinessBotBannerState();
}

class _BusinessBotBannerState extends State<_BusinessBotBanner> {
  Map<String, dynamic>? _s;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppServices>().api;
    try {
      // most people have no chatbot: ask once per app run, then only for chats when there is one
      if (!await BusinessBotState.connected(api)) return;
      final r = Map<String, dynamic>.from(await api.get('/chats/${widget.chatId}/business-bot') as Map);
      if (mounted) setState(() => _s = r);
    } catch (_) {}
  }

  Future<void> _toggle() async {
    final s = _s!;
    setState(() => _busy = true);
    try {
      await context.read<AppServices>().api.post('/chats/${widget.chatId}/business-bot/${s['paused'] == true ? 'resume' : 'pause'}', {});
      if (mounted) setState(() => _s = {...s, 'paused': s['paused'] != true});
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    if (s == null || s['managed'] != true) return const SizedBox.shrink();
    final paused = s['paused'] == true;
    final name = '@${(s['bot'] as Map?)?['username'] ?? 'bot'}';
    const color = Color(0xFF6D4AFF);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: 0.30))),
      child: Row(children: [
        Icon(paused ? Icons.pause_circle_rounded : Icons.smart_toy_rounded, color: color, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(paused ? '$name is paused in this chat' : '$name answers this chat for you',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ),
        TextButton(onPressed: _busy ? null : _toggle, child: Text(paused ? 'Resume' : 'Pause')),
      ]),
    );
  }
}
