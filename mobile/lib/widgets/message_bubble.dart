import 'delivery_receipt.dart';
import 'dart:math' as math;


import 'crypto_card.dart';
import 'coin_cards.dart';
import '../screens/coins_screen.dart' show CoinIcon, fmtCoins;
import 'package:flutter/material.dart';

import 'video_note.dart';
import 'tali_emoji.dart';
import 'message_extras.dart';
import '../theme/chat_theme.dart';
import '../models/models.dart';
import 'views_badge.dart';
import '../utils/format.dart';
import 'avatar.dart';
import 'media_widgets.dart';
import 'extras.dart';
import 'poll_view.dart';
import '../screens/calls_screen.dart';
import '../screens/thread_screen.dart';
import '../screens/user_profile_screen.dart';
import '../screens/story_screens.dart' show StoryThumb;
import 'bot_widgets.dart';
import '../theme/brand.dart';
import 'link_preview.dart';
import 'sticker_widgets.dart';
import 'contact_card.dart';
import 'paid_media.dart';
import 'view_once.dart';
import 'package:provider/provider.dart';
import '../state/chat_store.dart';
import 'signal_card.dart';

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.chat,
    required this.isMine,
    required this.showSender,
    this.onLongPress,
    this.onTap,
    this.onReplyTap,
    this.onCommand,
    this.commentMode = false,
    this.firstInGroup = true,
    this.lastInGroup = true,
    this.showAvatar = false,
    this.onDiscuss,
    this.onForward,
  });

  /// Channel posts: the round share button next to the post.
  final VoidCallback? onForward;

  /// Channel posts with a discussion group: open it.
  final VoidCallback? onDiscuss;

  /// Consecutive messages from one sender are drawn as one stack (tighter gaps, joined corners).
  final bool firstInGroup;
  final bool lastInGroup;

  /// Groups: the sender's photo next to the last message of their stack.
  final bool showAvatar;

  final Message message;
  final Chat chat;
  final bool isMine;
  final bool showSender;
  final VoidCallback? onLongPress;
  final VoidCallback? onTap;
  final VoidCallback? onReplyTap;
  final void Function(String command)? onCommand;

  /// Rendering a comment under a channel post (shows real authors, no channel header).
  final bool commentMode;

  bool get _asChannel => chat.isChannel && !commentMode;

  /// Clock → one tick → two ticks → read: each step fades and pops in instead of switching abruptly.
  Widget _ticks(BuildContext context, {bool onOverlay = false}) {
    final w = _tickIcon(context, onOverlay: onOverlay);
    if (w is! Icon) return w;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (c, a) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.6, end: 1.0).animate(a), child: c)),
      child: KeyedSubtree(key: ValueKey('${w.icon?.codePoint}-${w.color?.toARGB32()}'), child: w),
    );
  }

  Widget _tickIcon(BuildContext context, {bool onOverlay = false}) {
    final m = message;
    final soft = isMine && softMineOf(context);
    final meta = onOverlay ? Colors.white : soft ? const Color(0xFF8A85AD) : isMine ? Colors.white.withAlpha(150) : ChatColors.of(context).meta;
    if (m.sendState == SendState.sending) return Icon(Icons.schedule, size: 14, color: meta);
    if (m.sendState == SendState.failed) return Icon(Icons.error, size: 15, color: Theme.of(context).colorScheme.error);
    if (chat.isSavedMessages || _asChannel) return const SizedBox.shrink();
    return deliveryReceipt(messageId: m.id, deliveredUpTo: chat.deliveredUpTo, readUpTo: chat.readUpTo, onDark: onOverlay || (isMine ? !soft : Theme.of(context).brightness == Brightness.dark));
  }

  Widget _body(BuildContext context, Color accent) {
    final m = message;
    if (m.paidLocked) return PaidMediaLocked(message: m);
    if (m.viewOnce) {
      return ViewOnceBubble(message: m, isMine: isMine, color: isMine ? MineInk.line(context) : accent, myId: context.read<ChatStore>().myId);
    }
    switch (m.type) {
      case 'image':
        return ClipRRect(borderRadius: BorderRadius.circular(12), child: MessageImage(message: m));
      case 'video':
        return MessageVideo(message: m, isMine: isMine);
      case 'voice':
        return VoicePlayer(message: m, color: isMine ? MineInk.line(context) : accent, isMine: isMine, title: isMine ? 'You' : (m.sender?.name ?? chat.title));
      case 'video_note':
        return VideoNoteBubble(message: m, size: 200, isMine: isMine);
      case 'sticker': // a sticker sent as a reply sits inside the bubble, under the quote
        return StickerView(message: m, size: 120);
      case 'file':
        if (AudioFilePlayer.isAudio(m)) return AudioFilePlayer(message: m, color: isMine ? MineInk.line(context) : accent, isMine: isMine);
        return MessageFile(message: m, color: accent);
      case 'poll':
        return PollView(message: m, accent: accent);
      case 'location':
        return LocationView(message: m, accent: accent);
      case 'gif':
        return GifView(message: m);
      case 'contact':
        return ContactCardView(message: m, accent: accent);
      case 'crypto':
        return CryptoCard(message: m, isMine: isMine, chat: chat);
      case 'gift':
        return GiftCard(message: m, isMine: isMine);
      case 'giveaway':
        return GiveawayCard(message: m);
      case 'signal':
        return SignalCard(message: m, isMine: isMine, chat: chat);
      case 'call':
        return CallLogBubble(message: m, isMine: isMine, peer: chat.peer, accent: accent);
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final m = message;
    final bg = isMine ? ChatColors.of(context).mine : ChatColors.of(context).other;
    final themed = mineGradientOf(context);
    // My bubbles are deep ink with light text, so they use the dark theme inside.
    // on my violet bubble the accent (reply bar, links, names) is a light lilac so it stays readable
    final soft = isMine && softMineOf(context);
    // on a dark bubble the sender's colour is lightened so names, quotes and "Forwarded from" stay readable
    final accent = soft
        ? MineInk.accent
        : isMine
            ? const Color(0xFFDCD3FF)
            // channel posts have no sender: they use the app's violet, not the colour of user #0
            : _asChannel
                ? (dark ? Brand.primaryLight : Brand.primary)
                : (dark ? Color.lerp(colorForId(m.senderId ?? 0), Colors.white, 0.38)! : colorForId(m.senderId ?? 0));
    // a TP / SL update under a trade signal is drawn as a small card, not as its fallback text
    final signalUpdate = SignalUpdateView.of(m);
    final hasText = m.text.isNotEmpty && m.type != 'poll' && m.type != 'location' && signalUpdate == null;
    final colors = ChatColors.of(context);
    final meta = soft ? const Color(0xFF8A85AD) : isMine ? Colors.white.withAlpha(150) : colors.meta;
    final textColor = soft ? MineInk.ink : isMine ? Colors.white : scheme.onSurface;
    final reserveAvatar = chat.isGroup && !isMine && !_asChannel && !commentMode;
    // a photo / video on its own: no padding around it, the time sits on the picture
    final mediaOnly = (m.type == 'image' || m.type == 'video') &&
        !m.viewOnce &&
        !m.paidLocked &&
        !hasText &&
        m.replyTo == null &&
        m.quote == null &&
        m.storyRef == null &&
        m.forwardedFromName == null &&
        !(showSender && !isMine) &&
        !_asChannel &&
        m.reactions.isEmpty &&
        m.inlineKeyboard.isEmpty;

    final big = m.type == 'text' && m.replyTo == null && m.forwardedFromName == null && m.quote == null && m.inlineKeyboard.isEmpty && !m.viewOnce
        ? bigEmojiCount(m.text)
        : 0;
    if (((m.type == 'sticker' || m.type == 'video_note') && m.replyTo == null) || big > 0) {
      // stickers float without a bubble; a small time chip sits under them
      return _withAvatar(
        context,
        reserveAvatar,
        GestureDetector(
          onLongPress: onLongPress,
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: EdgeInsets.fromLTRB(reserveAvatar ? 2 : 10, 3, 10, 3),
            child: Column(crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (showSender && !isMine)
                Text(m.sender?.name ?? 'Deleted Account', style: TextStyle(color: colorForId(m.senderId ?? 0), fontWeight: FontWeight.w600, fontSize: 13)),
              if (big > 0)
                BigEmoji(text: m.text.trim(), count: big, fresh: DateTime.now().difference(m.createdAt).inSeconds.abs() < 8)
              else if (m.type == 'video_note')
                VideoNoteBubble(message: m, isMine: isMine)
              else
                StickerView(message: m),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(color: Colors.black.withAlpha(175), borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(messageTime(m.createdAt), style: const TextStyle(fontSize: 11, color: Colors.white)),
                  if (isMine) ...[const SizedBox(width: 3), _ticks(context, onOverlay: true)],
                ]),
              ),
              ReactionChips(message: m),
            ]),
          ),
        ),
      );
    }

    // a plain text message: the time and ticks sit at the end of the last line (no extra row)
    final inlineMeta = m.type == 'text' &&
        hasText &&
        !_asChannel &&
        !commentMode &&
        m.linkPreview == null &&
        m.reactions.isEmpty &&
        m.inlineKeyboard.isEmpty &&
        !(m.sendState == SendState.failed && m.errorText != null) &&
        !hasChecklist(m.text) &&
        !isOnlyTali(m.text) &&
        !_rtl.hasMatch(m.text);
    final children = <Widget>[
      if (_asChannel && !isMine)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(chat.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
            // the real badge, only for channels Hushavia verified
            if (chat.isVerified)
              const Padding(padding: EdgeInsets.only(left: 3), child: Icon(Icons.verified_rounded, size: 14, color: Brand.sky)),
          ]),
        ),
      if (showSender && !isMine && !_asChannel)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(m.sender?.name ?? 'Deleted Account',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: colorForId(m.senderId ?? 0), fontWeight: FontWeight.w600, fontSize: 13)),
            ),
            if (m.senderBadge != null) ...[
              const SizedBox(width: 6),
              Text(
                '${m.senderBadge!['text']}',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: m.senderBadge!['kind'] == 'tag' ? colorForId(m.senderId ?? 0).withValues(alpha: 0.85) : (dark ? Colors.white54 : const Color(0xFF7A8099)),
                ),
              ),
            ],
          ]),
        ),
      if (m.viaBot != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Text('via @${m.viaBot}', style: TextStyle(color: accent, fontWeight: FontWeight.w700, fontSize: 12)),
        ),
      if (m.forwardedFromName != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.shortcut_rounded, size: 14, color: accent),
            const SizedBox(width: 4),
            Flexible(
              child: Text('Forwarded from ${m.forwardedFromName}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      if (m.replyTo != null && signalUpdate == null)
        GestureDetector(
          onTap: onReplyTap,
          child: ConstrainedBox(
            // never squeezed to a few letters by a short answer ("ok"): the quote gets real room
            constraints: const BoxConstraints(minWidth: 190),
            child: Container(
              margin: const EdgeInsets.only(bottom: 5),
              padding: const EdgeInsets.fromLTRB(9, 5, 6, 5),
              decoration: BoxDecoration(
                color: accent.withAlpha(isMine ? 40 : 26),
                border: Border(left: BorderSide(color: accent, width: 3)),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (m.replyTo!.media != null && !m.replyTo!.deleted && const ['image', 'video', 'gif', 'sticker', 'video_note'].contains(m.replyTo!.type)) ...[
                  ReplyThumb(media: m.replyTo!.media!, type: m.replyTo!.type, size: 36),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(m.replyTo!.senderName.isEmpty ? chat.title : m.replyTo!.senderName,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontWeight: FontWeight.w700, fontSize: 12)),
                      Text(
                        replyLabel(m.replyTo!.type, m.replyTo!.text, deleted: m.replyTo!.deleted, media: m.replyTo!.media),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: textColor.withAlpha(215)),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ),
      if (m.quote != null) _quoteBlock(m.quote!, accent, textColor),
      if (m.storyRef != null) _storyBlock(m.storyRef!, accent, textColor),
      if (signalUpdate != null) SignalUpdateView(data: signalUpdate, isMine: isMine, onTap: m.replyTo != null ? onReplyTap : null),
      if (m.type != 'text' && !mediaOnly) _body(context, accent),
      if (mediaOnly)
        Stack(children: [
          ClipRRect(borderRadius: BorderRadius.circular(16), child: _body(context, accent)),
          Positioned(
            right: 6,
            bottom: 6,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(color: Colors.black.withAlpha(175), borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (m.editedAt != null) const Text('edited · ', style: TextStyle(fontSize: 11, color: Colors.white)),
                  Text(messageTime(m.createdAt), style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600)),
                  if (isMine) ...[const SizedBox(width: 3), _ticks(context, onOverlay: true)],
                ]),
              ),
            ),
          ),
        ]),
      if (m.type != 'text' && hasText) const SizedBox(height: 4),
      if (hasText)
        if (m.type == 'text' && hasChecklist(m.text))
          ChecklistText(message: m, canTick: isMine && !m.isLocal, style: TextStyle(fontFamily: Brand.textFont, fontSize: 16, height: 1.35, color: textColor))
        else if (inlineMeta)
          Stack(children: [
            MessageText(
              m.text,
              style: TextStyle(fontFamily: Brand.textFont, fontSize: 16, height: 1.35, color: textColor),
              onCommand: onCommand,
              // an invisible copy of the time keeps its place free at the end of the text
              trailing: WidgetSpan(
                alignment: PlaceholderAlignment.bottom,
                child: ExcludeSemantics(
                  child: IgnorePointer(child: Opacity(opacity: 0, child: Padding(padding: const EdgeInsets.only(left: 10), child: _metaRow(context, meta, ghost: true)))),
                ),
              ),
            ),
            Positioned(right: 0, bottom: 1.5, child: _metaRow(context, meta)),
          ])
        else
          MessageText(m.text, style: TextStyle(fontFamily: Brand.textFont, fontSize: 16, height: 1.35, color: textColor), onCommand: onCommand),
      if (m.linkPreview != null && m.type == 'text') LinkPreviewCard(data: m.linkPreview!, accent: accent),
      ReactionChips(message: m),
      if (m.inlineKeyboard.isNotEmpty) InlineKeyboard(message: m, botId: m.senderId, botName: m.sender?.name ?? chat.title),
      if (!mediaOnly && !inlineMeta) const SizedBox(height: 2),
      if (!mediaOnly && _asChannel)
        // channel post footer: who wrote it on the left; views, edited and time on the right
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(children: [
            if (m.authorSignature != null) ...[
              Icon(Icons.edit_rounded, size: 12, color: meta),
              const SizedBox(width: 3),
              Flexible(child: Text(m.authorSignature!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: meta, fontWeight: FontWeight.w600))),
            ],
            const Spacer(),
            const SizedBox(width: 10),
            if (m.tips > 0) ...[
              const CoinIcon(size: 13),
              const SizedBox(width: 3),
              Text(fmtCoins(m.tips), style: TextStyle(fontSize: 12, color: meta, fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
            ],
            if (!m.isLocal) ...[
              ViewsBadge(count: m.views, color: meta),
              const SizedBox(width: 8),
            ],
            if (m.editedAt != null)
              GestureDetector(
                onTap: m.isLocal ? null : () => showEditHistory(context, m),
                child: Padding(padding: const EdgeInsets.only(right: 6), child: Text('edited', style: TextStyle(fontSize: 12, color: meta, fontStyle: FontStyle.italic))),
              ),
            Text(messageTime(m.createdAt), style: TextStyle(fontSize: 12, color: meta, fontFeatures: const [FontFeature.tabularFigures()])),
            if (m.isLocal) ...[const SizedBox(width: 3), _ticks(context)],
          ]),
        ),
      if (!mediaOnly && !_asChannel && !inlineMeta) _metaRow(context, meta),
      if (m.sendState == SendState.failed && m.errorText != null)
        Text(m.errorText!, style: TextStyle(color: scheme.error, fontSize: 12)),
      if (_asChannel && onDiscuss != null && !m.isLocal)
        InkWell(
          onTap: onDiscuss,
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.forum_rounded, size: 15, color: accent),
              const SizedBox(width: 6),
              Text('Discuss', style: TextStyle(color: accent, fontWeight: FontWeight.w600, fontSize: 13)),
            ]),
          ),
        ),
      if (_asChannel && chat.commentsEnabled && !m.isLocal && !m.isSystem && m.threadId == null) ...[
        const SizedBox(height: 6),
        Divider(height: 1, thickness: 0.8, color: meta.withValues(alpha: 0.25)),
        InkWell(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ThreadScreen(chat: chat, root: m))),
          child: Padding(
            padding: const EdgeInsets.only(top: 7, bottom: 1),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: accent.withValues(alpha: 0.14), shape: BoxShape.circle),
                child: Icon(Icons.forum_rounded, size: 13, color: accent),
              ),
              const SizedBox(width: 8),
              Text(m.commentsCount == 0 ? 'Leave a comment' : '${compactNumber(m.commentsCount)} comment${m.commentsCount == 1 ? '' : 's'}',
                  style: TextStyle(color: accent, fontWeight: FontWeight.w700, fontSize: 13)),
              const Spacer(),
              Icon(Icons.chevron_right_rounded, size: 19, color: accent),
            ]),
          ),
        ),
      ],
    ];

    // a short text post in a channel was a wide card with a lot of empty space: text posts take the
    // width their words need (cards, pictures, polls and previews keep the full width)
    final fitText = _asChannel && m.type == 'text' && m.linkPreview == null && m.inlineKeyboard.isEmpty && !mediaOnly &&
        m.meta?['signal_update'] == null && (m.replyTo == null || m.replyTo!.media == null);
    final cardWidth = math.min(MediaQuery.sizeOf(context).width * 0.84, 520.0);
    final bubble = GestureDetector(
        onLongPress: onLongPress,
        onTap: onTap,
        child: Container(
          constraints: fitText
              ? BoxConstraints(minWidth: math.min(170.0, cardWidth), maxWidth: cardWidth)
              : _asChannel
              ? BoxConstraints.tightFor(width: cardWidth)
              : BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * (reserveAvatar ? 0.72 : 0.78)),
          margin: EdgeInsets.fromLTRB(showAvatar || reserveAvatar ? 0 : 8, firstInGroup ? 4 : 1, 8, lastInGroup ? 4 : 1),
          padding: mediaOnly ? const EdgeInsets.all(3) : const EdgeInsets.fromLTRB(12, 8, 12, 7),
          decoration: BoxDecoration(
            color: isMine && (themed != null || !dark) ? null : bg,
            gradient: isMine ? (themed ?? (dark ? null : Brand.mineGradient)) : null,
            // "Pebble" bubbles: very round, with a soft inner corner instead of a tail.
            // stacked messages share a straighter edge, the last one closes the stack with a round corner
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(isMine ? 20 : (firstInGroup ? 8 : 6)),
              topRight: Radius.circular(isMine ? (firstInGroup ? 8 : 6) : 20),
              bottomLeft: Radius.circular(isMine ? 20 : (lastInGroup ? 20 : 6)),
              bottomRight: Radius.circular(isMine ? (lastInGroup ? 20 : 6) : 20),
            ),
            // no drop shadows: a hairline edge reads just as well and scrolling long chats stays smooth
            border: soft
                ? Border.all(color: const Color(0xFFD8CFFF), width: 0.8)
                : isMine ? null : Border.all(color: dark ? Colors.white.withAlpha(16) : const Color(0xFFE6E8F0), width: 0.8),
          ),
          child: Theme(
            data: isMine && !soft ? _inkTheme : Theme.of(context),
            // everything inside (polls, contacts, files…) writes in the bubble's own ink unless it picks a colour
            child: DefaultTextStyle.merge(
              style: TextStyle(color: textColor),
              child: fitText
                // as wide as the longest line (or the footer), the footer spread across that
                ? IntrinsicWidth(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children))
                : _asChannel
                // channel posts are full cards (like a feed), so the footer can spread across them
                ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: children)
                : Column(
                    crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: children,
                  ),
            ),
          ),
        ),
      );
    if (_asChannel && onForward != null && !m.isLocal && !m.isSystem) {
      // channel post + a round "share" button beside it, like a magazine feed
      return Align(
        alignment: Alignment.centerLeft,
        child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Flexible(child: bubble),
          Padding(
            padding: EdgeInsets.only(bottom: lastInGroup ? 5 : 3, right: 6),
            child: Material(
              color: dark ? Colors.white.withAlpha(26) : Colors.black.withAlpha(64),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onForward,
                child: const Padding(padding: EdgeInsets.all(7), child: Icon(Icons.shortcut_rounded, size: 18, color: Colors.white)),
              ),
            ),
          ),
        ]),
      );
    }
    return _withAvatar(context, reserveAvatar, bubble);
  }

  static final _rtl = RegExp(r'[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]');

  /// Sender signature · views · edited · time · ticks (not for channel posts: they have a wider footer).
  Widget _metaRow(BuildContext context, Color meta, {bool ghost = false}) {
    final m = message;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (m.authorSignature != null) Text('${m.authorSignature} · ', style: TextStyle(fontSize: 11, color: meta)),
        // groups: how many members saw it; anywhere: a forwarded channel post shows the post's views
        if ((chat.isGroup || m.forwardedFromName != null) && m.views > 0 && !m.isLocal) ...[ViewsBadge(count: m.views, color: meta, fontSize: 11), const SizedBox(width: 6)],
        if (m.editedAt != null)
          GestureDetector(
            onTap: m.isLocal || ghost ? null : () => showEditHistory(context, m),
            child: Text('edited · ', style: TextStyle(fontSize: 11, color: meta, fontStyle: FontStyle.italic)),
          ),
        Text(messageTime(m.createdAt), style: TextStyle(fontSize: 11, color: meta)),
        if (isMine) ...[const SizedBox(width: 3), ghost ? _tickIcon(context) : _ticks(context)],
      ],
    );
  }

  /// Group chats keep a column on the left for the sender's photo (next to the last message of a stack).
  Widget _withAvatar(BuildContext context, bool reserveAvatar, Widget bubble) {
    final m = message;
    if (!reserveAvatar) {
      return Align(alignment: isMine ? Alignment.centerRight : Alignment.centerLeft, child: bubble);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(8, 0, 6, lastInGroup ? 3 : 1),
        child: SizedBox(
          width: 32,
          height: 32,
          child: showAvatar && m.sender != null
              ? GestureDetector(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => UserProfileScreen(userId: m.sender!.id))),
                  child: ClipOval(child: Avatar(id: m.sender!.id, name: m.sender!.name, url: m.sender!.avatarAbsolute, size: 32)),
                )
              : null,
        ),
      ),
      Flexible(child: Align(alignment: Alignment.centerLeft, child: bubble)),
    ]);
  }

  static final ThemeData _inkTheme = Brand.dark();

  /// "Replied to your story" / "Reacted to your story" with a small preview.
  Widget _storyBlock(Map<String, dynamic> st, Color accent, Color textColor) {
    final reaction = st['reaction'] != null;
    final mention = st['mention'] == true;
    final label = mention
        ? (isMine ? 'You mentioned them in your story' : 'Mentioned you in their story')
        : isMine
            ? (reaction ? 'You reacted to their story' : 'You replied to their story')
            : (reaction ? 'Reacted to your story' : 'Replied to your story');
    final caption = '${st['caption'] ?? ''}';
    final media = st['media'] is Map ? MediaInfo.fromJson(Map<String, dynamic>.from(st['media'] as Map)) : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: accent.withAlpha(isMine ? 40 : 26),
        border: Border(left: BorderSide(color: accent, width: 3)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 36, height: 52, child: StoryThumb(media: media, size: 52))),
        const SizedBox(width: 8),
        Flexible(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(mention ? Icons.alternate_email_rounded : (reaction ? Icons.add_reaction_rounded : Icons.amp_stories_rounded), size: 13, color: accent),
              const SizedBox(width: 4),
              Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontWeight: FontWeight.w600, fontSize: 12))),
            ]),
            Text(caption.isNotEmpty ? caption : (st['kind'] == 'video' ? 'Video story' : 'Photo story'),
                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: textColor.withAlpha(210))),
          ]),
        ),
        const SizedBox(width: 4),
      ]),
    );
  }

  /// "Replying privately" quote of a group message.
  Widget _quoteBlock(Map<String, dynamic> q, Color accent, Color textColor) {
    final from = '${q['sender_name'] ?? ''}';
    final where = '${q['chat_title'] ?? ''}';
    final text = '${q['text'] ?? ''}';
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.fromLTRB(9, 5, 10, 5),
      decoration: BoxDecoration(
        color: accent.withAlpha(isMine ? 40 : 26),
        border: Border(left: BorderSide(color: accent, width: 3)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.reply_all_rounded, size: 13, color: accent),
          const SizedBox(width: 4),
          Flexible(
            child: Text(where.isEmpty ? from : '$from · $where',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontWeight: FontWeight.w600, fontSize: 12)),
          ),
        ]),
        Text(text.isEmpty ? _typeLabel('${q['type'] ?? ''}') : stripFormatting(text),
            maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: textColor.withAlpha(210))),
      ]),
    );
  }

  static String _typeLabel(String type) => switch (type) {
        'image' => 'Photo',
        'video' => 'Video',
        'voice' => 'Voice message',
        'video_note' => 'Video message',
        'file' => 'File',
        'poll' => 'Poll',
        'signal' => 'Trade signal',
        'crypto' => 'Crypto',
        'gift' => 'Gift',
        'giveaway' => 'Giveaway',
        'contact' => 'Contact',
        'location' => 'Location',
        'sticker' => 'Sticker',
        'gif' => 'GIF',
        _ => 'Message',
      };
}

