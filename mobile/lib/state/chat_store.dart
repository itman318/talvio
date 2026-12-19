import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mime/mime.dart';

import '../core/api_client.dart';
import '../core/live_location.dart';
import '../core/services.dart';
import '../core/socket_service.dart';
import '../models/models.dart';

/// Holds chats, loaded messages, typing & presence, and handles realtime events.
class ChatStore extends ChangeNotifier {
  // ------------------------------------------------------------------ fine-grained redraws
  // An open chat redraws only when something in THAT chat changed (or something global did):
  // a message, typing or a tick in another chat no longer rebuilds the whole chat screen.
  int _globalRev = 0;
  final Map<int, int> _chatRev = {};
  final Set<int> _scope = {};
  bool _scoped = false;

  /// Changes whenever this chat (or anything not tied to one chat) changed.
  int revFor(int chatId) => _globalRev * 1000003 + (_chatRev[chatId] ?? 0);

  /// Redraw for changes that only concern these chats.
  void _touch(Iterable<int> chatIds) {
    for (final id in chatIds) {
      _chatRev[id] = (_chatRev[id] ?? 0) + 1;
    }
    _scoped = true;
    notifyListeners();
  }

  /// Goes up on every change (scoped or not): a cheap "anything changed" key for context.select.
  int get anyRev => _anyRev;
  int _anyRev = 0;

  @override
  void notifyListeners() {
    _anyRev++;
    if (!_scoped) _globalRev++;
    _scoped = false;
    super.notifyListeners();
  }

  ChatStore(this.services);

  final AppServices services;
  ApiClient get api => services.api;
  SocketService get socket => services.socket;

  int? myId;
  List<Chat> chats = [];

  /// Chats shown in the main list (message requests wait separately).
  List<Chat> get mainChats => chats.where((c) => !c.isRequest && !c.isLocked).toList();

  /// Chats hidden behind the fingerprint.
  List<Chat> get lockedChats => chats.where((c) => c.isLocked && !c.isRequest).toList();

  Future<void> setLocked(int chatId, bool locked) => updateChatSettings(chatId, {'is_locked': locked});

  /// View once: marks it opened on the server (allowed once), then the file can be fetched for a few minutes.
  Future<void> openOnce(Message m) async {
    await api.post('/messages/${m.id}/open-once');
    if (myId != null && !m.openedBy.contains(myId)) m.openedBy.add(myId!);
    notifyListeners();
  }

  /// A bot's paid photo or video: pay its price in coins, then it shows like any photo.
  Future<void> unlockPaid(Message m) async {
    final r = Map<String, dynamic>.from(await api.post('/messages/${m.id}/unlock', {'amount': m.paidPrice, 'confirm': true}) as Map);
    _replaceMessage(Message.fromJson(Map<String, dynamic>.from(r['message'] as Map)));
  }

  /// Message requests: private chats started by people who aren't in my contacts.
  List<Chat> get requests => chats.where((c) => c.isRequest).toList();

