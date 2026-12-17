import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/services.dart';
import '../theme/brand.dart';
import '../utils/format.dart';

/// A website's "Log in with Hushavia" link (https://hushavia.com/developers/login/?bot=…&redirect_uri=…),
/// as the query parameters, or null.
Map<String, String>? loginRequestFromLink(String link) {
  final u = Uri.tryParse(link.trim());
  if (u == null || !(u.host == 'hushavia.com' || u.host == 'www.hushavia.com')) return null;
  if (u.path != '/developers/login/' && u.path != '/developers/login') return null;
  final bot = u.queryParameters['bot'], back = u.queryParameters['redirect_uri'];
  if (bot == null || back == null) return null;
  return {'bot': bot, 'redirect_uri': back, if (u.queryParameters['state'] != null) 'state': u.queryParameters['state']!};
}

/// Asks the person, in the app, whether to log in to the website; on yes the browser goes back to
/// the site with the one-time code. The server checks the site is on the bot's own list.
Future<void> showLoginConsent(BuildContext context, Map<String, String> req) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _LoginSheet(req: req),
    );

class _LoginSheet extends StatefulWidget {
  const _LoginSheet({required this.req});
  final Map<String, String> req;
  @override
  State<_LoginSheet> createState() => _LoginSheetState();
}

class _LoginSheetState extends State<_LoginSheet> {
  Map<String, dynamic>? _r;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final q = Uri(queryParameters: {'bot': widget.req['bot']!, 'redirect_uri': widget.req['redirect_uri']!}).query;
      final r = await context.read<AppServices>().api.get('/login/check?$q');
      if (mounted) setState(() => _r = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _allow() async {
    setState(() => _busy = true);
    try {
      final r = Map<String, dynamic>.from(await context.read<AppServices>().api.post('/login/authorize', widget.req) as Map);
      final back = Uri.parse('${r['redirect']}');
      if (mounted) Navigator.pop(context);
      await launchUrl(back, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final hint = TextStyle(color: Theme.of(context).hintColor);
    if (r == null) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Center(child: _error != null ? Text(_error!, textAlign: TextAlign.center) : const CircularProgressIndicator()),
        ),
      );
    }
    final bot = Map<String, dynamic>.from(r['bot'] as Map);
    final you = Map<String, dynamic>.from(r['you'] as Map);
    final site = '${r['site']}'.replaceFirst(RegExp(r'^https?://'), '');
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Log in to $site', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text.rich(TextSpan(style: hint, children: [
            const TextSpan(text: 'with '),
            TextSpan(text: '${bot['name']} · @${bot['username']}', style: const TextStyle(fontWeight: FontWeight.w700)),
            if (bot['verified'] == true) const TextSpan(text: '  ✓ Verified', style: TextStyle(color: Brand.green)),
          ])),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Text('You', style: hint),
              const SizedBox(width: 12),
              Expanded(
                child: Text('${you['name']}${you['username'] != null ? ' · @${you['username']}' : ''}',
                    textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          const Text('The website will get your name, username and Hushavia ID. It won’t get your phone number, email, chats or contacts.'),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Brand.rose))),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel'))),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : _allow,
                child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)) : const Text('Allow'),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
