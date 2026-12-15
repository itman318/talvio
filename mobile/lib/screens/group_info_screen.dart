import 'dart:math' as math;

import 'package:intl/intl.dart';
import 'global_search_screen.dart' show SimilarChannels;
import 'coins_screen.dart' show CoinIcon, fmtCoins;
import 'channel_boost.dart';
import 'monetize_screen.dart';
import '../core/services.dart';
import 'package:flutter/material.dart';
import '../core/chat_links.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import 'shared_media_screen.dart';

import '../models/models.dart';
import '../state/auth_state.dart';
import '../state/chat_store.dart';
import '../utils/format.dart';
import '../widgets/profile_tags.dart';
import '../widgets/avatar.dart';
import '../widgets/report_dialog.dart';
import 'channel_screens.dart';
import 'more_screens.dart';
import 'new_chat_screen.dart';
import 'user_profile_screen.dart';
import 'group_admin_screens.dart';
import '../widgets/undo_bar.dart';
import 'chat_screen.dart';
import 'settings_screens.dart' show TwoStepScreen;
import '../theme/brand.dart';
import '../widgets/premium.dart';
import '../widgets/signal_card.dart';

class GroupInfoScreen extends StatefulWidget {
  const GroupInfoScreen({super.key, required this.chatId});
  final int chatId;

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  late final ChatStore _store;

  @override
  void initState() {
    super.initState();
    _store = context.read<ChatStore>();
    _store.loadMembers(widget.chatId).catchError((e) {
      if (mounted) showError(context, e);
      return <GroupMember>[];
    });
  }