/// What a reply shows of the message it answers: its text, or "📷 Photo", "🎤 Voice message"…
String replyLabel(String type, String text, {bool deleted = false, MediaInfo? media}) {
  if (deleted) return 'Deleted message';
  final t = taliToPlain(stripFormatting(wellFormed(text))).replaceAll('\n', ' ').trim();
  final kind = switch (type) {
    'image' => '📷 Photo',
    'video' => '🎬 Video',
    'gif' => 'GIF',
    'sticker' => 'Sticker',
    'voice' => '🎤 Voice message',
    'video_note' => '⏺ Video message',
    'file' => media?.isAudio == true ? '🎵 ${media!.audioTitle}' : '📄 File',
    'poll' => '📊 Poll',
    'location' => '📍 Location',
    'contact' => '👤 Contact',
    'crypto' => '💸 Crypto',
    'gift' => '🎁 Gift',
    'giveaway' => '🎉 Giveaway',
    'signal' => '📈 Trade signal',
    _ => '',
  };
  if (t.isNotEmpty) return t; // a caption says more than the kind
  return kind.isEmpty ? 'Message' : kind;
}

/// Small square picture of the photo / video / sticker a reply answers.
class ReplyThumb extends StatelessWidget {
  const ReplyThumb({super.key, required this.media, required this.type, this.size = 36});
  final MediaInfo media;
  final String type;
  final double size;

