import 'dart:convert';
import 'chat_theme_screen.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../core/chat_links.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:local_auth/local_auth.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../core/api_client.dart';
import '../core/prefs.dart';
import '../core/services.dart';
import '../models/models.dart';
import '../state/auth_state.dart';
import '../state/chat_store.dart';
import '../utils/format.dart';
import '../widgets/mascot.dart';
import '../widgets/avatar.dart';
import '../widgets/premium.dart';
import 'chat_screen.dart';
import '../theme/brand.dart';

// ================================================================== invite links
class InviteLinksScreen extends StatefulWidget {
  const InviteLinksScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<InviteLinksScreen> createState() => _InviteLinksScreenState();
}

class _InviteLinksScreenState extends State<InviteLinksScreen> {
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await context.read<ChatStore>().listInvites(widget.chat.id);
      if (mounted) setState(() => _data = d);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _create() async {
    final name = TextEditingController();
    int? hours;
    int? limit;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('New invite link'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, maxLength: 32, decoration: const InputDecoration(labelText: 'Name (optional)', hintText: 'e.g. Facebook post')),
            DropdownButtonFormField<int?>(
              value: hours,
              decoration: const InputDecoration(labelText: 'Expires'),
              items: const [
                DropdownMenuItem(value: null, child: Text('Never')),
                DropdownMenuItem(value: 1, child: Text('In 1 hour')),
                DropdownMenuItem(value: 24, child: Text('In 1 day')),
                DropdownMenuItem(value: 168, child: Text('In 7 days')),
                DropdownMenuItem(value: 720, child: Text('In 30 days')),
              ],
              onChanged: (v) => setState(() => hours = v),
            ),
            DropdownButtonFormField<int?>(
              value: limit,
              decoration: const InputDecoration(labelText: 'Number of uses'),
              items: const [
                DropdownMenuItem(value: null, child: Text('No limit')),
                DropdownMenuItem(value: 1, child: Text('1 person')),
                DropdownMenuItem(value: 10, child: Text('10 people')),
                DropdownMenuItem(value: 50, child: Text('50 people')),
                DropdownMenuItem(value: 100, child: Text('100 people')),
              ],
              onChanged: (v) => setState(() => limit = v),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<ChatStore>().createInvite(widget.chat.id, name: name.text.trim(), expireHours: hours, usageLimit: limit);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final links = (d?['links'] as List?)?.map((x) => Map<String, dynamic>.from(x as Map)).toList() ?? [];
    return Scaffold(
      appBar: AppBar(title: const Text('Invite links')),
      body: d == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              ListTile(
                leading: const Icon(Icons.link),
                title: Text(linkLabel(inviteChatLink('${d['primary']}'))),
                subtitle: const Text('Main invite link — never expires'),
                trailing: IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: inviteChatLink('${d['primary']}')));
                    if (context.mounted) showInfo(context, 'Copied');
                  },
                ),
              ),
              const Divider(),
              ...links.map((l) {
                final expired = l['expired'] == true;
                final parts = <String>[
                  '${l['usage_count']}${l['usage_limit'] != null ? '/${l['usage_limit']}' : ''} joined',
                  if (l['revoked'] == true) 'revoked' else if (expired) 'expired',
                  if (l['expires_at'] != null && !expired) 'expires ${chatListTime(DateTime.parse(l['expires_at'] as String).toLocal())}',
                ];
                return ListTile(
                  leading: Icon(Icons.link, color: expired ? Brand.faint : Brand.primary),
                  title: Text('${l['name']}'.isEmpty ? '${l['code']}' : '${l['name']}', style: TextStyle(color: expired ? Brand.faint : null)),
                  subtitle: Text(parts.join(' · ')),
                  trailing: expired
                      ? null
                      : PopupMenuButton<String>(popUpAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 150), reverseDuration: Duration(milliseconds: 100)), 
                          onSelected: (v) async {
                            if (v == 'copy') {
                              await Clipboard.setData(ClipboardData(text: inviteChatLink('${l['code']}')));
                              if (context.mounted) showInfo(context, 'Copied');
                            } else {
                              try {
                                await context.read<ChatStore>().revokeInvite(widget.chat.id, '${l['code']}');
                                await _load();
                              } catch (e) {
                                if (context.mounted) showError(context, e);
                              }
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'copy', child: Text('Copy link')),
                            PopupMenuItem(value: 'revoke', child: Text('Revoke')),
                          ],
                        ),
                );
              }),
            ]),
      floatingActionButton: FloatingActionButton.extended(onPressed: _create, icon: const Icon(Icons.add_link), label: const Text('New link')),
    );
  }
}

