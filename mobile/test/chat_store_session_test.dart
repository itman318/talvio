import 'dart:async';

import 'package:chatapp/core/api_client.dart';
import 'package:chatapp/core/services.dart';
import 'package:chatapp/state/chat_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements ApiClient {
  final draftWrites = <(String, Object?)>[];
  final unreadReply = Completer<Object?>();
  final chatReply = Completer<Object?>();

  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) {
    if (path == '/notices/unread') return unreadReply.future;
    if (path == '/chats/7') return chatReply.future;
    throw StateError('Unexpected request: $path');
  }

  @override
  Future<dynamic> put(String path, [Object? body]) async {
    draftWrites.add((path, body));
  }
}

class _Services extends Fake implements AppServices {
  _Services(this.api);

  @override
  final ApiClient api;
}

void main() {
  testWidgets('switching sessions cancels the old draft, not the new one', (tester) async {
    final api = _Api();
    final store = ChatStore(_Services(api))..myId = 1;
    store.syncDraft(7, 'old account');
    store.stop();
    store.myId = 2;
    await tester.pump(const Duration(milliseconds: 801));
    expect(api.draftWrites, isEmpty);

    store.syncDraft(7, 'current account');
    await tester.pump(const Duration(milliseconds: 801));
    expect(api.draftWrites.single.$1, '/chats/7/draft');
    expect(api.draftWrites.single.$2, {'text': 'current account'});
  });

  test('old account notice and 404 responses cannot mutate the active store', () async {
    final api = _Api();
    final store = ChatStore(_Services(api))..myId = 1;
    store.noticeUnread.value = 3;
    store.lastNotice.value = {'id': 17};
    final unread = store.refreshNoticeCount();
    final chat = store.refreshChat(7);
    store.stop();
    store.myId = 2;
    var redraws = 0;
    store.addListener(() => redraws++);

    api.unreadReply.complete({'unread': 42});
    api.chatReply.completeError(ApiException(404, 'not_found', 'Not found'));
    await unread;
    await chat;
    expect(store.noticeUnread.value, 0);
    expect(store.lastNotice.value, isNull);
    expect(redraws, 0);
  });
}