  @override
  Widget build(BuildContext context) {
    final video = type == 'video' || type == 'video_note' || media.kind == 'video';
    return ClipRRect(
      borderRadius: BorderRadius.circular(type == 'video_note' ? size : 6),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(fit: StackFit.expand, children: [
          StoryThumb(media: media, size: size),
          if (video && media.kind != 'video')
            const Center(child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 18, shadows: [Shadow(blurRadius: 4)])),
        ]),
      ),
    );
  }
}

class SystemBubble extends StatelessWidget {
  const SystemBubble({super.key, required this.text, this.date = false});
  final String text;
  final bool date;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: date ? 10 : 6, horizontal: 24),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          // no blur in the message list (costly while scrolling): a soft solid chip
          child: Builder(
            builder: (_) => Container(
              padding: EdgeInsets.symmetric(horizontal: date ? 14 : 12, vertical: 5),
              decoration: BoxDecoration(
                color: dark ? const Color(0xFF1E2338).withAlpha(230) : Colors.white.withAlpha(225),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: dark ? Colors.white.withAlpha(14) : Colors.white.withAlpha(230), width: 0.8),
              ),
              child: Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: dark ? Colors.white.withAlpha(200) : const Color(0xFF4E556B),
                    fontSize: date ? 12 : 12.5,
                    fontWeight: date ? FontWeight.w700 : FontWeight.w600,
                    letterSpacing: date ? 0.3 : 0,
                  )),
            ),
          ),
        ),
      ),
    );
  }
}