  Future<void> acceptRequest(int chatId) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.post('/chats/$chatId/request/accept') as Map));
    _upsertChat(c);
  }

  Future<void> declineRequest(int chatId, {bool block = false, bool report = false}) async {
    await api.post('/chats/$chatId/request/decline', {'block': block, 'report': report});
    _removeChat(chatId);
  }
  bool chatsLoaded = false;
  bool connected = false;
  Timer? _offlineTimer;
  int? activeChatId;
  bool appInForeground = true;
  void Function()? onSessionRevoked;

  final Map<int, List<Message>> _messages = {}; // newest first
  final Map<int, bool> _hasMore = {};
  final _loadingMore = <(int, int, int?), Set<int>>{};
  final Map<(int, int, int?), Future<void>> _historyRequests = {};
  final Map<int, Map<int, DateTime>> _typing = {}; // chatId -> userId -> expiry
  final Map<int, Map<int, String>> _typingAction = {}; // chatId -> userId -> typing | recording_voice | uploading_photo…
  final Map<int, DateTime> _typingSent = {};
  final Map<int, int> _lastReadSent = {};
  final Map<int, AppUser> userCache = {};
  final Map<int, List<GroupMember>> members = {};
  List<ChatFolder> folders = [];
  List<StoryGroup> stories = [];
  List<Announcement> announcements = [];
  final Map<int, Set<int>> _viewsSent = {};

  /// Another device just logged in to this account (to ask "was this you?").
  void Function(Map<String, dynamic> session)? onNewLogin;

  /// A message came in for a chat that isn't on screen while the app is open (→ in-app banner).
  void Function(Chat chat, Message m)? onInAppMessage;

  /// A blocked login attempt (wrong two-step password / code used elsewhere).
  void Function(Map<String, dynamic> alert)? onSecurityAlert;

  /// Short notices for the chat on screen (e.g. "Sent for approval").
  final notices = StreamController<String>.broadcast();

  /// Message effects to play now: (chatId, effect) — for messages arriving in the chat on screen.
  final effects = StreamController<(int, String)>.broadcast();

  /// Bumped whenever an admin answers a support ticket (screens listen and refresh).
  final supportUpdates = ValueNotifier<int>(0);
  /// Unread in-app notifications (the bell on the chat list).
  final noticeUnread = ValueNotifier<int>(0);
  /// The newest notification that just arrived (shown as a small banner).
  final lastNotice = ValueNotifier<Map<String, dynamic>?>(null);

  Future<void> refreshNoticeCount() async {
    if (myId == null) return;
    final gen = _session;
    try {
      final r = await api.get('/notices/unread') as Map;
      if (gen != _session) return;
      noticeUnread.value = ((r['unread'] as num?) ?? 0).toInt();
    } catch (_) {}
  }

  StreamSubscription<SocketEvent>? _eventSub;
  StreamSubscription<bool>? _connSub;
  Timer? _typingTimer;
  int _localId = -1;
  final _rand = Random();

  // ------------------------------------------------------------------ lifecycle
  void start(int meId) {
    stop();
    myId = meId;
    _restoration = _restoreOutbox(meId, _session);
    // the app opening shouldn't flash "Connecting…" for the second it takes to connect: like a
    // short drop, it is only said once connecting takes a few seconds
    connected = true;
    _offlineTimer?.cancel();
    _offlineTimer = Timer(const Duration(seconds: 3), () {
      if (!socket.isConnected && connected) {
        connected = false;
        notifyListeners();
      }
    });
    _eventSub = socket.events.listen(_onEvent);
    _connSub = socket.connectionChanges.listen((c) {
      _offlineTimer?.cancel();
      if (c) {
        final changed = !connected;
        connected = true;
        if (changed) notifyListeners();
        _resync();
        return;
      }
      // a short drop (switching Wi-Fi/mobile data, a weak signal) usually comes back in a moment:
      // only say "Connecting…" when it lasts a few seconds
      _offlineTimer = Timer(const Duration(seconds: 3), () {
        if (!socket.isConnected && connected) {
          connected = false;
          notifyListeners();
        }
      });
    });
    _typingTimer = Timer.periodic(const Duration(seconds: 2), (_) => _expireTyping());
    unawaited(_showCachedChats(meId)); // the last list from disk: the screen is ready at once, the server updates it
    _refreshChatList().catchError((_) {});
    loadFolders().catchError((_) {});
    loadStories().catchError((_) {});
    loadAnnouncements().catchError((_) {});
  }

  /// Bumped on every start/stop: answers that arrive for an earlier session (logout, account switch) are dropped.
  int _session = 0;

  void stop() {
    _session++;
    for (final timer in _draftTimers.values) {
      timer.cancel();
    }
    _draftTimers.clear();
    _soon?.cancel();
    _scope.clear();
    _typingSent.clear();
    _typingSentAction.clear();
    _hidingChats.clear();
    _hidingHistory.clear();
    _hidingMsgs.clear();
    _clearedBy.clear();
    removedChats.clear();
    _sentHere.clear();
    _prefetched = false;
    _cacheOnly.clear();
    for (final t in _diskTimers.values) {
      t.cancel();
    }
    _diskTimers.clear();
    _raw.clear();
    _chatRev.clear();
    _lastCatchUp = DateTime.fromMillisecondsSinceEpoch(0);
    _pending.clear();
    _pendingTimer?.cancel();
    _pendingConn?.cancel();
    _pendingConn = null;
    _pendingTries = 0;
    bookmarked.clear();
    _eventSub?.cancel();
    _connSub?.cancel();
    _offlineTimer?.cancel();
    _typingTimer?.cancel();
    _eventSub = null;
    _connSub = null;
    chats = [];
    chatsLoaded = false;
    activeChatId = null;
    _messages.clear();
    _hasMore.clear();
    _typing.clear();
    _typingAction.clear();
    _lastReadSent.clear();
    _seenEvents.clear();
    _changes.clear();
    _epochs.clear();
    userCache.clear();
    members.clear();
    folders = [];
    stories = [];
    announcements = [];
    _viewsSent.clear();
    myId = null;
    noticeUnread.value = 0;
    lastNotice.value = null;
  }

  void setForeground(bool fg) {
    final resumed = fg && !appInForeground;
    appInForeground = fg;
    if (!fg) _saveAllNow();
    if (resumed && myId != null) {
      socket.ensureConnected();
      if (socket.isConnected) unawaited(_resync());
      unawaited(_flushPending(soon: true));
    }
    if (fg && activeChatId != null) markChatRead(activeChatId!);
  }

  // ------------------------------------------------------------------ chats
  Chat? chatById(int id) {
    for (final c in chats) {
      if (c.id == id) return c;
    }
    return null;
  }

  int get totalUnread => chats.where((c) => !c.isMuted).fold(0, (s, c) => s + c.unreadCount);

  Future<File?> _chatCacheFile(int meId) async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/chats_$meId.json');
    } catch (_) {
      return null;
    }
  }

  Future<void> _showCachedChats(int meId) async {
    final gen = _session;
    try {
      final f = await _chatCacheFile(meId);
      if (f == null || !await f.exists()) return;
      final raw = await f.readAsString();
      final data = await _decodeFast(raw);
      if (gen != _session || chatsLoaded) return; // the server answered first
      chats = data.map((j) => Chat.fromJson(Map<String, dynamic>.from(j as Map))).where((c) => !_hidingChats.contains(c.id)).toList();
      for (final c in chats) {
        if (c.peer != null) userCache[c.peer!.id] = c.peer!;
      }
      _sortChats();
      chatsLoaded = true;
      notifyListeners();
    } catch (_) {}
  }

  /// Logged out: the saved chat list and saved messages go too.
  Future<void> forgetCache(int meId) async {
    try {
      final f = await _chatCacheFile(meId);
      if (f != null && await f.exists()) await f.delete();
      final dir = await getApplicationSupportDirectory();
      await for (final e in dir.list()) {
        if (e is File && e.uri.pathSegments.last.startsWith('msgs_${meId}_')) await e.delete();
      }
    } catch (_) {}
  }

  /// The newest messages of a chat, saved on the phone: an opened chat shows them at once,
  /// then the server's fresh copy replaces them.
  Future<File?> _msgCacheFile(int meId, int chatId) async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/msgs_${meId}_$chatId.json');
    } catch (_) {
      return null;
    }
  }

  // ---- the phone's copy of each chat, kept up to date as messages come and go (not only when the
  // chat was last opened), so a chat reopened later — even after the app was closed — shows
  // everything at once, without waiting for the connection
  final Map<int, Map<int, Map>> _raw = {}; // chat → message id → the server's JSON for it
  final Map<int, Timer> _diskTimers = {};

  /// [replace]: a fresh page from the server. Live additions only go to chats whose copy is known
  /// (loaded from the server or the phone) — a lone new message must not overwrite a saved copy of 50.
  void _keepRaw(int chatId, Iterable<dynamic> list, {bool replace = false}) {
    if (!replace && _changes.containsKey(chatId)) {
      for (final j in list.whereType<Map>()) {
        if (j['id'] is int) _changes[chatId]![j['id'] as int] = j;
      }
    }
    if (!replace && !_raw.containsKey(chatId)) return;
    final into = replace ? (_raw[chatId] = {}) : _raw[chatId]!;
    for (final j in list) {
      if (j is! Map) continue;
      final id = j['id'];
      if (id is int && id > 0) into[id] = j;
    }
    _saveSoon(chatId);
  }

  void _dropRaw(int chatId, Iterable<int> ids) {
    for (final id in ids) {
      _changes[chatId]?[id] = null;
    }
    final r = _raw[chatId];
    if (r == null) return;
    for (final id in ids) {
      r.remove(id);
    }
    _saveSoon(chatId);
  }

  void _saveSoon(int chatId) {
    _diskTimers.remove(chatId)?.cancel();
    _diskTimers[chatId] = Timer(const Duration(seconds: 2), () => _saveNow(chatId));
  }

  Future<void> _saveNow(int chatId) async {
    _diskTimers.remove(chatId)?.cancel();
    final me = myId;
    final r = _raw[chatId];
    if (me == null || r == null) return;
    // disappearing and view-once messages are never written to the phone; the newest 50 are enough
    final ids = r.keys.toList()..sort((a, b) => b.compareTo(a));
    final keep = <Map>[];
    for (final id in ids) {
      final j = r[id]!;
      if (j['expires_at'] != null || j['view_once'] == true) continue;
      keep.add(j);
      if (keep.length >= 50) break;
    }
    // trim what's kept in memory too
    if (r.length > 120) r.removeWhere((id, _) => id < ids[119]);
    try {
      await (await _msgCacheFile(me, chatId))?.writeAsString(jsonEncode(keep));
    } catch (_) {}
  }

  /// Leaving the app: write every pending copy now (the app may be closed by the phone any moment).
  void _saveAllNow() {
    for (final id in _diskTimers.keys.toList()) {
      unawaited(_saveNow(id));
    }
  }

  /// Shows the messages saved on the phone while the server answers; returns their ids.
  Future<Set<int>> _showCachedMessages(int chatId) {
    final key = (_session, chatId, _epochs[chatId]);
    return _cacheReads.putIfAbsent(key, () =>
        _readCachedMessages(chatId).whenComplete(() { _cacheReads.remove(key); }));
  }

  final Map<(int, int, int?), Future<Set<int>>> _cacheReads = {};

  Future<Set<int>> _readCachedMessages(int chatId) async {
    final me = myId;
    if (me == null || (_messages[chatId]?.any((m) => !m.isLocal) ?? false)) return const {};
    final gen = _session;
    final epoch = _epochs[chatId];
    try {
      final f = await _msgCacheFile(me, chatId);
      if (f == null || !await f.exists()) return const {};
      final data = await _decodeFast(await f.readAsString());
      if (gen != _session || epoch != _epochs[chatId] || (_messages[chatId]?.any((m) => !m.isLocal) ?? false)) return const {}; // the server answered first
      final list = data.map((j) => Message.fromJson(Map<String, dynamic>.from(j as Map))).toList();
      _cacheSenders(list);
      final into = _raw[chatId] ??= {};
      for (final j in data) {
        if (j is Map && j['id'] is int) into.putIfAbsent(j['id'] as int, () => j);
      }
      _cacheOnly.add(chatId);
      _messages[chatId] = [...?_messages[chatId], ...list];
      notifyListeners();
      return {for (final m in list) m.id};
    } catch (_) {
      return const {};
    }
  }

  static List<dynamic> _decodeList(String raw) => jsonDecode(raw) as List;

  /// Small saved lists decode right here (starting a background isolate costs more than the work);
  /// only big ones go to the background.
  static Future<List<dynamic>> _decodeFast(String raw) async => raw.length < 150000 ? _decodeList(raw) : compute(_decodeList, raw);

  final Map<int, Future<void>> _listRefreshes = {};

  Future<void> _refreshChatList() {
    final gen = _session;
    return _listRefreshes.putIfAbsent(gen, () =>
        loadChats().whenComplete(() { _listRefreshes.remove(gen); }));
  }

  Future<void> loadChats() async {
    final gen = _session;
    final data = await api.get('/chats') as List;
    if (gen != _session) return;
    final me = myId;
    if (me != null) {
      unawaited(() async {
        try {
          await (await _chatCacheFile(me))?.writeAsString(jsonEncode(data));
        } catch (_) {}
      }());
    }
    unawaited(refreshNoticeCount());
    chats = data.map((j) => Chat.fromJson(Map<String, dynamic>.from(j as Map))).where((c) => !_hidingChats.contains(c.id)).toList();
    for (final c in chats) {
      if (c.serverDraft.isNotEmpty && c.id != activeChatId) onDraftSynced?.call(c.id, c.serverDraft, false);
    }
    for (final c in chats) {
      if (c.peer != null) userCache[c.peer!.id] = c.peer!;
    }
    _sortChats();
    chatsLoaded = true;
    notifyListeners();
    if (!_prefetched) {
      _prefetched = true;
      unawaited(loadBookmarks().then((_) {}).catchError((_) {}));
      unawaited(_prefetchTop(gen));
    }
  }

  bool _prefetched = false;

  /// The few chats at the top (where new messages are) are loaded in the background,
  /// so opening them shows the newest messages at once.
  Future<void> _prefetchTop(int gen) async {
    await Future<void>.delayed(const Duration(milliseconds: 800)); // let the screen settle first
    // the chats you're most likely to open next: unread and pinned first, then the most recent
    final open = chats.where((c) => !c.isLocked && !_messages.containsKey(c.id)).toList();
    final top = [...open.where((c) => c.unreadCount > 0 || c.isPinned), ...open.where((c) => c.unreadCount == 0 && !c.isPinned)].take(10).toList();
    for (final c in top) {
      if (gen != _session || _messages.containsKey(c.id)) continue;
      try {
        await loadMessages(c.id);
      } catch (_) {}
    }
  }

  Future<List<Chat>> loadArchived() async {
    final data = await api.get('/chats', query: {'archived': 'true'}) as List;
    return data.map((j) => Chat.fromJson(Map<String, dynamic>.from(j as Map))).toList();
  }

  Future<Chat?> refreshChat(int id) async {
    final gen = _session;
    try {
      final c = Chat.fromJson(Map<String, dynamic>.from(await api.get('/chats/$id') as Map));
      if (gen != _session) return null;
      _upsertChat(c);
      return c;
    } on ApiException catch (e) {
      if (gen == _session && e.status == 404) _removeChat(id);
      return null;
    }
  }

  /// Fetches a chat (from cache or server) without adding hidden chats to the list.
  Future<Chat> getChat(int id) async {
    return chatById(id) ?? Chat.fromJson(Map<String, dynamic>.from(await api.get('/chats/$id') as Map));
  }

  void _upsertChat(Chat c) {
    if (c.peer != null) userCache[c.peer!.id] = c.peer!;
    removedChats.remove(c.id); // back in (joined again, added again)
    if (_hidingChats.contains(c.id)) return; // being deleted (undo window)
    chats.removeWhere((x) => x.id == c.id);
    if (!c.isArchived && (c.lastMessage != null || c.historyCleared || c.isGroup || c.id == activeChatId)) chats.add(c);
    _sortChats();
    notifyListeners();
  }

  /// Groups and channels I was taken out of during this session (an open chat shows it instead of failing on send).
  final Set<int> removedChats = {};

  void _invalidateHistory(int id) {
    _epochs[id] = (_epochs[id] ?? 0) + 1;
    _changes.remove(id);
    _lastReadSent.remove(id);
    _hasMore.remove(id);
  }

  void _removeChat(int id) {
    _invalidateHistory(id);
    chats.removeWhere((c) => c.id == id);
    _messages.remove(id);
    members.remove(id);
    // a chat that's gone (deleted, left, removed from it) leaves nothing behind on the phone
    _diskTimers.remove(id)?.cancel();
    _raw.remove(id);
    _cacheOnly.remove(id);
    final me = myId;
    if (me != null) {
      unawaited(() async {
        try {
          await (await _msgCacheFile(me, id))?.delete();
        } catch (_) {}
      }());
    }
    notifyListeners();
  }

  void _sortChats() {
    chats.sort((a, b) {
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      return b.sortTime.compareTo(a.sortTime);
    });
  }

  // ------------------------------------------------------------------ messages
  List<Message> messagesOf(int chatId) {
    final list = _messages[chatId] ?? const <Message>[];
    final hide = _hidingMsgs[chatId];
    final upTo = _hidingHistory[chatId];
    if ((hide == null || hide.isEmpty) && upTo == null) return list;
    return list.where((m) => !(hide?.contains(m.id) ?? false) && (upTo == null || m.isLocal || m.id > upTo)).toList();
  }

  // ------------------------------------------------------------------ undo window
  // Deleting messages, clearing a history or deleting a chat happens on screen at once; the server
  // is asked only when the 5-second "Undo" bar is gone, so Undo brings everything back instantly.
  final Map<int, Set<int>> _hidingMsgs = {};
  final Map<int, int> _hidingHistory = {}; // chat → newest message id when it was cleared
  final Set<int> _hidingChats = {};

  bool isHidingHistory(int chatId) => _hidingHistory.containsKey(chatId);

  void hideMessages(int chatId, List<int> ids) {
    (_hidingMsgs[chatId] ??= {}).addAll(ids);
    notifyListeners();
  }

  void unhideMessages(int chatId, List<int> ids) {
    _hidingMsgs[chatId]?.removeAll(ids);
    notifyListeners();
  }

  Future<void> commitDeleteMessages(int chatId, List<int> ids, {required bool forEveryone}) async {
    try {
      await deleteMessages(chatId, ids, forEveryone: forEveryone);
    } finally {
      _hidingMsgs[chatId]?.removeAll(ids);
      notifyListeners();
    }
  }

  /// Hides the whole history now; returns what Undo needs.
  (Message?, int, bool) hideHistory(int chatId) {
    final list = _messages[chatId] ?? const <Message>[];
    var top = 0;
    for (final m in list) {
      if (!m.isLocal && m.id > top) top = m.id;
    }
    _hidingHistory[chatId] = top;
    final chat = chatById(chatId);
    final snap = (chat?.lastMessage, chat?.unreadCount ?? 0, chat?.historyCleared ?? false);
    if (chat != null) {
      chat.lastMessage = null;
      chat.unreadCount = 0;
      chat.historyCleared = true;
    }
    notifyListeners();
    return snap;
  }

  void unhideHistory(int chatId, (Message?, int, bool) snap) {
    _hidingHistory.remove(chatId);
    final chat = chatById(chatId);
    if (chat != null) {
      chat.lastMessage = snap.$1;
      chat.unreadCount = snap.$2;
      chat.historyCleared = snap.$3;
    }
    notifyListeners();
  }

  Future<void> commitClearHistory(int chatId, {required bool forEveryone}) async {
    try {
      await clearHistory(chatId, forEveryone: forEveryone);
    } finally {
      _hidingHistory.remove(chatId);
      notifyListeners();
    }
  }

  /// Takes a chat off the list now; returns it for Undo.
  Chat? hideChat(int chatId) {
    final c = chatById(chatId);
    _hidingChats.add(chatId);
    chats.removeWhere((x) => x.id == chatId);
    notifyListeners();
    return c;
  }

  void unhideChat(Chat c) {
    _hidingChats.remove(c.id);
    chats.removeWhere((x) => x.id == c.id);
    chats.add(c);
    _sortChats();
    notifyListeners();
  }

  Future<void> commitLeaveOrDelete(Chat c) async {
    try {
      await leaveOrDelete(c.id);
      _hidingChats.remove(c.id);
    } catch (_) {
      unhideChat(c); // didn't work: put it back
      rethrow;
    }
  }
  bool isLoaded(int chatId) => _messages.containsKey(chatId);
  bool hasMore(int chatId) => _hasMore[chatId] ?? true;

  /// Finger down on a chat in the list: read its saved messages from the phone now, so they are on
  /// screen as the chat slides in (the server is asked when it actually opens).
  void warm(int chatId) {
    if (_messages[chatId]?.any((m) => !m.isLocal) ?? false) return;
    unawaited(_showCachedMessages(chatId));
  }

  final Set<int> _cacheOnly = {}; // shown from the phone's copy only, not yet from the server

  Future<void> openChat(int chatId) async {
    final gen = _session;
    activeChatId = chatId;
    if (_cacheOnly.contains(chatId) || !(_messages[chatId]?.any((m) => !m.isLocal) ?? false)) await loadMessages(chatId);
    if (gen == _session && activeChatId == chatId) markChatRead(chatId);
  }

  void closeChat(int chatId) {
    if (activeChatId == chatId) activeChatId = null;
  }

  void _cacheSenders(Iterable<Message> list) {
    for (final m in list) {
      final s = m.sender;
      if (s != null && !userCache.containsKey(s.id)) userCache[s.id] = s;
    }
  }

  // Only record changes during an outstanding request. A late snapshot must
  // never undo a concurrent deletion, edit, or newly delivered message.
  final _changes = <int, Map<int, Map?>>{};
  final _epochs = <int, int>{};
  final _seenEvents = <int>{};

  Future<void> loadMessages(int chatId, {bool reconnect = false}) {
    final key = (_session, chatId, _epochs[chatId]);
    return _historyRequests.putIfAbsent(key, () =>
        _loadMessages(chatId, key.$1, reconnect).whenComplete(() {
          _historyRequests.remove(key);
          if (key.$1 == _session && key.$3 == _epochs[chatId]) _changes.remove(chatId);
        }));
  }

  /// A page of a chat's history: over the open live connection when there is one (one round trip,
  /// no new handshake), else over HTTPS.
  Future<dynamic> _fetchHistory(int chatId, Map<String, String> query) async {
    var live = false;
    try {
      live = socket.isConnected;
    } catch (_) {}
    if (live) {
      final viaSocket = socket.request('messages:list', {'chat_id': chatId, ...query}, timeout: const Duration(seconds: 6));
      try {
        return await viaSocket.timeout(const Duration(milliseconds: 1200));
      } on TimeoutException {
        // slow answer: the connection may be half-dead. Ask over HTTPS too and take whichever comes
        // first (was a 4 s wait before HTTPS), and check the connection meanwhile
        unawaited(socket.verify());
        final first = Completer<dynamic>();
        viaSocket.then((v) {
          if (!first.isCompleted) first.complete(v);
        }, onError: (_) {});
        api.get('/chats/$chatId/messages', query: query).then((v) {
          if (!first.isCompleted) first.complete(v);
        }, onError: (Object e, StackTrace st) {
          if (!first.isCompleted) first.completeError(e, st);
        });
        return first.future;
      } on ApiException catch (e) {
        if (e.status != 0) rethrow; // a real answer (not a member, …) — HTTPS would say the same
      } catch (_) {}
    }
    return api.get('/chats/$chatId/messages', query: query);
  }

  Future<void> _loadMessages(int chatId, int gen, bool reconnect) async {
    final changes = _changes[chatId] = <int, Map?>{};
    final fresh = _fetchHistory(chatId, {'limit': reconnect ? '60' : '50'});
    fresh.ignore();
    await _showCachedMessages(chatId);
    final data = Map<String, dynamic>.from(await fresh as Map);
    if (gen != _session || !identical(changes, _changes[chatId])) return;
    final page = (data['messages'] as List).cast<Map>();
    final raw = {for (final j in page) _int(j['id']): j};
    final oldest = raw.isEmpty ? 0 : raw.keys.reduce(min);
    final previous = _messages[chatId] ?? <Message>[];
    final overlap = reconnect && data['has_more'] == true &&
        previous.any((m) => !m.isLocal && raw.containsKey(m.id));
    for (final e in changes.entries) {
      if (e.value == null) {
        raw.remove(e.key);
      } else {
        raw[e.key] = e.value!;
      }
    }
    final recent = [for (final j in raw.values) Message.fromJson(Map<String, dynamic>.from(j))]
      ..sort(_byNewest);
    final byId = {for (final m in recent) m.id: m};
    final arrived = {for (final m in recent)
      if (m.clientId != null && (m.senderId == myId || m.senderId == null)) m.clientId};
    final locals = <Message>[];
    final older = <Message>[];
    for (final old in previous) {
      if (old.isLocal) {
        if (arrived.contains(old.clientId)) {
          unawaited(_forgetLocal(old));
        } else {
          locals.add(old);
        }
        continue;
      }
      final now = byId[old.id];
      if (now != null && now.type == old.type && now.media?.id == old.media?.id) {
        now.localFilePath ??= old.localFilePath;
      } else if (now == null && overlap && old.id < oldest && !changes.containsKey(old.id)) {
        older.add(old);
      }
    }
    _cacheSenders(recent);
    _keepRaw(chatId, raw.values, replace: true);
    _cacheOnly.remove(chatId);
    final merged = [...recent, ...older];
    if (older.isNotEmpty && recent.isNotEmpty && recent.last.id < older.first.id) merged.sort(_byNewest);
    _messages[chatId] = [...locals, ...merged];
    if (older.isEmpty) _hasMore[chatId] = data['has_more'] == true;
    _touch([chatId]);
  }

  Future<void> loadMore(int chatId) async {
    final key = (_session, chatId, _epochs[chatId]);
    if (_loadingMore.containsKey(key) || !hasMore(chatId)) return;
    final list = _messages[chatId];
    if (list == null) return;
    final oldest = list.lastWhere((m) => !m.isLocal, orElse: () => list.isEmpty ? Message(id: 0, chatId: chatId, type: 'text', createdAt: DateTime.now()) : list.last);
    if (oldest.id <= 0) {
      _hasMore[chatId] = false;
      return;
    }
    final deleted = _loadingMore[key] = <int>{};
    try {
      final data = Map<String, dynamic>.from(
          await _fetchHistory(chatId, {'before': '${oldest.id}', 'limit': '50'}) as Map);
      if (_session != key.$1 || !identical(list, _messages[chatId])) return;
      final older = (data['messages'] as List).map((j) => Message.fromJson(Map<String, dynamic>.from(j as Map))).toList();
      _cacheSenders(older);
      final known = list.map((m) => m.id).toSet();
      list.addAll(older.where((m) => !deleted.contains(m.id) && known.add(m.id)));
      _hasMore[chatId] = data['has_more'] == true;
    } finally {
      _loadingMore.remove(key);
      if (_session == key.$1 && key.$3 == _epochs[chatId]) _touch([chatId]);
    }
  }

  /// After a reconnect: fetch anything we missed in the open chat; drop other caches.
  DateTime _lastCatchUp = DateTime.fromMillisecondsSinceEpoch(0);

  /// A notification arrived while the app is open: the server didn't hear back from this phone, so the
  /// live connection is probably dead. Fetch what's new now and start a fresh connection.
  Future<void> catchUp() async {
    if (myId == null) return;
    final now = DateTime.now();
    if (now.difference(_lastCatchUp) < const Duration(seconds: 5)) return; // several at once: once is enough
    _lastCatchUp = now;
    socket.connect();
    await _resync();
  }

  Future<void> _resync() async {
    final gen = _session;
    // Recover the visible conversation without waiting for the chat list.
    unawaited(_refreshChatList().catchError((_) {}));
    final active = activeChatId;
    // Other chats keep the messages already loaded (they used to be dropped, so a chat opened after
    // reconnecting looked empty until the server answered); they're refreshed when opened.
    // Chats with a message still sending (or failed) are refreshed now.
    for (final e in _messages.entries) {
      if (e.key == active) continue;
      _cacheOnly.add(e.key);
      if (e.value.any((m) => m.isLocal)) unawaited(loadMessages(e.key).catchError((_) {}));
    }
    if (active == null) return;
    try {
      await loadMessages(active, reconnect: !_cacheOnly.contains(active));
      if (gen == _session && activeChatId == active) markChatRead(active);
    } catch (_) {}
  }

  @visibleForTesting
  Future<void> resyncForTest() => _resync();

  @visibleForTesting
  void eventForTest(SocketEvent event) => _onEvent(event);

  void markChatRead(int chatId) {
    if (!appInForeground) return;
    final list = _messages[chatId];
    final chat = chatById(chatId);
    if (list == null) return;
    final newest = list.firstWhere((m) => !m.isLocal, orElse: () => Message(id: 0, chatId: chatId, type: 'text', createdAt: DateTime.now()));
    if (newest.id <= 0) return;
    final dirty = chat != null && (chat.unreadCount != 0 || chat.markedUnread || chat.unreadMentions != 0);
    if ((_lastReadSent[chatId] ?? 0) >= newest.id && !dirty) return;
    final markedUnread = chat?.markedUnread ?? false;
    _lastReadSent[chatId] = newest.id;
    if (chat != null && dirty) {
      chat.unreadCount = 0;
      chat.unreadMentions = 0;
      chat.markedUnread = false;
      notifyListeners();
    }
    final payload = {'chat_id': chatId, 'message_id': newest.id};
    if (socket.isConnected && !markedUnread) {
      socket.emit('message:read', payload);
    } else {
      final gen = _session;
      api.post('/chats/$chatId/read', {'message_id': newest.id}).catchError((_) {
        if (_session == gen && _lastReadSent[chatId] == newest.id) _lastReadSent.remove(chatId);
        return null;
      });
    }
  }

  // ------------------------------------------------------------------ sending
  String _newClientId() {
    final id = '${DateTime.now().microsecondsSinceEpoch}-${_rand.nextInt(1 << 30)}';
    _sentHere.add(id);
    return id;
  }

  // Messages sent from this phone keep ONE identity on screen from "sending" to "sent": the bubble
  // (and its photo) is not rebuilt when the server gives the message its real number.
  final Set<String> _sentHere = {};
  Object keyOf(Message m) => m.clientId != null && _sentHere.contains(m.clientId) ? 'c${m.clientId}' : m.id;

  // Messages that just arrived / were just sent slide in instead of popping.
  final Map<Object, int> _arrivedAt = {};
  void _markFresh(Message m) {
    if (_arrivedAt.length > 60) _arrivedAt.clear();
    _arrivedAt.putIfAbsent(keyOf(m), () => DateTime.now().millisecondsSinceEpoch);
  }

  bool isFresh(Message m) {
    final t = _arrivedAt[keyOf(m)];
    return t != null && DateTime.now().millisecondsSinceEpoch - t < 500;
  }


  Future<void> _restoreOutbox(int owner, int generation) async {
    try {
      final dir = await _outboxDir(owner);
      if (!await dir.exists()) return;
      final restored = <Message>[];
      await for (final entry in dir.list()) {
        if (generation != _session) return;
        if (entry is! Directory) continue;
        final record = File('${entry.path}/message.json');
        if (!await record.exists()) continue;
        final data = jsonDecode(await record.readAsString()) as Map<String, dynamic>;
        final m = Message.fromJson({...data, 'id': _localId--});
        if (m.senderId != owner || m.clientId == null) continue;
        m.outbox = data['payload'] as Map<String, dynamic>;
        m.uploadKind = data['upload_kind'] as String?;
        m.localFilePath = m.uploadKind == null ? null : '${entry.path}/attachment';
        m.sendState = SendState.sending;
        final failed = File('${entry.path}/failed');
        if (await failed.exists()) {
          m.sendState = SendState.failed;
          m.errorText = await failed.readAsString();
        }
        restored.add(m);
      }
      if (generation != _session) return;
      restored.sort((a,b) => a.createdAt.compareTo(b.createdAt));
      for (final m in restored) {
        final list = _messages.putIfAbsent(m.chatId, () => []);
        if (list.any((x) => x.clientId == m.clientId)) continue;
        list.add(m);
        list.sort(_byNewest);
        if (m.sendState == SendState.sending) _pending.add(m);
        _sentHere.add(m.clientId!);
      }
      if (restored.isNotEmpty) {
        notifyListeners();
        unawaited(_flushPending(soon: true));
      }
    } catch (e) {
      if (_session == generation) notices.add('Could not restore all pending messages');
    }
  }

  Future<Directory> _outboxDir(int owner) async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/outbox/$owner');
  }

  Future<bool> _prepareLocal(Message m) async {
    final gen = _session;
    if (m.senderId == null || m.senderId != myId) return false;
    await _restoration;
    if (gen != _session) return false;
    // Time-limited shares and disappearing messages must not be replayed later.
    final durable = !m.viewOnce && m.meta?['live'] == null &&
        chatById(m.chatId)?.disappearAfterSec == 0;
    // on screen at once; the copy kept for a restart is written right after (a disk flush, or copying a
    // big video, used to hold the bubble back)
    _insertLocal(m);
    if (durable) {
      try {
        final parent = await _outboxDir(m.senderId!);
        final dir = Directory('${parent.path}/${m.clientId}');
        await dir.create(recursive: true);
        final media = m.media;
        if (m.localFilePath != null) {
          final copy = await File(m.localFilePath!).copy('${dir.path}/attachment');
          m.localFilePath = copy.path;
        }
        final r = m.replyTo;
        final record = {
          'chat_id': m.chatId, 'client_id': m.clientId, 'sender_id': m.senderId,
          'created_at': m.createdAt.toUtc().toIso8601String(), 'type': m.type,
          'text': m.text, 'meta': m.meta, 'album_id': m.albumId,
          'payload': m.outbox, 'upload_kind': m.uploadKind,
          if (r != null) 'reply_to': {'id': r.id, 'type': r.type, 'text': r.text,
            'sender_id': r.senderId, 'sender_name': r.senderName},
          if (media != null) 'media': {'id': media.id, 'kind': media.kind,
            'mime': media.mime, 'name': media.name, 'size': media.size, 'url': media.url,
            'duration': media.duration, 'width': media.width, 'height': media.height},
        };
        final tmp = File('${dir.path}/message.tmp');
        await tmp.writeAsString(jsonEncode(record), flush: true);
        await tmp.rename('${dir.path}/message.json');
      } on FileSystemException {
        if (gen == _session) notices.add('Could not save this message for restart');
      }
    }
    return gen == _session;
  }

  Future<void> _forgetLocal(Message m) async {
    if (m.senderId == null || m.clientId == null) return;
    try {
      final parent = await _outboxDir(m.senderId!);
      final dir = Directory('${parent.path}/${m.clientId}');
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException { /* An acknowledged retry uses the same client ID. */ }
  }

  Future<void> _markOutboxFailed(Message m, String? reason) async {
    if (m.senderId == null || m.clientId == null) return;
    try {
      final parent = await _outboxDir(m.senderId!);
      final dir = Directory('${parent.path}/${m.clientId}');
      if (!await dir.exists()) return;
      final file = File('${dir.path}/failed');
      if (reason != null) {
        await file.writeAsString(reason, flush: true);
      } else if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException { /* The message may already have been discarded. */ }
  }

  Future<void>? _restoration;

  void _insertLocal(Message m) {
    final list = _messages.putIfAbsent(m.chatId, () => []);
    list.insert(0, m);
    _markFresh(m);
    final chat = chatById(m.chatId);
    if (chat != null) {
      chat.lastMessage = m;
      _sortChats();
    }
    notifyListeners();
  }

  ReplyInfo? _replyInfo(Message? r) => r == null
      ? null
      : ReplyInfo(
          id: r.id,
          senderId: r.senderId,
          senderName: r.sender?.name ?? '',
          type: r.type,
          text: r.text,
          media: r.viewOnce || !const ['image', 'video', 'gif', 'sticker', 'video_note'].contains(r.type) ? null : r.media,
        );

  Future<void> sendText(int chatId, String text, {Message? replyTo, bool silent = false, String? effect, Message? quote, bool asDraft = false}) async {
    final local = Message(
      id: _localId--,
      chatId: chatId,
      senderId: myId,
      type: 'text',
      text: text,
      replyTo: _replyInfo(replyTo),
      clientId: _newClientId(),
      createdAt: DateTime.now(),
      sendState: SendState.sending,
      meta: {
        if (effect != null) 'effect': effect,
        if (quote != null)
          'quote': {'chat_id': quote.chatId, 'message_id': quote.id, 'sender_name': quote.sender?.name ?? '', 'text': quote.text, 'type': quote.type, 'chat_title': ''},
      },
      outbox: {
        'type': 'text',
        'text': text,
        if (replyTo != null) 'reply_to_id': replyTo.id,
        if (silent) 'silent': true,
        if (effect != null) 'effect': effect,
        if (quote != null) 'quote_message_id': quote.id,
        if (asDraft) 'as_draft': true,
      },
    );
    if (!await _prepareLocal(local)) return;
    await _deliver(local);
  }

  Future<void> sendLocation(int chatId, double lat, double lng, {String title = ''}) async {
    final local = Message(
      id: _localId--,
      chatId: chatId,
      senderId: myId,
      type: 'location',
      text: title,
      meta: {
        'location': {'lat': lat, 'lng': lng, 'title': title},
      },
      clientId: _newClientId(),
      createdAt: DateTime.now(),
      sendState: SendState.sending,
      outbox: {
        'type': 'location',
        'location': {'lat': lat, 'lng': lng, 'title': title},
      },
    );
    if (!await _prepareLocal(local)) return;
    await _deliver(local);
  }

  /// Stickers, GIFs, contact cards and live locations: no upload, just a typed payload.
  Future<void> sendSpecial(int chatId, String type, Map<String, dynamic> payload, {Map<String, dynamic>? meta, String text = '', Message? replyTo}) async {
    final local = Message(
      id: _localId--,
      chatId: chatId,
      senderId: myId,
      type: type,
      text: text,
      meta: meta,
      clientId: _newClientId(),
      createdAt: DateTime.now(),
      sendState: SendState.sending,
      outbox: {'type': type, if (text.isNotEmpty) 'text': text, if (replyTo != null) 'reply_to_id': replyTo.id, ...payload},
    );
    if (!await _prepareLocal(local)) return;
    await _deliver(local);
  }

  /// Live location for [minutes] (15, 60 or 480); the phone keeps it updated while the app is open.
  late final live = LiveLocationService(this);
  Future<void> sendLiveLocation(int chatId, double lat, double lng, int minutes) async {
    final local = Message(
      id: _localId--,
      chatId: chatId,
      senderId: myId,
      type: 'location',
      text: '',
      meta: {
        'location': {'lat': lat, 'lng': lng, 'title': ''},
        'live': {'until': DateTime.now().add(Duration(minutes: minutes)).toUtc().toIso8601String()},
      },
      clientId: _newClientId(),
      createdAt: DateTime.now(),
      sendState: SendState.sending,
      outbox: {
        'type': 'location',
        'location': {'lat': lat, 'lng': lng, 'title': '', 'live_minutes': minutes},
      },
    );
    if (!await _prepareLocal(local)) return;
    final real = await _deliver(local);
    final until = DateTime.tryParse('${(real?.meta?['live'] as Map?)?['until'] ?? ''}');
    if (real != null && until != null) live.start(real.id, until);
  }

  Future<void> sendSticker(int chatId, Map<String, dynamic> sticker) => sendSpecial(chatId, 'sticker', {'sticker_id': sticker['id']},
      meta: {'sticker': {'id': sticker['id'], 'emoji': sticker['emoji'], 'url': sticker['url'], 'pack_id': sticker['pack_id']}});

  /// An animated Tavi sticker (drawn by the app — nothing to upload).
  Future<void> sendTavi(int chatId, String pose, String emoji) =>
      sendSpecial(chatId, 'sticker', {'tavi': pose, 'emoji': emoji}, meta: {'sticker': {'tavi': pose, 'emoji': emoji}});

  /// A Pebo sticker (Hushavia's animated pack, drawn by the app).
  Future<void> sendPebo(int chatId, String pose, String emoji) =>
      sendSpecial(chatId, 'sticker', {'anim': pose, 'emoji': emoji}, meta: {'sticker': {'anim': pose, 'emoji': emoji}});

  Future<void> sendGif(int chatId, Map<String, dynamic> gif) => sendSpecial(chatId, 'gif', {'gif': gif}, meta: {'gif': gif});

  /// type: image | video | voice | file
  Future<void> sendMedia(
    int chatId,
    String path, {
    required String type,
    String caption = '',
    String? mime,
    String? name,
    int? duration,
    int? width,
    int? height,
    Message? replyTo,
    String? albumId,
    List<int>? waveform,
    bool viewOnce = false,
  }) async {
    final file = File(path);
    // the file can be gone by now (cleaned up, moved, or a resend of an old failed upload)
    if (!await file.exists()) {
      throw ApiException(0, 'file_missing', 'This file is no longer on your phone. Please choose it again.');
    }
    final local = Message(
      id: _localId--,
      chatId: chatId,
      senderId: myId,
      type: type,
      text: caption,
      albumId: albumId,
      replyTo: _replyInfo(replyTo),
      clientId: _newClientId(),
      createdAt: DateTime.now(),
      sendState: SendState.sending,
      localFilePath: path,
      meta: waveform == null ? null : {'waveform': waveform},
      viewOnce: viewOnce,
      uploadKind: type == 'video_note' ? 'video' : type,
      media: MediaInfo(
        id: 0,
        kind: type == 'video_note' ? 'video' : type,
        mime: mime ?? 'application/octet-stream',
        size: await file.length(),
        name: name ?? path.split(Platform.pathSeparator).last,
        duration: duration,
        width: width,
        height: height,
        url: '',
      ),
      outbox: {
        'type': type,
        'text': caption,
        if (replyTo != null) 'reply_to_id': replyTo.id,
        if (albumId != null) 'album_id': albumId,
        if (waveform != null) 'waveform': waveform,
        if (viewOnce) 'view_once': true,
      },
    );
    if (!await _prepareLocal(local)) return;
    await _uploadAndDeliver(local);
  }

  /// client ids being uploaded / sent right now: a retry tap and the automatic resend must not run the
  /// same message twice (the first one to finish deletes its saved copy while the other still reads it)
  final Set<String> _inFlight = {};

  Future<void> _uploadAndDeliver(Message local) async {
    final key = local.clientId;
    if (key != null && !_inFlight.add(key)) return;
    try {
      await _uploadAndDeliverOnce(local);
    } finally {
      if (key != null) _inFlight.remove(key);
    }
  }

  Future<void> _uploadAndDeliverOnce(Message local) async {
    final generation = _session;
    if (local.senderId != myId) return;
    if (local.uploadKind != null) {
      final action = switch (local.type) {
        'image' => 'uploading_photo',
        'video' => 'uploading_video',
        'video_note' => 'recording_video',
        'voice' => 'recording_voice',
        _ => 'uploading_file',
      };
      sendTyping(local.chatId, action: action);
      final pulse = Timer.periodic(const Duration(seconds: 3), (timer) {
        if (generation != _session) {
          timer.cancel();
          return;
        }
        sendTyping(local.chatId, action: action);
      });
      try {
        final m = local.media!;
        final attachmentExists = await File(local.localFilePath!).exists();
        if (generation != _session) return;
        if (!attachmentExists) {
          _fail(local, 'Attachment missing from this phone');
          return;
        }
        final media = await api.upload(local.localFilePath!, kind: local.uploadKind!, mime: m.mime, filename: m.name.isEmpty ? null : m.name, fields: {
          if (m.duration != null) 'duration': '${m.duration}',
          if (m.width != null) 'width': '${m.width}',
          if (m.height != null) 'height': '${m.height}',
        });
        if (generation != _session) return;
        final info = MediaInfo.fromJson(media);
        await services.media.putLocal(info, local.localFilePath!);
        if (generation != _session) return;
        local.outbox!['media_id'] = info.id;
        local.uploadKind = null;
      } on ApiException catch (e) {
        if (generation != _session) return;
        if (e.status == 0 || e.status >= 500 || e.status == 408 || e.status == 429) {
          _waitForNetwork(local, e.message);
        } else {
          _fail(local, e.message);
        }
        return;
      } catch (e) {
        if (generation == _session) _waitForNetwork(local, 'Upload failed');
        return;
      } finally {
        pulse.cancel();
        if (generation == _session) sendTyping(local.chatId, action: 'cancel');
      }
    }
    if (generation == _session) await _deliver(local);
  }

  /// Sends a message that waits on this phone. The same client id is used every time, so the server
  /// keeps one copy however often it is tried (a reply that got lost on the way is not a lost message).
  ///  - the live connection first; if it doesn't answer quickly, the same message over plain HTTPS;
  ///  - no network at all: the message stays "sending" and goes out by itself when the phone is back online.
  /// Only a real refusal from the server (not allowed, too long…) marks it as failed.
  Future<Message?> _deliver(Message local) async {
    final generation = _session;
    if (myId != local.senderId) return null;
    final payload = <String, dynamic>{...local.outbox!, 'chat_id': local.chatId, 'client_id': local.clientId};
    Map<String, dynamic>? r;
    ApiException? lastNet;
    Future<Map<String, dynamic>>? slowSocket;
    if (socket.isConnected) {
      final viaSocket = socket.request('message:send', payload, timeout: const Duration(seconds: 8));
      try {
        r = Map<String, dynamic>.from(await viaSocket.timeout(const Duration(milliseconds: 2500)) as Map);
      } on TimeoutException {
        // no answer in 2.5 s: the connection is probably half-dead (network switch) — send over HTTPS
        // as well instead of waiting 8 s; the server keeps one copy (same client id)
        slowSocket = viaSocket..ignore();
        unawaited(socket.verify()); // and find out now whether the connection is dead (incoming messages too)
      } on ApiException catch (e) {
        if (generation != _session) return null;
        if (e.status == 429) {
          _waitForNetwork(local, e.message);
          return null;
        }
        if (e.status != 0 && e.status != 408 && e.status < 500) return _refused(local, e);
        lastNet = e; // the connection is half-dead (a network change): try HTTPS below
      } catch (_) {}
    }
    if (generation != _session) return null;
    if (r == null) {
      try {
        final j = Map<String, dynamic>.from(await api.post('/chats/${local.chatId}/messages', payload) as Map);
        r = j['queued'] != null ? j : {'message': j};
      } on ApiException catch (e) {
        if (generation != _session) return null;
        if (e.status != 0 && e.status != 408 && e.status != 429 && e.status < 500) return _refused(local, e);
        lastNet = e;
      } catch (_) {}
    }
    if (generation != _session) return null;
    if (r == null && slowSocket != null) {
      try {
        r = Map<String, dynamic>.from(await slowSocket as Map);
      } catch (_) {}
      if (generation != _session) return null;
    }
    if (r == null) {
      _waitForNetwork(local, lastNet?.message);
      return null;
    }
    _pending.remove(local);
    if (r['queued'] != null) return _queued(local);
    final real = Message.fromJson(Map<String, dynamic>.from(r['message'] as Map));
    _confirm(local, real);
    if (real.threadId == null) _keepRaw(real.chatId, [r['message']]);
    return real;
  }

  Message? _refused(Message local, ApiException e) {
    _pending.remove(local);
    _fail(local, e.message);
    return null;
  }

  // ------------------------------------------------------------------ messages waiting for the network
  final Set<Message> _pending = {};
  Timer? _pendingTimer;
  int _pendingTries = 0;
  StreamSubscription<bool>? _pendingConn;

  void _waitForNetwork(Message local, String? why) {
    if (local.senderId != myId) return;
    _pending.add(local);
    // still "sending" (a clock), not an error: it will go by itself
    if (local.sendState != SendState.sending) {
      local.sendState = SendState.sending;
      local.errorText = null;
      notifyListeners();
    }
    _pendingConn ??= socket.connectionChanges.listen((up) {
      if (up) _flushPending(soon: true);
    });
    _schedulePending();
  }

  void _schedulePending() {
    if (_pendingTimer?.isActive ?? false) return;
    // 3 s, 6 s, 12 s … up to a minute between tries
    final wait = Duration(seconds: (3 * (1 << _pendingTries.clamp(0, 4))).clamp(3, 60));
    _pendingTimer = Timer(wait, () => _flushPending());
  }

  bool _flushingPending = false;

  Future<void> _flushPending({bool soon = false}) async {
    if (_flushingPending) return;
    _flushingPending = true;
    final gen = _session;
    try {
    if (soon) _pendingTries = 0;
    _pendingTimer?.cancel();
    if (_pending.isEmpty) return;
    final batch = _pending.toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _pending.clear();
    _pendingTries++;
    for (final m in batch) {
      if (gen != _session) return;
      if (!(_messages[m.chatId]?.contains(m) ?? false)) continue; // deleted meanwhile
      if (m.uploadKind != null) {
        await _uploadAndDeliver(m);
      } else {
        await _deliver(m);
      }
    }
    if (_pending.isNotEmpty) {
      // after ~2 minutes without network, show it as "not sent" — it still goes by itself when the network is back
      if (_pendingTries >= 6) {
        for (final m in _pending) {
          m.sendState = SendState.failed;
          m.errorText = 'Waiting for the internet — will send automatically';
        }
        notifyListeners();
      }
      _schedulePending();
    } else {
      _pendingTries = 0;
    }
    } finally {
      _flushingPending = false;
      if (_pending.isNotEmpty) _schedulePending();
    }
  }

  /// A channel post that waits for an admin's approval (or was saved as a draft).
  Message? _queued(Message local) {
    discard(local);
    notices.add(local.outbox?['as_draft'] == true ? 'Saved as a draft for the channel admins' : 'Sent to the channel admins for approval');
    refreshChat(local.chatId);
    return null;
  }

  void _fail(Message local, String error) {
    unawaited(_markOutboxFailed(local, error));
    local.sendState = SendState.failed;
    local.errorText = error;
    notifyListeners();
  }

  void _confirm(Message local, Message real) {
    unawaited(_forgetLocal(local));
    final list = _messages[local.chatId];
    if (list != null) {
      for (var i = 0; i < list.length && list[i].isLocal; i++) {
        if (!identical(list[i], local)) continue;
        list.removeAt(i);
        final slot = _serverSlot(list, real.id);
        if (slot == list.length || list[slot].id != real.id) list.insert(slot, real);
        break;
      }
    }
    final chat = chatById(local.chatId);
    if (chat != null && (chat.lastMessage == local || (chat.lastMessage?.id ?? 0) < real.id)) {
      chat.lastMessage = real;
      _sortChats();
    } else if (chat == null) {
      refreshChat(local.chatId);
    }
    _touch([local.chatId]);
  }

  static int _byNewest(Message a, Message b) {
    if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
    if (a.isLocal) return b.createdAt.compareTo(a.createdAt); // more negative = newer
    return b.id.compareTo(a.id);
  }

  Future<void> retry(Message local) async {
    final generation = _session;
    await _markOutboxFailed(local, null);
    if (generation != _session || local.senderId != myId) return;
    _pending.remove(local);
    local.sendState = SendState.sending;
    local.errorText = null;
    notifyListeners();
    await _uploadAndDeliver(local);
  }

  void discard(Message local) {
    unawaited(_forgetLocal(local));
    _pending.remove(local);
    _messages[local.chatId]?.remove(local);
    final chat = chatById(local.chatId);
    if (chat != null && chat.lastMessage == local) {
      final rest = messagesOf(local.chatId);
      chat.lastMessage = rest.isEmpty ? null : rest.first;
    }
    notifyListeners();
  }

  final Map<int, String> _typingSentAction = {};

  /// Tells the chat what I'm doing: typing (default), recording_voice, recording_video,
  /// uploading_photo / _video / _file, choosing_sticker — or cancel when I stopped.
  void sendTyping(int chatId, {String action = 'typing'}) {
    final last = _typingSent[chatId];
    final same = _typingSentAction[chatId] == action;
    if (same && last != null && DateTime.now().difference(last).inMilliseconds < 3000) return;
    if (action == 'cancel' && _typingSentAction[chatId] == null) return;
    _typingSent[chatId] = DateTime.now();
    _typingSentAction[chatId] = action == 'cancel' ? '' : action;
    if (action == 'cancel') _typingSentAction.remove(chatId);
    socket.emit('typing', {'chat_id': chatId, 'action': action});
  }

  // ------------------------------------------------------------------ message actions
  /// Marks what happened to a trade signal (tp + index, sl, be, close, cancel, reopen).
  Future<void> updateSignal(Message m, String action, {int? index, bool announce = false, Map<String, dynamic>? extra}) async {
    final json = await api.post('/messages/${m.id}/signal', {'action': action, if (index != null) 'index': index, 'announce': announce, ...?extra});
    final updated = Message.fromJson(Map<String, dynamic>.from(json as Map));
    _replaceMessage(updated);
    if (_raw[updated.chatId]?.containsKey(updated.id) ?? false) _keepRaw(updated.chatId, [json]);
  }

  Future<void> editMessage(Message m, String text) async {
    final json = await api.patch('/messages/${m.id}', {'text': text});
    final edited = Message.fromJson(Map<String, dynamic>.from(json as Map));
    _replaceMessage(edited);
    if (_raw[edited.chatId]?.containsKey(edited.id) ?? false) _keepRaw(edited.chatId, [json]);
  }

  Future<void> deleteMessages(int chatId, List<int> ids, {required bool forEveryone}) async {
    await api.post('/chats/$chatId/messages/delete', {'message_ids': ids, 'for_everyone': forEveryone});
    _removeMessages(chatId, ids);
  }

  Future<int> forward(int fromChatId, List<int> messageIds, List<int> toChatIds) async {
    final r = await api.post('/messages/forward', {
      'from_chat_id': fromChatId,
      'message_ids': messageIds,
      'to_chat_ids': toChatIds,
    });
    return ((r as Map)['forwarded'] as num).toInt();
  }

  void _replaceMessage(Message m) {
    final list = _messages[m.chatId];
    if (list != null) {
      final i = list.indexWhere((x) => x.id == m.id);
      if (i >= 0) list[i] = m;
    }
    final chat = chatById(m.chatId);
    if (chat != null && chat.lastMessage?.id == m.id) chat.lastMessage = m;
    _touch([m.chatId]);
  }

  void _removeMessages(int chatId, List<int> ids) {
    _loadingMore[(_session, chatId, _epochs[chatId])]?.addAll(ids);
    final removed = ids.toSet();
    _messages[chatId]?.removeWhere((m) => removed.contains(m.id));
    _dropRaw(chatId, ids); // also from the phone's copy, so "delete for me" stays deleted after a restart
    final chat = chatById(chatId);
    if (chat != null && ids.contains(chat.lastMessage?.id)) refreshChat(chatId);
    _touch([chatId]);
  }

  // ------------------------------------------------------------------ chat actions
  Future<Chat> openPrivateWith(int userId) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.post('/chats/private', {'user_id': userId}) as Map));
    if (c.peer != null) userCache[c.peer!.id] = c.peer!;
    return c;
  }

  Future<(Chat, List<int>)> createGroup(String title, List<int> memberIds, {String? avatarPath}) async {
    final r = Map<String, dynamic>.from(await api.post('/chats/group', {'title': title, 'member_ids': memberIds}) as Map);
    var chat = Chat.fromJson(Map<String, dynamic>.from(r['chat'] as Map));
    final skipped = (r['skipped'] as List).map((s) => ((s as Map)['user_id'] as num).toInt()).toList();
    if (avatarPath != null) {
      try {
        chat = await setGroupAvatar(chat.id, avatarPath);
      } catch (_) {}
    }
    _upsertChat(chat);
    return (chat, skipped);
  }

  Future<Chat> updateChatSettings(int chatId, Map<String, dynamic> body) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.patch('/chats/$chatId/settings', body) as Map));
    _upsertChat(c);
    return c;
  }

  Future<void> leaveOrDelete(int chatId) async {
    await api.post('/chats/$chatId/leave');
    _removeChat(chatId);
  }

  /// Typing / online events arrive in bursts: redraw at most ~8 times a second instead of on every event.
  Timer? _soon;
  void _notifySoon([Iterable<int>? chatIds]) {
    if (chatIds == null) {
      _scope.add(-1); // something global
    } else {
      _scope.addAll(chatIds);
    }
    if (_soon?.isActive == true) return;
    _soon = Timer(const Duration(milliseconds: 120), () {
      final ids = Set.of(_scope);
      _scope.clear();
      if (ids.contains(-1)) {
        notifyListeners();
      } else {
        _touch(ids);
      }
    });
  }

  Future<void> clearHistory(int chatId, {bool forEveryone = false}) async {
    await api.post('/chats/$chatId/clear', {'for_everyone': forEveryone});
    _clearedLocally(chatId, by: myId);
  }

  final Map<int, int?> _clearedBy = {};

  /// Who cleared this chat's history while the app was open (shown in the empty chat), or null.
  int? clearedBy(int chatId) => _clearedBy[chatId];

  void _clearedLocally(int chatId, {int? by}) {
    _invalidateHistory(chatId);
    _clearedBy[chatId] = by ?? myId;
    _messages[chatId] = [];
    _diskTimers.remove(chatId)?.cancel();
    _raw.remove(chatId);
    final me = myId;
    if (me != null) {
      unawaited(() async {
        try {
          await (await _msgCacheFile(me, chatId))?.delete();
        } catch (_) {}
      }());
    }
    _hasMore[chatId] = false;
    final chat = chatById(chatId);
    if (chat != null) {
      chat.lastMessage = null;
      chat.unreadCount = 0;
      chat.historyCleared = true;
    }
    notifyListeners();
  }

  Future<void> setMemberTag(int chatId, int userId, String? tag) async {
    await api.put('/chats/$chatId/members/$userId/tag', {'tag': tag});
    await loadMembers(chatId);
  }

  Future<List<Map<String, dynamic>>> similarChannels(int chatId) async {
    final r = await api.get('/chats/$chatId/similar') as Map;
    return (r['channels'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  // ------------------------------------------------------------------ read later
  final Set<int> bookmarked = {};

  Future<List<Map<String, dynamic>>> loadBookmarks() async {
    final gen = _session;
    final r = await api.get('/bookmarks') as Map;
    if (gen != _session) return [];
    final items = (r['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    bookmarked
      ..clear()
      ..addAll(items.map((i) => _int((i['message'] as Map)['id'])));
    notifyListeners();
    return items;
  }

  Future<void> setBookmark(Message m, bool on) async {
    if (on) {
      bookmarked.add(m.id);
      notifyListeners();
      await api.post('/messages/${m.id}/bookmark');
    } else {
      bookmarked.remove(m.id);
      notifyListeners();
      await api.delete('/messages/${m.id}/bookmark');
    }
  }

  Future<List<GroupMember>> loadMembers(int chatId) async {
    final data = await api.get('/chats/$chatId/members') as List;
    final list = data.map((j) => GroupMember.fromJson(Map<String, dynamic>.from(j as Map))).toList();
    for (final m in list) {
      userCache[m.user.id] = m.user;
    }
    members[chatId] = list;
    notifyListeners();
    return list;
  }

  Future<Chat> updateGroup(int chatId, {String? title, String? description}) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.patch('/chats/$chatId', {
      if (title != null) 'title': title,
      if (description != null) 'description': description,
    }) as Map));
    _upsertChat(c);
    return c;
  }

  Future<Chat> setDisappearing(int chatId, int seconds) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.put('/chats/$chatId/disappearing', {'seconds': seconds}) as Map));
    _upsertChat(c);
    return c;
  }

  /// Live location: post the latest position (or stop sharing).
  Future<Map<String, dynamic>> updateLiveLocation(int messageId, {double? lat, double? lng, double? accuracy, bool stop = false}) async {
    return Map<String, dynamic>.from(await api.post('/messages/$messageId/live', {
      if (stop) 'stop': true,
      if (!stop) 'lat': lat,
      if (!stop) 'lng': lng,
      if (accuracy != null) 'accuracy': accuracy,
    }) as Map);
  }

  Future<Chat> setGroupAvatar(int chatId, String? path) async {
    int? mediaId;
    if (path != null) mediaId = ((await api.upload(path, kind: 'avatar'))['id'] as num).toInt();
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.put('/chats/$chatId/avatar', {'media_id': mediaId}) as Map));
    _upsertChat(c);
    return c;
  }

  Future<List<int>> addMembers(int chatId, List<int> userIds) async {
    final r = Map<String, dynamic>.from(await api.post('/chats/$chatId/members', {'user_ids': userIds}) as Map);
    await loadMembers(chatId);
    return (r['skipped'] as List).map((s) => ((s as Map)['user_id'] as num).toInt()).toList();
  }

  Future<void> removeMember(int chatId, int userId) async {
    await api.delete('/chats/$chatId/members/$userId');
    await loadMembers(chatId);
  }

  Future<void> setRole(int chatId, int userId, String role, {Map<String, bool>? rights, String? title}) async {
    await api.put('/chats/$chatId/members/$userId/role', {'role': role, if (rights != null) 'rights': rights, if (title != null) 'title': title});
    await loadMembers(chatId);
  }

  /// Mutes a member (minutes: 60, 1440, 10080, 525600; 0 = lift).
  Future<void> restrictMember(int chatId, int userId, int minutes) async {
    await api.post('/chats/$chatId/members/$userId/restrict', {'minutes': minutes});
    await loadMembers(chatId);
  }

  Future<List<Map<String, dynamic>>> chatEvents(int chatId, {int? before}) async =>
      (await api.get('/chats/$chatId/events', query: {if (before != null) 'before': '$before'}) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<Map<String, dynamic>> messageInfo(Message m) async => Map<String, dynamic>.from(await api.get('/messages/${m.id}/info') as Map);

  Future<Map<String, dynamic>> channelDirectory({String? category, String q = ''}) async => Map<String, dynamic>.from(
      await api.get('/channels/directory', query: {if (category != null) 'category': category, if (q.isNotEmpty) 'q': q}) as Map);

  Future<Map<String, dynamic>> postQueue(int chatId) async => Map<String, dynamic>.from(await api.get('/chats/$chatId/queue') as Map);
  Future<Map<String, dynamic>> previewQueued(int chatId, int id) async =>
      Map<String, dynamic>.from(await api.get('/chats/$chatId/queue/$id') as Map);

  Future<void> reviewQueued(int chatId, int id, int revision, String status, String reason) async {
    await api.post('/chats/$chatId/queue/$id/review', {'revision': revision, 'status': status, 'reason': reason});
    await refreshChat(chatId);
  }

  Future<void> reviseQueued(int chatId, int id, int revision, String? text) async {
    await api.patch('/chats/$chatId/queue/$id', {'revision': revision, if (text != null) 'text': text});
    await refreshChat(chatId);
  }

  Future<void> publishQueued(int chatId, int id, {int? revision}) async {
    await api.post('/chats/$chatId/queue/$id/publish', {if (revision != null) 'revision': revision});
    await refreshChat(chatId);
  }

  Future<void> deleteQueued(int chatId, int id) async {
    await api.delete('/chats/$chatId/queue/$id');
    await refreshChat(chatId);
  }

  /// Group / channel settings that live on the chat (welcome, rules, reactions, linked group…).
  /// New member passes the group's "I'm not a robot" check.
  Future<Chat> verifyHuman(int chatId) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.post('/chats/$chatId/verify-human') as Map));
    _upsertChat(c);
    return c;
  }

  Future<Chat> updateChat(int chatId, Map<String, dynamic> body) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.patch('/chats/$chatId', body) as Map));
    _upsertChat(c);
    return c;
  }

  // ------------------------------------------------------------------ drafts on all my devices
  final Map<int, Timer> _draftTimers = {};

  /// Called with (chatId, text) when a draft arrives from another device (or with the chat list).
  void Function(int chatId, String text, bool live)? onDraftSynced;

  void syncDraft(int chatId, String text) {
    if (myId == null) return;
    final gen = _session;
    _draftTimers[chatId]?.cancel();
    _draftTimers[chatId] = Timer(const Duration(milliseconds: 800), () {
      _draftTimers.remove(chatId);
      if (gen != _session) return;
      api.put('/chats/$chatId/draft', {'text': text}).catchError((_) => null);
    });
  }

  Future<String> regenerateInvite(int chatId) async {
    final r = await api.post('/chats/$chatId/invite/regenerate');
    await refreshChat(chatId);
    return (r as Map)['invite_code'] as String;
  }

  Future<Map<String, dynamic>> invitePreview(String code) async =>
      Map<String, dynamic>.from(await api.get('/chats/invite/${Uri.encodeComponent(code)}') as Map);

  /// Returns null when the chat requires admin approval (request sent).
  Future<Chat?> joinByInvite(String code) async {
    final r = Map<String, dynamic>.from(await api.post('/chats/invite/${Uri.encodeComponent(code)}/join') as Map);
    if (r['requested'] == true) return null;
    final c = Chat.fromJson(r);
    _upsertChat(c);
    return c;
  }


  // ------------------------------------------------------------------ reactions
  // the same list as the server; the first eight show in the menu's quick bar, the rest behind “+”
  static const reactionEmojis = ['👍', '❤️', '🔥', '😂', '😮', '😢', '👏', '🙏', '🎉', '👎', '😍', '🥰', '🤩', '😁', '🤣', '🥳', '😎', '😇', '🤔', '🤯', '😱', '😡', '😴', '👀', '🙌', '💪', '🤝', '👌', '💯', '⚡', '🏆', '🚀', '🎯', '💜', '💔', '🍾'];

  Message? _findMessage(int chatId, int messageId) {
    final list = _messages[chatId];
    if (list == null) return null;
    for (final m in list) {
      if (m.id == messageId) return m;
    }
    return null;
  }

  /// Sets (or clears with null / same emoji) this user's reaction.
  Future<void> react(Message m, String? emoji) async {
    final next = emoji == m.myReaction ? null : emoji;
    final r = Map<String, dynamic>.from(await api.put('/messages/${m.id}/reaction', {'emoji': next}) as Map);
    m.reactions = ReactionCount.listFrom(r['reactions']);
    m.myReaction = r['my_reaction'] as String?;
    notifyListeners();
  }

  // ------------------------------------------------------------------ polls
  Future<void> sendPoll(int chatId, Map<String, dynamic> poll) async {
    await api.post('/chats/$chatId/messages', {'type': 'poll', 'poll': poll, 'client_id': _newClientId()});
  }

  Future<void> vote(Message m, List<int> options) async {
    final p = PollInfo.fromJson(Map<String, dynamic>.from(await api.post('/messages/${m.id}/vote', {'options': options}) as Map));
    _applyPoll(m, p, own: true);
  }

  Future<void> closePoll(Message m) async {
    final p = PollInfo.fromJson(Map<String, dynamic>.from(await api.post('/messages/${m.id}/poll/close') as Map));
    _applyPoll(m, p, own: true);
  }

  Future<List<AppUser>> pollVoters(Message m, int option) async {
    final data = await api.get('/messages/${m.id}/poll/voters', query: {'option': '$option'}) as List;
    return data.map((j) => AppUser.fromJson(Map<String, dynamic>.from(j as Map))).toList();
  }

  void _applyPoll(Message m, PollInfo p, {required bool own}) {
    final current = m.poll;
    if (current == null) return;
    current.mergeCounts(p);
    if (own) current.myVotes = p.myVotes;
    notifyListeners();
  }

  // ------------------------------------------------------------------ channels & public chats
  Future<Chat> createChannel({required String title, String description = '', String? username, String? avatarPath}) async {
    var chat = Chat.fromJson(Map<String, dynamic>.from(await api.post('/chats/channel', {
      'title': title,
      'description': description,
      if (username != null && username.isNotEmpty) 'username': username,
    }) as Map));
    if (avatarPath != null) {
      try {
        chat = await setGroupAvatar(chat.id, avatarPath);
      } catch (_) {}
    }
    _upsertChat(chat);
    return chat;
  }

  Future<List<Map<String, dynamic>>> searchPublic(String q) async {
    final data = await api.get('/chats/search', query: {'q': q}) as List;
    return data.map((j) => Map<String, dynamic>.from(j as Map)).toList();
  }

  /// The id of the bot with exactly this @username, or null.
  Future<int?> botByUsername(String username) async {
    final r = await api.get('/users/search', query: {'q': username});
    final list = (r is Map ? r['users'] : r) as List? ?? const [];
    for (final j in list) {
      final u = Map<String, dynamic>.from(j as Map);
      if ('${u['username']}'.toLowerCase() == username.toLowerCase() && u['is_bot'] == true) return (u['id'] as num).toInt();
    }
    return null;
  }

  Future<Map<String, dynamic>> publicPreview(String username) async =>
      Map<String, dynamic>.from(await api.get('/chats/public/${Uri.encodeComponent(username)}') as Map);

  /// Returns null when the chat requires admin approval (request sent).
  Future<Chat?> joinPublic(int chatId) async {
    final r = Map<String, dynamic>.from(await api.post('/chats/$chatId/join') as Map);
    if (r['requested'] == true) return null;
    final c = Chat.fromJson(r);
    _upsertChat(c);
    return c;
  }

  Future<Chat> setChatUsername(int chatId, String? username) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.put('/chats/$chatId/username', {'username': username}) as Map));
    _upsertChat(c);
    return c;
  }

  Future<Chat> setSignatures(int chatId, bool on) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.patch('/chats/$chatId', {'signatures': on}) as Map));
    _upsertChat(c);
    return c;
  }

  Future<Map<String, dynamic>> stats(int chatId) async => Map<String, dynamic>.from(await api.get('/chats/$chatId/stats') as Map);

  /// Reports channel posts as seen (each post counted once per user on the server).
  Future<void> recordViews(int chatId, Iterable<Message> visible) async {
    final sent = _viewsSent.putIfAbsent(chatId, () => {});
    final ids = visible.where((m) => !m.isLocal && !m.isSystem && !sent.contains(m.id)).map((m) => m.id).take(100).toList();
    if (ids.isEmpty) return;
    sent.addAll(ids);
    try {
      final r = Map<String, dynamic>.from(await api.post('/chats/$chatId/views', {'message_ids': ids}) as Map);
      final views = Map<String, dynamic>.from(r['views'] as Map);
      views.forEach((k, v) => _findMessage(chatId, int.parse(k))?.views = (v as num).toInt());
      _touch([chatId]);
    } catch (_) {
      sent.removeAll(ids);
    }
  }

  // ------------------------------------------------------------------ scheduled messages
  Future<void> scheduleText(int chatId, String text, DateTime at) async {
    await api.post('/chats/$chatId/messages', {'type': 'text', 'text': text, 'schedule_at': at.toUtc().toIso8601String()});
  }

  Future<List<Map<String, dynamic>>> listScheduled(int chatId) async {
    final data = await api.get('/chats/$chatId/scheduled') as List;
    return data.map((j) => Map<String, dynamic>.from(j as Map)).toList();
  }

  Future<void> updateScheduled(int chatId, int id, int revision, {String? text, DateTime? at, bool retry = false}) async {
    await api.patch('/chats/$chatId/scheduled/$id', {
      'revision': revision,
      if (text != null) 'text': text,
      if (at != null) 'schedule_at': at.toUtc().toIso8601String(),
      if (retry) 'retry': true,
    });
  }

  Future<void> cancelScheduled(int id, {int? chatId}) async =>
      api.delete(chatId == null ? '/scheduled/$id' : '/chats/$chatId/scheduled/$id');

  // ------------------------------------------------------------------ folders
  Future<void> loadFolders() async {
    final gen = _session;
    final data = await api.get('/folders') as List;
    if (gen != _session) return;
    folders = data.map((j) => ChatFolder.fromJson(Map<String, dynamic>.from(j as Map))).toList();
    notifyListeners();
  }

  Future<void> saveFolder(ChatFolder? existing, Map<String, dynamic> body) async {
    if (existing == null) {
      await api.post('/folders', body);
    } else {
      await api.patch('/folders/${existing.id}', body);
    }
    await loadFolders();
  }

  Future<void> deleteFolder(int id) async {
    await api.delete('/folders/$id');
    await loadFolders();
  }

  Future<void> reorderFolders(List<int> ids) async {
    final data = await api.put('/folders/order', {'folder_ids': ids}) as List;
    folders = data.map((j) => ChatFolder.fromJson(Map<String, dynamic>.from(j as Map))).toList();
    notifyListeners();
  }


  // ------------------------------------------------------------------ stories
  Future<void> loadStories() async {
    final gen = _session;
    final data = await api.get('/stories') as List;
    if (gen != _session) return;
    stories = data.map((j) => StoryGroup.fromJson(Map<String, dynamic>.from(j as Map))).toList();
    notifyListeners();
  }

  /// type: image | video. privacy: contacts | everyone
  Future<void> postStory(String path,
      {required String type, String caption = '', String privacy = 'contacts', String? mime, List<int> mentions = const [], String? musicPath, String? musicTitle}) async {
    final m = await api.upload(path, kind: type, mime: mime);
    final music = musicPath == null ? null : await api.upload(musicPath, kind: 'file', mime: lookupMimeType(musicPath) ?? 'audio/mpeg');
    await api.post('/stories', {
      'media_id': m['id'],
      'caption': caption,
      'privacy': privacy,
      if (mentions.isNotEmpty) 'mentions': mentions,
      if (music != null) 'music_media_id': music['id'],
      if (music != null && musicTitle != null) 'music_title': musicTitle,
    });
    await loadStories();
  }

  Future<void> markStoryViewed(StoryItem s, {String? emoji}) async {
    if (s.userId == myId) return;
    if (s.viewed && emoji == null) return;
    s.viewed = true;
    await api.post('/stories/${s.id}/view', {if (emoji != null) 'emoji': emoji});
  }

  Future<void> deleteStory(StoryItem s) async {
    await api.delete('/stories/${s.id}');
    await loadStories();
  }

  Future<List<Map<String, dynamic>>> storyViewers(StoryItem s) async {
    final data = await api.get('/stories/${s.id}/viewers') as List;
    return data.map((j) => Map<String, dynamic>.from(j as Map)).toList();
  }

  Future<void> replyToStory(StoryItem s, String text) async {
    await api.post('/stories/${s.id}/reply', {'text': text});
  }

  /// Quick emoji reaction: lands in the author's chat as "Reacted to your story".
  Future<void> reactToStory(StoryItem s, String emoji) async {
    s.viewed = true;
    await api.post('/stories/${s.id}/react', {'emoji': emoji});
  }

  // ------------------------------------------------------------------ highlights
  Future<List<StoryHighlight>> highlightsOf(int userId) async {
    final r = Map<String, dynamic>.from(await api.get('/users/$userId/highlights') as Map);
    return [for (final j in (r['highlights'] as List? ?? const [])) StoryHighlight.fromJson(Map<String, dynamic>.from(j as Map))];
  }

  /// One highlight with its stories, ready for the story viewer.
  Future<(StoryGroup, String, bool)> openHighlight(int id) async {
    final r = Map<String, dynamic>.from(await api.get('/highlights/$id') as Map);
    final group = StoryGroup(
      user: AppUser.fromJson(Map<String, dynamic>.from(r['user'] as Map)),
      stories: [for (final j in (r['stories'] as List? ?? const [])) StoryItem.fromJson(Map<String, dynamic>.from(j as Map))],
      hasUnseen: false,
    );
    return (group, '${r['title'] ?? ''}', r['mine'] == true);
  }

  Future<List<StoryItem>> storyArchive() async {
    final r = Map<String, dynamic>.from(await api.get('/me/stories/archive') as Map);
    return [for (final j in (r['stories'] as List? ?? const [])) StoryItem.fromJson(Map<String, dynamic>.from(j as Map))];
  }

  Future<void> saveHighlight({int? id, required String title, required List<int> storyIds}) async {
    final body = {'title': title, 'story_ids': storyIds};
    if (id == null) {
      await api.post('/highlights', body);
    } else {
      await api.patch('/highlights/$id', body);
    }
  }

  Future<List<int>> highlightStoryIds(int id) async {
    final r = Map<String, dynamic>.from(await api.get('/highlights/$id') as Map);
    return [for (final j in (r['stories'] as List? ?? const [])) (j as Map)['id'] as int];
  }

  Future<void> deleteHighlight(int id) => api.delete('/highlights/$id');

  /// Adds one story to a highlight (keeping the ones already in it).
  Future<void> addToHighlight(int highlightId, String title, int storyId) async {
    final ids = await highlightStoryIds(highlightId);
    if (!ids.contains(storyId)) ids.add(storyId);
    await saveHighlight(id: highlightId, title: title, storyIds: ids);
  }

  // ------------------------------------------------------------------ birthdays & call links
  /// Contacts with a birthday today or in the next days: [(user, inDays)].
  Future<List<(AppUser, int)>> upcomingBirthdays() async {
    final r = Map<String, dynamic>.from(await api.get('/me/birthdays') as Map);
    return [
      for (final j in (r['birthdays'] as List? ?? const []))
        (AppUser.fromJson(Map<String, dynamic>.from((j as Map)['user'] as Map)), (j['in_days'] as num).toInt()),
    ];
  }

  Future<List<Map<String, dynamic>>> callLinks() async {
    final r = Map<String, dynamic>.from(await api.get('/calls/links') as Map);
    return [for (final j in (r['links'] as List? ?? const [])) Map<String, dynamic>.from(j as Map)];
  }

  Future<Map<String, dynamic>> createCallLink({bool video = false}) async {
    final r = Map<String, dynamic>.from(await api.post('/calls/links', {'video': video}) as Map);
    return Map<String, dynamic>.from(r['link'] as Map);
  }

  Future<void> deleteCallLink(String code) => api.delete('/calls/links/$code');

  /// Who a call link calls: (user, video, mine).
  Future<(AppUser, bool, bool)> resolveCallLink(String code) async {
    final r = Map<String, dynamic>.from(await api.get('/calls/links/$code') as Map);
    return (AppUser.fromJson(Map<String, dynamic>.from(r['user'] as Map)), (r['link'] as Map)['video'] == true, r['mine'] == true);
  }

  /// Re-evaluates "unseen" rings after viewing.
  void refreshStoryRings() {
    for (final g in stories) {
      g.hasUnseen = g.user.id != myId && g.stories.any((s) => !s.viewed);
    }
    notifyListeners();
  }

  // ------------------------------------------------------------------ announcements
  Future<void> loadAnnouncements() async {
    final gen = _session;
    final data = await api.get('/announcements') as List;
    if (gen != _session) return;
    announcements = data.map((j) => Announcement.fromJson(Map<String, dynamic>.from(j as Map))).toList();
    notifyListeners();
  }

  Future<void> dismissAnnouncement(Announcement a) async {
    announcements.remove(a);
    notifyListeners();
    await api.post('/announcements/${a.id}/dismiss');
  }


  // ------------------------------------------------------------------ pins
  Future<List<Message>> listPins(int chatId) async {
    final data = await api.get('/chats/$chatId/pins') as List;
    return data.map((j) => Message.fromJson(Map<String, dynamic>.from(j as Map))).toList();
  }

  Future<void> pin(int chatId, int messageId) async {
    await api.post('/chats/$chatId/pins', {'message_id': messageId});
    await refreshChat(chatId);
  }

  Future<void> unpin(int chatId, Object messageId) async {
    await api.delete('/chats/$chatId/pins/$messageId');
    await refreshChat(chatId);
  }

  // ------------------------------------------------------------------ unread marks
  Future<void> setMarkedUnread(Chat chat, bool value) async {
    if (!value) {
      chat.markedUnread = false;
      chat.unreadCount = 0;
      notifyListeners();
      final last = chat.lastMessage;
      if (last != null && !last.isLocal) {
        await api.post('/chats/${chat.id}/read', {'message_id': last.id});
      } else {
        await api.patch('/chats/${chat.id}/settings', {'marked_unread': false});
      }
      return;
    }
    await updateChatSettings(chat.id, {'marked_unread': true});
  }

  // ------------------------------------------------------------------ search
  /// Returns pairs of (chat summary, message), newest first.
  Future<List<(Map<String, dynamic>, Message)>> searchMessages(String q, {int? chatId}) async {
    final r = Map<String, dynamic>.from(await api.get('/search/messages', query: {
      'q': q,
      if (chatId != null) 'chat_id': '$chatId',
    }) as Map);
    return (r['results'] as List).map((x) {
      final m = Map<String, dynamic>.from(x as Map);
      return (Map<String, dynamic>.from(m['chat'] as Map), Message.fromJson(Map<String, dynamic>.from(m['message'] as Map)));
    }).toList();
  }

  // ------------------------------------------------------------------ contacts
  Future<List<AppUser>> syncContacts(List<String> phones) async {
    final out = <AppUser>[];
    for (var i = 0; i < phones.length; i += 2000) {
      final part = phones.sublist(i, (i + 2000).clamp(0, phones.length).toInt());
      final data = await api.post('/contacts/sync', {'phones': part}) as List;
      out.addAll(data.map((j) => AppUser.fromJson(Map<String, dynamic>.from(j as Map))));
    }
    return out;
  }

  // ------------------------------------------------------------------ group admin tools
  Future<Chat> patchChat(int chatId, Map<String, dynamic> body) async {
    final c = Chat.fromJson(Map<String, dynamic>.from(await api.patch('/chats/$chatId', body) as Map));
    _upsertChat(c);
    return c;
  }

  Future<Map<String, dynamic>> listInvites(int chatId) async => Map<String, dynamic>.from(await api.get('/chats/$chatId/invites') as Map);

  Future<void> createInvite(int chatId, {String name = '', int? expireHours, int? usageLimit}) async {
    await api.post('/chats/$chatId/invites', {
      'name': name,
      if (expireHours != null) 'expire_hours': expireHours,
      if (usageLimit != null) 'usage_limit': usageLimit,
    });
  }

  Future<void> revokeInvite(int chatId, String code) async => api.delete('/chats/$chatId/invites/$code');

  Future<List<Map<String, dynamic>>> joinRequests(int chatId) async {
    final data = await api.get('/chats/$chatId/join-requests') as List;
    return data.map((j) => Map<String, dynamic>.from(j as Map)).toList();
  }

  Future<void> resolveJoinRequest(int chatId, int userId, bool approve) async {
    await api.post('/chats/$chatId/join-requests/$userId/${approve ? 'approve' : 'decline'}');
    await refreshChat(chatId);
    if (members.containsKey(chatId)) await loadMembers(chatId);
  }

  Future<void> transferOwnership(int chatId, int userId, {required String password}) async {
    await api.put('/chats/$chatId/owner', {'user_id': userId, 'password': password});
    await refreshChat(chatId);
    await loadMembers(chatId);
  }

  // ------------------------------------------------------------------ typing & names
  String userName(int? id) {
    if (id == null) return 'Someone';
    if (id == myId) return 'You';
    return userCache[id]?.name ?? 'a member';
  }

  static const _actionText = {
    'typing': 'typing',
    'recording_voice': 'recording a voice message',
    'recording_video': 'recording a video message',
    'uploading_photo': 'sending a photo',
    'uploading_video': 'sending a video',
    'uploading_file': 'sending a file',
    'choosing_sticker': 'choosing a sticker',
  };

  /// What the other side is doing right now: typing, recording_voice, uploading_photo… (null = nothing).
  String? typingAction(Chat chat) {
    final t = _typing[chat.id];
    if (t == null || t.isEmpty) return null;
    return _typingAction[chat.id]?[t.keys.first] ?? 'typing';
  }

  /// "typing…" / "Ali is recording a voice message…" / "2 people are typing…", or null.
  String? typingText(Chat chat) {
    final t = _typing[chat.id];
    if (t == null || t.isEmpty) return null;
    final what = _actionText[typingAction(chat)] ?? 'typing';
    if (!chat.isGroup) return '$what…';
    if (t.length == 1) return '${userCache[t.keys.first]?.firstName ?? 'Someone'} is $what…';
    return '${t.length} people are typing…';
  }

  void _expireTyping() {
    final now = DateTime.now();
    var changed = false;
    for (final m in _typing.values) {
      final before = m.length;
      m.removeWhere((_, exp) => exp.isBefore(now));
      if (m.length != before) changed = true;
    }
    if (changed) notifyListeners();
  }

  // ------------------------------------------------------------------ realtime events
  int _int(dynamic v) => (v as num).toInt();

  void _onEvent(SocketEvent e) {
    final d = e.data;
    switch (e.name) {
      case 'message:new':
        final m = Message.fromJson(Map<String, dynamic>.from(d['message'] as Map));
        if (!_seenEvents.add(m.id)) return;
        if (_seenEvents.length > 1024) _seenEvents.remove(_seenEvents.first);
        if (m.threadId == null && _containsServerMessage(m)) return;
        _onNewMessage(m);
        if (m.threadId == null) _keepRaw(m.chatId, [d['message']]);
        break;
      case 'message:edited':
        final em = Message.fromJson(Map<String, dynamic>.from(d['message'] as Map));
        _replaceMessage(em);
        if ((_changes.containsKey(em.chatId) && _containsServerMessage(em)) || (_raw[em.chatId]?.containsKey(em.id) ?? false)) _keepRaw(em.chatId, [d['message']]);
        break;
      case 'security:alert':
        onSecurityAlert?.call(Map<String, dynamic>.from(d));
        break;
      case 'vc:update':
        final vcChat = chatById(_int(d['chat_id']));
        if (vcChat != null) {
          final vc = d['voice_chat'];
          vcChat.extra['voice_chat'] = vc is Map ? {'id': vc['id'], 'title': vc['title'], 'count': (vc['participants'] as List?)?.length ?? 0} : null;
          _touch([vcChat.id]);
        }
        break;
      case 'bookmarks:changed':
        final bid = _int(d['message_id']);
        if (d['saved'] == true) {
          bookmarked.add(bid);
        } else {
          bookmarked.remove(bid);
        }
        notifyListeners();
        break;
      case 'message:played':
        for (final m in messagesOf(_int(d['chat_id']))) {
          if (m.id == _int(d['message_id'])) {
            m.played = true;
            _touch([m.chatId]);
            break;
          }
        }
        break;
      case 'message:deleted':
        _removeMessages(_int(d['chat_id']), (d['message_ids'] as List).map(_int).toList());
        break;
      case 'receipt:read':
        final chat = chatById(_int(d['chat_id']));
        if (chat != null) {
          chat.readUpTo = max(chat.readUpTo, _int(d['message_id']));
          chat.deliveredUpTo = max(chat.deliveredUpTo, chat.readUpTo);
          _touch([chat.id]);
        }
        break;
      case 'receipt:delivered':
        final dChat = chatById(_int(d['chat_id']));
        if (dChat != null) {
          dChat.deliveredUpTo = max(dChat.deliveredUpTo, _int(d['message_id']));
          _touch([dChat.id]);
        }
        break;
      case 'draft:updated':
        final dChatId = _int(d['chat_id']);
        if (dChatId != activeChatId) onDraftSynced?.call(dChatId, '${d['text'] ?? ''}', true);
        break;
      case 'chat:updated':
        final id = _int(d['chat_id']);
        refreshChat(id);
        if (members.containsKey(id)) loadMembers(id).catchError((_) => <GroupMember>[]);
        break;
      case 'chat:removed':
        // removed by an admin / the group was deleted while I may be looking at it
        if (!_hidingChats.contains(_int(d['chat_id']))) removedChats.add(_int(d['chat_id']));
        _removeChat(_int(d['chat_id']));
        break;
      case 'chat:cleared':
        // the other person (or an admin) cleared the history for everyone
        _clearedLocally(_int(d['chat_id']), by: d['by'] == null ? null : _int(d['by']));
        break;
      case 'typing':
        final uid = _int(d['user_id']);
        if (uid == myId) break;
        final tChat = _int(d['chat_id']);
        final action = '${d['action'] ?? 'typing'}';
        if (action == 'cancel') {
          _typing[tChat]?.remove(uid);
        } else {
          _typing.putIfAbsent(tChat, () => {})[uid] = DateTime.now().add(const Duration(seconds: 6));
          _typingAction.putIfAbsent(tChat, () => {})[uid] = action;
        }
        _notifySoon([tChat]);
        break;
      case 'presence':
        _onPresence(_int(d['user_id']), d['online'] == true, d['last_seen'] as String?);
        break;
      case 'user:updated':
        final changedId = _int(d['user_id']);
        for (final c in chats.where((c) => c.peer?.id == changedId).toList()) {
          refreshChat(c.id);
        }
        break;
      case 'message:tips':
        final tm = _findMessage(_int(d['chat_id']), _int(d['message_id']));
        if (tm != null) {
          tm.tips = _int(d['tips']);
          _touch([tm.chatId]);
        }
        break;
      case 'message:reactions':
        final rm = _findMessage(_int(d['chat_id']), _int(d['message_id']));
        if (rm != null) {
          rm.reactions = ReactionCount.listFrom(d['reactions']);
          _touch([rm.chatId]);
        }
        break;
      case 'message:poll':
        final pm = _findMessage(_int(d['chat_id']), _int(d['message_id']));
        if (pm != null && d['poll'] != null) {
          _applyPoll(pm, PollInfo.fromJson(Map<String, dynamic>.from(d['poll'] as Map)), own: false);
        }
        break;
      case 'notice:new':
        noticeUnread.value++;
        lastNotice.value = Map<String, dynamic>.from(d);
        break;
      case 'support:updated':
        supportUpdates.value++;
        break;
      case 'session:revoked':
        onSessionRevoked?.call();
        break;
      case 'session:new':
        onNewLogin?.call(d);
        break;
    }
  }

  void _onPresence(int userId, bool online, String? lastSeen) {
    final seen = lastSeen == null ? null : DateTime.parse(lastSeen).toLocal();
    final affected = <int>[];
    for (final c in chats) {
      if (c.peer?.id == userId) {
        affected.add(c.id);
        c.peer!.online = online;
        if (seen != null) c.peer!.lastSeen = seen;
      }
    }
    final u = userCache[userId];
    if (u != null) {
      u.online = online;
      if (seen != null) u.lastSeen = seen;
    }
    // only chats with this person redraw (their header shows "online"); groups count online members on their own
    _notifySoon(affected);
  }

  // Pending sends precede server messages, which are ordered by descending id.
  static int _serverSlot(List<Message> list, int id) {
    var lo = 0;
    var hi = list.length;
    if (hi == 0 || (!list.first.isLocal && list.first.id <= id)) return 0;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (list[mid].isLocal || list[mid].id > id) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  bool _containsServerMessage(Message m) {
    final list = _messages[m.chatId];
    if (list == null) return chatById(m.chatId)?.lastMessage?.id == m.id;
    final i = _serverSlot(list, m.id);
    return i < list.length && list[i].id == m.id;
  }

  void _onNewMessage(Message m) {
    if (m.threadId != null) {
      // a comment under a channel post: not part of the channel timeline
      for (final x in _messages[m.chatId] ?? <Message>[]) {
        if (x.id == m.threadId) x.commentsCount += 1;
      }
      notifyListeners();
      return;
    }
    _cacheSenders([m]);
    // Channel posts carry no sender id, so a matching optimistic copy is how we know it's ours.
    var hadLocal = false;
    final list = _messages[m.chatId];
    if (list != null) {
      if (m.clientId != null && (m.senderId == myId || m.senderId == null)) {
        for (var i = 0; i < list.length && list[i].isLocal; i++) {
          if (list[i].clientId != m.clientId) continue;
          unawaited(_forgetLocal(list.removeAt(i)));
          hadLocal = true;
          break;
        }
      }
      list.insert(_serverSlot(list, m.id), m);
      if (!hadLocal) _markFresh(m);
    }
    final mine = (m.senderId == myId && !m.isSystem) || hadLocal;
    final chat = chatById(m.chatId);
    if (chat == null) {
      refreshChat(m.chatId);
    } else {
      if ((chat.lastMessage?.id ?? 0) <= m.id || chat.lastMessage!.isLocal) chat.lastMessage = m;
      if (mine && chat.isRequest) chat.isRequest = false; // replying accepts a message request (server does the same)
      if (!mine && (m.senderId != myId || m.senderId == null)) {
        final viewing = activeChatId == m.chatId && appInForeground;
        if (!viewing) {
          chat.unreadCount += 1;
          if (m.mentions.contains(myId)) chat.unreadMentions += 1;
          // banner inside the app — only while looking at another chat (the list shows it already)
          final mentioned = m.mentions.contains(myId);
          if (appInForeground && activeChatId != null && !m.isSystem && !m.silent && (!chat.isMuted || mentioned) && (!chat.isChannel || mentioned) && !chat.isArchived) {
            onInAppMessage?.call(chat, m);
          }
        }
        _typing[m.chatId]?.remove(m.senderId);
      }
      _sortChats();
    }
    if (!mine && m.senderId != myId && activeChatId == m.chatId && appInForeground) {
      final fx = m.effect ?? (m.type == 'text' ? autoEffectFor(m.text) : null);
      if (fx != null) effects.add((m.chatId, fx));
    }
    if (!mine && m.senderId != myId) {
      socket.emit('message:delivered', {'chat_id': m.chatId, 'message_id': m.id});
      if (activeChatId == m.chatId) markChatRead(m.chatId);
    }
    _touch([m.chatId]);
  }
}
