import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_client.dart';
import '../core/services.dart';
import '../theme/brand.dart';
import '../utils/format.dart';
import '../widgets/premium.dart';
import '../state/auth_state.dart';
import 'catalog_screen.dart';
import 'orders_screen.dart';

/// Quick replies, cached for the composer ("/" in any chat shows them).
class QuickReplies {
  static List<Map<String, dynamic>> list = [];
  static bool _loaded = false;

  static Future<void> load(AppServices s, {bool force = false}) async {
    if (_loaded && !force) return;
    try {
      list = (await s.api.get('/me/quick-replies') as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _loaded = true;
    } catch (_) {}
  }

  /// Replies whose shortcut starts with what's typed after "/".
  static List<Map<String, dynamic>> match(String typed) {
    if (!typed.startsWith('/') || typed.contains(' ') || typed.contains('\n')) return const [];
    final q = typed.substring(1).toLowerCase();
    return list.where((r) => '${r['shortcut']}'.startsWith(q)).take(6).toList();
  }
}

/// Whether this person has a business chatbot (asked once per app run; the Business screen keeps it current).
class BusinessBotState {
  static Future<bool>? _known;

  static Future<bool> connected(ApiClient api) => _known ??= api.get('/me/business-bot').then((r) => (r as Map)['connection'] != null).catchError((_) {
        _known = null;
        return false;
      });

  static void set(bool on) => _known = Future.value(on);
}

const _days = [('mon', 'Monday'), ('tue', 'Tuesday'), ('wed', 'Wednesday'), ('thu', 'Thursday'), ('fri', 'Friday'), ('sat', 'Saturday'), ('sun', 'Sunday')];

/// Settings → Hushavia Business: greeting, away message, working hours, quick replies.
class BusinessScreen extends StatefulWidget {
  const BusinessScreen({super.key});

  @override
  State<BusinessScreen> createState() => _BusinessScreenState();
}

class _BusinessScreenState extends State<BusinessScreen> {
  Map<String, dynamic>? _s;
  Map<String, dynamic>? _bot; // the connected chatbot, or null

  @override
  void initState() {
    super.initState();
    _load();
    _loadBot();
  }

  Future<void> _loadBot() async {
    try {
      final r = await context.read<AppServices>().api.get('/me/business-bot') as Map;
      BusinessBotState.set(r['connection'] != null);
      if (mounted) setState(() => _bot = r['connection'] == null ? null : Map<String, dynamic>.from(r['connection'] as Map));
    } catch (_) {}
  }

  static const _botChats = [
    ('all', 'All private chats'),
    ('contacts', 'Only my contacts'),
    ('non_contacts', 'Only people not in my contacts'),
    ('new', 'Only new chats'),
  ];