// ================================================================== join requests
class JoinRequestsScreen extends StatefulWidget {
  const JoinRequestsScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<JoinRequestsScreen> createState() => _JoinRequestsScreenState();
}

class _JoinRequestsScreenState extends State<JoinRequestsScreen> {
  List<Map<String, dynamic>>? _list;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<ChatStore>().joinRequests(widget.chat.id);
      if (mounted) setState(() => _list = r);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  final Set<int> _busy = {}; // a second tap while the first is on its way does nothing

  Future<void> _resolve(int userId, bool approve, {bool reload = true}) async {
    if (!_busy.add(userId)) return;
    setState(() {});
    try {
      await context.read<ChatStore>().resolveJoinRequest(widget.chat.id, userId, approve);
      // gone from the list at once
      if (mounted) setState(() => _list?.removeWhere((r) => (r['user'] as Map)['id'] == userId));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _busy.remove(userId);
      if (reload) await _load();
    }
  }

  Future<void> _approveAll() async {
    final ids = [for (final r in _list ?? const <Map<String, dynamic>>[]) ((r['user'] as Map)['id'] as num).toInt()];
    if (ids.isEmpty) return;
    if (!await confirm(context, 'Approve all ${ids.length}?', 'They all join “${widget.chat.title}”.', ok: 'Approve all')) return;
    for (final id in ids) {
      if (!mounted) return;
      await _resolve(id, true, reload: false);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('Join requests'), actions: [
        if ((list?.length ?? 0) > 1 && _busy.isEmpty) TextButton(onPressed: _approveAll, child: const Text('Approve all')),
      ]),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? const Center(child: Text('No pending requests'))
              : ListView(
                  children: list.map((r) {
                    final u = AppUser.fromJson(Map<String, dynamic>.from(r['user'] as Map));
                    return ListTile(
                      leading: Avatar(id: u.id, name: u.name, url: u.avatarAbsolute, size: 42),
                      title: Text(u.name),
                      subtitle: Text(u.username != null ? '@${u.username}' : 'requested ${chatListTime(DateTime.parse(r['requested_at'] as String).toLocal())}'),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(icon: const Icon(Icons.close, color: Colors.red), tooltip: 'Decline', onPressed: _busy.contains(u.id) ? null : () => _resolve(u.id, false)),
                        IconButton(icon: const Icon(Icons.check, color: Brand.accent), tooltip: 'Approve', onPressed: _busy.contains(u.id) ? null : () => _resolve(u.id, true)),
                      ]),
                    );
                  }).toList(),
                ),
    );
  }
}

// ================================================================== find friends from phone contacts
class ContactsSyncScreen extends StatefulWidget {
  const ContactsSyncScreen({super.key});

  @override
  State<ContactsSyncScreen> createState() => _ContactsSyncScreenState();
}

class _ContactsSyncScreenState extends State<ContactsSyncScreen> {
  List<AppUser>? _found;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  /// Local numbers ("07400 123456") get the country code of my own number (or the app default).
  String get _myCode {
    final mine = context.read<AuthState>().me?.phone ?? '';
    for (final c in const ['+971', '+966', '+880', '+92', '+44', '+91', '+90', '+49', '+33', '+61', '+1']) {
      if (mine.startsWith(c)) return c;
    }
    return AppConfig.defaultCountryCode;
  }

