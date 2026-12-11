import '../widgets/delivery_receipt.dart';
import 'global_search_screen.dart';
import '../widgets/crypto_card.dart';
import '../widgets/update_widgets.dart';
import '../widgets/undo_bar.dart';
import '../widgets/mascot.dart';
import '../core/proxy.dart';
import 'proxy_screen.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'notices_screen.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../core/chat_passcode.dart';
import '../core/prefs.dart';
import '../models/models.dart';
import '../state/auth_state.dart';
import '../state/chat_store.dart';
import '../utils/format.dart';
import '../widgets/birthday_strip.dart';
import '../widgets/prayer_strip.dart';
import '../widgets/avatar.dart';
import 'channel_screens.dart';
import 'secret_screens.dart';
import '../state/secret_store.dart';
import 'chat_screen.dart';
import 'folder_support_screens.dart';
import 'link_device_screen.dart';
import 'new_chat_screen.dart';
import 'settings_screens.dart';
import 'story_screens.dart';
import '../theme/brand.dart';
import '../widgets/premium.dart';
import '../widgets/tali_emoji.dart';
import '../core/chat_lock.dart';
import '../widgets/emoji_status.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _searching = false;
  final _search = TextEditingController();
  int? _folderId; // null = all chats
  List<(Map<String, dynamic>, Message)> _found = [];
  bool _searchingMessages = false;
  Timer? _debounce;

  void _onSearch(String q) {
    setState(() {});
    _debounce?.cancel();
    if (q.trim().length < 2) {
      setState(() => _found = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searchingMessages = true);
      try {
        final r = await context.read<ChatStore>().searchMessages(q.trim());
        if (mounted && _search.text.trim() == q.trim()) setState(() => _found = r);
      } catch (_) {
      } finally {
        if (mounted) setState(() => _searchingMessages = false);
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _refresh(ChatStore store) async {
    try {
      await Future.wait([store.loadChats(), store.loadStories(), store.loadAnnouncements(), store.loadFolders()]);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _compose() async {
    final choice = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.person_outline), title: const Text('New message'), onTap: () => Navigator.pop(ctx, 'chat')),
          ListTile(leading: const Icon(Icons.group_add_outlined), title: const Text('New group'), onTap: () => Navigator.pop(ctx, 'group')),
          if (context.read<AuthState>().feature('channels'))
            ListTile(leading: const Icon(Icons.campaign_outlined), title: const Text('New channel'), onTap: () => Navigator.pop(ctx, 'channel')),
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    final Widget page = switch (choice) {
      'group' => const NewGroupScreen(),
      'channel' => const NewChannelScreen(),
      _ => const NewChatScreen(),
    };
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  /// Search everything: chats, people, groups, channels, bots and messages.
  void _openSearch() => Navigator.push(context, MaterialPageRoute(builder: (_) => const GlobalSearchScreen()));

  @override
  Widget build(BuildContext context) {
    // While a chat (or any screen / sheet) is open on top, the list behind it does not rebuild on every
    // new message, receipt or history page — it catches up once, when it is visible again.
    final covered = !(ModalRoute.of(context)?.isCurrent ?? true);
    context.select<ChatStore, int>((s) => covered ? -1 : s.anyRev);
    final store = context.read<ChatStore>();
    final auth = context.watch<AuthState>();
    final q = _search.text.trim().toLowerCase();
    ChatFolder? folder;
    for (final f in store.folders) {
      if (f.id == _folderId) folder = f;
    }
    final showSpecial = q.isEmpty && folder == null;
    final main = <Chat>[];
    final requests = <Chat>[];
    final locked = <Chat>[];
    for (final chat in store.chats) {
      if (chat.isRequest) {
        if (showSpecial) requests.add(chat);
      } else if (chat.isLocked) {
        if (showSpecial) locked.add(chat);
      } else {
        main.add(chat);
      }
    }
    final extraRows = (requests.isEmpty ? 0 : 1) + (locked.isEmpty ? 0 : 1);
    final chats = folder == null && q.isEmpty ? main : main.where((c) =>
        (folder?.matches(c) ?? true) && (q.isEmpty || c.title.toLowerCase().contains(q))).toList();
    final showStories = q.isEmpty && folder == null && auth.feature('stories');
    final secrets = q.isEmpty && folder == null ? context.watch<SecretStore>().sortedChats : const <SecretChat>[];
    final showFound = q.length >= 2;
    // one list, newest first: vault chats sit among the others by time (they used to be stuck on top,
    // so a new message never brought its chat to the top); pinned chats stay first
    final rows = <Object>[...chats, ...secrets];
    if (secrets.isNotEmpty) rows.sort((a, b) {
      final pa = a is Chat && a.isPinned, pb = b is Chat && b.isPinned;
      if (pa != pb) return pa ? -1 : 1;
      final ta = a is Chat ? a.sortTime : (a as SecretChat).lastActivity;
      final tb = b is Chat ? b.sortTime : (b as SecretChat).lastActivity;
      return tb.compareTo(ta);
    });

    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _search,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Search chats and messages', border: InputBorder.none),
                onChanged: _onSearch,
              )
            : Row(children: [
                const BrandMark(size: 30),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                        store.connected || !store.chatsLoaded
                            ? AppConfig.appName
                            : (context.watch<ProxyManager>().enabled ? 'Connecting to proxy…' : 'Connecting…'),
                        style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                    if (!store.connected && store.chatsLoaded)
                      GestureDetector(
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ProxySettingsScreen())),
                        child: const Text('Set up proxy ›', style: TextStyle(fontSize: 13, color: Brand.primary, fontWeight: FontWeight.w600)),
                      ),
                  ]),
                ),
              ]),
        actions: [
          if (!_searching)
            ValueListenableBuilder<int>(
              valueListenable: store.noticeUnread,
              builder: (_, n, __) => IconButton(
                tooltip: 'Notifications',
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NoticesScreen())),
                icon: Badge(
                  isLabelVisible: n > 0,
                  label: Text(n > 99 ? '99+' : '$n'),
                  backgroundColor: Brand.rose,
                  child: Icon(n > 0 ? Icons.notifications_active_rounded : Icons.notifications_none_rounded),
                ),
              ),
            ),
          if (_searching)
          IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => setState(() {
              _searching = !_searching;
              _search.clear();
              _found = [];
            }),
          ),
          PopupMenuButton<String>(popUpAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 150), reverseDuration: Duration(milliseconds: 100)), 
            onSelected: (v) {
              final Widget page = switch (v) {
                'archived' => const ArchivedChatsScreen(),
                'folders' => const FoldersScreen(),
                'support' => const SupportListScreen(),
                'scan' => const LinkDeviceScreen(anyCode: true),
                _ => const SettingsScreen(),
              };
              Navigator.push(context, MaterialPageRoute(builder: (_) => page));
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'scan', child: Text('Scan QR code')),
              PopupMenuItem(value: 'archived', child: Text('Archived chats')),
              PopupMenuItem(value: 'folders', child: Text('Chat folders')),
              PopupMenuItem(value: 'support', child: Text('Help & support')),
            ],
          ),
        ],
        bottom: store.folders.isEmpty
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(44),
                child: SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: [
                      _FolderChip(label: 'All', selected: _folderId == null, onTap: () => setState(() => _folderId = null)),
                      ...store.folders.map((f) {
                        final unread = main.where((c) => c.unreadCount != 0 && !c.isMuted && f.matches(c)).fold<int>(0, (s, c) => s + c.unreadCount);
                        return _FolderChip(
                          label: unread > 0 ? '${f.name}  $unread' : f.name,
                          selected: _folderId == f.id,
                          onTap: () => setState(() => _folderId = f.id),
                          onLongPress: () => Navigator.push(context, MaterialPageRoute(builder: (_) => EditFolderScreen(folder: f))),
                        );
                      }),
                    ],
                  ),
                ),
              ),
      ),
      body: Column(
        children: [
          const UpdateBanner(), // in-app updates: checks, downloads and installs the newest Hushavia
          ...store.announcements.map((a) {
            // a warm note in both modes: cream with dark text by day, deep amber with light text at night
            final dark = Theme.of(context).brightness == Brightness.dark;
            final fg = dark ? const Color(0xFFF5E6C4) : const Color(0xFF3D2E0A);
            return Container(
              width: double.infinity,
              color: dark ? const Color(0xFF2A2412) : const Color(0xFFFFF4D6),
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
              child: Row(children: [
                const Icon(Icons.campaign, color: Colors.orange),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.title, style: TextStyle(fontWeight: FontWeight.w600, color: fg)),
                    Text(a.body, style: TextStyle(color: fg)),
                  ]),
                ),
                IconButton(icon: Icon(Icons.close, size: 18, color: fg), onPressed: () => store.dismissAnnouncement(a).catchError((_) {})),
              ]),
            );
          }),
          Expanded(
            child: !store.chatsLoaded
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: () => _refresh(store),
                    child: showFound
                        ? _searchResults(chats)
                        : ListView.builder(
                      cacheExtent: 800, // rows just below the screen are ready before you scroll to them
                      padding: const EdgeInsets.only(bottom: 96), // room above the floating button
                      itemCount: 1 + extraRows + rows.length + (showStories ? 1 : 0) + (rows.isEmpty ? 1 : 0),
                      itemBuilder: (ctx, i0) {
                        if (i0 == 0) return Column(mainAxisSize: MainAxisSize.min, children: [_searchPill(), if (q.isEmpty && folder == null) const PrayerStrip(), if (q.isEmpty) const BirthdayStrip()]);
                        if (locked.isNotEmpty && i0 == 1) return _lockedRow(locked);
                        if (requests.isNotEmpty && i0 == 1 + (locked.isEmpty ? 0 : 1)) return _requestsRow(requests);
                        final i = i0 - 1 - extraRows;
                        if (showStories && i == 0) return const StoryBar();
                        final idx = i - (showStories ? 1 : 0);
                        if (idx >= rows.length) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: q.isNotEmpty
                                ? const EmptyState(pose: TaviPose.search, title: 'No chats found', subtitle: 'Try another name.')
                                : folder == null
                                ? EmptyState(
                                    tali: 'hello',
                                    title: 'Say hello!',
                                    subtitle: 'Start a conversation with a friend, create a group or a channel.',
                                    action: 'Start chatting',
                                    onAction: _compose,
                                  )
                                : const EmptyState(tali: 'think', title: 'Nothing here yet', subtitle: 'Chats that match this folder will show up here.'),
                          );
                        }
                        final row = rows[idx];
                        return row is Chat ? ChatTile(key: ValueKey('c${row.id}'), chat: row) : SecretChatTile(key: ValueKey('s${(row as SecretChat).id}'), chat: row);
                      },
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'New message',
        backgroundColor: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFFCBC6FF) : const Color(0xFF504A96),
        foregroundColor: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF272346) : Colors.white,
        elevation: 2,
        shape: const CircleBorder(),
        onPressed: _compose,
        child: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