  Future<void> _saveBot(String username, Map<String, dynamic> patch) async {
    final b = _bot;
    try {
      final r = await context.read<AppServices>().api.put('/me/business-bot', {
        'username': username,
        'can_reply': b?['can_reply'] ?? true,
        'can_post_stories': b?['can_post_stories'] ?? false,
        'chats': b?['chats'] ?? 'all',
        ...patch,
      }) as Map;
      BusinessBotState.set(true);
      if (mounted) setState(() => _bot = Map<String, dynamic>.from(r['connection'] as Map));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _connectBot() async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Connect a chatbot'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('The bot gets the messages of your private chats and can answer customers for you. Every answer is marked with the bot’s name.',
              style: TextStyle(height: 1.35)),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(prefixText: '@', labelText: 'Bot username')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim().replaceFirst('@', '')), child: const Text('Connect')),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 500), c.dispose);
    if (name == null || name.isEmpty) return;
    await _saveBot(name, const {});
  }

  Future<void> _disconnectBot() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Disconnect the chatbot?'),
        content: const Text('It stops getting your messages and can’t answer for you any more.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<AppServices>().api.delete('/me/business-bot');
      BusinessBotState.set(false);
      if (mounted) setState(() => _bot = null);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  List<Widget> _botTiles() {
    final b = _bot;
    if (b == null) {
      return [
        SettingsTile(
          icon: Icons.smart_toy_rounded,
          color: const Color(0xFF6D4AFF),
          title: 'Connect a chatbot',
          subtitle: 'A bot answers customers in your chats for you · Hushavia Plus',
          onTap: _connectBot,
        ),
      ];
    }
    final user = '${(b['bot'] as Map?)?['username'] ?? ''}';
    final chats = _botChats.firstWhere((o) => o.$1 == b['chats'], orElse: () => _botChats.first).$2;
    return [
      SettingsTile(icon: Icons.smart_toy_rounded, color: const Color(0xFF6D4AFF), title: '@$user', subtitle: 'Connected — you can pause it in any chat'),
      SettingsSwitchTile(
        icon: Icons.reply_rounded,
        color: Brand.green,
        title: 'Can reply',
        subtitle: 'Answers within 24 hours of the customer’s last message',
        value: b['can_reply'] == true,
        onChanged: (v) => _saveBot(user, {'can_reply': v}),
      ),
      SettingsSwitchTile(
        icon: Icons.amp_stories_rounded,
        color: Brand.rose,
        title: 'Can post stories',
        value: b['can_post_stories'] == true,
        onChanged: (v) => _saveBot(user, {'can_post_stories': v}),
      ),
      SettingsTile(
        icon: Icons.forum_rounded,
        color: Brand.sky,
        title: 'Chats',
        trailing: chats,
        onTap: () async {
          final m = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)),
            context: context,
            builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final o in _botChats)
                  ListTile(title: Text(o.$2), trailing: b['chats'] == o.$1 ? const Icon(Icons.check_rounded, color: Brand.primary) : null, onTap: () => Navigator.pop(c, o.$1)),
              ]),
            ),
          );
          if (m != null) await _saveBot(user, {'chats': m});
        },
      ),
      SettingsTile(icon: Icons.link_off_rounded, color: const Color(0xFFE5484D), title: 'Disconnect', onTap: _disconnectBot),
    ];
  }

  Future<void> _load() async {
    final api = context.read<AppServices>();
    try {
      final s = Map<String, dynamic>.from(await api.api.get('/me/business') as Map);
      await QuickReplies.load(api, force: true);
      if (mounted) setState(() => _s = s);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<bool> _save(Map<String, dynamic> patch) async {
    try {
      final s = Map<String, dynamic>.from(await context.read<AppServices>().api.put('/me/business', {
        ...patch,
        'tz_offset_min': DateTime.now().timeZoneOffset.inMinutes,
      }) as Map);
      if (mounted) setState(() => _s = s);
      return true;
    } catch (e) {
      if (mounted) showError(context, e);
      return false;
    }
  }

  Future<String?> _editText(String title, String current, String hint) async {
    final c = TextEditingController(text: current);
    final r = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, minLines: 3, maxLines: 8, maxLength: 1000, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    // the dialog is still animating closed with its text field: let go of the controller after that
    Future.delayed(const Duration(milliseconds: 500), c.dispose);
    return r;
  }

  Future<void> _toggle(String key, String textKey, bool v, String title, String hint) async {
    if (v && '${_s![textKey]}'.trim().isEmpty) {
      final t = await _editText(title, '', hint);
      if (t == null || t.isEmpty) return;
      await _save({key: true, textKey: t});
      return;
    }
    await _save({key: v});
  }

  String _fmt(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  String _hoursSummary(Map hours) {
    if (hours.isEmpty) return 'Open 24/7';
    final open = _days.where((d) => (hours[d.$1] as List?)?.isNotEmpty ?? false).length;
    return '$open day${open == 1 ? '' : 's'} a week';
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return Scaffold(
      appBar: AppBar(title: const Text('Hushavia Business')),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              Container(
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(20)),
                child: const Row(children: [
                  Icon(Icons.storefront_rounded, color: Colors.white, size: 34),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Answer customers faster: greet new people, reply when you’re away and send saved answers with “/”.',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, height: 1.35)),
                  ),
                ]),
              ),
              SettingsGroup(title: 'Catalog', children: [
                SettingsTile(
                  icon: Icons.storefront_rounded,
                  color: const Color(0xFF6D4AFF),
                  title: 'My catalog',
                  subtitle: 'Products with photos and prices — customers order in the chat or pay with coins',
                  onTap: () {
                    final me = context.read<AuthState>().me;
                    if (me != null) Navigator.push(context, MaterialPageRoute(builder: (_) => CatalogScreen(userId: me.id, name: me.name)));
                  },
                ),
                SettingsTile(
                  icon: Icons.receipt_long_rounded,
                  color: Brand.green,
                  title: 'Customer orders',
                  subtitle: 'Mark orders packed, shipped and delivered — customers see each step',
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const OrdersScreen(seller: true))),
                ),
              ]),
              SettingsGroup(title: 'Chatbot', children: _botTiles()),
              SettingsGroup(title: 'Greeting message', children: [
                SettingsSwitchTile(
                  icon: Icons.waving_hand_rounded,
                  color: Brand.amber,
                  title: 'Greet new customers',
                  subtitle: 'Sent automatically when someone writes to you for the first time',
                  value: s['greeting_on'] == true,
                  onChanged: (v) => _toggle('greeting_on', 'greeting_text', v, 'Greeting message', 'Hi! Thanks for reaching out — how can we help?'),
                ),
                SettingsTile(
                  icon: Icons.edit_note_rounded,
                  color: Brand.sky,
                  title: 'Message',
                  subtitle: '${s['greeting_text']}'.isEmpty ? 'Not written yet' : '${s['greeting_text']}',
                  onTap: () async {
                    final t = await _editText('Greeting message', '${s['greeting_text']}', 'Hi! Thanks for reaching out — how can we help?');
                    if (t != null && t.isNotEmpty) await _save({'greeting_text': t});
                  },
                ),
                SettingsTile(
                  icon: Icons.hourglass_bottom_rounded,
                  color: Brand.violet,
                  title: 'Greet again after',
                  trailing: '${s['greeting_days']} day${s['greeting_days'] == 1 ? '' : 's'} of silence',
                  onTap: () async {
                    final d = await showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
                      context: context,
                      builder: (c) => SafeArea(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          for (final n in const [1, 7, 14, 28])
                            ListTile(title: Text('$n day${n == 1 ? '' : 's'}'), trailing: s['greeting_days'] == n ? const Icon(Icons.check_rounded, color: Brand.primary) : null, onTap: () => Navigator.pop(c, n)),
                        ]),
                      ),
                    );
                    if (d != null) await _save({'greeting_days': d});
                  },
                ),
              ]),
              SettingsGroup(title: 'Away message', children: [
                SettingsSwitchTile(
                  icon: Icons.nightlight_round,
                  color: Brand.violet,
                  title: 'Reply when I’m away',
                  subtitle: 'Once every 6 hours per person',
                  value: s['away_on'] == true,
                  onChanged: (v) => _toggle('away_on', 'away_text', v, 'Away message', 'We’re closed right now and will reply as soon as we open.'),
                ),
                SettingsTile(
                  icon: Icons.edit_note_rounded,
                  color: Brand.sky,
                  title: 'Message',
                  subtitle: '${s['away_text']}'.isEmpty ? 'Not written yet' : '${s['away_text']}',
                  onTap: () async {
                    final t = await _editText('Away message', '${s['away_text']}', 'We’re closed right now and will reply as soon as we open.');
                    if (t != null && t.isNotEmpty) await _save({'away_text': t});
                  },
                ),
                SettingsTile(
                  icon: Icons.schedule_rounded,
                  color: Brand.green,
                  title: 'Send it',
                  trailing: const {'always': 'Always', 'outside_hours': 'Outside working hours', 'offline': 'When I’m offline'}[s['away_mode']] ?? '',
                  onTap: () async {
                    final m = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
                      context: context,
                      builder: (c) => SafeArea(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          for (final o in const [('outside_hours', 'Outside working hours'), ('offline', 'When I’m offline'), ('always', 'Always')])
                            ListTile(title: Text(o.$2), trailing: s['away_mode'] == o.$1 ? const Icon(Icons.check_rounded, color: Brand.primary) : null, onTap: () => Navigator.pop(c, o.$1)),
                        ]),
                      ),
                    );
                    if (m != null) await _save({'away_mode': m});
                  },
                ),
              ]),
              SettingsGroup(title: 'Working hours', children: [
                SettingsTile(
                  icon: Icons.access_time_filled_rounded,
                  color: Brand.rose,
                  title: 'Opening hours',
                  trailing: _hoursSummary(Map.from(s['hours'] as Map? ?? {})),
                  onTap: () async {
                    final h = await Navigator.push<Map<String, dynamic>>(
                      context,
                      MaterialPageRoute(builder: (_) => _HoursScreen(hours: Map<String, dynamic>.from(s['hours'] as Map? ?? {}), fmt: _fmt)),
                    );
                    if (h != null) await _save({'hours': h});
                  },
                ),
              ]),
              SettingsGroup(title: 'Quick replies', children: [
                for (final r in QuickReplies.list)
                  SettingsTile(
                    icon: Icons.bolt_rounded,
                    color: Brand.primary,
                    title: '/${r['shortcut']}',
                    subtitle: '${r['text']}',
                    onTap: () => _editReply(r),
                  ),
                SettingsTile(icon: Icons.add_rounded, color: Brand.green, title: 'New quick reply', onTap: () => _editReply(null)),
              ]),
              Padding(
                padding: EdgeInsets.fromLTRB(22, 2, 22, 0),
                child: Text('In any chat, type “/” and pick a quick reply — or type its shortcut, like /price.', style: TextStyle(color: Brand.muted, fontSize: 12, height: 1.35)),
              ),
            ]),
    );
  }

  Future<void> _editReply(Map<String, dynamic>? r) async {
    final sc = TextEditingController(text: r == null ? '' : '${r['shortcut']}');
    final tx = TextEditingController(text: r == null ? '' : '${r['text']}');
    final api = context.read<AppServices>();
    final res = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(r == null ? 'New quick reply' : 'Quick reply'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: sc, autofocus: r == null, decoration: const InputDecoration(prefixText: '/', labelText: 'Shortcut', hintText: 'price')),
          const SizedBox(height: 8),
          TextField(controller: tx, minLines: 3, maxLines: 8, maxLength: 4000, decoration: const InputDecoration(labelText: 'Message')),
        ]),
        actions: [
          if (r != null) TextButton(onPressed: () => Navigator.pop(d, 'delete'), child: const Text('Delete', style: TextStyle(color: Color(0xFFE5484D)))),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, 'save'), child: const Text('Save')),
        ],
      ),
    );
    try {
      if (res == 'delete' && r != null) await api.api.delete('/me/quick-replies/${r['id']}');
      if (res == 'save') {
        final body = {'shortcut': sc.text.trim(), 'text': tx.text.trim()};
        r == null ? await api.api.post('/me/quick-replies', body) : await api.api.put('/me/quick-replies/${r['id']}', body);
      }
      if (res != null) {
        await QuickReplies.load(api, force: true);
        if (mounted) setState(() {});
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
    sc.dispose();
    tx.dispose();
  }
}

