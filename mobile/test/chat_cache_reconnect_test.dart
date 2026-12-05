import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../lib/core/api_client.dart';
import '../lib/core/services.dart';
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
