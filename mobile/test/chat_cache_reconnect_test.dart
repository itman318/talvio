import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../lib/core/api_client.dart';
import '../lib/core/services.dart';
import '../lib/core/socket_service.dart';
import '../lib/models/models.dart';
import '../lib/state/chat_store.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.directory);
  final Directory directory;
  int reads = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    reads++;
    return directory.path;
  }
}

class _Api extends Fake implements ApiClient {
  final history = <Completer<dynamic>>[];
  final bookmarks = Completer<dynamic>();

  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) {
    if (path == '/bookmarks') return bookmarks.future;
    if (path == '/chats/7/messages') {
      history.add(Completer<dynamic>());
      return history.last.future;
    }
    throw StateError(path);
  }
}

class _Services extends Fake implements AppServices {
  @override
  final _Api api = _Api();
  @override
  late final SocketService socket = SocketService(api);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('tap and open share the disk read and retry history after an offline open', () async {
    final directory = await Directory.systemTemp.createTemp();
    final original = PathProviderPlatform.instance;
    final paths = _Paths(directory);
    PathProviderPlatform.instance = paths;
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    await File('${directory.path}/msgs_1_7.json').writeAsString('[{"chat_id":7,"id":18,"type":"text"}]');
    final services = _Services();
    final store = ChatStore(services)
      ..myId = 1
      ..appInForeground = false;
    final cached = Completer<void>();
    store.addListener(() {
      if (!cached.isCompleted && store.messagesOf(7).isNotEmpty) cached.complete();
    });
    store.warm(7);
    final opening = store.openChat(7);
    await cached.future;
    expect(paths.reads, 1);
    services.api.history.single.completeError(StateError('offline'));
    await expectLater(opening, throwsStateError);
    expect(store.messagesOf(7).single.id, 18);

    final reopening = store.openChat(7);
    expect(services.api.history.length, 2);
    services.api.history.last.complete({'messages': [], 'has_more': false});
    await reopening;
    expect(store.messagesOf(7), isEmpty);
  });

  Map<String, dynamic> msg(int id, [String text = 'hello']) =>
      {'chat_id': 7, 'id': id, 'sender_id': 2, 'type': 'text', 'text': text};

  test('reconnect preserves live changes, deduplicates alerts and clears stale history', () async {
    final services = _Services();
    final store = ChatStore(services)..myId = 1..appInForeground = false;
    final chat = Chat.fromJson({'id': 7, 'type': 'group'});
    store.chats.add(chat);
    final opening = store.openChat(7);
    services.api.history.single.complete({'messages': [msg(5), msg(4)], 'has_more': false});
    await opening;
    final syncing = store.resyncForTest();
    for (final id in [9, 7, 8, 7]) {
      store.eventForTest(SocketEvent('message:new', {'message': msg(id)}));
    }
    expect(chat.unreadCount, 3);
    expect(store.messagesOf(7).map((m) => m.id), [9, 8, 7, 5, 4]);
    store.eventForTest(SocketEvent('message:deleted', {'chat_id': 7, 'message_ids': [4]}));
    store.eventForTest(SocketEvent('message:edited', {'message': msg(5, 'edited')}));
    services.api.history.last.complete({'messages': [msg(6), msg(5), msg(4)], 'has_more': false});
    await syncing;
    expect(store.messagesOf(7).map((m) => m.id), [9, 8, 7, 6, 5]);
    expect(store.messagesOf(7).last.text, 'edited');
    final empty = store.resyncForTest();
    services.api.history.last.complete({'messages': [], 'has_more': false});
    await empty;
    expect(store.messagesOf(7), isEmpty);
    expect(store.hasMore(7), isFalse);
    store.stop();
  });

  test('a late history response cannot undo clear history', () async {
    final services = _Services();
    final store = ChatStore(services)..myId = 1..appInForeground = false;
    final opening = store.openChat(7);
    store.eventForTest(SocketEvent('chat:cleared', {'chat_id': 7, 'by': 2}));
    services.api.history.single.complete({'messages': [msg(1)], 'has_more': true});
    await opening;
    expect(store.messagesOf(7), isEmpty);
    expect(store.hasMore(7), isFalse);
    store.stop();
  });

  test('older pages respect live deletions and remain loaded across an overlapping reconnect', () async {
    final services = _Services();
    final store = ChatStore(services)..myId = 1..appInForeground = false;
    final opening = store.openChat(7);
    services.api.history.single.complete({'messages': [msg(5), msg(4)], 'has_more': true});
    await opening;
    final more = store.loadMore(7);
    store.eventForTest(SocketEvent('message:deleted', {'chat_id': 7, 'message_ids': [3]}));
    services.api.history.last.complete({'messages': [msg(3), msg(2)], 'has_more': false});
    await more;
    expect(store.messagesOf(7).map((m) => m.id), [5, 4, 2]);
    final refresh = store.resyncForTest();
    services.api.history.last.complete({'messages': [msg(6), msg(5)], 'has_more': true});
    await refresh;
    expect(store.messagesOf(7).map((m) => m.id), [6, 5, 4, 2]);
    expect(store.hasMore(7), isFalse);
    store.stop();
  });

  test('old bookmark responses cannot populate the next session', () async {
    final services = _Services();
    final store = ChatStore(services)..myId = 1;
    final loading = store.loadBookmarks();
    store.stop();
    services.api.bookmarks.complete({'items': [{'message': {'id': 33}}]});
    expect(await loading, isEmpty);
    expect(store.bookmarked, isEmpty);
  });
}