extension on _HomeScreenState {
  Widget _searchPill() {
    if (_searching) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Material(
        color: dark ? const Color(0xFF302C37) : const Color(0xFFEEEAF0),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _openSearch,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(children: [
              Icon(Icons.search_rounded, size: 21, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Search people, groups, channels, bots',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 15)),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _lockedRow(List<Chat> locked) {
    final unread = locked.fold<int>(0, (a, c) => a + c.unreadCount);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      minVerticalPadding: 7,
      horizontalTitleGap: 12,
      visualDensity: const VisualDensity(vertical: -1),
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(gradient: Brand.auroraSoft(Theme.of(context).brightness == Brightness.dark), borderRadius: BorderRadius.circular(18)),
        child: const Icon(Icons.lock_rounded, color: Brand.violet),
      ),
      title: const Text('Locked chats', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
      subtitle: Text(unread > 0 ? 'New messages' : '${locked.length} chat${locked.length == 1 ? '' : 's'} · fingerprint to open', maxLines: 1),
      trailing: unread > 0 ? Container(width: 10, height: 10, decoration: const BoxDecoration(color: Brand.violet, shape: BoxShape.circle)) : const Icon(Icons.chevron_right_rounded),
      onTap: () async {
        if (!await ChatLock.unlock(context)) return;
        if (mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => const LockedChatsScreen()));
      },
    );
  }

  Widget _requestsRow(List<Chat> requests) {
    final unread = requests.fold<int>(0, (a, c) => a + c.unreadCount);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      minVerticalPadding: 7,
      horizontalTitleGap: 12,
      visualDensity: const VisualDensity(vertical: -1),
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(gradient: Brand.auroraSoft(Theme.of(context).brightness == Brightness.dark), borderRadius: BorderRadius.circular(18)),
        child: const Icon(Icons.mark_email_unread_rounded, color: Brand.rose),
      ),
      title: const Text('Message requests', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
      subtitle: Text(
        requests.length == 1 ? '${requests.first.title} wants to message you' : '${requests.length} people want to message you',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: unread > 0 ? CountBadge(unread, muted: true) : const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RequestsScreen())),
    );
  }