  /// "0300 1234567" → "+923001234567".
  String? _normalize(String raw) {
    var p = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (p.startsWith('00')) p = '+${p.substring(2)}';
    if (p.startsWith('+')) return p.length >= 9 ? p : null;
    if (p.startsWith('0')) p = p.substring(1);
    if (p.length < 7) return null;
    return '$_myCode$p';
  }

  Future<void> _sync() async {
    setState(() {
      _error = null;
      _found = null;
    });
    try {
      if (!await FlutterContacts.requestPermission(readonly: true)) {
        if (!mounted) return;
        setState(() => _error = 'Allow access to contacts to find friends who use the app.');
        return;
      }
      final contacts = await FlutterContacts.getContacts(withProperties: true);
      final phones = <String>{};
      for (final c in contacts) {
        for (final ph in c.phones) {
          final n = _normalize(ph.number);
          if (n != null) phones.add(n);
        }
      }
      if (!mounted) return;
      final users = await context.read<ChatStore>().syncContacts(phones.toList());
      if (mounted) setState(() => _found = users);
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiException ? e.message : 'Could not read contacts');
    }
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Scaffold(
      appBar: AppBar(title: const Text('Friends from contacts')),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _sync, child: const Text('Try again')),
                ]),
              ),
            )
          : found == null
              ? const Center(child: CircularProgressIndicator())
              : found.isEmpty
                  ? const Center(child: Text('None of your contacts use the app yet.'))
                  : ListView(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text('${found.length} of your contacts are here. They were added to your contacts list.',
                              style: TextStyle(color: Brand.muted)),
                        ),
                        ...found.map((u) => ListTile(
                              leading: Avatar(id: u.id, name: u.name, url: u.avatarAbsolute),
                              title: Text(u.name),
                              subtitle: Text(u.username != null ? '@${u.username}' : lastSeenText(u)),
                              onTap: () async {
                                try {
                                  final chat = await context.read<ChatStore>().openPrivateWith(u.id);
                                  if (context.mounted) {
                                    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
                                  }
                                } catch (e) {
                                  if (context.mounted) showError(context, e);
                                }
                              },
                            )),
                      ],
                    ),
    );
  }
}

// ================================================================== appearance
class AppearanceScreen extends StatelessWidget {
  const AppearanceScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPrefs>();
    final scheme = Theme.of(context).colorScheme;
    // three little pictures of the app: pick one by tapping it
    Widget themeCard(ThemeMode m) {
      final on = prefs.themeMode == m;
      final label = switch (m) { ThemeMode.system => 'Auto', ThemeMode.light => 'Light', ThemeMode.dark => 'Dark' };
      Widget half(bool dark) => Expanded(
            child: Container(
              color: dark ? const Color(0xFF17151F) : const Color(0xFFF4F4FA),
              padding: const EdgeInsets.fromLTRB(7, 9, 7, 7),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(height: 7, width: 26, decoration: BoxDecoration(color: dark ? const Color(0xFF2B2838) : Colors.white, borderRadius: BorderRadius.circular(4))),
                const Spacer(),
                Align(
                  alignment: Alignment.centerRight,
                  child: Container(height: 9, width: 30, decoration: BoxDecoration(color: Brand.primary, borderRadius: BorderRadius.circular(5))),
                ),
                const SizedBox(height: 4),
                Container(height: 9, width: 38, decoration: BoxDecoration(color: dark ? const Color(0xFF2B2838) : Colors.white, borderRadius: BorderRadius.circular(5))),
              ]),
            ),
          );
      return Expanded(
        child: GestureDetector(
          onTap: () => prefs.setThemeMode(m),
          child: Column(children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: 96,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: on ? Brand.primary : scheme.outlineVariant, width: on ? 2.5 : 1),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Row(children: switch (m) {
                  ThemeMode.system => [half(false), half(true)],
                  ThemeMode.light => [half(false)],
                  ThemeMode.dark => [half(true)],
                }),
              ),
            ),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 17, color: on ? Brand.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 5),
              Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500))),
            ]),
          ]),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Appearance')),
      body: ListView(padding: const EdgeInsets.only(top: 4, bottom: 24), children: [
        SettingsGroup(title: 'App style', children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Soft Lilac')),
                ButtonSegment(value: false, label: Text('Original')),
              ],
              selected: {prefs.softLilac},
              onSelectionChanged: (value) => prefs.setSoftLilac(value.single),
            ),
          ),
        ]),
        SettingsGroup(title: 'Theme', children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
            child: Row(children: [
              themeCard(ThemeMode.system),
              const SizedBox(width: 12),
              themeCard(ThemeMode.light),
              const SizedBox(width: 12),
              themeCard(ThemeMode.dark),
            ]),
          ),
        ]),
        SettingsGroup(title: 'Chats', children: [
          SettingsTile(
            icon: Icons.wallpaper_rounded,
            color: Brand.sky,
            title: 'Chat theme & wallpaper',
            subtitle: 'Colours, patterns or your own photo',
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ChatThemeScreen())),
          ),
        ]),
        SettingsGroup(title: 'Text size', children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(children: [
              Text('A', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: prefs.textScale,
                  min: 0.85,
                  max: 1.4,
                  divisions: 11,
                  label: '${(prefs.textScale * 100).round()}%',
                  onChanged: prefs.setTextScale,
                ),
              ),
              Text('A', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
            child: Row(children: [
              Expanded(child: Text('This is how messages will look.', style: TextStyle(color: scheme.onSurfaceVariant))),
              Text('${(prefs.textScale * 100).round()}%', style: TextStyle(fontWeight: FontWeight.w800, color: Brand.primary)),
            ]),
          ),
        ]),
      ]),
    );
  }
}

