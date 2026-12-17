import '../widgets/bot_invoice_sheet.dart';
import '../widgets/login_consent_sheet.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../models/models.dart';
import '../screens/channel_screens.dart' show PublicChatPreviewScreen;
import '../screens/chat_screen.dart';
import '../screens/new_chat_screen.dart' show openInviteCode;
import '../state/chat_store.dart';
import '../utils/format.dart';

/// Full shareable links:
///   public  → https://hushavia.com/@<username>        (a post: /@<username>/<postCode>)
///   private → https://hushavia.com/i/<invite code>    (codes look like kmx-pqrt-wzn)
/// The older /c/<username> and /join/<code> links keep working.
String publicChatLink(String username) => '${AppConfig.serverUrl}/@$username';
String publicPostLink(String username, int messageId) => '${AppConfig.serverUrl}/@$username/${postCode(messageId)}';

/// A post's place in a link, scrambled ("p3k9x0q2m") so links don't show how many messages Hushavia
/// has. It is a fixed, reversible mix of the id (multiply by an odd number, mod 2^40, then xor).
String postCode(int messageId) {
  const mask = (1 << 40) - 1;
  return 'p${(((messageId * 25214903917) & mask) ^ 42470972311).toRadixString(36)}';
}

/// The message id inside a [postCode] (or a plain number from older links); null if it isn't one.
int? postIdFrom(String code) {
  final plain = int.tryParse(code);
  if (plain != null) return plain;
  if (!RegExp(r'^p[0-9a-z]{1,9}$').hasMatch(code)) return null;
  const mask = (1 << 40) - 1;
  final x = int.tryParse(code.substring(1), radix: 36);
  if (x == null || x > mask) return null;
  return ((x ^ 42470972311) * 963612709733) & mask;
}
String inviteChatLink(String code) => '${AppConfig.serverUrl}/i/$code';

/// The link as people read it: "hushavia.com/@outlookfx" (copying still gives the full https link).
String linkLabel(String link) => link.replaceFirst(RegExp(r'^https?://'), '');

/// The best link for this chat (public if it has a username, else the invite link if I can see it).
String? chatLinkOf(Chat chat) {
  final u = chat.username;
  if (u != null && u.isNotEmpty) return publicChatLink(u);
  final code = chat.inviteCode;
  return code == null ? null : inviteChatLink(code);
}

/// ('c', username) or ('join', code) for our links: hushavia://c/x, https://<our server>/join/x …
(String, String)? parseChatLink(String raw) {
  final s = raw.trim();
  final deep = RegExp(r'^hushavia://(c|join)/([A-Za-z0-9_\-]{3,64})(/\d+)?/?(\?.*)?$').firstMatch(s);
  if (deep != null) return (deep.group(1)!, deep.group(2)!);
  final uri = Uri.tryParse(s);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) return null;
  final ours = Uri.tryParse(AppConfig.serverUrl);
  if (ours == null || uri.host != ours.host) return null;
  final seg = uri.pathSegments.where((x) => x.isNotEmpty).toList();
  // /@<name> and /@<name>/<post>
  if (seg.isNotEmpty && seg[0].startsWith('@') && (seg.length == 1 || (seg.length == 2 && postIdFrom(seg[1]) != null))) {
    final name = seg[0].substring(1);
    return RegExp(r'^[A-Za-z0-9_\-]{3,64}$').hasMatch(name) ? ('c', name) : null;
  }
  // /i/<code>
  if (seg.length == 2 && seg[0] == 'i' && RegExp(r'^[A-Za-z0-9_\-]{3,64}$').hasMatch(seg[1])) return ('join', seg[1]);
  if ((seg.length == 2 || (seg.length == 3 && seg[0] == 'c' && int.tryParse(seg[2]) != null)) &&
      (seg[0] == 'c' || seg[0] == 'join') &&
      RegExp(r'^[A-Za-z0-9_\-]{3,64}$').hasMatch(seg[1])) {
    return (seg[0], seg[1]); // /c/<name>/<post> opens the channel
  }
  return null;
}

/// Opens a Hushavia chat link inside the app. Returns false when [link] isn't one of ours.
Future<bool> openChatLink(BuildContext context, String link) async {
  // a bot's coin invoice: paid right here
  final invoice = invoiceIdFromLink(link);
  if (invoice != null) {
    await showBotInvoice(context, invoice);
    return true;
  }
  // a website's "Log in with Hushavia": asked right here
  final login = loginRequestFromLink(link);
  if (login != null) {
    await showLoginConsent(context, login);
    return true;
  }
  final p = parseChatLink(link);
  if (p == null) return false;
  if (p.$1 == 'join') {
    await openInviteCode(context, p.$2);
    return true;
  }
  final store = context.read<ChatStore>();
  // bots: t.me-style links, optionally with ?start=<payload> → "/start <payload>"
  final start = RegExp(r'[?&]start=([A-Za-z0-9_\-]{1,64})').firstMatch(link)?.group(1);
  try {
    final bot = await store.botByUsername(p.$2);
    if (bot != null) {
      final chat = await store.openPrivateWith(bot);
      if (start != null) await store.sendText(chat.id, '/start $start');
      if (context.mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
      return true;
    }
  } catch (_) {
    // not a bot → a group or channel
  }
  try {
    final info = await store.publicPreview(p.$2);
    if (!context.mounted) return true;
    if (info['is_member'] == true) {
      final chat = await store.getChat((info['chat_id'] as num).toInt());
      if (context.mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (_) => PublicChatPreviewScreen(info: info)));
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
  return true;
}