  Widget _searchResults(List<Chat> chats) {
    return ListView(children: [
      if (chats.isNotEmpty) const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('Chats', style: TextStyle(fontWeight: FontWeight.w600))),
      ...chats.map((c) => ChatTile(chat: c)),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          const Text('Messages', style: TextStyle(fontWeight: FontWeight.w600)),
          if (_searchingMessages) const Padding(padding: EdgeInsets.only(left: 8), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
        ]),
      ),
      if (!_searchingMessages && _found.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No messages found')),
      ..._found.where((r) => !(context.read<ChatStore>().chatById((r.$1['id'] as num).toInt())?.isLocked ?? false)).map((r) {
        final (chatInfo, m) = r;
        final title = '${chatInfo['title'] ?? ''}';
        final avatar = chatInfo['avatar_url'] as String?;
        return ListTile(
          leading: Avatar(id: (chatInfo['id'] as num).toInt(), name: title, url: avatar == null ? null : AppConfig.absolute(avatar)),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${m.sender != null && chatInfo['type'] != 'private' ? '${m.sender!.firstName}: ' : ''}${m.preview}',
              maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: Text(chatListTime(m.createdAt), style: const TextStyle(fontSize: 12)),
          onTap: () {
            final id = (chatInfo['id'] as num).toInt();
            Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: id, initial: context.read<ChatStore>().chatById(id))));
          },
        );
      }),
    ]);
  }
}