class DateChip extends StatelessWidget {
  const DateChip({super.key, required this.date});
  final DateTime date;

  @override
  Widget build(BuildContext context) => SystemBubble(text: dateSeparator(date), date: true);
}


/// Emoji test by code point (no regex Unicode properties: not every Android runtime has them).
bool _isPictographic(int r) =>
    (r >= 0x1F000 && r <= 0x1FAFF) || // emoji, flags, skin tones, symbols & pictographs
    (r >= 0x2600 && r <= 0x27BF) || // misc symbols, dingbats (☀ ❤ ✅)
    (r >= 0x2300 && r <= 0x23FF) || // ⌚ ⏰
    (r >= 0x2B00 && r <= 0x2BFF) || // ⭐ ⬆
    (r >= 0x2190 && r <= 0x21FF) || // arrows
    (r >= 0x25A0 && r <= 0x25FF) || // ▶ ◀
    r == 0x00A9 || r == 0x00AE || r == 0x203C || r == 0x2049 || r == 0x2122 || r == 0x2139 ||
    r == 0x24C2 || r == 0x2934 || r == 0x2935 || r == 0x3030 || r == 0x303D || r == 0x3297 || r == 0x3299;

bool _isEmojiGlue(int r) =>
    r == 0x200D || r == 0xFE0F || r == 0xFE0E || r == 0x20E3 || (r >= 0xE0020 && r <= 0xE007F) || // ZWJ, variation, keycap, tags
    r == 0x23 || r == 0x2A || (r >= 0x30 && r <= 0x39); // # * 0-9 (keycaps)