// ================================================================== app lock
class AppLockSettingsScreen extends StatelessWidget {
  const AppLockSettingsScreen({super.key});

  Future<String?> _askPin(BuildContext context, String title) async {
    final first = await _pinDialog(context, title);
    if (first == null || !context.mounted) return null;
    final second = await _pinDialog(context, 'Repeat the PIN');
    if (second != first) {
      if (context.mounted) showInfo(context, 'PINs did not match');
      return null;
    }
    return first;
  }

  Future<String?> _pinDialog(BuildContext context, String title) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SecretEntryMascot(child: TextField(
          controller: c,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(hintText: '4–6 digits'),
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.length >= 4 ? c.text : null), child: const Text('OK')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPrefs>();
    return Scaffold(
      appBar: AppBar(title: const Text('App lock')),
      body: ListView(padding: const EdgeInsets.only(top: 4, bottom: 24), children: [
        SettingsGroup(children: [
        SettingsSwitchTile(
          icon: Icons.lock_rounded,
          color: Brand.primary,
          title: 'Lock the app with a PIN',
          subtitle: 'Asks for your PIN when you open the app',
          value: prefs.lockEnabled,
          onChanged: (on) async {
            if (on) {
              final pin = await _askPin(context, 'Choose a PIN');
              if (pin != null) await prefs.enableLock(pin);
            } else {
              await prefs.disableLock();
            }
          },
        ),
        ]),
        if (prefs.lockEnabled)
          SettingsGroup(children: [
          SettingsSwitchTile(
            icon: Icons.fingerprint_rounded,
            color: Brand.green,
            title: 'Unlock with fingerprint / face',
            value: prefs.biometric,
            onChanged: (on) async {
              if (on) {
                final auth = LocalAuthentication();
                final can = await auth.canCheckBiometrics || await auth.isDeviceSupported();
                if (!can) {
                  if (context.mounted) showInfo(context, 'This phone has no fingerprint or face unlock set up');
                  return;
                }
              }
              prefs.setBiometric(on);
            },
          ),
          SettingsTile(
            icon: Icons.timer_rounded,
            color: Brand.amber,
            title: 'Auto-lock',
            trailing: prefs.lockAfterMinutes == 0 ? 'Immediately' : (prefs.lockAfterMinutes == 60 ? 'After 1 hour' : 'After ${prefs.lockAfterMinutes} min'),
            onTap: () async {
              final v = await showDialog<int>(
                context: context,
                builder: (ctx) => SimpleDialog(
                  title: const Text('Auto-lock'),
                  children: [0, 1, 5, 60]
                      .map((m) => SimpleDialogOption(
                            onPressed: () => Navigator.pop(ctx, m),
                            child: Text(m == 0 ? 'Immediately' : (m == 60 ? 'After 1 hour' : 'After $m min')),
                          ))
                      .toList(),
                ),
              );
              if (v != null) prefs.setLockAfter(v);
            },
          ),
          SettingsTile(
            icon: Icons.pin_rounded,
            color: Brand.violet,
            title: 'Change PIN',
            onTap: () async {
              final pin = await _askPin(context, 'New PIN');
              if (pin != null) await prefs.enableLock(pin);
            },
          ),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
          child: Text('Choose a PIN you’ll remember: if it’s forgotten, the only way back in is to reinstall the app and log in again.',
              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      ]),
    );
  }
}

/// Full-screen lock shown over the app until the PIN / biometric check passes.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.onUnlocked});
  final VoidCallback onUnlocked;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _pin = '';
  bool _wrong = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _biometric());
  }