class _FolderChip extends StatelessWidget {
  const _FolderChip({required this.label, required this.selected, required this.onTap, this.onLongPress});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: GestureDetector(
        onLongPress: onLongPress,
        child: ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
      ),
    );
  }
}

class ChatTile extends StatelessWidget {
  const ChatTile({super.key, required this.chat});
  final Chat chat;

  @override
  Widget build(BuildContext context) {
    // the list above rebuilds the rows when chats change; a row itself only listens for its own typing line
    final store = context.read<ChatStore>();
    final protected = ChatPasscode.has(chat.id);
    final draft = context.select<AppPrefs, String?>((prefs) => protected ? null : prefs.draft(chat.id));
    final typing = protected ? null : context.select<ChatStore, String?>((s) => s.typingText(chat));
    if (!protected) context.select<ChatStore, String?>((s) => s.typingAction(chat));
    final last = chat.lastMessage;
    final mine = last != null && last.senderId == store.myId && !last.isSystem;
    final unread = chat.unreadCount > 0 || chat.markedUnread;

    String preview = '';
    String prefix = '';
    IconData? kindIcon;
    if (protected) {
      kindIcon = Icons.lock_rounded;
      preview = 'Protected with a passcode';
    } else if (last != null) {
      if (last.isSystem) {
        preview = systemText(last, store);
      } else {
        prefix = mine && !chat.isChannel && !chat.isSavedMessages ? 'You: ' : (chat.isGroup ? '${last.sender?.firstName ?? ''}: ' : '');
        (kindIcon, preview) = previewParts(last);
      }
    }

    Widget? tick;
    if (mine && !chat.isSavedMessages && !chat.isChannel) {
      if (last.sendState == SendState.sending) {
        tick = Icon(Icons.schedule, size: 14, color: Brand.muted);
      } else if (last.sendState == SendState.failed) {
        tick = const Icon(Icons.error, size: 15, color: Colors.red);
      } else {
        tick = deliveryReceipt(messageId: last.id, deliveredUpTo: chat.deliveredUpTo, readUpTo: chat.readUpTo, onDark: Theme.of(context).brightness == Brightness.dark);
      }
    }

    final online = chat.peer?.online == true && !chat.isSavedMessages && !chat.isBot;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tile = ListTile(
      // compact rows: more chats fit on screen, still easy to tap
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      minVerticalPadding: 7,
      horizontalTitleGap: 12,
      visualDensity: const VisualDensity(vertical: -1),
      leading: Stack(clipBehavior: Clip.none, children: [
        Avatar(
          id: chat.id,
          name: chat.title,
          url: chat.avatarAbsolute,
          size: 48,
          icon: chat.isSavedMessages ? Icons.bookmark : null,
        ),
        if (online)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: Brand.accent,
                shape: BoxShape.circle,
                border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 2.2),
              ),
            ),
          ),
      ]),
      title: Row(
        children: [
          // The name takes all the room it needs; only the time/ticks stay on the right.
          Expanded(
            child: Row(children: [
              if (chat.isGroup) Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.group_rounded, size: 17, color: Brand.muted)),
              if (chat.isChannel) Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.campaign_rounded, size: 17, color: Brand.muted)),
              Flexible(
                child: Text(chat.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: unread ? FontWeight.w800 : FontWeight.w600, fontSize: 15.5, letterSpacing: -0.2)),
              ),
              if (chat.isVerified) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.verified_rounded, size: 16, color: Brand.sky)),
              EmojiStatusBadge(chat.peer, size: 15),
              if (chat.isMuted) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.volume_off_rounded, size: 15, color: Brand.faint)),
            ]),
          ),
          const SizedBox(width: 6),
          if (tick != null) Padding(padding: const EdgeInsets.only(right: 4), child: tick),
          if (last != null)
            Text(chatListTime(last.createdAt),
                style: TextStyle(fontSize: 12, color: unread && !chat.isMuted ? Brand.primary : Brand.muted, fontWeight: unread ? FontWeight.w700 : FontWeight.w500)),
        ],
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: typing == null && draft != null && draft.trim().isNotEmpty
                ? Text.rich(
                    TextSpan(children: [
                      const TextSpan(text: 'Draft: ', style: TextStyle(color: Brand.rose, fontWeight: FontWeight.w700)),
                      TextSpan(text: draft.replaceAll('\n', ' ')),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : typing != null
                    ? Row(children: [
                        if (activityIcon(store.typingAction(chat)) != null)
                          Padding(padding: const EdgeInsets.only(right: 4), child: Icon(activityIcon(store.typingAction(chat)), size: 15, color: Brand.primary)),
                        Flexible(
                          child: Text(typing.replaceAll('…', ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.primary, fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 4),
                        const TypingDots(color: Brand.primary),
                      ])
                    : Text.rich(
                        TextSpan(children: [
                          if (prefix.isNotEmpty)
                            TextSpan(text: prefix, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8), fontWeight: FontWeight.w600)),
                          if (kindIcon != null)
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(padding: const EdgeInsets.only(right: 4), child: Icon(kindIcon, size: 16, color: Brand.muted)),
                            ),
                          if (!protected && last == null && chat.historyCleared)
                            const TextSpan(text: 'History was cleared', style: TextStyle(color: Brand.primary, fontWeight: FontWeight.w500))
                          else
                            ...taliSpans(preview.replaceAll('\n', ' '), null, scale: 1.15),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: unread && !chat.isMuted ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.85) : null,
                          fontWeight: unread && !chat.isMuted ? FontWeight.w500 : null,
                        ),
                      ),
          ),
          if (chat.unreadMentions > 0)
            Container(
              margin: const EdgeInsets.only(left: 6),
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: const BoxDecoration(gradient: Brand.aurora, shape: BoxShape.circle),
              child: const Text('@', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)),
            ),
          if (chat.unreadCount > 0)
            Padding(padding: const EdgeInsets.only(left: 6), child: CountBadge(chat.unreadCount, muted: chat.isMuted))
          else if (chat.markedUnread)
            Container(
              margin: const EdgeInsets.only(left: 6),
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: chat.isMuted ? Brand.faint : Brand.primary, shape: BoxShape.circle),
            )
          else if (chat.isPinned)
            Transform.rotate(angle: 0.6, child: const Icon(Icons.push_pin_rounded, size: 16, color: Brand.faint)),
        ],
      ),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat))),
      onLongPress: () => showChatActions(context, chat),
    );
    final warmTile = Listener(onPointerDown: (_) { if (!chat.isLocked) context.read<ChatStore>().warm(chat.id); }, child: tile);
    // a hairline under each row, starting at the text (not under the photo): the list reads cleaner
    final row = Stack(children: [
      warmTile,
      Positioned(
        left: 74,
        right: 0,
        bottom: 0,
        child: IgnorePointer(child: Container(height: 0.6, color: dark ? Colors.white.withValues(alpha: 0.06) : const Color(0xFFE6E9F1))),
      ),
    ]);
    // pinned chats sit on a faint tint so the top of the list reads as one block (a Material, so taps still ripple)
    return Material(
      color: chat.isPinned ? (dark ? Colors.white.withValues(alpha: 0.03) : Brand.ink.withValues(alpha: 0.03)) : Colors.transparent,
      child: row,
    );
  }
}

