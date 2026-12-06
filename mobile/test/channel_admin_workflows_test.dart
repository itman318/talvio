import 'package:chatapp/core/api_client.dart';
import 'package:chatapp/core/services.dart';
import 'package:chatapp/models/models.dart';
import 'package:chatapp/screens/group_info_screen.dart';
import 'package:chatapp/state/auth_state.dart';
import 'package:chatapp/state/chat_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Api extends Fake implements ApiClient {
  _Api(this.chat, this.draft);

  final Map<String, dynamic> chat;
  final Map<String, dynamic> draft;
  final mutations = <(String, Object?)>[];
  bool requested = true;

  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) async =>
      switch (path) {
        '/chats/7' => chat,
        '/chats/7/members' => [],
        '/chats/7/join-requests' => [
            if (requested)
              {
                'requested_at': '2026-01-01T12:00:00Z',
                'user': {'id': 3, 'first_name': 'Applicant'},
              },
          ],
        '/chats/7/queue' => {
            'posts': [draft]
          },
        '/chats/7/queue/9' => draft,
        '/chats/7/scheduled' => [
            {
              'id': 11,
              'revision': 3,
              'status': 'failed',
              'type': 'text',
              'text': 'Scheduled caption',
              'send_at': '2026-01-01T12:00:00Z',
              'error': 'Publishing permission was removed',
              'can_manage': true,
              'can_edit_text': true,
              'author': {'id': 2, 'first_name': 'Writer'},
            },
          ],
        _ => throw StateError('Unexpected GET $path'),
      };

  @override
  Future<dynamic> post(String path, [Object? body]) async {
    mutations.add((path, body));
    if (path.endsWith('/approve')) requested = false;
    if (path.endsWith('/review')) {
      draft['review_reason'] = (body as Map)['reason'];
      draft['status'] = body['status'];
      draft['revision'] = 2;
    }
    return {'ok': true};
  }

  @override
  Future<dynamic> patch(String path, [Object? body]) async {
    mutations.add((path, body));
    return path == '/chats/7' ? {...chat, ...(body as Map)} : {'ok': true};
  }
}

class _Services extends Fake implements AppServices {
  _Services(this.api);

  @override
  final _Api api;
}

class _Auth extends ChangeNotifier implements AuthState {
  _Auth(this.coins);

  final bool coins;