  Future<void> _biometric() async {
    if (!context.read<AppPrefs>().biometric) return;
    try {
      final ok = await LocalAuthentication().authenticate(localizedReason: 'Unlock ${AppConfig.appName}');
      if (ok) widget.onUnlocked();
    } catch (_) {}
  }

  /// Digits in my PIN (4–6); 6 until it is known (older PINs — learnt at the first unlock).
  int get _len => context.read<AppPrefs>().pinLength ?? 6;

  void _tap(String d) {
    final len = _len;
    if (_pin.length >= len) return;
    setState(() {
      _pin += d;
      _wrong = false;
    });
    if (_pin.length >= 4 && context.read<AppPrefs>().checkPin(_pin)) {
      widget.onUnlocked();
    } else if (_pin.length == len) {
      HapticFeedback.heavyImpact();
      setState(() {
        _pin = '';
        _wrong = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final biometric = context.watch<AppPrefs>().biometric;
    Widget key(String d) => Padding(
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            width: 72,
            height: 72,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(shape: const CircleBorder()),
              onPressed: () => _tap(d),
              child: Text(d, style: const TextStyle(fontSize: 26)),
            ),
          ),
        );
    return Scaffold(
      body: SafeArea(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          AppMascot(pose: _pin.isEmpty ? TaviPose.idle : TaviPose.hideEyes, size: 120),
          const SizedBox(height: 12),
          Text(_wrong ? 'Wrong PIN, try again' : 'Enter your PIN', style: TextStyle(fontSize: 18, color: _wrong ? Colors.red : null)),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(
              context.watch<AppPrefs>().pinLength ?? 6,
              (i) => Container(
                margin: const EdgeInsets.all(6),
                width: 14,
                height: 14,
                decoration: BoxDecoration(shape: BoxShape.circle, color: i < _pin.length ? Brand.primary : Colors.black12),
              ),
            ),
          ),
          const SizedBox(height: 24),
          for (final row in [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
          ])
            Row(mainAxisAlignment: MainAxisAlignment.center, children: row.map(key).toList()),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            SizedBox(
              width: 88,
              height: 88,
              child: biometric ? IconButton(icon: const Icon(Icons.fingerprint, size: 36), onPressed: _biometric) : null,
            ),
            key('0'),
            SizedBox(
              width: 88,
              height: 88,
              child: IconButton(
                icon: const Icon(Icons.backspace_outlined),
                onPressed: _pin.isEmpty ? null : () => setState(() => _pin = _pin.substring(0, _pin.length - 1)),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

// ================================================================== data & storage
class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  int? _size;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final s = await context.read<AppServices>().media.sizeBytes();
    if (mounted) setState(() => _size = s);
  }

  Future<void> _reviewChat() async {
    final store = context.read<ChatStore>();
    final services = context.read<AppServices>();
    final cache = services.media;
    final chat = await showModalBottomSheet<Chat>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), context: context, builder: (ctx) => SafeArea(child: ListView(children: [
      for (final c in store.mainChats) ListTile(title: Text(c.title), onTap: () => Navigator.pop(ctx, c)),
    ])));
    if (chat == null || !mounted) return;
    try {
      final files = <MediaInfo, int>{};
      final seen = <int>{};
      Stream<Message> history() async* {
        yield* Stream.fromIterable(store.messagesOf(chat.id));
        int? before;
        while (mounted) {
          final page = await services.api.get('/chats/${chat.id}/messages?limit=100${before == null ? '' : '&before=$before'}') as Map;
          final rows = page['messages'] as List;
          if (rows.isEmpty) break;
          late int next;
          for (final row in rows) {
            if (!mounted) return;
            final message = Message.fromJson(Map<String, dynamic>.from(row as Map));
            next = message.id;
            yield message;
          }
          if (page['has_more'] != true || (before != null && next >= before)) break;
          before = next;
        }
      }
      await for (final message in history()) {
        final media = message.media;
        if (media == null || !seen.add(media.id)) continue;
        final full = await cache.cached(media);
        final preview = await cache.cachedPreview(media);
        final bytes = (full == null ? 0 : await full.length()) + (preview == null ? 0 : await preview.length());
        if (bytes > 0) files[media] = bytes;
      }
      if (!mounted) return;
      if (files.isEmpty) { showInfo(context, 'No downloaded copies found for this chat.'); return; }
      final selected = <MediaInfo>{};
      final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, update) => AlertDialog(
        title: Text(chat.title), content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true, children: [
          for (final entry in files.entries) CheckboxListTile(title: Text(entry.key.name), subtitle: Text(fileSize(entry.value)), value: selected.contains(entry.key), onChanged: (v) => update(() { if (v == true) { selected.add(entry.key); } else { selected.remove(entry.key); } })),
        ])), actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true), child: Text('Remove copies · ${fileSize(selected.fold<int>(0, (n, m) => n + files[m]!))}')),
        ])));
      if (ok != true || !mounted) return;
      for (final media in selected) { await cache.remove(media); }
      if (mounted) await _measure();
    } catch (e) { if (mounted) showError(context, e); }
  }

  Future<void> _clear() async {
    final bytes = await context.read<AppServices>().media.sizeBytes();
    if (!mounted || !await confirm(context, 'Remove downloaded copies?', 'Free up approximately ${fileSize(bytes)} on this phone. Messages stay in your chats. Media can download again when opened.', ok: 'Remove copies')) return;
    if (!mounted) return;
    await context.read<AppServices>().media.clear();
    await _measure();
    if (mounted) showInfo(context, 'Cache cleared');
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final data = await context.read<AppServices>().api.get('/me/export');
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/my-chatapp-data.json');
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
      await OpenFilex.open(file.path);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Data & storage')),
      body: ListView(padding: const EdgeInsets.only(top: 4, bottom: 24), children: [
        SettingsGroup(children: [
          SettingsSwitchTile(
            icon: Icons.data_saver_on_rounded,
            color: Brand.green,
            title: 'Data saver',
            subtitle: 'Media loads only when you tap; lighter uploads and calls',
            value: context.watch<AppPrefs>().dataSaver,
            onChanged: (v) => context.read<AppPrefs>().setDataSaver(v),
          ),
        ]),
        SettingsGroup(title: 'On this phone', children: [
          SettingsTile(
            icon: Icons.sd_storage_rounded,
            color: Brand.sky,
            title: 'Media cache',
            subtitle: _size == null ? 'Calculating…' : fileSize(_size!),
            trailingWidget: TextButton(onPressed: (_size ?? 0) == 0 ? null : _clear, child: const Text('Clear')),
          ),
          SettingsTile(
            icon: Icons.folder_open_rounded,
            color: Brand.amber,
            title: 'Review files by chat',
            subtitle: 'See and delete what a chat saved on this phone',
            onTap: _reviewChat,
          ),
        ]),
        for (final (net, title, _, color) in [
          ('wifi', 'Download automatically on Wi-Fi', Icons.wifi_rounded, Brand.primary),
          ('mobile', 'Download automatically on mobile data', Icons.signal_cellular_alt_rounded, Brand.violet),
        ])
          SettingsGroup(title: title, children: [
            for (final (kind, label, kIcon) in const [('photos', 'Photos', Icons.photo_rounded), ('videos', 'Videos', Icons.videocam_rounded), ('files', 'Files', Icons.insert_drive_file_rounded)])
              SettingsSwitchTile(
                icon: kIcon,
                color: color,
                title: label,
                value: (net == 'wifi' ? context.watch<AppPrefs>().autoWifi : context.watch<AppPrefs>().autoMobile).contains(kind),
                onChanged: (v) => context.read<AppPrefs>().setAutoDownload(net, kind, v),
              ),
          ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Text('Voice messages always download. Videos over 100 MB and files over 50 MB wait for a tap.',
              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        SettingsGroup(title: 'Your data', children: [
          SettingsTile(
            icon: Icons.download_rounded,
            color: Brand.green,
            title: 'Download my data',
            subtitle: 'Your profile, chat list and the messages you sent, as a file',
            trailingWidget: _exporting ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
            onTap: _exporting ? null : _export,
          ),
        ]),
      ]),
    );
  }
}

// ================================================================== terms / privacy / faq
class ContentPageScreen extends StatelessWidget {
  const ContentPageScreen({super.key, required this.slug, required this.fallbackTitle});
  final String slug;
  final String fallbackTitle;

  static const _icons = {
    'privacy': Icons.privacy_tip_rounded,
    'terms': Icons.gavel_rounded,
    'faq': Icons.quiz_rounded,
    'about': Icons.info_rounded,
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(fallbackTitle)),
      body: FutureBuilder<dynamic>(
        future: context.read<AppServices>().api.get('/pages/$slug'),
        builder: (ctx, snap) {
          if (snap.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}', textAlign: TextAlign.center)));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final p = Map<String, dynamic>.from(snap.data as Map);
          return _ContentBody(title: '${p['title'] ?? fallbackTitle}', body: '${p['body'] ?? ''}', icon: _icons[slug] ?? Icons.article_rounded, faq: slug == 'faq');
        },
      ),
    );
  }
}