/// Icon + text for a chat-list preview ("Photo", "Voice message"…), without emoji prefixes.
(IconData?, String) previewParts(Message m) {
  if (m.viewOnce) return (Icons.looks_one_rounded, m.type == 'voice' ? 'Voice message' : (m.type == 'video' ? 'Video' : 'Photo'));
  switch (m.type) {
    case 'image':
      return (Icons.photo_rounded, m.text.isNotEmpty ? m.text : 'Photo');
    case 'video':
      return (Icons.videocam_rounded, m.text.isNotEmpty ? m.text : 'Video');
    case 'gif':
      return (Icons.gif_box_rounded, m.text.isNotEmpty ? m.text : 'GIF');
    case 'voice':
      return (Icons.mic_rounded, 'Voice message');
    case 'video_note':
      return (Icons.radio_button_checked_rounded, 'Video message');
    case 'file':
      return (Icons.insert_drive_file_rounded, m.media?.name ?? 'File');
    case 'poll':
      return (Icons.poll_rounded, m.text);
    case 'location':
      return (Icons.location_on_rounded, m.meta?['live'] != null ? 'Live location' : (m.text.isNotEmpty ? m.text : 'Location'));
    case 'contact':
      return (Icons.person_rounded, '${(m.meta?['contact'] as Map?)?['name'] ?? 'Contact'}');
    case 'gift':
      return (Icons.card_giftcard_rounded, 'Gift: ${(m.meta?['gift'] as Map?)?['name'] ?? 'coins'}');
    case 'giveaway':
      return (Icons.celebration_rounded, 'Giveaway');
    case 'crypto':
      return (Icons.account_balance_wallet_rounded, cryptoLabel(m.meta).replaceFirst('💸 ', ''));
    case 'sticker':
      return (null, '${(m.meta?['sticker'] as Map?)?['emoji'] ?? '🙂'} Sticker');
    case 'call':
      final c = m.callMeta ?? const {};
      final st = '${c['status'] ?? ''}';
      final missed = st == 'missed' || st == 'busy';
      return (missed ? Icons.call_missed_rounded : (c['video'] == true ? Icons.videocam_rounded : Icons.call_rounded), m.preview.replaceFirst(RegExp(r'^\S+ '), ''));
    case 'text':
      return (null, stripFormatting(m.text)); // keeps Tali emoji (drawn as pictures in the list)
    default:
      return (null, m.preview);
  }
}

