// Renders real screens with pretend data to PNG files, so the look can be checked without a phone
// (CI saves them to the ci-logs branch, folder "screens").
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:chatapp/core/api_client.dart';
import 'package:chatapp/core/services.dart';
import 'package:chatapp/core/socket_service.dart';
import 'package:chatapp/models/models.dart';
import 'package:chatapp/core/accounts.dart';
import 'package:chatapp/core/proxy.dart';
import 'package:chatapp/screens/coins_screen.dart';
import 'package:chatapp/core/prefs.dart';
import 'package:chatapp/screens/group_info_screen.dart';
import 'package:chatapp/screens/more_screens.dart';
import 'package:chatapp/screens/prayer_screen.dart';
import 'package:chatapp/screens/tasbeeh_screen.dart';
import 'package:chatapp/screens/home_screen.dart' show ChatTile;
import 'package:chatapp/screens/my_profile_screen.dart';
import 'package:chatapp/screens/settings_screens.dart';
import 'package:chatapp/screens/premium_screens.dart';
import 'package:chatapp/state/auth_state.dart';
import 'package:chatapp/state/chat_store.dart';
import 'package:chatapp/theme/brand.dart';
import 'package:chatapp/widgets/tali_emoji.dart';
import 'package:chatapp/widgets/emoji_tab.dart';
import 'package:chatapp/widgets/coin_cards.dart';
import 'package:chatapp/widgets/album_view.dart';
import 'package:chatapp/widgets/extras.dart';
import 'package:chatapp/widgets/message_bubble.dart';

const _channel = {
  'id': 20, 'type': 'channel', 'title': 'Global Sports', 'description': 'Scores, highlights and match news — every day.',
  'member_count': 12480, 'my_role': 'owner', 'username': 'globalsports', 'is_public': true, 'is_verified': true,
  'monetized': true, 'signatures': false, 'comments_enabled': true, 'join_approval': false, 'pending_requests': 2,
  'queue_count': 3, 'invite_code': 'kmx-pqrt-wzn', 'created_at': '2026-10-01T10:00:00Z',
};

const _group = {
  'id': 21, 'type': 'group', 'title': 'Weekend Hikers', 'description': 'Trails, meet-up times and photos from our walks.',
  'member_count': 48, 'my_role': 'member', 'created_at': '2026-10-01T10:00:00Z',
};

const _plans = [
  {'id': 1, 'name': '1 month', 'months': 1, 'price_text': r'$3.99', 'per_month_text': r'$3.99', 'price': 3.99, 'save_percent': 0, 'badge': null, 'usdt': 3.99},
  {'id': 2, 'name': '3 months', 'months': 3, 'price_text': r'$10.49', 'per_month_text': r'$3.50', 'price': 10.49, 'save_percent': 12, 'badge': 'Popular', 'usdt': 10.49},
  {'id': 3, 'name': '6 months', 'months': 6, 'price_text': r'$19.99', 'per_month_text': r'$3.33', 'price': 19.99, 'save_percent': 16, 'badge': null, 'usdt': 19.99},
  {'id': 4, 'name': '12 months', 'months': 12, 'price_text': r'$35.99', 'per_month_text': r'$3.00', 'price': 35.99, 'save_percent': 25, 'badge': 'Best value', 'usdt': 35.99},
];