/// Renders the simple page format: "# Heading", "## Sub", "• bullet", "Q:"/"A:" pairs, paragraphs.
class _ContentBody extends StatefulWidget {
  const _ContentBody({required this.title, required this.body, required this.icon, required this.faq});
  final String title;
  final String body;
  final IconData icon;
  final bool faq;

  @override
  State<_ContentBody> createState() => _ContentBodyState();
}

class _ContentBodyState extends State<_ContentBody> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final lines = widget.body.replaceAll('\r', '').split('\n');
    final out = <Widget>[];
    String? updated;
    final para = StringBuffer();
    void flush() {
      final t = para.toString().trim();
      para.clear();
      if (t.isEmpty || _q.isNotEmpty) return;
      out.add(Padding(padding: const EdgeInsets.only(bottom: 12), child: SelectableText(t, style: TextStyle(height: 1.55, fontSize: 14.5, color: scheme.onSurface))));
    }

    for (var i = 0; i < lines.length; i++) {
      final l = lines[i].trimRight();
      final t = l.trim();
      if (t.isEmpty) {
        flush();
        continue;
      }
      if (t.startsWith('Last updated:')) {
        updated = t;
        continue;
      }
      if (t.startsWith('## ')) {
        flush();
        if (_q.isEmpty) out.add(Padding(padding: const EdgeInsets.fromLTRB(0, 6, 0, 6), child: Text(t.substring(3), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))));
        continue;
      }
      if (t.startsWith('# ')) {
        flush();
        if (_q.isEmpty) {
          out.add(Padding(
            padding: const EdgeInsets.fromLTRB(0, 14, 0, 8),
            child: Row(children: [
              Container(width: 4, height: 20, decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 10),
              Expanded(child: Text(t.substring(2), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2))),
            ]),
          ));
        }
        continue;
      }
      if (t.startsWith('• ')) {
        flush();
        if (_q.isEmpty) {
          out.add(Padding(
            padding: const EdgeInsets.only(bottom: 7, left: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 8), child: Container(width: 6, height: 6, decoration: const BoxDecoration(color: Brand.primary, shape: BoxShape.circle))),
              const SizedBox(width: 10),
              Expanded(child: SelectableText(t.substring(2), style: TextStyle(height: 1.5, fontSize: 14.5, color: scheme.onSurface))),
            ]),
          ));
        }
        continue;
      }
      if (t.startsWith('Q: ')) {
        flush();
        final q = t.substring(3);
        final a = StringBuffer();
        while (i + 1 < lines.length && !lines[i + 1].trim().startsWith('Q: ') && !lines[i + 1].trim().startsWith('# ')) {
          i++;
          final x = lines[i].trim();
          if (x.isEmpty) continue;
          a.writeln(x.startsWith('A: ') ? x.substring(3) : x);
        }
        final answer = a.toString().trim();
        if (_q.isNotEmpty && !'$q $answer'.toLowerCase().contains(_q)) continue;
        out.add(Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: dark ? Colors.white10 : const Color(0xFFE8EBF2)),
          ),
          child: Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: _q.isNotEmpty,
              shape: const RoundedRectangleBorder(),
              tilePadding: const EdgeInsets.symmetric(horizontal: 14),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              leading: const Icon(Icons.help_outline_rounded, color: Brand.primary),
              title: Text(q, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [SelectableText(answer, style: TextStyle(height: 1.5, color: scheme.onSurfaceVariant))],
            ),
          ),
        ));
        continue;
      }
      para.writeln(t);
    }
    flush();

    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
      Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(gradient: Brand.auroraSoft(dark), borderRadius: BorderRadius.circular(22)),
        child: Row(children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(15)),
            child: Icon(widget.icon, color: Colors.white),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
              if (updated != null) ...[
                const SizedBox(height: 3),
                Text(updated, style: TextStyle(fontSize: 12.5, color: Brand.muted)),
              ],
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      if (widget.faq)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
            decoration: const InputDecoration(hintText: 'Search questions', prefixIcon: Icon(Icons.search_rounded), isDense: true),
          ),
        ),
      if (out.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(_q.isEmpty ? 'Nothing here yet.' : 'No matching questions.', textAlign: TextAlign.center)),
      ...out,
    ]);
  }
}