  Future<void> _run(Future<void> Function() fn, [String? ok]) async {
    try {
      await fn();
      if (ok != null && mounted) showInfo(context, ok);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _editText(Chat chat, {required bool title}) async {
    final ctrl = TextEditingController(text: title ? chat.title : chat.description);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title ? (chat.isChannel ? 'Channel name' : 'Group name') : 'Description'),
        content: TextField(controller: ctrl, autofocus: true, maxLength: title ? 128 : 255, maxLines: title ? 1 : 4),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await _run(() => _store.updateGroup(chat.id, title: title ? v : null, description: title ? null : v));
  }

  Future<void> _editUsername(Chat chat) async {
    final ctrl = TextEditingController(text: chat.username ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Public link'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: ctrl, autofocus: true, maxLength: 32, decoration: const InputDecoration(prefixText: '@', hintText: 'username')),
          Text('Leave empty to make it private.', style: TextStyle(fontSize: 12, color: Brand.muted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim().replaceFirst('@', '')), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await _run(() => _store.setChatUsername(chat.id, v.isEmpty ? null : v), v.isEmpty ? 'Now private' : 'Public link saved');
  }

  Future<void> _changePhoto(Chat chat) async {
    final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.photo), title: const Text('Choose photo'), onTap: () => Navigator.pop(ctx, 'pick')),
          if (chat.avatarUrl != null)
            ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Remove photo'), onTap: () => Navigator.pop(ctx, 'remove')),
        ]),
      ),
    );
    if (a == 'pick') {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1024, imageQuality: 85);
      if (x != null) await _run(() => _store.setGroupAvatar(chat.id, x.path));
    } else if (a == 'remove') {
      await _run(() => _store.setGroupAvatar(chat.id, null));
    }
  }

  Future<void> _addMembers(Chat chat) async {
    final picked = <int, AppUser>{};
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setState) => Scaffold(
            appBar: AppBar(title: Text(picked.isEmpty ? 'Add members' : '${picked.length} selected')),
            body: UserSearch(
              selectedIds: picked.keys.toSet(),
              onTap: (u) => setState(() {
                if (picked.containsKey(u.id)) {
                  picked.remove(u.id);
                } else {
                  picked[u.id] = u;
                }
              }),
            ),
            floatingActionButton: FloatingActionButton(onPressed: () => Navigator.pop(ctx, true), child: const Icon(Icons.check)),
          ),
        ),
      ),
    );
    if (ok != true || picked.isEmpty) return;
    try {
      final skipped = await _store.addMembers(chat.id, picked.keys.toList());
      if (!mounted) return;
      showInfo(context, skipped.isEmpty ? 'Members added' : '${skipped.length} could not be added (privacy settings)');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  static const _slowModes = [0, 10, 30, 60, 300, 900, 3600];

  static String _slowLabel(int sec) {
    if (sec == 0) return 'Off';
    if (sec < 60) return '${sec}s';
    if (sec < 3600) return '${sec ~/ 60}m';
    return '${sec ~/ 3600}h';
  }

  Future<void> _setSubPrice(Chat chat) async {
    final ctl = TextEditingController(text: chat.subPrice > 0 ? '${chat.subPrice}' : '');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paid subscription'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            decoration: const InputDecoration(labelText: 'Coins for 30 days', hintText: '0 = free', prefixIcon: Padding(padding: EdgeInsets.all(12), child: CoinIcon(size: 20))),
          ),
          const SizedBox(height: 10),
          Text('New members pay this to join, and again every 30 days from their balance. People already in the channel, and people you add yourself, stay for free. You receive the coins.',
              style: TextStyle(color: Brand.muted, fontSize: 12, height: 1.35)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(ctl.text) ?? 0), child: const Text('Save')),
        ],
      ),
    );
    if (v == null || v == chat.subPrice) return;
    await _run(() async {
      await context.read<AppServices>().api.post('/chats/${chat.id}/subscription', {'price': v});
      chat.subPrice = v;
      if (mounted) setState(() {});
    });
  }

  Future<void> _pickSlowMode(Chat chat) async {
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Slow mode'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('Members can send one message per this interval. Admins are not limited.'),
          ),
          ..._slowModes.map((s) => RadioListTile<int>(
                value: s,
                groupValue: chat.slowModeSec,
                title: Text(_slowLabel(s)),
                onChanged: (x) => Navigator.pop(ctx, x),
              )),
        ],
      ),
    );
    if (v == null || v == chat.slowModeSec) return;
    await _run(() => _store.patchChat(chat.id, {'slow_mode_sec': v}));
  }

  Future<void> _memberActions(Chat chat, GroupMember m) async {
    if (m.user.id == _store.myId) return;
    final canRemove = chat.isOwner || (chat.myRole == 'admin' && m.role == 'member' && chat.can('ban_users'));
    final canMute = chat.isGroup && m.role == 'member' && chat.can('ban_users');
    // the owner manages every admin; an admin with "Add new admins" only the ones they added
    final canPromote = chat.isOwner || (chat.can('add_admins') && (m.role == 'member' || (m.role == 'admin' && m.promotedBy == _store.myId)));
    final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.person), title: const Text('View profile'), onTap: () => Navigator.pop(ctx, 'profile')),
          if (chat.isGroup && m.role == 'member' && chat.can('ban_users'))
            ListTile(leading: const Icon(Icons.sell_rounded), title: Text(m.tag == null ? 'Add a member tag' : 'Edit tag “${m.tag}”'), onTap: () => Navigator.pop(ctx, 'tag')),
          if (canPromote && m.role == 'member')
            ListTile(leading: const Icon(Icons.admin_panel_settings), title: const Text('Make admin or moderator'), onTap: () => Navigator.pop(ctx, 'admin')),
          if (canPromote && m.role == 'admin')
            ListTile(leading: const Icon(Icons.tune_rounded), title: const Text('Edit admin rights'), onTap: () => Navigator.pop(ctx, 'admin')),
          if (canPromote && m.role == 'admin')
            ListTile(leading: const Icon(Icons.remove_moderator), title: const Text('Remove admin rights'), onTap: () => Navigator.pop(ctx, 'member')),
          if (canMute)
            ListTile(
              leading: Icon(m.isRestricted ? Icons.volume_up_rounded : Icons.volume_off_rounded),
              title: Text(m.isRestricted ? 'Muted — change or unmute' : 'Mute in this group'),
              onTap: () => Navigator.pop(ctx, 'restrict'),
            ),
          if (chat.isOwner && !m.user.isBot && !m.user.deleted)
            ListTile(leading: const Icon(Icons.key_outlined), title: const Text('Transfer ownership'), onTap: () => Navigator.pop(ctx, 'owner')),
          if (canRemove && m.role != 'owner')
            ListTile(
              leading: const Icon(Icons.person_remove, color: Colors.red),
              title: Text(chat.isChannel ? 'Remove from channel' : 'Remove from group', style: const TextStyle(color: Colors.red)),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
        ]),
      ),
    );
    if (!mounted || a == null) return;
    switch (a) {
      case 'profile':
        Navigator.push(context, MaterialPageRoute(builder: (_) => UserProfileScreen(userId: m.user.id)));
        break;
      case 'admin':
        final r = await editAdminRights(context,
            name: m.user.name,
            channel: chat.isChannel,
            current: m.role == 'admin' ? m.rights : null,
            title: m.title,
            allowed: chat.isOwner ? null : {for (final k in adminRightLabels.keys) k: chat.can(k)});
        if (r == null) return;
        await _run(() => _store.setRole(chat.id, m.user.id, 'admin', rights: r.$1, title: r.$2), '${m.user.name} is an admin');
        break;
      case 'member':
        await _run(() => _store.setRole(chat.id, m.user.id, 'member'));
        break;
      case 'tag':
        final c = TextEditingController(text: m.tag ?? '');
        final tag = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Tag for ${m.user.name}'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: c, autofocus: true, maxLength: 16, decoration: const InputDecoration(hintText: 'Mentor, VIP, Trader…')),
              Text('Shown next to their name in the group.', style: TextStyle(fontSize: 12, color: Brand.muted)),
            ]),
            actions: [
              if (m.tag != null) TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Remove')),
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Save')),
            ],
          ),
        );
        if (tag == null) return;
        await _run(() => _store.setMemberTag(chat.id, m.user.id, tag.isEmpty ? null : tag), tag.isEmpty ? 'Tag removed' : 'Tag saved');
        break;
      case 'restrict':
        final minutes = await pickRestriction(context, name: m.user.name, restricted: m.isRestricted);
        if (minutes == null) return;
        await _run(() => _store.restrictMember(chat.id, m.user.id, minutes), minutes == 0 ? '${m.user.name} can write again' : '${m.user.name} is muted');
        break;
      case 'owner':
        await _transferOwnership(chat, m);
        break;
      case 'remove':
        if (await confirm(context, 'Remove ${m.user.name}?', 'They will be removed from “${chat.title}”.', ok: 'Remove', danger: true)) {
          await _run(() => _store.removeMember(chat.id, m.user.id));
        }
        break;
    }
  }

  // ------------------------------------------------------------------ admin: compact card + Manage screen
  Widget _adminCard(Chat chat) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final what = chat.isChannel ? 'channel' : 'group';
    final waiting = (chat.isChannel ? chat.queueCount : 0) +
        (chat.can('invite_users') ? chat.pendingRequests : 0);
    Widget tile(IconData icon, Color c, String label, VoidCallback onTap, {int badge = 0}) => Expanded(
          child: Material(
            color: c.withValues(alpha: dark ? 0.16 : 0.09),
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: SizedBox(
                height: 70,
                child: Stack(children: [
                  Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(icon, color: c, size: 23),
                      const SizedBox(height: 5),
                      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c)),
                    ]),
                  ),
                  if (badge > 0) Positioned(top: 6, right: 8, child: CountBadge(badge)),
                ]),
              ),
            ),
          ),
        );
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF181C30) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Brand.primary.withValues(alpha: 0.18)),
      ),
      child: Column(children: [
        Row(children: [
          const Icon(Icons.shield_moon_rounded, color: Brand.primary, size: 18),
          const SizedBox(width: 8),
          Text(chat.isOwner ? 'You own this $what' : 'You are an admin', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          tile(Icons.insights_rounded, Brand.green, 'Stats', () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatStatsScreen(chat: chat)))),

          const SizedBox(width: 8),
          tile(Icons.history_rounded, Brand.sky, 'Activity', () => Navigator.push(context, MaterialPageRoute(builder: (_) => RecentActionsScreen(chat: chat)))),
          const SizedBox(width: 8),
          tile(Icons.tune_rounded, Brand.violet, 'Manage', () => _openManage(chat), badge: waiting),
        ]),
      ]),
    );
  }

  void _openManage(Chat chat) {
    final what = chat.isChannel ? 'channel' : 'group';
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Consumer<ChatStore>(builder: (ctx, store, _) {
          final c = store.chatById(chat.id);
          if (c == null || !c.isAdmin) return Scaffold(appBar: AppBar(), body: const Center(child: Text('You are no longer an admin here')));
          return Scaffold(
            appBar: AppBar(title: Text('Manage $what')),
            body: ListView(padding: const EdgeInsets.only(bottom: 28), children: c.isChannel ? _channelDashboard(c) : _manageGroups(c)),
          );
        }),
      ),
    );
  }

  Future<void> _addAdmin(Chat chat) async {
    final members = (_store.members[chat.id] ?? []).where((m) => m.role == 'member' && m.user.id != _store.myId && !m.user.deleted).toList();
    if (members.isEmpty) {
      showInfo(context, chat.isChannel ? 'Add subscribers first, then make one an admin' : 'Add members first, then make one an admin');
      return;
    }
    final pick = await showModalBottomSheet<GroupMember>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Choose a new admin', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            for (final m in members)
              ListTile(
                leading: Avatar(id: m.user.id, name: m.user.name, url: m.user.avatarAbsolute, size: 42),
                title: Row(children: [Flexible(child: Text(m.user.name, maxLines: 1, overflow: TextOverflow.ellipsis)), TagMark(m.user.tags)]),
                subtitle: Text(lastSeenText(m.user), maxLines: 1),
                onTap: () => Navigator.pop(ctx, m),
              ),
          ]),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final r = await editAdminRights(context,
        name: pick.user.name, channel: chat.isChannel, allowed: chat.isOwner ? null : {for (final k in adminRightLabels.keys) k: chat.can(k)});
    if (r == null) return;
    await _run(() => _store.setRole(chat.id, pick.user.id, 'admin', rights: r.$1, title: r.$2), '${pick.user.name} is now ${r.$2.isEmpty ? 'an admin' : r.$2}');
  }

  /// Giving the group/channel away: a clear warning, then the two-step password (the server also
  /// requires this device to have been logged in for a day). Without two-step verification on, the
  /// owner is sent to turn it on first.
  Future<void> _transferOwnership(Chat chat, GroupMember m) async {
    final what = chat.isChannel ? 'channel' : 'group';
    final ok = await confirm(
      context,
      'Make ${m.user.name} the owner?',
      'They get full control of “${chat.title}”: they can remove you, change everything and delete the $what. You stay as an admin, and you can’t undo this yourself.',
      ok: 'Continue',
      danger: true,
    );
    if (!ok || !mounted) return;
    final twoStepOn = await context.read<AppServices>().api.get('/me/password').then((r) => (r as Map)['enabled'] == true).catchError((_) => true);
    if (!mounted) return;
    if (!twoStepOn) {
      final go = await confirm(context, 'Turn on two-step verification first',
          'To keep your $what safe, ownership can only be given away with your two-step password. It takes a minute to set up.',
          ok: 'Set it up');
      if (go && mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => const TwoStepScreen()));
      return;
    }
    final pw = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.key_rounded),
        title: const Text('Enter your two-step password'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('To give “${chat.title}” to ${m.user.name}.', style: TextStyle(color: Brand.muted)),
          const SizedBox(height: 12),
          TextField(
            controller: pw,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Password'),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, pw.text),
            child: const Text('Transfer'),
          ),
        ],
      ),
    );
    // the dialog is still animating closed with its text field: let go of the controller after that
    Future.delayed(const Duration(milliseconds: 500), pw.dispose);
    if (password == null || password.isEmpty || !mounted) return;
    await _run(() => _store.transferOwnership(chat.id, m.user.id, password: password), '${m.user.name} is now the owner');
  }

  // ------------------------------------------------------------------ channel dashboard
  // What admins do most sits on top (numbers, what's waiting, six big buttons); settings below
  // under plain names; the admin list has its own page.
  // asked once per visit; the Manage page is its own route, so the numbers come through a FutureBuilder
  final Map<int, Future<Map<String, dynamic>?>> _stats = {};
  // the last numbers seen, for the whole app session: the dashboard shows them at once (they used
  // to start at 0 on every visit) while fresh ones are asked for
  static final Map<int, Map<String, dynamic>> _lastStats = {};
  Future<Map<String, dynamic>?> _statsOf(Chat chat) => _stats[chat.id] ??= _store.stats(chat.id).then<Map<String, dynamic>?>((s) {
        _lastStats[chat.id] = s;
        return s;
      }).catchError((_) => _lastStats[chat.id]);

  /// Splits buttons into rows of at most four, as even as possible (5 → 3+2, 6 → 3+3, 7 → 4+3).
  static List<List<Widget>> _rowsOf(List<Widget> b) {
    if (b.isEmpty) return const [];
    final rows = (b.length / 4).ceil();
    final per = (b.length / rows).ceil();
    return [for (var i = 0; i < b.length; i += per) b.sublist(i, math.min(i + per, b.length))];
  }

  void _openAdmins(Chat chat) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Consumer<ChatStore>(builder: (ctx, store, _) {
          final c = store.chatById(chat.id);
          if (c == null || !c.isAdmin) return Scaffold(appBar: AppBar(), body: const Center(child: Text('You are no longer an admin here')));
          return Scaffold(
            appBar: AppBar(title: const Text('Admins')),
            body: ListView(padding: const EdgeInsets.only(bottom: 28), children: [_adminsGroup(c)]),
          );
        }),
      ),
    );
  }

  Widget _adminsGroup(Chat chat) {
    final admins = (_store.members[chat.id] ?? []).where((m) => m.role != 'member').toList();
    final canAdd = chat.isOwner || chat.can('add_admins');
    String rightsLine(GroupMember m) {
      if (m.role == 'owner') return 'Owner · can do everything';
      final r = m.rights;
      if (r == null) return 'All rights';
      final on = adminRightLabels.keys.where((k) => r[k] != false && (chat.isChannel || k != 'post_messages')).length;
      final total = adminRightLabels.keys.where((k) => chat.isChannel || k != 'post_messages').length;
      return on >= total ? 'All rights' : '$on of $total rights';
    }

    return SettingsGroup(title: chat.isChannel ? 'People who run this channel' : 'Admins & moderators', children: [
      for (final m in admins)
        ListTile(
          leading: Avatar(id: m.user.id, name: m.user.name, url: m.user.avatarAbsolute, size: 40),
          title: Text(m.user.id == _store.myId ? '${m.user.name} (you)' : m.user.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(rightsLine(m), maxLines: 1),
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(color: (m.role == 'owner' ? Brand.premium : Brand.primary).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
            child: Text(m.title?.isNotEmpty == true ? m.title! : (m.role == 'owner' ? 'Owner' : 'Admin'),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: m.role == 'owner' ? Brand.premium : Brand.primary)),
          ),
          onTap: () => _memberActions(chat, m),
        ),
      if (canAdd)
        SettingsTile(
          icon: Icons.person_add_alt_1_rounded,
          color: Brand.green,
          title: 'Add an admin',
          subtitle: 'Choose exactly what they may do',
          onTap: () => _addAdmin(chat),
        ),
    ]);
  }

  List<Widget> _channelDashboard(Chat chat) {
    final auth = context.read<AuthState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final surface = Theme.of(context).colorScheme.surface;
    final info = chat.can('change_info');
    final post = chat.can('post_messages');
    final invite = chat.inviteCode != null && chat.can('invite_users') ? inviteChatLink(chat.inviteCode!) : null;
    final shareLink = chat.username != null ? publicChatLink(chat.username!) : invite;
    final admins = (_store.members[chat.id] ?? []).where((m) => m.role != 'member').toList();
    void go(Widget page) => Navigator.push(context, MaterialPageRoute(builder: (_) => page));

    Future<void> copyLink() async {
      if (shareLink == null) {
        showInfo(context, 'Only admins who may invite people can share the link');
        return;
      }
      await Clipboard.setData(ClipboardData(text: shareLink));
      if (mounted) showInfo(context, 'Link copied — paste it anywhere to invite people');
    }

    // a Material (not a coloured box) so the rows inside show their tap ripple — newer Flutter
    // also asserts on a ListTile inside a coloured DecoratedBox
    Widget card({required Widget child, EdgeInsets pad = const EdgeInsets.all(14)}) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Material(
            color: surface,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: Padding(padding: pad, child: child),
          ),
        );

    // ---- 1. the channel
    final head = card(
      child: Row(children: [
        GestureDetector(
          onTap: info ? () => _changePhoto(chat) : null,
          child: Stack(clipBehavior: Clip.none, children: [
            Avatar(id: chat.id, name: chat.title, url: chat.avatarAbsolute, size: 64),
            if (info)
              Positioned(
                right: -3,
                bottom: -3,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle, border: Border.all(color: surface, width: 2.5)),
                  child: const Icon(Icons.photo_camera_rounded, size: 12, color: Colors.white),
                ),
              ),
          ]),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: info ? () => _editText(chat, title: true) : null,
              child: Row(children: [
                Flexible(child: Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                if (info) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.edit_rounded, size: 15, color: Brand.muted)),
              ]),
            ),
            const SizedBox(height: 3),
            Text('${compactNumber(chat.memberCount)} subscriber${chat.memberCount == 1 ? '' : 's'}', style: TextStyle(color: Brand.muted, fontSize: 14)),
            const SizedBox(height: 6),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: chat.isOwner ? () => _editUsername(chat) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: (chat.username != null ? Brand.green : Brand.muted).withValues(alpha: 0.13), borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(chat.username != null ? Icons.public_rounded : Icons.lock_rounded, size: 13, color: chat.username != null ? Brand.green : Brand.muted),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(chat.username != null ? 'Public · @${chat.username}' : 'Private',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: chat.username != null ? Brand.green : Brand.muted)),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ]),
    );

    // ---- 2. waiting for you
    final waitingParts = <String>[
      if (chat.queueCount > 0) '${chat.queueCount} post${chat.queueCount == 1 ? '' : 's'} to approve',
      if (chat.can('invite_users') && chat.pendingRequests > 0) '${chat.pendingRequests} join request${chat.pendingRequests == 1 ? '' : 's'}',
    ];
    final waiting = waitingParts.isEmpty
        ? null
        : Container(
            margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Material(
              color: Brand.amber.withValues(alpha: dark ? 0.18 : 0.14),
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => chat.queueCount > 0 ? go(PostQueueScreen(chat: chat)) : go(JoinRequestsScreen(chat: chat)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  child: Row(children: [
                    const Icon(Icons.notifications_active_rounded, color: Color(0xFFB7791F), size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Waiting for you', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        Text(waitingParts.join(' · '), style: TextStyle(color: Brand.muted, fontSize: 13)),
                      ]),
                    ),
                    Icon(Icons.chevron_right_rounded, color: Brand.muted),
                  ]),
                ),
              ),
            ),
          );

    // ---- 3. numbers
    Widget number(String value, String label, {Color? color}) => Expanded(
          child: Column(children: [
            Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(label, textAlign: TextAlign.center, maxLines: 2, style: TextStyle(fontSize: 12, color: Brand.muted, height: 1.2)),
          ]),
        );
    final numbers = FutureBuilder<Map<String, dynamic>?>(
      future: _statsOf(chat),
      initialData: _lastStats[chat.id],
      builder: (context, snap) {
    final stats = snap.data;
    int n(String k) => int.tryParse('${stats?[k] ?? ''}') ?? 0;
    final joined = n('joined_7d') - n('left_7d');
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Material(
        color: surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => go(ChatStatsScreen(chat: chat)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 10),
            child: Column(children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                number(stats == null ? '–' : '${joined >= 0 ? '+' : ''}${compactNumber(joined.abs())}', 'This week', color: stats == null ? null : (joined >= 0 ? Brand.green : Brand.rose)),
                number(stats == null ? '–' : compactNumber(n('avg_views_30d')), 'Views per post'),
                number(stats == null ? '–' : compactNumber(n('reactions_30d')), 'Reactions'),
                number(stats == null ? '–' : compactNumber(n('posts_30d')), 'Posts'),
              ]),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('Last 30 days · All statistics', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Brand.primary)),
                Icon(Icons.chevron_right_rounded, size: 16, color: Brand.primary),
              ]),
            ]),
          ),
        ),
      ),
    );
      },
    );

    // ---- 4. six big buttons
    Widget action(IconData icon, Color c, String label, VoidCallback? onTap, {int badge = 0}) => Expanded(
          child: Opacity(
            opacity: onTap == null ? 0.45 : 1,
            child: Material(
              color: c.withValues(alpha: dark ? 0.17 : 0.10),
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: onTap,
                child: SizedBox(
                  height: 78,
                  child: Stack(children: [
                    Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(icon, color: c, size: 25),
                        const SizedBox(height: 6),
                        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c)),
                      ]),
                    ),
                    if (badge > 0) Positioned(top: 7, right: 9, child: CountBadge(badge)),
                  ]),
                ),
              ),
            ),
          ),
        );
    // only the buttons this admin can use, three to a row
    final canPromote = chat.username != null && auth.feature('coins') && info;
    final buttons = <Widget>[
      if (shareLink != null) action(Icons.link_rounded, Brand.primary, 'Copy link', copyLink),
      if (post) action(Icons.schedule_send_rounded, Brand.sky, 'Schedule', () => go(ScheduledScreen(chatId: chat.id, channel: true))),
      action(Icons.pending_actions_rounded, const Color(0xFFD08A16), 'Drafts', () => go(PostQueueScreen(chat: chat)), badge: chat.queueCount),
      if (canPromote) action(Icons.rocket_launch_rounded, Brand.rose, 'Promote', () => showChannelBoost(context, chat)),
      action(Icons.history_rounded, Brand.violet, 'Activity', () => go(RecentActionsScreen(chat: chat))),
    ];
    final actions = Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(children: [
        // up to four in a row, the rows as even as they can be (no empty places)
        for (final (k, row) in _rowsOf(buttons).indexed) ...[
          if (k > 0) const SizedBox(height: 8),
          Row(children: [
            for (var j = 0; j < row.length; j++) ...[
              if (j > 0) const SizedBox(width: 8),
              row[j],
            ],
          ]),
        ],
      ]),
    );

    // ---- 5. who runs it (summary; the list is on its own page)
    final adminsRow = card(
      pad: EdgeInsets.zero,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 4, 10, 4),
        leading: SizedBox(
          // overlap only the edges, so each face or initials stays readable
          width: 36 + 25.0 * (math.min(admins.length, 3) - 1).clamp(0, 2),
          height: 36,
          child: Stack(children: [
            for (var i = 0; i < admins.length && i < 3; i++)
              Positioned(
                left: i * 25.0,
                child: Container(
                  decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: surface, width: 2)),
                  child: Avatar(id: admins[i].user.id, name: admins[i].user.name, url: admins[i].user.avatarAbsolute, size: 32),
                ),
              ),
          ]),
        ),
        title: Text(admins.length <= 1 ? 'Only you run this channel' : '${admins.length} people run this channel', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(chat.isOwner || chat.can('add_admins') ? 'See admins, change rights or add one' : 'See who the admins are'),
        trailing: Icon(Icons.chevron_right_rounded, color: Brand.muted),
        onTap: () => _openAdmins(chat),
      ),
    );

    return [
      head,
      if (waiting != null) waiting,
      numbers,
      actions,
      adminsRow,
      if (info)
        SettingsGroup(title: 'Profile & link', children: [
          SettingsTile(
            icon: Icons.notes_rounded,
            color: Brand.sky,
            title: 'Description',
            subtitle: chat.description.isEmpty ? 'Tell people what this channel is about' : chat.description,
            maxSubtitleLines: 1,
            onTap: () => _editText(chat, title: false),
          ),
          if (chat.isOwner)
            SettingsTile(
              icon: chat.username != null ? Icons.public_rounded : Icons.lock_rounded,
              color: Brand.green,
              title: chat.username != null ? 'Public link' : 'Private channel',
              subtitle: chat.username != null ? linkLabel(publicChatLink(chat.username!)) : 'Make it public so anyone can find it',
              onTap: () => _editUsername(chat),
            ),
          if (chat.can('invite_users'))
            SettingsTile(
              icon: Icons.add_link_rounded,
              color: Brand.primary,
              title: 'Invite links',
              subtitle: 'Extra links with a name, a time limit or a number of uses',
              onTap: () => go(InviteLinksScreen(chat: chat)),
            ),
          if (chat.username != null)
            SettingsTile(
              icon: Icons.category_rounded,
              color: Brand.amber,
              title: 'Category in Explore',
              trailing: chat.category == null ? 'None' : (channelCategories[chat.category]?.$2 ?? chat.category!),
              onTap: () => pickChannelCategory(context, chat),
            ),
          SettingsTile(
            icon: Icons.gavel_rounded,
            color: Brand.violet,
            title: 'Rules',
            subtitle: chat.rules.isEmpty ? 'Shown to new subscribers first' : chat.rules,
            maxSubtitleLines: 1,
            onTap: () => editChatText(context, chat, field: 'rules', title: 'Rules', hint: '1. Be kind\n2. No spam', max: 2000, current: chat.rules),
          ),
        ]),
      if (info)
        SettingsGroup(title: 'Posts', children: [
          SettingsSwitchTile(
            icon: Icons.draw_rounded,
            color: Brand.amber,
            title: 'Show who posted',
            subtitle: 'The admin’s name appears under each post',
            value: chat.signatures,
            onChanged: (v) => _run(() => _store.setSignatures(chat.id, v)),
          ),
          if (auth.feature('channel_comments'))
            SettingsSwitchTile(
              icon: Icons.mode_comment_rounded,
              color: Brand.sky,
              title: 'Comments',
              subtitle: 'Subscribers can comment under posts',
              value: chat.commentsEnabled,
              onChanged: (v) => _run(() => _store.patchChat(chat.id, {'comments_enabled': v})),
            ),
          SettingsTile(
            icon: Icons.forum_rounded,
            color: Brand.green,
            title: 'Discussion group',
            trailing: chat.linkedChat?.title ?? 'Off',
            onTap: () => pickDiscussionGroup(context, chat),
          ),
          SettingsTile(
            icon: Icons.add_reaction_rounded,
            color: Brand.primary,
            title: 'Reactions',
            trailing: chat.allowedReactions == null ? 'All' : (chat.allowedReactions!.isEmpty ? 'Off' : chat.allowedReactions!.join(' ')),
            onTap: () => editAllowedReactions(context, chat),
          ),
          SettingsSwitchTile(
            icon: Icons.no_encryption_gmailerrorred_rounded,
            color: Brand.rose,
            title: 'Stop copying',
            subtitle: 'Subscribers can’t forward, copy or save posts',
            value: chat.protectedContent,
            onChanged: (v) => _run(() => _store.updateChat(chat.id, {'protected_content': v})),
          ),
        ]),
      if (info || chat.can('invite_users') || chat.can('ban_users'))
        SettingsGroup(title: 'Subscribers', children: [
          if (info)
            SettingsSwitchTile(
              icon: Icons.how_to_reg_rounded,
              color: Brand.green,
              title: 'Approve new subscribers',
              subtitle: 'People with an invite link wait until an admin lets them in',
              value: chat.joinApproval,
              onChanged: (v) => _run(() => _store.patchChat(chat.id, {'join_approval': v})),
            ),
          if (chat.can('invite_users'))
            SettingsTile(
              icon: Icons.person_search_rounded,
              color: Brand.primary,
              title: 'Join requests',
              trailingWidget: chat.pendingRequests > 0 ? CountBadge(chat.pendingRequests) : null,
              onTap: () => go(JoinRequestsScreen(chat: chat)),
            ),
          if (chat.can('ban_users'))
            SettingsTile(
              icon: Icons.person_off_rounded,
              color: const Color(0xFFE5484D),
              title: 'Removed people',
              subtitle: 'They can’t come back by link until you let them',
              onTap: () => go(BannedMembersScreen(chat: chat)),
            ),
        ]),
      if (chat.isOwner && auth.feature('coins'))
        SettingsGroup(title: 'Earnings', children: [
          SettingsTile(
            icon: Icons.verified_rounded,
            color: const Color(0xFF12B89C),
            title: 'Monetization',
            subtitle: chat.monetized ? 'On — earning from ads, tips and subscriptions' : 'See the requirements and start earning',
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MonetizeScreen(chat: chat))).then((_) {
              if (mounted) setState(() {});
            }),
          ),
          if (chat.monetized)
            SettingsTile(
              icon: Icons.monetization_on_rounded,
              color: const Color(0xFFF5A623),
              title: 'Paid subscription',
              trailing: chat.subPrice > 0 ? '${fmtCoins(chat.subPrice)} coins' : 'Off',
              onTap: () => _setSubPrice(chat),
            ),
          if (chat.monetized)
            SettingsSwitchTile(
              icon: Icons.campaign_rounded,
              color: const Color(0xFFE5484D),
              title: 'Sponsored messages',
              subtitle: 'Earn coins from ads shown at the end of your channel',
              value: !chat.adsOff,
              onChanged: (v) => _run(() async {
                await context.read<AppServices>().api.post('/chats/${chat.id}/ads', {'off': !v});
                chat.adsOff = !v;
                if (mounted) setState(() {});
              }),
            ),
        ]),
    ];
  }

  List<Widget> _manageGroups(Chat chat) {
    final auth = context.read<AuthState>();
    final info = chat.can('change_info');
    final admins = (_store.members[chat.id] ?? []).where((m) => m.role != 'member').toList();
    final canAdd = chat.isOwner || chat.can('add_admins');
    String rightsLine(GroupMember m) {
      if (m.role == 'owner') return 'Owner · can do everything';
      final r = m.rights;
      if (r == null) return 'All rights';
      final on = adminRightLabels.keys.where((k) => r[k] != false && (chat.isChannel || k != 'post_messages')).length;
      final total = adminRightLabels.keys.where((k) => chat.isChannel || k != 'post_messages').length;
      return on >= total ? 'All rights' : '$on of $total rights';
    }

    final dark = Theme.of(context).brightness == Brightness.dark;
    final invite = chat.inviteCode != null && chat.can('invite_users') ? inviteChatLink(chat.inviteCode!) : null;
    final shareLink = chat.username != null ? publicChatLink(chat.username!) : invite;
    return [
      // who it is: photo, name and description, each one tap to change
      Container(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
        decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(24)),
        child: Column(children: [
          GestureDetector(
            onTap: info ? () => _changePhoto(chat) : null,
            child: Stack(clipBehavior: Clip.none, children: [
              Avatar(id: chat.id, name: chat.title, url: chat.avatarAbsolute, size: 88),
              if (info)
                Positioned(
                  right: -2,
                  bottom: -2,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).colorScheme.surface, width: 3)),
                    child: const Icon(Icons.photo_camera_rounded, size: 15, color: Colors.white),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: info ? () => _editText(chat, title: true) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(chat.title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
                if (info) Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.edit_rounded, size: 16, color: Brand.muted)),
              ]),
            ),
          ),
          const SizedBox(height: 6),
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: info ? () => _editText(chat, title: false) : null,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: dark ? Colors.white.withValues(alpha: 0.05) : const Color(0xFFF4F5FA), borderRadius: BorderRadius.circular(14)),
              child: Text(
                chat.description.isEmpty ? (info ? 'Add a description — tell people what this ${chat.isChannel ? 'channel' : 'group'} is about' : 'No description') : chat.description,
                textAlign: TextAlign.center,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: chat.description.isEmpty ? Brand.muted : null, height: 1.4),
              ),
            ),
          ),
        ]),
      ),
      if (shareLink != null)
        Container(
          margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(20)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(chat.username != null ? 'PUBLIC LINK' : 'INVITE LINK', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: Brand.muted)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(color: Brand.primary.withValues(alpha: dark ? 0.16 : 0.07), borderRadius: BorderRadius.circular(12)),
              child: Text(shareLink.replaceFirst(RegExp(r'^https?://'), ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, color: Brand.primary)),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: shareLink));
                    if (mounted) showInfo(context, 'Link copied');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('Copy'),
                ),
              ),
              if (chat.username == null && invite != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _run(() => _store.regenerateInvite(chat.id), 'New link made — the old one stopped working'),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('New'),
                  ),
                ),
              ],
              if (chat.can('invite_users')) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => InviteLinksScreen(chat: chat))),
                    icon: const Icon(Icons.add_link_rounded, size: 18),
                    label: const Text('More'),
                  ),
                ),
              ],
            ]),
          ]),
        ),
      SettingsGroup(title: 'Admins & moderators', children: [
        for (final m in admins)
          ListTile(
            leading: Avatar(id: m.user.id, name: m.user.name, url: m.user.avatarAbsolute, size: 40),
            title: Text(m.user.id == _store.myId ? '${m.user.name} (you)' : m.user.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(rightsLine(m), maxLines: 1),
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(color: (m.role == 'owner' ? Brand.premium : Brand.primary).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
              child: Text(m.title?.isNotEmpty == true ? m.title! : (m.role == 'owner' ? 'Owner' : 'Admin'),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: m.role == 'owner' ? Brand.premium : Brand.primary)),
            ),
            onTap: () => _memberActions(chat, m),
          ),
        if (canAdd)
          SettingsTile(
            icon: Icons.person_add_alt_1_rounded,
            color: Brand.green,
            title: 'Add admin or moderator',
            subtitle: 'Choose exactly what they may do',
            onTap: () => _addAdmin(chat),
          ),
      ]),
      if (info)
        SettingsGroup(title: chat.isChannel ? 'Channel' : 'Group', children: [
          if (chat.isOwner)
            SettingsTile(
              icon: Icons.alternate_email_rounded,
              color: Brand.sky,
              title: chat.username != null ? 'Public link' : 'Type',
              trailing: chat.username != null ? '@${chat.username}' : 'Private',
              onTap: () => _editUsername(chat),
            ),
          SettingsTile(
            icon: Icons.gavel_rounded,
            color: Brand.violet,
            title: 'Rules',
            subtitle: chat.rules.isEmpty ? 'Rules new members see first' : chat.rules,
            maxSubtitleLines: 1,
            onTap: () => editChatText(context, chat, field: 'rules', title: 'Rules', hint: '1. Be kind\n2. No spam', max: 2000, current: chat.rules),
          ),
          if (chat.isGroup)
            SettingsTile(
              icon: Icons.waving_hand_rounded,
              color: Brand.amber,
              title: 'Welcome message',
              subtitle: chat.welcomeText.isEmpty ? 'Greet new members automatically' : chat.welcomeText,
              maxSubtitleLines: 1,
              onTap: () => editChatText(context, chat, field: 'welcome_text', title: 'Welcome message', hint: 'Glad to have you! Please read the rules.', max: 500, current: chat.welcomeText),
            ),
          if (chat.isChannel && chat.username != null && auth.feature('coins'))
            SettingsTile(
              icon: Icons.rocket_launch_rounded,
              color: const Color(0xFF6D4AFF),
              title: 'Promote channel',
              subtitle: 'Show it first in Explore channels, paid with coins',
              onTap: () => showChannelBoost(context, chat),
            ),
          if (chat.isChannel && chat.username != null)
            SettingsTile(
              icon: Icons.category_rounded,
              color: Brand.sky,
              title: 'Category',
              subtitle: 'Where it shows in Explore channels',
              trailing: chat.category == null ? 'None' : (channelCategories[chat.category]?.$2 ?? chat.category!),
              onTap: () => pickChannelCategory(context, chat),
            ),
        ]),
      if (chat.isChannel)
        SettingsGroup(title: 'Posts', children: [
          if (info) SettingsSwitchTile(
            icon: Icons.draw_rounded,
            color: Brand.amber,
            title: 'Sign messages',
            subtitle: 'Show the admin’s name on posts',
            value: chat.signatures,
            onChanged: (v) => _run(() => _store.setSignatures(chat.id, v)),
          ),
          if (info && auth.feature('channel_comments'))
            SettingsSwitchTile(
              icon: Icons.mode_comment_rounded,
              color: Brand.sky,
              title: 'Comments',
              subtitle: 'Subscribers can comment under posts',
              value: chat.commentsEnabled,
              onChanged: (v) => _run(() => _store.patchChat(chat.id, {'comments_enabled': v})),
            ),
          if (info) SettingsTile(
            icon: Icons.forum_rounded,
            color: Brand.green,
            title: 'Discussion group',
            trailing: chat.linkedChat?.title ?? 'Off',
            onTap: () => pickDiscussionGroup(context, chat),
          ),
          SettingsTile(
            icon: Icons.pending_actions_rounded,
            color: Brand.amber,
            title: 'Drafts & approvals',
            trailingWidget: chat.queueCount > 0 ? CountBadge(chat.queueCount) : null,
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostQueueScreen(chat: chat))),
          ),
          if (chat.can('post_messages'))
            SettingsTile(
              icon: Icons.schedule_send_outlined,
              color: Brand.sky,
              title: 'Scheduled posts',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ScheduledScreen(chatId: chat.id, channel: true))),
            ),
        ]),
      if (chat.isChannel && chat.isOwner && auth.feature('coins'))
        SettingsGroup(title: 'Earnings', children: [
          SettingsTile(
            icon: Icons.verified_rounded,
            color: const Color(0xFF12B89C),
            title: 'Monetization',
            subtitle: chat.monetized ? 'On — the channel earns from ads, tips and subscriptions' : 'See the requirements and start earning',
            trailing: chat.monetized ? 'On' : 'Off',
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MonetizeScreen(chat: chat))).then((_) {
              if (mounted) setState(() {});
            }),
          ),
          if (chat.monetized)
            SettingsTile(
              icon: Icons.monetization_on_rounded,
              color: const Color(0xFFF5A623),
              title: 'Paid subscription',
              subtitle: chat.subPrice > 0 ? 'New members pay to join, every 30 days' : 'Free to join',
              trailing: chat.subPrice > 0 ? '${fmtCoins(chat.subPrice)} coins' : 'Off',
              onTap: () => _setSubPrice(chat),
            ),
          if (chat.monetized)
            SettingsSwitchTile(
              icon: Icons.campaign_rounded,
              color: const Color(0xFFE5484D),
              title: 'Sponsored messages',
              subtitle: 'Earn coins from ads shown at the end of your channel (public channels with enough subscribers)',
              value: !chat.adsOff,
              onChanged: (v) => _run(() async {
                await context.read<AppServices>().api.post('/chats/${chat.id}/ads', {'off': !v});
                chat.adsOff = !v;
                if (mounted) setState(() {});
              }),
            ),
        ]),
      if (chat.isGroup || (chat.isChannel && (info || chat.can('invite_users'))))
        SettingsGroup(title: 'Members', children: [
          if (chat.isGroup && info)
            SettingsTile(
              icon: Icons.tune_rounded,
              color: Brand.violet,
              title: 'Member permissions',
              subtitle: () {
                final off = chat.memberPerms.entries.where((e) => !e.value).length;
                return off == 0 ? 'Members can send everything' : '$off kind${off == 1 ? '' : 's'} of messages turned off';
              }(),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MemberPermissionsScreen(chatId: chat.id))),
            ),
          if (chat.isGroup && info) SettingsTile(icon: Icons.timer_rounded, color: const Color(0xFF5E6B8C), title: 'Slow mode', trailing: _slowLabel(chat.slowModeSec), onTap: () => _pickSlowMode(chat)),
          if (chat.isGroup && info && auth.feature('topics'))
            SettingsSwitchTile(
              icon: Icons.topic_rounded,
              color: Brand.violet,
              title: 'Topics',
              subtitle: 'Split the group into topics like “Help” and “Off-topic”',
              value: chat.isForum,
              onChanged: (v) => _run(() => _store.patchChat(chat.id, {'is_forum': v})),
            ),
          if (info)
            SettingsSwitchTile(
              icon: Icons.how_to_reg_rounded,
              color: Brand.green,
              title: 'Approve new members',
              subtitle: 'People with an invite must be approved by an admin',
              value: chat.joinApproval,
              onChanged: (v) => _run(() => _store.patchChat(chat.id, {'join_approval': v})),
            ),
          if (chat.can('invite_users'))
            SettingsTile(
              icon: Icons.person_search_rounded,
              color: Brand.primary,
              title: 'Join requests',
              trailingWidget: chat.pendingRequests > 0 ? CountBadge(chat.pendingRequests) : null,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => JoinRequestsScreen(chat: chat))),
            ),
        ]),
      if (info || (chat.isChannel && chat.can('ban_users')))
        SettingsGroup(title: 'Safety', children: [
          if (chat.isGroup)
            SettingsTile(
              icon: Icons.security_rounded,
              color: const Color(0xFF12A150),
              title: 'Group Guard',
              subtitle: () {
                final on = [
                  if (chat.joinCaptcha) 'Human check',
                  if (chat.raidShield) 'Raid shield',
                  if (chat.antiFlood) 'Anti-flood',
                  if (chat.antiLinks) 'No links',
                  if (chat.antiForward) 'No forwards',
                  if (chat.guardPenalty != 'none') '3 strikes',
                  if (chat.bannedWords.isNotEmpty) '${chat.bannedWords.length} blocked words',
                ];
                return on.isEmpty ? 'Human check, raid shield, spam filter, 3 strikes' : on.join(' · ');
              }(),
              maxSubtitleLines: 1,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => GroupProtectionScreen(chatId: chat.id))),
            ),
          if (chat.can('ban_users'))
            SettingsTile(
              icon: Icons.person_off_rounded,
              color: const Color(0xFFE5484D),
              title: 'Removed people',
              subtitle: 'They can’t come back by link until you unban them',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BannedMembersScreen(chat: chat))),
            ),
          if (info) SettingsSwitchTile(
            icon: Icons.no_encryption_gmailerrorred_rounded,
            color: Brand.rose,
            title: 'Protect content',
            subtitle: chat.isChannel ? 'Subscribers can’t forward or copy posts' : 'Members can’t forward or copy messages',
            value: chat.protectedContent,
            onChanged: (v) => _run(() => _store.updateChat(chat.id, {'protected_content': v})),
          ),
          if (info) SettingsTile(
            icon: Icons.add_reaction_rounded,
            color: Brand.primary,
            title: 'Reactions',
            trailing: chat.allowedReactions == null ? 'All' : (chat.allowedReactions!.isEmpty ? 'Off' : chat.allowedReactions!.join(' ')),
            onTap: () => editAllowedReactions(context, chat),
          ),
        ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final chat = store.chatById(widget.chatId);
    if (chat == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('You are no longer a member here')));
    }
    final members = store.members[chat.id] ?? [];
    final what = chat.isChannel ? 'channel' : 'group';
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white, // over the cover banner
        systemOverlayStyle: SystemUiOverlayStyle.light,
        actions: [
          if (chat.can('change_info')) IconButton(icon: const Icon(Icons.edit_rounded), tooltip: 'Edit name', onPressed: () => _editText(chat, title: true)),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          ProfileHero(
            id: chat.id,
            name: chat.title,
            avatarUrl: chat.avatarAbsolute,
            topPadding: MediaQuery.of(context).padding.top + 44,
            onAvatarTap: chat.can('change_info')
                ? () => _changePhoto(chat)
                : (chat.avatarAbsolute == null ? null : () => showPhotoViewer(context, chat.avatarAbsolute!, tag: 'avatar-${chat.id}')),
            avatarBadge: chat.can('change_info')
                ? Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 3)),
                    child: const Icon(Icons.photo_camera_rounded, size: 16, color: Colors.white),
                  )
                : null,
            badges: [if (chat.isVerified) const Icon(Icons.verified_rounded, color: Brand.sky, size: 22)],
            status: chat.countHidden ? 'Official channel' : '${chat.memberCount} ${chat.isChannel ? 'subscribers' : 'members'}${chat.username != null ? ' · public' : ''}',
            actions: [
              ProfileAction(
                icon: chat.isMuted ? Icons.notifications_off_rounded : Icons.notifications_rounded,
                label: chat.isMuted ? 'Unmute' : 'Mute',
                onTap: () => _run(() => _store.updateChatSettings(chat.id, {'muted_until': chat.isMuted ? null : 'forever'})),
              ),
              ProfileAction(icon: Icons.perm_media_rounded, label: 'Media', onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SharedMediaScreen(chat: chat)))),
              if (chat.can('invite_users') && !chat.isSuspended)
                ProfileAction(icon: Icons.person_add_alt_1_rounded, label: 'Add', highlight: true, onTap: () => _addMembers(chat)),
              ProfileAction(
                icon: Icons.ios_share_rounded,
                label: 'Share',
                onTap: () async {
                  final link = chatLinkOf(chat);
                  if (link == null) {
                    showInfo(context, 'Only admins can share the invite link');
                    return;
                  }
                  await Clipboard.setData(ClipboardData(text: link));
                  if (context.mounted) showInfo(context, 'Link copied — paste it anywhere to invite people');
                },
              ),
            ],
          ),
          if (chat.isSuspended)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
              child: const Text('Suspended by moderators', textAlign: TextAlign.center, style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
            ),
          SettingsGroup(title: 'Info', children: [
            if (chat.description.isNotEmpty || chat.can('change_info'))
              SettingsTile(
                icon: Icons.info_rounded,
                color: Brand.violet,
                title: chat.description.isEmpty ? 'Description' : chat.description,
                subtitle: chat.description.isEmpty ? 'Add a few words about this $what' : 'Description',
                maxSubtitleLines: 1,
                onTap: chat.can('change_info') ? () => _editText(chat, title: false) : null,
              ),
            // a private channel's "make it public" lives on its Manage page (not repeated here)
            if (chat.username != null || (chat.isOwner && !chat.isChannel))
              SettingsTile(
                icon: Icons.alternate_email_rounded,
                color: Brand.sky,
                title: chat.username != null ? linkLabel(publicChatLink(chat.username!)) : 'Make this $what public',
                subtitle: chat.username != null ? 'Public link · @${chat.username} — anyone can find and join' : 'Private — joins only with an invite link',
                maxSubtitleLines: 2,
                trailingWidget: chat.username != null
                    ? IconButton(
                        tooltip: 'Copy link',
                        icon: const Icon(Icons.copy_rounded, size: 20),
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: publicChatLink(chat.username!)));
                          if (context.mounted) showInfo(context, 'Link copied');
                        },
                      )
                    : null,
                onTap: chat.isOwner ? () => _editUsername(chat) : null,
              ),
            if (chat.rules.isNotEmpty || (chat.isAdmin && chat.can('change_info') && !chat.isChannel))
              SettingsTile(
                icon: Icons.gavel_rounded,
                color: Brand.violet,
                title: 'Rules',
                subtitle: chat.rules.isEmpty ? 'Add rules new members see first' : chat.rules,
                maxSubtitleLines: 2,
                onTap: chat.can('change_info')
                    ? () => editChatText(context, chat, field: 'rules', title: 'Rules', hint: '1. Be kind\n2. No spam', max: 2000, current: chat.rules)
                    : () => showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(title: const Text('Rules'), content: SingleChildScrollView(child: Text(chat.rules))),
                        ),
              ),
            if (chat.linkedChat != null)
              SettingsTile(
                icon: Icons.forum_rounded,
                color: Brand.green,
                title: 'Discussion group',
                subtitle: chat.linkedChat!.title,
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.linkedChat!.id, initial: store.chatById(chat.linkedChat!.id)))),
              ),
            if (chat.linkedChannelId != null)
              SettingsTile(
                icon: Icons.campaign_rounded,
                color: Brand.sky,
                title: 'Linked channel',
                subtitle: 'Posts from the channel appear here',
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.linkedChannelId!, initial: store.chatById(chat.linkedChannelId!)))),
              ),
          ]),
          if (chat.isMulti) SignalStatsTile(chatId: chat.id),
          if (chat.isAdmin) _adminCard(chat),
          SettingsGroup(
            title: chat.isChannel && !chat.isAdmin
                ? 'Admins'
                : chat.isChannel
                    ? '${NumberFormat.decimalPattern().format(chat.memberCount)} subscribers'
                    : '${NumberFormat.decimalPattern().format(chat.memberCount > members.length ? chat.memberCount : members.length)} members',
            children: [
              if (chat.can('invite_users') && !chat.isSuspended)
                SettingsTile(
                  icon: Icons.person_add_rounded,
                  color: Brand.primary,
                  title: chat.isChannel ? 'Add subscribers' : 'Add members',
                  onTap: () => _addMembers(chat),
                ),
              ...members.map((m) => InkWell(
                    onTap: () => _memberActions(chat, m),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      child: Row(children: [
                        Stack(clipBehavior: Clip.none, children: [
                          Avatar(id: m.user.id, name: m.user.name, url: m.user.avatarAbsolute, size: 42),
                          if (m.user.online)
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: Container(
                                width: 13,
                                height: 13,
                                decoration: BoxDecoration(color: Brand.accent, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2)),
                              ),
                            ),
                        ]),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(m.user.id == store.myId ? '${m.user.name} (you)' : m.user.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            Text(lastSeenText(m.user),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: m.user.online ? Brand.accent : Theme.of(context).colorScheme.onSurfaceVariant)),
                          ]),
                        ),
                        if (m.isRestricted)
                          const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.volume_off_rounded, size: 18, color: Brand.amber)),
                        if (m.role == 'member' && m.tag != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(color: colorForId(m.user.id).withValues(alpha: dark ? 0.22 : 0.12), borderRadius: BorderRadius.circular(20)),
                            child: Text(m.tag!, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: colorForId(m.user.id))),
                          ),
                        if (m.role != 'member')
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: (m.role == 'owner' ? Brand.premium : Brand.primary).withValues(alpha: dark ? 0.22 : 0.12),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(m.title?.isNotEmpty == true ? m.title! : (m.role == 'owner' ? 'Owner' : 'Admin'),
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: m.role == 'owner' ? Brand.premium : Brand.primary)),
                          ),
                      ]),
                    ),
                  )),
            ],
          ),
          if (chat.isChannel && chat.isPublic) SimilarChannels(chatId: chat.id),
          SettingsGroup(children: [
            SettingsTile(icon: Icons.flag_rounded, color: Brand.amber, title: 'Report $what', onTap: () => showReportDialog(context, targetType: 'chat', targetId: chat.id)),
            SettingsTile(
              icon: Icons.exit_to_app_rounded,
              color: const Color(0xFFE5484D),
              title: 'Leave $what',
              danger: true,
              onTap: () async {
                // the owner leaving hands the $what on: say to whom, so it isn't a surprise
                final heir = chat.isOwner
                    ? (members.where((m) => m.role == 'admin' && !m.user.isBot && !m.user.deleted).firstOrNull ??
                        members.where((m) => m.role == 'member' && !m.user.isBot && !m.user.deleted).firstOrNull)
                    : null;
                final why = chat.isOwner
                    ? (heir == null
                        ? 'You are the only member: the $what will be deleted.'
                        : 'You are the owner. ${heir.user.name} becomes the new owner. To choose someone else, use “Transfer ownership” on a member first.')
                    : 'You will stop receiving messages from “${chat.title}”.';
                if (!await confirm(context, 'Leave $what?', why, ok: 'Leave', danger: true)) return;
                if (!context.mounted) return;
                final store = _store;
                final hidden = store.hideChat(chat.id) ?? chat;
                showUndoBar(
                  context,
                  icon: Icons.logout_rounded,
                  text: 'You left “${chat.title}”',
                  commit: () => store.commitLeaveOrDelete(hidden),
                  undo: () => store.unhideChat(hidden),
                );
                Navigator.of(context).popUntil((r) => r.isFirst);
              },
            ),
          ]),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