final _answers = <String, Object?>{
  '/coins': {
    'balance': 2450,
    'packs': [
      {'id': 1, 'coins': 100, 'bonus': 0, 'total': 100, 'price_text': r'$0.99', 'badge': null},
      {'id': 2, 'coins': 500, 'bonus': 25, 'total': 525, 'price_text': r'$4.99', 'badge': null},
      {'id': 3, 'coins': 1000, 'bonus': 100, 'total': 1100, 'price_text': r'$9.99', 'badge': 'Popular'},
      {'id': 4, 'coins': 5000, 'bonus': 1000, 'total': 6000, 'price_text': r'$49.99', 'badge': 'Best value'},
    ],
    'crypto_networks': [{'id': 'bsc', 'name': 'BNB Smart Chain (BEP-20)', 'fee_hint': 'Lowest fee'}],
    'plus': [{'plan_id': 1, 'name': '1 month', 'months': 1, 'coins': 399}, {'plan_id': 4, 'name': '12 months', 'months': 12, 'coins': 3599}],
    'history': [
      {'id': 5, 'delta': 200, 'balance': 2450, 'kind': 'giveaway_win', 'note': 'Giveaway', 'peer': null, 'created_at': '2026-11-12T10:00:00Z'},
      {'id': 4, 'delta': -50, 'balance': 2250, 'kind': 'gift_sent', 'note': 'Cake', 'peer': {'id': 2, 'name': 'Emma Wilson'}, 'created_at': '2026-11-12T09:00:00Z'},
      {'id': 3, 'delta': -100, 'balance': 2300, 'kind': 'tip_sent', 'note': 'Global Sports', 'peer': {'id': 3, 'name': 'Oliver'}, 'created_at': '2026-11-11T09:00:00Z'},
      {'id': 2, 'delta': -300, 'balance': 2400, 'kind': 'sub_paid', 'note': 'Emma Daily', 'peer': {'id': 2, 'name': 'Emma Wilson'}, 'created_at': '2026-11-11T08:00:00Z'},
      {'id': 1, 'delta': 2900, 'balance': 2900, 'kind': 'purchase', 'note': null, 'peer': null, 'created_at': '2026-11-10T09:00:00Z'},
    ],
    'rules': 'Coins are for use inside Hushavia. They can’t be withdrawn or exchanged back for money.',
  },
  '/premium': {
    'is_premium': false, 'premium_until': null, 'sales_open': true, 'currency': 'USD', 'plans': _plans,
    'perks': [
      {'key': 'badge', 'title': 'Plus badge', 'text': 'A star next to your name'},
      {'key': 'uploads', 'title': 'Upload files up to 500 MB', 'text': 'Instead of 50 MB'},
      {'key': 'no_ads', 'title': 'No sponsored messages', 'text': 'No ads in channels'},
    ],
    'methods': [{'id': 'crypto', 'name': 'your wallet (USDT)'}],
    'crypto_networks': [{'id': 'bsc', 'name': 'BNB Smart Chain (BEP-20)'}],
    'coins': {'balance': 2450, 'prices': {'1': 399, '2': 1049, '3': 1999, '4': 3599}},
    'payments_note': null,
  },
  '/coins/gifts': [
    {'id': 'rose', 'name': 'Rose', 'emoji': '🌹', 'coins': 10}, {'id': 'chai', 'name': 'Cup of coffee', 'emoji': '☕', 'coins': 25}, {'id': 'cake', 'name': 'Cake', 'emoji': '🎂', 'coins': 50},
    {'id': 'heart', 'name': 'Big heart', 'emoji': '💖', 'coins': 100}, {'id': 'teddy', 'name': 'Teddy bear', 'emoji': '🧸', 'coins': 200}, {'id': 'trophy', 'name': 'Trophy', 'emoji': '🏆', 'coins': 500},
    {'id': 'diamond', 'name': 'Diamond', 'emoji': '💎', 'coins': 1000}, {'id': 'crown', 'name': 'Crown', 'emoji': '👑', 'coins': 2500}, {'id': 'rocket', 'name': 'Rocket', 'emoji': '🚀', 'coins': 5000},
  ],
  // a channel I own (Manage channel page)
  '/chats/20': _channel,
  '/chats/20/members': [
    {'user': {'id': 1, 'first_name': 'Muhammad', 'last_name': 'Shareef'}, 'role': 'owner', 'joined_at': '2026-10-01T10:00:00Z'},
    {'user': {'id': 2, 'first_name': 'Emma', 'last_name': 'Wilson'}, 'role': 'admin', 'title': 'Editor', 'rights': {'post_messages': true, 'change_info': false}, 'joined_at': '2026-10-02T10:00:00Z'},
    {'user': {'id': 3, 'first_name': 'Daniel', 'last_name': 'Brooks'}, 'role': 'admin', 'joined_at': '2026-10-03T10:00:00Z'},
  ],
  '/chats/20/stats': {'members': 12480, 'joined_7d': 318, 'left_7d': 41, 'posts_30d': 46, 'avg_views_30d': 5320, 'views_total': 980000, 'reactions_30d': 2210, 'shares_30d': 340, 'joins_30d': [], 'top_posts': []},
  '/chats/21': _group,
  '/chats/21/members': [
    {'user': {'id': 2, 'first_name': 'Emma', 'last_name': 'Wilson'}, 'role': 'owner', 'joined_at': '2026-10-02T10:00:00Z'},
    {'user': {'id': 1, 'first_name': 'Muhammad', 'last_name': 'Shareef'}, 'role': 'member', 'joined_at': '2026-10-03T10:00:00Z'},
    {'user': {'id': 3, 'first_name': 'Daniel', 'last_name': 'Brooks'}, 'role': 'member', 'joined_at': '2026-10-03T10:00:00Z'},
  ],
  '/coins/giveaways/7': {'id': 7, 'status': 'open', 'entries': 128, 'joined': false, 'ends_at': DateTime.now().add(const Duration(hours: 5, minutes: 12)).toIso8601String(), 'winner_list': []},
  '/coins/giveaways/8': {'id': 8, 'status': 'done', 'entries': 342, 'joined': true, 'ends_at': '2026-11-11T09:00:00Z', 'winner_list': [{'id': 1, 'name': 'James Miller', 'username': 'james'}, {'id': 2, 'name': 'Emma Wilson', 'username': null}]},
};