/// 1–3 emoji and nothing else → how many (shown big, without a bubble); otherwise 0.
int bigEmojiCount(String text) {
  final t = text.replaceAll(RegExp(r'\s'), '');
  if (t.isEmpty || t.length > 48) return 0;
  var pictographic = false;
  for (final r in t.runes) {
    if (_isPictographic(r)) {
      pictographic = true;
    } else if (!_isEmojiGlue(r)) {
      return 0;
    }
  }
  if (!pictographic) return 0;
  final n = t.characters.length;
  return n <= 3 ? n : 0;
}

/// Emoji sent on their own: large, with a soft shadow; a fresh one pops in.
class BigEmoji extends StatelessWidget {
  const BigEmoji({super.key, required this.text, required this.count, this.fresh = false});
  final String text;
  final int count;
  final bool fresh;

  @override
  Widget build(BuildContext context) {
    final size = switch (count) { 1 => 76.0, 2 => 58.0, _ => 48.0 };
    final glyph = Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Text(
        text,
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontSize: size,
          height: 1.15,
          letterSpacing: count > 1 ? 2 : 0,
          shadows: [Shadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 10, offset: const Offset(0, 4))],
        ),
      ),
    );
    if (!fresh) return glyph;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.4, end: 1),
      duration: const Duration(milliseconds: 520),
      curve: Curves.elasticOut,
      builder: (_, v, child) => Transform.scale(scale: v, child: child),
      child: glyph,
    );
  }
}