Future<void> showChatActions(BuildContext context, Chat chat) async {
  final store = context.read<ChatStore>();
  final action = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    builder: (ctx) => SafeArea(
      child: Wrap(children: [
        ListTile(
          leading: Icon(chat.isPinned ? Icons.push_pin_outlined : Icons.push_pin),
          title: Text(chat.isPinned ? 'Unpin' : 'Pin to top'),
          onTap: () => Navigator.pop(ctx, 'pin'),
        ),
        ListTile(
          leading: Icon(chat.unreadCount > 0 || chat.markedUnread ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined),
          title: Text(chat.unreadCount > 0 || chat.markedUnread ? 'Mark as read' : 'Mark as unread'),
          onTap: () => Navigator.pop(ctx, 'unread'),
        ),
        ListTile(
          leading: Icon(chat.isMuted ? Icons.volume_up : Icons.volume_off),
          title: Text(chat.isMuted ? 'Unmute' : 'Mute notifications'),
          onTap: () => Navigator.pop(ctx, 'mute'),
        ),
        ListTile(
          leading: Icon(chat.isArchived ? Icons.unarchive : Icons.archive),
          title: Text(chat.isArchived ? 'Unarchive' : 'Archive'),
          onTap: () => Navigator.pop(ctx, 'archive'),
        ),
        if (!chat.isRequest)
          ListTile(
            leading: Icon(chat.isLocked ? Icons.lock_open_rounded : Icons.lock_rounded),
            title: Text(chat.isLocked ? 'Unlock chat' : 'Lock chat'),
            subtitle: chat.isLocked ? null : const Text('Hide it behind your fingerprint'),
            onTap: () => Navigator.pop(ctx, 'lock'),
          ),
        ListTile(
          leading: const Icon(Icons.delete_outline, color: Colors.red),
          title: Text(chat.isChannel ? 'Leave channel' : (chat.isGroup ? 'Leave group' : 'Delete chat'), style: const TextStyle(color: Colors.red)),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ]),
    ),
  );
  if (action == null || !context.mounted) return;
  try {
    switch (action) {
      case 'pin':
        await store.updateChatSettings(chat.id, {'is_pinned': !chat.isPinned});
        break;
      case 'mute':
        await store.updateChatSettings(chat.id, {'muted_until': chat.isMuted ? null : 'forever'});
        break;
      case 'unread':
        await store.setMarkedUnread(chat, !(chat.unreadCount > 0 || chat.markedUnread));
        break;
      case 'archive':
        await store.updateChatSettings(chat.id, {'is_archived': !chat.isArchived});
        break;
      case 'lock':
        if (!await ChatLock.unlock(context, reason: chat.isLocked ? 'Unlock this chat' : 'Lock this chat')) return;
        await store.setLocked(chat.id, !chat.isLocked);
        if (context.mounted) showInfo(context, chat.isLocked ? 'Chat unlocked' : 'Chat locked — find it under “Locked chats” at the top');
        break;
      case 'delete':
        final ok = await confirm(
          context,
          chat.isMulti ? 'Leave “${chat.title}”?' : 'Delete chat?',
          chat.isMulti ? 'You will stop receiving messages from “${chat.title}”.' : 'The chat history will be removed for you.',
          ok: chat.isMulti ? 'Leave' : 'Delete',
          danger: true,
        );
        if (ok && context.mounted) {
          final hidden = store.hideChat(chat.id) ?? chat;
          showUndoBar(
            context,
            icon: chat.isMulti ? Icons.logout_rounded : Icons.delete_outline_rounded,
            text: chat.isMulti ? 'You left “${chat.title}”' : 'Chat with ${chat.title} deleted',
            commit: () => store.commitLeaveOrDelete(hidden),
            undo: () => store.unhideChat(hidden),
          );
        }
        break;
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

class ArchivedChatsScreen extends StatefulWidget {
  const ArchivedChatsScreen({super.key});

  @override
  State<ArchivedChatsScreen> createState() => _ArchivedChatsScreenState();
}

class _ArchivedChatsScreenState extends State<ArchivedChatsScreen> {
  late Future<List<Chat>> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<ChatStore>().loadArchived();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Archived chats')),
      body: FutureBuilder<List<Chat>>(
        future: _future,
        builder: (ctx, snap) {
          if (!snap.hasData) {
            return snap.hasError ? Center(child: Text('${snap.error}')) : const Center(child: CircularProgressIndicator());
          }
          final list = snap.data!;
          if (list.isEmpty) return const Center(child: Text('No archived chats'));
          return ListView.builder(
            itemCount: list.length,
            itemBuilder: (_, i) => ListTile(
              leading: Avatar(id: list[i].id, name: list[i].title, url: list[i].avatarAbsolute),
              title: Text(list[i].title),
              subtitle: Text(list[i].lastMessage?.preview ?? (list[i].historyCleared ? 'History was cleared' : ''), maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.unarchive),
                tooltip: 'Unarchive',
                onPressed: () async {
                  try {
                    await context.read<ChatStore>().updateChatSettings(list[i].id, {'is_archived': false});
                    if (mounted) setState(() => _future = context.read<ChatStore>().loadArchived());
                  } catch (e) {
                    if (context.mounted) showError(context, e);
                  }
                },
              ),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: list[i].id, initial: list[i]))),
            ),
          );
        },
      ),
    );
  }
}