class _Api implements ApiClient {
  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) async => _answers[path] ?? (throw ApiException(404, 'not_found', 'Not found'));
  @override
  Future<dynamic> post(String path, [Object? body]) async => <String, dynamic>{};
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Socket implements SocketService {
  @override
  Stream<SocketEvent> get events => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Services implements AppServices {
  @override
  final ApiClient api = _Api();
  @override
  SocketService get socket => _Socket();
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Auth extends ChangeNotifier implements AuthState {
  @override
  Map<String, dynamic> get appConfig => {'plus_available': true};
  @override
  AppUser? get me => null;
  @override
  bool feature(String key) => true;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

/// Logged in as a pretend person (profile and settings pages).
class _AuthMe extends _Auth {
  final _me = AppUser.fromJson({'id': 1, 'first_name': 'Muhammad', 'last_name': 'Shareef', 'username': 'shareef', 'phone': '+92 300 1234567', 'email': 'me@example.com', 'bio': 'Building Hushavia — a private messenger. Tea first, code later.'});
  @override
  AppUser? get me => _me;
  @override
  final accounts = AccountStore();
  @override
  int get maxAccounts => 3;
  @override
  List<StoredAccount> get otherAccounts => const [];
  @override
  bool get plusAvailable => true;
}

class _Chats extends ChangeNotifier implements ChatStore {
  @override
  int? get myId => 1;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  var any = false;
  for (final f in files) {
    final file = File(f);
    if (!file.existsSync()) continue;
    final bytes = file.readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    any = true;
  }
  if (any) await loader.load();
}

Message _msg(int id, String type, Map<String, dynamic> meta, {int? sender}) =>
    Message(id: id, chatId: 5, senderId: sender, type: type, meta: meta, createdAt: DateTime(2026, 11, 12, 10));

void main() {
  testWidgets('render screens', (tester) async {
    final out = Directory(Platform.environment['SCREENS_OUT'] ?? 'build/screens')..createSync(recursive: true);
    SharedPreferences.setMockInitialValues({'emoji_recent_v2': ['😂', '❤️', '👍', '🔥', '🙏']});
    final flutter = Platform.environment['FLUTTER_ROOT'] ?? '';
    await _font('Jakarta', [for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) 'assets/fonts/PlusJakartaSans-$w.ttf']);
    await _font('MaterialIcons', ['$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
    await _font('Emoji', ['/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf']);
    tester.view.physicalSize = const Size(780, 1688); // a 390 × 844 phone at 2×
    tester.view.devicePixelRatio = 2;
    final shot = GlobalKey();

    Future<void> save(String name) async {
      await tester.runAsync(() async {
        final boundary = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${out.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    Future<void> show(Widget screen, String name, {bool dark = false, bool me = false, Future<void> Function()? then, ChatStore? store}) async {
      final base = dark ? Brand.dark() : Brand.light();
      await tester.pumpWidget(RepaintBoundary(
        key: shot,
        child: MultiProvider(
          providers: [
            Provider<AppServices>.value(value: _Services()),
            ChangeNotifierProvider<AuthState>.value(value: me ? _AuthMe() : _Auth()),
            ChangeNotifierProvider<ProxyManager>.value(value: ProxyManager.instance),
            ChangeNotifierProvider<AppPrefs>.value(value: AppPrefs()),
            ChangeNotifierProvider<ChatStore>.value(value: store ?? _Chats()),
          ],
          child: MaterialApp(
            key: ValueKey(name),
            debugShowCheckedModeBanner: false,
            theme: base.copyWith(textTheme: base.textTheme.apply(fontFamilyFallback: const ['Emoji'])),
            home: screen,
          ),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      if (then != null) await then();
      await save(name);
    }

    await show(const MyProfileScreen(), 'profile', me: true);
    await show(const MyProfileScreen(), 'profile-dark', me: true, dark: true);
    await show(const EditProfileScreen(), 'edit-profile', me: true);
    await show(const EditProfileScreen(), 'edit-profile-dark', me: true, dark: true);
    await show(const SettingsScreen(), 'settings', me: true);
    await show(const SettingsScreen(), 'settings-dark', me: true, dark: true);
    await show(const SettingsScreen(), 'settings-2', me: true, then: () async {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 400));
    });
    // ---- chat list rows
    final now = DateTime.now();
    Map<String, dynamic> lm(int id, int from, String text, {String type = 'text', int ago = 5, Map<String, dynamic>? sender}) => {
          'id': id, 'chat_id': id, 'sender_id': from, 'type': type, 'text': text,
          'created_at': now.subtract(Duration(minutes: ago)).toIso8601String(), if (sender != null) 'sender': sender,
        };
    final listChats = [
      Chat.fromJson({'id': 11, 'type': 'private', 'title': 'Emma Wilson', 'is_pinned': true, 'unread_count': 2, 'read_up_to': 0, 'peer': {'id': 2, 'first_name': 'Emma', 'last_name': 'Wilson', 'online': true}, 'last_message': lm(101, 2, 'Are we meeting tomorrow at 11?', ago: 3)}),
      Chat.fromJson({'id': 12, 'type': 'group', 'title': 'Family', 'member_count': 6, 'unread_count': 14, 'unread_mentions': 1, 'last_message': lm(102, 3, 'Dinner will be ready at 8.', ago: 12, sender: {'id': 3, 'first_name': 'Daniel', 'last_name': 'Brooks'})}),
      Chat.fromJson({'id': 13, 'type': 'private', 'title': 'James Miller', 'read_up_to': 103, 'delivered_up_to': 103, 'peer': {'id': 5, 'first_name': 'James', 'last_name': 'Miller'}, 'last_message': lm(103, 1, 'Sounds good. Talk tomorrow!', ago: 40)}),
      Chat.fromJson({'id': 14, 'type': 'channel', 'title': 'Global Sports', 'is_verified': true, 'is_muted': true, 'muted_until': '2099-01-01T00:00:00Z', 'unread_count': 37, 'last_message': lm(104, 9, 'What a fantastic match! 🏆', type: 'image', ago: 90)}),
      Chat.fromJson({'id': 15, 'type': 'private', 'title': 'Sophia', 'peer': {'id': 4, 'first_name': 'Sophia'}, 'last_message': lm(105, 4, '', type: 'voice', ago: 300)}),
      Chat.fromJson({'id': 16, 'type': 'private', 'title': 'Oliver Davis', 'peer': {'id': 6, 'first_name': 'Oliver', 'last_name': 'Davis'}, 'last_message': lm(106, 6, 'Missed call', type: 'call', ago: 1500)}),
      Chat.fromJson({'id': 17, 'type': 'group', 'title': 'Office Team', 'member_count': 24, 'last_message': lm(107, 7, 'The report is ready. Take a look.', ago: 3000, sender: {'id': 7, 'first_name': 'Lucas', 'last_name': ''})}),
      Chat.fromJson({'id': 18, 'type': 'private', 'title': 'Saved Messages', 'is_saved_messages': true, 'peer': {'id': 1, 'first_name': 'Me'}, 'last_message': lm(108, 1, 'Travel itinerary', type: 'file', ago: 6000)}),
    ];
    Widget chatList() => Scaffold(
          appBar: AppBar(title: const Text('Hushavia')),
          body: ListView(children: [for (final c in listChats) ChatTile(chat: c)]),
        );
    await show(chatList(), 'chat-list', me: true);
    // ---- look concepts (previews only): the same chats, three new looks that keep the brand
    Widget search({bool onColor = false}) => Container(
          height: 44,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: onColor ? Colors.white.withValues(alpha: 0.18) : const Color(0xFFEFF0F7),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(children: [
            Icon(Icons.search_rounded, color: onColor ? Colors.white : const Color(0xFF8A90A6)),
            const SizedBox(width: 10),
            Text('Search', style: TextStyle(fontSize: 16, color: onColor ? Colors.white.withValues(alpha: 0.85) : const Color(0xFF8A90A6))),
          ]),
        );
    Widget chips({bool onColor = false}) => SizedBox(
          height: 40,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            for (final (i, t) in ['All  14', 'Personal', 'Groups  2', 'Channels'].indexed)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: i == 0 ? (onColor ? Colors.white : Brand.primary) : (onColor ? Colors.white.withValues(alpha: 0.16) : const Color(0xFFEFF0F7)),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(t, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600,
                    color: i == 0 ? (onColor ? Brand.primary : Colors.white) : (onColor ? Colors.white : const Color(0xFF4E556B)))),
              ),
          ]),
        );
    Widget bottomNav({bool dark = false}) => Container(
          height: 64,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF1B1F36) : Colors.white,
            borderRadius: BorderRadius.circular(32),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.10), blurRadius: 20, offset: const Offset(0, 6))],
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            for (final (i, ic) in [Icons.chat_bubble_rounded, Icons.call_rounded, Icons.auto_awesome_rounded, Icons.person_rounded].indexed)
              Container(
                width: 52,
                height: 40,
                decoration: BoxDecoration(gradient: i == 0 ? Brand.aurora : null, borderRadius: BorderRadius.circular(20)),
                child: Icon(ic, color: i == 0 ? Colors.white : const Color(0xFF8A90A6)),
              ),
          ]),
        );
    // A: an aurora band on top, the chats on a white sheet over it
    await show(
        Scaffold(
          backgroundColor: Colors.white,
          body: Stack(children: [
            Container(height: 250, decoration: const BoxDecoration(gradient: Brand.aurora)),
            Column(children: [
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 12, 12),
                child: Row(children: [
                  const Text('Hushavia', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.6)),
                  const Spacer(),
                  IconButton(onPressed: () {}, icon: const Icon(Icons.notifications_none_rounded, color: Colors.white)),
                  IconButton(onPressed: () {}, icon: const Icon(Icons.edit_square, color: Colors.white)),
                ]),
              ),
              search(onColor: true),
              const SizedBox(height: 8),
              chips(onColor: true),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
                  clipBehavior: Clip.antiAlias,
                  child: ListView(padding: const EdgeInsets.only(top: 8), children: [for (final c in listChats) ChatTile(chat: c)]),
                ),
              ),
            ]),
          ]),
        ),
        'concept-a',
        me: true);
    // B: each chat on its own rounded card, a floating bar at the bottom
    await show(
        Scaffold(
          backgroundColor: const Color(0xFFF1F0FA),
          body: Column(children: [
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
              child: Row(children: [
                ShaderMask(
                  shaderCallback: (r) => Brand.aurora.createShader(r),
                  child: const Text('Hushavia', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.8)),
                ),
                const Spacer(),
                IconButton(onPressed: () {}, icon: const Icon(Icons.search_rounded)),
                IconButton(onPressed: () {}, icon: const Icon(Icons.more_vert_rounded)),
              ]),
            ),
            chips(),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(12, 6, 12, 8), children: [
                for (final c in listChats)
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(22)),
                    clipBehavior: Clip.antiAlias,
                    child: ChatTile(chat: c),
                  ),
              ]),
            ),
            bottomNav(),
          ]),
        ),
        'concept-b',
        me: true);
    // C: deep night-blue (dark by default), purple accents
    await show(
        Scaffold(
          backgroundColor: const Color(0xFF0F1226),
          body: Column(children: [
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 12),
              child: Row(children: [
                const BrandMark(size: 34),
                const SizedBox(width: 10),
                const Text('Hushavia', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.6)),
                const Spacer(),
                IconButton(onPressed: () {}, icon: const Icon(Icons.search_rounded, color: Colors.white)),
              ]),
            ),
            Expanded(child: ListView(children: [for (final c in listChats) ChatTile(chat: c)])),
            bottomNav(dark: true),
          ]),
        ),
        'concept-c',
        me: true,
        dark: true);
    await show(chatList(), 'chat-list-dark', me: true, dark: true);
    await show(const CoinsScreen(), 'coins');
    await show(const CoinsScreen(), 'coins-dark', dark: true);
    await show(const PremiumScreen(), 'plus');
    await show(const PremiumScreen(), 'plus-2', then: () async {
      await tester.drag(find.byType(ListView).first, const Offset(0, -520));
      await tester.pump(const Duration(milliseconds: 400));
    });

    Widget cards() => Scaffold(
          appBar: AppBar(title: const Text('Cards in a chat')),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Align(alignment: Alignment.centerRight, child: GiftCard(isMine: true, message: _msg(1, 'gift', {'gift': {'name': 'Cake', 'emoji': '🎂', 'coins': 50, 'note': 'Happy birthday!'}}, sender: 1))),
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerLeft, child: GiftCard(isMine: false, message: _msg(2, 'gift', {'gift': {'name': 'Diamond', 'emoji': '💎', 'coins': 1000}}, sender: 2))),
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerLeft, child: GiveawayCard(message: _msg(3, 'giveaway', {'giveaway': {'id': 7, 'coins_each': 200, 'winners': 5, 'ends_at': DateTime.now().add(const Duration(hours: 5)).toIso8601String()}}))),
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerLeft, child: GiveawayCard(message: _msg(4, 'giveaway', {'giveaway': {'id': 8, 'coins_each': 500, 'winners': 2, 'ends_at': '2026-11-11T09:00:00Z'}}))),
          ]),
        );
    await show(cards(), 'chat-cards');
    await show(cards(), 'chat-cards-dark', dark: true);

    // ---- chat bubbles: a private chat and a group, with pretend messages
    final day = DateTime(2026, 11, 12, 10);
    Message t(int id, int from, String text, {int min = 0, Map<String, dynamic>? reply, String? fwd, bool edited = false, List<Map<String, dynamic>>? reactions, String? album, String type = 'text', AppUser? sender}) => Message.fromJson({
          'id': id, 'chat_id': 5, 'sender_id': from, 'type': type, 'text': text, 'album_id': album,
          'created_at': day.add(Duration(minutes: min)).toIso8601String(),
          if (edited) 'edited_at': day.add(Duration(minutes: min + 1)).toIso8601String(),
          if (fwd != null) 'forwarded_from': {'name': fwd},
          if (reactions != null) 'reactions': reactions,
          if (sender != null) 'sender': {'id': sender.id, 'first_name': sender.firstName, 'last_name': sender.lastName},
          if (reply != null) 'reply_to': reply,
        });
    Widget bubbles(Chat chat, List<Widget> rows) => Scaffold(
          appBar: AppBar(title: Text(chat.title)),
          body: Builder(builder: (c) => ColoredBox(color: ChatColors.of(c).background, child: ListView(padding: const EdgeInsets.symmetric(vertical: 10), children: rows))),
        );
    final priv = Chat.fromJson({'id': 5, 'type': 'private', 'title': 'Emma Wilson', 'read_up_to': 6, 'delivered_up_to': 8, 'peer': {'id': 2, 'first_name': 'Emma', 'last_name': 'Wilson'}});
    MessageBubble b(Chat chat, Message m, {bool first = true, bool last = true, bool sender = false}) =>
        MessageBubble(message: m, chat: chat, isMine: m.senderId == 1, showSender: sender, firstInGroup: first, lastInGroup: last, showAvatar: last && chat.isGroup && m.senderId != 1);
    List<Widget> privRows() => [
          DateChip(date: day),
          b(priv, t(1, 2, 'Hi! How are you?')),
          b(priv, t(2, 1, 'All good, thanks 🙂', min: 1), last: false),
          b(priv, t(3, 1, 'Tomorrow’s meeting is confirmed for 11 at the office — please bring the file too.', min: 1, edited: true), first: false),
          b(priv, t(4, 2, 'ok', min: 2), last: false),
          b(priv, t(5, 2, 'Check this: https://hushavia.com/plan and **bold**, _italic_, `code`', min: 2), first: false),
          b(priv, t(6, 1, 'Done ✅', min: 3, reply: {'id': 5, 'sender_id': 2, 'sender_name': 'Emma Wilson', 'type': 'text', 'text': 'Check this: https://hushavia.com/plan'})),
          b(priv, t(7, 2, 'یہ پیغام اردو میں ہے، وقت الگ سطر پر رہے گا', min: 4)),
          b(priv, t(8, 1, 'Great news!', min: 5, reactions: [{'emoji': '❤️', 'count': 1}, {'emoji': '👍', 'count': 1}])),
          b(priv, t(9, 2, 'Forwarded text with a longer line to see wrapping in the bubble', min: 6, fwd: 'Global Sports')),
          b(priv, t(10, 1, '🎉', min: 7)),
          const SystemBubble(text: 'Emma Wilson pinned a message'),
          AlbumBubble(chat: priv, isMine: true, items: [for (var i = 0; i < 3; i++) t(20 + i, 1, '', min: 8, album: 'a1', type: 'image')]),
          AlbumBubble(chat: priv, isMine: false, items: [for (var i = 0; i < 5; i++) t(30 + i, 2, i == 0 ? 'Trip photos 🌄' : '', min: 9, album: 'a2', type: 'image')]),
        ];
    List<Widget> fmtRows() => [
          DateChip(date: day),
          b(priv, t(70, 2, '**Gold** analysis for today — ++H4++ chart\n\n> 🟢 **BUY SETUP**\n> **Entry:** 3640–3642\n> **SL:** 3634\n> **TP1:** 3650\n> **TP2:** 3660\n\nMore on [our website](https://hushavia.com) and _**bold italic**_ too.')),
          b(priv, t(71, 1, 'Here is the code:\n```\nlot = balance * 0.01\nrisk = 1%\n```\n~old~ ++new++ `mono` ||spoiler||', min: 2)),
          b(priv, t(72, 2, '> Line 1\n> Line 2\n> Line 3\n> Line 4\n> Line 5\n> Line 6\n> Line 7\n> Line 8\nA long quote folds.', min: 3)),
        ];
    await show(Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: TextField(maxLines: null, controller: EmojiTextController(text: '**Gold** ++sell++ _now_\n> **Entry:** 3750\n> SL 3760\nSee [chart](https://hushavia.com)\n```\nlot = 0.10\n```')))), 'composer-formatting');
    // the emoji tab of the message-box panel (categories on top, one grid, the delete key)
    EmojiTab.useAllEmoji();
    await show(
        Scaffold(
          backgroundColor: const Color(0xFFE9ECF5),
          body: Column(children: [
            const Expanded(child: SizedBox()),
            Container(
              height: 330,
              decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
              clipBehavior: Clip.antiAlias,
              child: EmojiTab(controller: EmojiTextController(), bottomSpace: 64, deleteBottom: 10),
            ),
          ]),
        ),
        'composer-emoji');
    Message sig(int id, int from, Map<String, dynamic> signal, {String text = ''}) => Message.fromJson({
          'id': id, 'chat_id': 5, 'sender_id': from, 'type': 'signal', 'text': text, 'meta': {'signal': signal},
          'created_at': day.add(Duration(minutes: id)).toIso8601String(),
        });
    List<Widget> sigRows() => [
          DateChip(date: day),
          b(priv, sig(80, 2, {'symbol': 'XAUUSD', 'side': 'sell', 'entry': '3750-3752', 'sl': '3760', 'status': 'running', 'tps': [{'price': '3744', 'hit': true}, {'price': '3730', 'hit': false}, {'price': '3720', 'hit': false}]}, text: 'Wait for the **H1** close')),
          b(priv, sig(81, 1, {'symbol': 'EURUSD', 'side': 'buy', 'entry': '1.0840', 'sl': '1.0815', 'status': 'open', 'tps': [{'price': '1.0870', 'hit': false}, {'price': '1.0900', 'hit': false}]})),
          b(priv, sig(82, 2, {'symbol': 'BTC/USDT', 'side': 'buy', 'entry': '97,500', 'sl': '95,900', 'status': 'closed', 'result': 'loss', 'sl_hit': true, 'tps': [{'price': '99,000', 'hit': false}]})),
        ];
    // a channel's signal as the server sends it now: entry low to high, result, close time, and the
    // TP update drawn as a small card; the poll and quotes in the app's violet
    final fx = Chat.fromJson({'id': 7, 'type': 'channel', 'title': 'OutlookFX', 'is_verified': true});
    Message cm(Map<String, dynamic> j) => Message.fromJson({'chat_id': 7, 'sender_id': null, ...j});
    List<Widget> channelSigRows() => [
          DateChip(date: day),
          b(fx, cm({'id': 90, 'type': 'poll', 'created_at': day.toIso8601String(),
            'poll': {'id': 2, 'question': 'Are you happy with our signals?', 'total_voters': 2, 'anonymous': true, 'my_votes': [0], 'options': [{'text': 'Yes', 'votes': 2}, {'text': 'No', 'votes': 0}]}})),
          b(fx, cm({'id': 91, 'type': 'signal', 'text': '', 'created_at': day.add(const Duration(minutes: 24)).toIso8601String(), 'meta': {'signal': {
            'symbol': 'XAUUSD', 'side': 'buy', 'entry': '3692-90', 'sl': '3684', 'status': 'closed', 'result': 'win',
            'tps': [{'price': '3699', 'hit': true}, {'price': '3708', 'hit': true}, {'price': '3716', 'hit': true}],
            'summary': {'entry_text': '3690 – 3692', 'closed_at': day.add(const Duration(minutes: 50)).toUtc().toIso8601String(),
              'outcome': {'exit': 3716, 'final': true, 'pips': 250, 'rr': 3.57}}}}})),
          b(fx, cm({'id': 92, 'type': 'text', 'text': 'BUY XAUUSD: 🎯 TP3 hit (3716) — all targets reached ✅ · +250 pips · R:R 1:3.6',
            'created_at': day.add(const Duration(minutes: 50)).toIso8601String(),
            'reply_to': {'id': 91, 'sender_id': null, 'sender_name': '', 'type': 'signal', 'text': '🟢 BUY XAUUSD'},
            'meta': {'signal_update': {'message_id': 91, 'side': 'buy', 'symbol': 'XAUUSD', 'event': 'tp', 'index': 2, 'price': '3716', 'targets': 3, 'hit': 3,
              'status': 'closed', 'result': 'win', 'outcome': {'exit': 3716, 'final': true, 'pips': 250, 'rr': 3.57}}}})),
          b(fx, cm({'id': 93, 'type': 'text', 'text': 'SELL XAUUSD: ❌ Stop loss hit (3760) · −90 pips · −1R', 'created_at': day.add(const Duration(minutes: 70)).toIso8601String(),
            'reply_to': {'id': 80, 'sender_id': null, 'sender_name': '', 'type': 'signal', 'text': '🔴 SELL XAUUSD'},
            'meta': {'signal_update': {'message_id': 80, 'side': 'sell', 'symbol': 'XAUUSD', 'event': 'sl', 'index': null, 'price': '3760', 'targets': 3, 'hit': 0,
              'status': 'closed', 'result': 'loss', 'outcome': {'exit': 3760, 'final': true, 'pips': -90, 'rr': -1}}}})),
        ];
    Widget upd(int id, String text, Map<String, dynamic> u) => b(fx, cm({'id': id, 'type': 'text', 'text': text,
          'created_at': day.add(Duration(minutes: id)).toIso8601String(),
          'reply_to': {'id': 91, 'sender_id': null, 'sender_name': '', 'type': 'signal', 'text': '🟢 BUY XAUUSD'},
          'meta': {'signal_update': {'message_id': 91, 'symbol': 'XAUUSD', 'targets': 3, ...u}}}));
    List<Widget> updateRows() => [
          DateChip(date: day),
          upd(101, 'TP1', {'side': 'buy', 'event': 'tp', 'index': 0, 'price': '3699', 'hit': 1, 'status': 'running', 'outcome': {'pips': 80, 'rr': 1.14}}),
          upd(102, 'TP2', {'side': 'buy', 'event': 'tp', 'index': 1, 'price': '3708', 'hit': 2, 'status': 'running', 'outcome': {'pips': 170, 'rr': 2.43}}),
          upd(103, 'TP3', {'side': 'buy', 'event': 'tp', 'index': 2, 'price': '3716', 'hit': 3, 'status': 'closed', 'result': 'win', 'outcome': {'pips': 250, 'rr': 3.57}}),
          upd(104, 'SL', {'side': 'sell', 'event': 'sl', 'price': '3760', 'hit': 0, 'status': 'closed', 'result': 'loss', 'outcome': {'pips': -90, 'rr': -1}}),
          upd(105, 'BE', {'side': 'sell', 'event': 'be', 'hit': 0, 'status': 'closed', 'result': 'be', 'outcome': {'pips': 0, 'rr': 0}}),
          upd(106, 'SL moved', {'side': 'buy', 'event': 'sl_moved', 'price': '3691', 'from': '3684', 'hit': 1, 'status': 'running'}),
          upd(107, 'Targets', {'side': 'buy', 'event': 'edited', 'tps': ['3699', '3712', '3725'], 'hit': 1, 'status': 'running'}),
        ];
    await show(Builder(builder: (c) => bubbles(fx, updateRows())), 'chat-signal-updates');
    await show(Builder(builder: (c) => bubbles(fx, updateRows())), 'chat-signal-updates-dark', dark: true);
    await show(Builder(builder: (c) => bubbles(fx, channelSigRows())), 'chat-channel-signal');
    await show(Builder(builder: (c) => bubbles(fx, channelSigRows())), 'chat-channel-signal-dark', dark: true);
    await show(Builder(builder: (c) => bubbles(priv, sigRows())), 'chat-signal');
    await show(Builder(builder: (c) => bubbles(priv, sigRows())), 'chat-signal-dark', dark: true);
    await show(Builder(builder: (c) => bubbles(priv, fmtRows())), 'chat-formatting');
    await show(Builder(builder: (c) => bubbles(priv, fmtRows())), 'chat-formatting-dark', dark: true);
    await show(Builder(builder: (c) => bubbles(priv, privRows())), 'chat-private');
    await show(Builder(builder: (c) => bubbles(priv, privRows())), 'chat-private-dark', dark: true);
    await show(Builder(builder: (c) => bubbles(priv, privRows())), 'chat-private-2', then: () async {
      await tester.drag(find.byType(ListView).first, const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 400));
    });
    final group = Chat.fromJson({'id': 5, 'type': 'group', 'title': 'Family', 'member_count': 6, 'read_up_to': 3});
    final ali = AppUser.fromJson({'id': 3, 'first_name': 'Daniel', 'last_name': 'Brooks'});
    final sara = AppUser.fromJson({'id': 4, 'first_name': 'Sophia', 'last_name': ''});
    List<Widget> groupRows() => [
          DateChip(date: day),
          b(group, t(1, 3, 'Is everyone coming this evening?', sender: ali), sender: true, last: false),
          b(group, t(2, 3, 'Dinner at 8', min: 1, sender: ali), first: false),
          b(group, t(3, 1, 'Yes, I’ll be there by 7:30', min: 2)),
          b(group, t(4, 4, '👍', min: 3, sender: sara), sender: true),
          b(group, t(5, 4, 'I will bring dessert', min: 3, sender: sara, reply: {'id': 2, 'sender_id': 3, 'sender_name': 'Daniel Brooks', 'type': 'text', 'text': 'Dinner at 8'})),
          AlbumBubble(chat: group, isMine: false, senderName: 'Daniel Brooks', sender: ali, showAvatar: true, items: [for (var i = 0; i < 4; i++) t(40 + i, 3, '', min: 5, album: 'a3', type: 'image', sender: ali)]),
          b(group, Message.fromJson({'id': 60, 'chat_id': 5, 'sender_id': 1, 'type': 'poll', 'created_at': day.add(const Duration(minutes: 4)).toIso8601String(),
            'poll': {'id': 1, 'question': 'Kis din milna hai?', 'total_voters': 5, 'anonymous': false, 'my_votes': [0], 'options': [{'text': 'Saturday', 'votes': 3}, {'text': 'Sunday', 'votes': 2}]}})),
          AlbumBubble(chat: group, isMine: true, items: [for (var i = 0; i < 2; i++) t(50 + i, 1, i == 0 ? 'Yeh dekho' : '', min: 6, album: 'a4', type: 'image')]),
        ];
    await show(Builder(builder: (c) => bubbles(group, groupRows())), 'chat-group');
    await show(Builder(builder: (c) => bubbles(group, groupRows())), 'chat-group-dark', dark: true);

    Widget launcher(Future<void> Function(BuildContext) run) => Scaffold(body: Builder(builder: (c) => Center(child: TextButton(onPressed: () => run(c), child: const Text('open')))));
    Future<void> open() async {
      await tester.tap(find.text('open'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
    }

    // ---- Manage channel (the admin dashboard), with a real ChatStore over the pretend answers
    Future<void> manage(String name, {bool dark = false, double scroll = 0}) async {
      final store = ChatStore(_Services())..chats = [Chat.fromJson(Map<String, dynamic>.from(_channel))];
      await show(const GroupInfoScreen(chatId: 20), name, dark: dark, me: true, store: store, then: () async {
        await tester.tap(find.text('Manage'));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
        if (scroll > 0) {
          await tester.drag(find.byType(ListView).last, Offset(0, -scroll));
          await tester.pump(const Duration(milliseconds: 400));
        }
      });
    }

    await manage('channel-manage');
    await manage('channel-manage-dark', dark: true);
    await manage('channel-manage-2', scroll: 700);
    await manage('channel-manage-3', scroll: 1500);

    // ---- more screens (a real ChatStore over the pretend answers; empty lists show the empty states)
    ChatStore live() => ChatStore(_Services())..chats = [Chat.fromJson(Map<String, dynamic>.from(_channel)), Chat.fromJson(Map<String, dynamic>.from(_group))];
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    for (final (w, name) in <(Widget, String)>[
      (const PrivacyScreen(), 'privacy'),
      (const AppearanceScreen(), 'appearance'),
      (const PrayerScreen(), 'prayer'),
      (const TasbeehScreen(), 'tasbeeh'),
      (const AppLockSettingsScreen(), 'app-lock'),
      (const SecurityCheckupScreen(), 'security-checkup'),
      (const GroupInfoScreen(chatId: 21), 'group-info'),
    ]) {
      await show(w, name, me: true, store: live(), then: settle);
      if (const {'group-info', 'privacy'}.contains(name)) await show(w, '$name-dark', me: true, dark: true, store: live(), then: settle);
    }

    await show(launcher((c) => sendGiftFlow(c, 5, 'Emma')), 'gift-picker', then: open);
    await show(launcher((c) => giveawayFlow(c, 5)), 'giveaway-form', then: open);
    await show(launcher((c) => tipFlow(c, _msg(9, 'text', const {}))), 'tip-sheet', then: open);
  });
}