  @override
  bool feature(String key) => key != 'coins' || coins;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Api> _manage(
  WidgetTester tester, {
  String role = 'owner',
  String type = 'channel',
  bool coins = true,
  bool monetized = true,
  Map<String, bool> rights = const {},
  bool returned = false,
}) async {
  final chat = <String, dynamic>{
    'id': 7,
    'type': type,
    'title': 'Fixture',
    'my_role': role,
    'my_rights': rights,
    'monetized': monetized,
    'created_at': '2026-01-01T12:00:00Z',
  };
  final api = _Api(chat, {
    'id': 9,
    'revision': 1,
    'text': 'Full caption for the draft',
    'type': 'image',
    'has_media': true,
    'created_at': '2026-01-01T12:00:00Z',
    'author': {'id': 2, 'first_name': 'Writer'},
    'status': returned ? 'returned' : 'pending',
    'mine': returned,
    'can_publish': !returned,
    if (returned) 'review_reason': 'Expand the caption',
    'media': {
      'mime': 'application/pdf',
      'name': 'Fixture attachment',
      'inline': false
    },
    'buttons': [
      [
        {'text': 'Read more', 'url': 'https://example.invalid/more'}
      ]
    ],
  });
  final services = _Services(api);
  final store = ChatStore(services)..chats = [Chat.fromJson(chat)];
  final auth = _Auth(coins);
  addTearDown(store.dispose);
  addTearDown(auth.dispose);
  await tester.binding.setSurfaceSize(const Size(900, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MultiProvider(providers: [
    Provider<AppServices>.value(value: services),
    ChangeNotifierProvider<ChatStore>.value(value: store),
    ChangeNotifierProvider<AuthState>.value(value: auth),
  ], child: const MaterialApp(home: GroupInfoScreen(chatId: 7))));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Manage'));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('owner sees channel earnings, approval, and shared schedule',
      (tester) async {
    final api = await _manage(tester);
    expect(find.text('Monetization'), findsOneWidget);
    expect(find.text('Paid subscription'), findsOneWidget);
    expect(find.text('Sponsored messages'), findsOneWidget);
    expect(find.text('Schedule'), findsOneWidget);
    expect(find.text('Member permissions'), findsNothing);
    await tester.tap(find.text('Approve new subscribers'));
    await tester.pumpAndSettle();
    expect(api.mutations.last.$1, '/chats/7');
    expect((api.mutations.last.$2 as Map)['join_approval'], true);
  });

  testWidgets(
      'feature flag hides channel earnings and group settings stay available',
      (tester) async {
    await _manage(tester, coins: false);
    expect(find.text('Monetization'), findsNothing);
    expect(find.text('Paid subscription'), findsNothing);
    expect(find.text('Sponsored messages'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await _manage(tester, type: 'group');
    expect(find.text('Slow mode'), findsOneWidget);
    expect(find.text('Topics'), findsOneWidget);
    expect(find.text('Join requests'), findsOneWidget);
    expect(find.text('Monetization'), findsNothing);
    expect(find.text('Scheduled posts'), findsNothing);
  });

  testWidgets(
      'invite moderator can resolve requests without owner or publisher controls',
      (tester) async {
    final api = await _manage(tester, role: 'admin', rights: {
      'change_info': false,
      'invite_users': true,
      'ban_users': true,
      'post_messages': false,
    });
    expect(find.text('Removed people'), findsOneWidget);
    expect(find.text('Monetization'), findsNothing);
    expect(find.text('Approve new subscribers'), findsNothing);
    expect(find.text('Schedule'), findsNothing);
    expect(find.text('Promote'), findsNothing);
    expect(find.text('Add an admin'), findsNothing);
    await tester.tap(find.text('Join requests'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Approve'));
    await tester.pumpAndSettle();
    expect(api.mutations.single.$1, '/chats/7/join-requests/3/approve');
    expect(find.text('No pending requests'), findsOneWidget);
  });

  testWidgets(
      'publisher reviews the full post, buttons and attachment, then returns it with a reason',
      (tester) async {
    final api = await _manage(tester, role: 'admin', rights: {
      'change_info': false,
      'invite_users': false,
      'post_messages': true,
    });
    expect(find.text('Join requests'), findsNothing);
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full caption for the draft'));
    await tester.pumpAndSettle();
    expect(find.text('Post preview'), findsOneWidget);
    expect(find.text('Fixture attachment'), findsOneWidget);
    expect(find.text('Read more'), findsOneWidget);
    expect(
        find.text('Read more: https://example.invalid/more'), findsOneWidget);
    await tester.tap(find.text('Return for changes'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Return'))
            .onPressed,
        isNull);
    await tester.enterText(find.byType(TextFormField), 'Expand the caption');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Return'));
    await tester.pumpAndSettle();
    final (path, body) = api.mutations.single;
    expect(path, '/chats/7/queue/9/review');
    expect(body,
        {'revision': 1, 'status': 'returned', 'reason': 'Expand the caption'});
    expect(find.textContaining('Changes requested'), findsOneWidget);
  });

  testWidgets('author can resubmit a returned draft without a publish control',
      (tester) async {
    final api = await _manage(tester, role: 'admin', returned: true, rights: {
      'change_info': false,
      'post_messages': false,
    });
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full caption for the draft'));
    await tester.pumpAndSettle();
    expect(find.text('Reviewer’s reason: Expand the caption'), findsOneWidget);
    expect(find.text('Publish'), findsNothing);
    await tester.tap(find.text('Revise & resubmit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Revised caption');
    await tester.tap(find.text('Resubmit'));
    await tester.pumpAndSettle();
    final (path, body) = api.mutations.single;
    expect(path, '/chats/7/queue/9');
    expect(body, {'revision': 1, 'text': 'Revised caption'});
  });

  testWidgets('channel publisher can retry a failed scheduled post from Manage',
      (tester) async {
    final api = await _manage(tester,
        role: 'admin', rights: {'change_info': false, 'post_messages': true});
    await tester.tap(find.text('Schedule'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Failed: Publishing permission was removed'),
        findsOneWidget);
    await tester.tap(find.byTooltip('Scheduled message actions'));
    await tester.pumpAndSettle();
    expect(find.text('Edit text'), findsOneWidget);
    expect(find.text('Retry at another time'), findsOneWidget);
    await tester.tap(find.text('Retry now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    final (path, body) = api.mutations.single;
    expect(path, '/chats/7/scheduled/11');
    expect(body, {'revision': 3, 'retry': true});
  });
}