/// Chats → Message requests.
class RequestsScreen extends StatelessWidget {
  const RequestsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final list = context.watch<ChatStore>().requests;
    return Scaffold(
      appBar: AppBar(title: const Text('Message requests')),
      body: list.isEmpty
          ? const EmptyState(tali: 'cool', title: 'No requests', subtitle: 'Messages from people who are not in your contacts wait here, without notifications.')
          : ListView(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Text('These people are not in your contacts. Open a chat to accept, block or delete it.',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
              ),
              ...list.map((c) => ChatTile(chat: c)),
            ]),
    );
  }
}

/// Small icon for what someone is doing (null for plain typing).
IconData? activityIcon(String? action) => switch (action) {
      'recording_voice' => Icons.mic_rounded,
      'recording_video' => Icons.radio_button_checked_rounded,
      'uploading_photo' => Icons.photo_rounded,
      'uploading_video' => Icons.videocam_rounded,
      'uploading_file' => Icons.insert_drive_file_rounded,
      'choosing_sticker' => Icons.sticky_note_2_rounded,
      _ => null,
    };

/// Chats → Locked chats (after the fingerprint).
class LockedChatsScreen extends StatelessWidget {
  const LockedChatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final list = context.watch<ChatStore>().lockedChats;
    return Scaffold(
      appBar: AppBar(title: const Text('Locked chats')),
      body: list.isEmpty
          ? const EmptyState(pose: TaviPose.hideEyes, title: 'No locked chats', subtitle: 'Long-press a chat → Lock chat to hide it behind your fingerprint.')
          : ListView(children: [for (final c in list) ChatTile(chat: c)]),
    );
  }
}