// ================================================================== ban appeal
/// Shown when login fails because the account is banned. Lets the user file an appeal.
Future<void> showBannedDialog(BuildContext context, ApiException e) async {
  final token = e.extra['appeal_token'] as String?;
  final appeal = e.extra['appeal'] is Map ? Map<String, dynamic>.from(e.extra['appeal'] as Map) : null;
  final until = e.extra['until'] as String?;
  final reason = e.extra['reason'] as String?;
  final pending = appeal?['status'] == 'pending';
  final text = TextEditingController();
  final api = context.read<AppServices>().api;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Account banned'),
      content: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (reason != null) Text('Reason: $reason'),
          Text(until == null ? 'This ban is permanent.' : 'Until ${DateTime.parse(until).toLocal().toString().substring(0, 16)}'),
          if (appeal != null) ...[
            const SizedBox(height: 12),
            Text('Your last appeal: ${appeal['status']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (appeal['reply'] != null) Text('Moderators: ${appeal['reply']}'),
          ],
          if (token != null && !pending) ...[
            const SizedBox(height: 12),
            const Text('Think this is a mistake? Tell the moderators:'),
            TextField(controller: text, maxLines: 4, maxLength: 2000, decoration: const InputDecoration(hintText: 'Explain what happened')),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        if (token != null && !pending)
          FilledButton(
            onPressed: () async {
              try {
                await api.post('/appeals', {'appeal_token': token, 'message': text.text.trim()});
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) showInfo(context, 'Appeal sent. Try logging in again later.');
              } catch (err) {
                if (ctx.mounted) showError(ctx, err);
              }
            },
            child: const Text('Send appeal'),
          ),
      ],
    ),
  );
}