class _HoursScreen extends StatefulWidget {
  const _HoursScreen({required this.hours, required this.fmt});
  final Map<String, dynamic> hours;
  final String Function(int) fmt;

  @override
  State<_HoursScreen> createState() => _HoursScreenState();
}

class _HoursScreenState extends State<_HoursScreen> {
  late final Map<String, List<int>?> _h = {
    for (final d in _days)
      d.$1: ((widget.hours[d.$1] as List?)?.isNotEmpty ?? false) ? [((widget.hours[d.$1] as List).first as List)[0] as int, ((widget.hours[d.$1] as List).first as List)[1] as int] : null,
  };
  late bool _always = widget.hours.isEmpty;

  Future<int?> _pick(int m) async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60));
    return t == null ? null : t.hour * 60 + t.minute;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Opening hours'), actions: [
        TextButton(
          onPressed: () {
            if (_always) {
              Navigator.pop(context, <String, dynamic>{});
              return;
            }
            Navigator.pop(context, {
              for (final e in _h.entries)
                if (e.value != null) e.key: [e.value],
            });
          },
          child: const Text('Save'),
        ),
      ]),
      body: ListView(children: [
        SettingsGroup(children: [
          SettingsSwitchTile(icon: Icons.all_inclusive_rounded, color: Brand.green, title: 'Open 24/7', value: _always, onChanged: (v) => setState(() => _always = v)),
        ]),
        if (!_always)
          SettingsGroup(title: 'Days', children: [
            for (final d in _days)
              ListTile(
                title: Text(d.$2, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: _h[d.$1] == null
                    ? const Text('Closed')
                    : InkWell(
                        onTap: () async {
                          final a = await _pick(_h[d.$1]![0]);
                          if (a == null || !mounted) return;
                          final b = await _pick(_h[d.$1]![1]);
                          if (b == null) return;
                          if (b <= a) {
                            if (mounted) showInfo(this.context, 'Closing time must be after opening time');
                            return;
                          }
                          setState(() => _h[d.$1] = [a, b]);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text('${widget.fmt(_h[d.$1]![0])} – ${widget.fmt(_h[d.$1]![1])}  ✎', style: const TextStyle(color: Brand.primary, fontWeight: FontWeight.w700)),
                        ),
                      ),
                trailing: Switch(value: _h[d.$1] != null, onChanged: (v) => setState(() => _h[d.$1] = v ? [540, 1080] : null)),
              ),
          ]),
      ]),
    );
  }
}
