import 'login_activity_screen.dart';
import '../core/updater.dart';
import '../widgets/update_widgets.dart';
import '../widgets/mascot.dart';
import '../core/proxy.dart';
import 'proxy_screen.dart';
import 'notifications_screen.dart';
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'ads_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../core/services.dart';
import '../models/models.dart';
import '../state/auth_state.dart';
import '../utils/format.dart';
import '../widgets/avatar.dart';
import 'folder_support_screens.dart';
import 'home_screen.dart';
import 'more_screens.dart';
import 'premium_screens.dart';
import 'coins_screen.dart';
import 'bot_screens.dart';
import 'link_device_screen.dart';
import 'business_screen.dart';
import 'prayer_screen.dart';
import 'tasbeeh_screen.dart';
import 'backup_screen.dart';
import 'wallet_screen.dart';
import 'qr_screens.dart';
import 'calls_screen.dart' show CallLinksScreen;
import 'story_screens.dart' show MyHighlightsScreen;
import 'new_chat_screen.dart' show PickUsersScreen;
import '../core/passkeys.dart';
import '../core/prefs.dart';
import '../widgets/sticker_widgets.dart';
import '../theme/brand.dart';
import '../widgets/premium.dart';
import '../widgets/message_extras.dart';
import '../widgets/emoji_status.dart';

/// One row of Settings (also what the settings search looks through).
class _Item {
  const _Item(this.section, this.icon, this.color, this.title, {this.subtitle, this.trailing, this.onTap, this.keywords = ''});
  final String section;
  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final String? trailing;
  final VoidCallback? onTap;
  final String keywords;

  bool matches(String q) {
    final searchable = '$title ${subtitle ?? ''} $keywords $section'.toLowerCase();
    return q.split(RegExp(r'\s+')).every(searchable.contains);
  }
  // one-line hints: the list stays short and easy to scan
  Widget tile() => SettingsTile(icon: icon, color: color, title: title, subtitle: subtitle, trailing: trailing, onTap: onTap, maxSubtitleLines: 1);
}

Future<void> _checkForUpdates(BuildContext context) async {
  final up = AppUpdater.instance;
  if (up.stage == UpdateStage.downloading || up.stage == UpdateStage.verifying) {
    await showUpdateSheet(context);
    return;
  }
  if (AppUpdater.currentBuild == 0) {
    showInfo(context, 'Updates work in the release app');
    return;
  }
  final result = await up.check(context.read<AppServices>().api, force: true);
  if (!context.mounted) return;
  if (result?.available == true) {
    await showUpdateSheet(context);
  } else {
    showInfo(context, result == null
        ? 'Could not check for updates. Check your connection and try again.'
        : 'No newer version is available for this device.');
  }
}

List<_Item> _settingsItems(BuildContext context, AuthState auth, AppUser me, String support) {
    void go(Widget page) => Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    const acc = 'Account', money = 'Coins & wallet', notif = 'Notifications', priv = 'Privacy & security', chats = 'Chats', data = 'Data & connection', extra = 'Extras', help = 'Help';
    return [
      _Item(acc, Icons.person_rounded, Brand.sky, 'Edit profile', subtitle: 'Name, photo, username, bio, birthday', keywords: 'name photo avatar username bio', onTap: () => go(const EditProfileScreen())),
      _Item(acc, Icons.auto_awesome_rounded, Brand.rose, 'Story highlights', subtitle: 'Keep your best stories on your profile', keywords: 'stories', onTap: () => go(const MyHighlightsScreen())),
      _Item(acc, Icons.add_link_rounded, const Color(0xFF3C83DE), 'Call links', subtitle: 'A link anyone can use to call you', keywords: 'call', onTap: () => go(const CallLinksScreen())),
      if (auth.accounts.list.length < auth.maxAccounts)
        _Item(acc, Icons.person_add_alt_1_rounded, Brand.primary, 'Add another account', subtitle: 'Switch between accounts in one tap', keywords: 'switch login', onTap: () async {
          Navigator.of(context).popUntil((r) => r.isFirst);
          try {
            await auth.addAccount();
          } catch (e) {
            if (context.mounted) showError(context, e);
          }
        }),
      if (auth.feature('coins'))
      _Item(money, Icons.monetization_on_rounded, const Color(0xFFF5A623), 'Coins', subtitle: 'Your Hushavia Coins: buy, send to friends, pay for Plus', keywords: 'coin coins gift balance stars money', onTap: () => go(const CoinsScreen())),
      if (auth.feature('wallet'))
      _Item(money, Icons.account_balance_wallet_rounded, const Color(0xFF12B89C), 'Wallet', subtitle: 'USDT, ETH, BNB, TRX … — your keys stay on this phone', keywords: 'crypto usdt trx tron money send receive', onTap: () => go(const WalletScreen())),
      if (auth.feature('coins'))
      _Item(money, Icons.campaign_rounded, const Color(0xFFE5484D), 'Advertise', subtitle: 'Show your ad in channels, paid with coins', keywords: 'ads ad sponsored promote marketing', onTap: () => go(const AdsScreen())),
      _Item(notif, Icons.notifications_rounded, const Color(0xFFE5484D), 'Notifications', subtitle: 'Chats, groups, channels, sound, vibration', keywords: 'sound vibrate alert push preview', onTap: () => go(const NotificationsScreen())),
      _Item(priv, Icons.health_and_safety_rounded, const Color(0xFF12A150), 'Security checkup', subtitle: 'Your protection score and quick fixes', keywords: 'secure score', onTap: () => go(const SecurityCheckupScreen())),
      _Item(priv, Icons.visibility_rounded, Brand.green, 'Privacy', subtitle: 'Who can see, message, call and find you', keywords: 'last seen online phone', onTap: () => go(const PrivacyScreen())),
      _Item(priv, Icons.key_rounded, Brand.amber, 'Two-step verification', subtitle: 'An extra password when logging in', keywords: 'password 2fa', onTap: () => go(const TwoStepScreen())),
      _Item(priv, Icons.fingerprint_rounded, const Color(0xFFC8366E), 'Passkeys', subtitle: 'Log in with your fingerprint or face', keywords: 'biometric', onTap: () => go(const PasskeysScreen())),
      _Item(priv, Icons.pin_rounded, Brand.violet, 'App lock', subtitle: 'PIN or fingerprint to open Hushavia', keywords: 'pin lock passcode', onTap: () => go(const AppLockSettingsScreen())),
      _Item(priv, Icons.devices_rounded, Brand.sky, 'Devices', subtitle: 'Where you are logged in', keywords: 'sessions logout', onTap: () => go(const SessionsScreen())),
      _Item(priv, Icons.manage_history_rounded, const Color(0xFF3C83DE), 'Login activity', subtitle: 'Every login and blocked attempt', keywords: 'history', onTap: () => go(const LoginActivityScreen())),
      _Item(priv, Icons.block_rounded, const Color(0xFFE5484D), 'Blocked users', keywords: 'block', onTap: () => go(const BlockedUsersScreen())),
      _Item(chats, Icons.palette_rounded, Brand.rose, 'Appearance', subtitle: 'Dark mode, chat theme, text size', keywords: 'theme dark night font wallpaper colour color', onTap: () => go(const AppearanceScreen())),
      _Item(chats, Icons.emoji_emotions_rounded, Brand.primary, 'Stickers & emoji', keywords: 'sticker emoji', onTap: () => go(const StickerPacksScreen())),
      _Item(chats, Icons.folder_rounded, Brand.sky, 'Chat folders', keywords: 'folder tabs', onTap: () => go(const FoldersScreen())),
      _Item(chats, Icons.alarm_rounded, Brand.amber, 'Reminders', subtitle: 'Messages you asked to be reminded about', keywords: 'remind', onTap: () => go(const RemindersScreen())),
      _Item(chats, Icons.archive_rounded, const Color(0xFF8A93B4), 'Archived chats', keywords: 'archive', onTap: () => go(const ArchivedChatsScreen())),
      _Item(data, Icons.data_usage_rounded, Brand.green, 'Data & storage', subtitle: 'Auto-download, data saver, storage', keywords: 'download cache space', onTap: () => go(const StorageScreen())),
      _Item(data, Icons.cloud_upload_rounded, Brand.violet, 'Chat backup', subtitle: 'Save a copy to Google Drive or your phone', keywords: 'backup restore drive', onTap: () => go(const BackupScreen())),
      _Item(data, Icons.vpn_lock_rounded, const Color(0xFF3C83DE), 'Proxy', trailing: context.watch<ProxyManager>().enabled ? 'On' : 'Off', keywords: 'socks vpn blocked', onTap: () => go(const ProxySettingsScreen())),
      _Item(extra, Icons.storefront_rounded, const Color(0xFF6D4AFF), 'Hushavia Business',
          subtitle: 'Greeting, away message, hours, quick replies',
          trailing: me.isPremium ? null : '⭐ Plus',
          keywords: 'business shop customers auto reply away greeting quick replies hours plus premium',
          onTap: () => me.isPremium
              ? go(const BusinessScreen())
              : showPlusFeature(context,
                  icon: Icons.storefront_rounded,
                  title: 'Hushavia Business',
                  text: 'Greet new customers automatically, reply when you’re away or closed, set working hours and answer fast with saved quick replies.')),
      _Item(extra, Icons.mosque_rounded, const Color(0xFF13A07E), 'Prayer times', subtitle: 'Qibla, Jummah, Suhoor & Iftar reminders', keywords: 'namaz salah qibla ramadan jummah', onTap: () => go(const PrayerScreen())),
      _Item(extra, Icons.radio_button_checked_rounded, const Color(0xFF0B7A5A), 'Tasbeeh', subtitle: 'Count your dhikr', keywords: 'tasbih zikr dhikr counter', onTap: () => go(const TasbeehScreen())),
      if (auth.feature('bots')) _Item(extra, Icons.smart_toy_rounded, const Color(0xFF5B49D6), 'My bots', subtitle: 'Create bots and get their keys', keywords: 'bot api botforge', onTap: () => go(const MyBotsScreen())),
      _Item(help, Icons.support_agent_rounded, Brand.sky, 'Help & support', subtitle: support.isNotEmpty ? 'Or message @$support' : null, keywords: 'contact', onTap: () => go(const SupportListScreen())),
      _Item(help, Icons.quiz_rounded, Brand.amber, 'FAQ', keywords: 'questions', onTap: () => go(const ContentPageScreen(slug: 'faq', fallbackTitle: 'FAQ'))),
      _Item(help, Icons.system_update_rounded, Brand.primary, 'Check for updates',
          subtitle: 'Hushavia v${AppConfig.appVersion}', keywords: 'apk version download upgrade update',
          onTap: () => _checkForUpdates(context)),
      _Item(help, Icons.info_rounded, Brand.primary, 'About Hushavia', keywords: 'version app info', onTap: () => go(const ContentPageScreen(slug: 'about', fallbackTitle: 'About'))),
      _Item(help, Icons.description_rounded, const Color(0xFF8A93B4), 'Terms of service', onTap: () => go(const ContentPageScreen(slug: 'terms', fallbackTitle: 'Terms'))),
      _Item(help, Icons.privacy_tip_rounded, Brand.green, 'Privacy policy', onTap: () => go(const ContentPageScreen(slug: 'privacy', fallbackTitle: 'Privacy'))),
    ];
  }


const Map<String, String> _sectionHint = {
  'Account': 'Profile, highlights, call links, accounts',
  'Coins & wallet': 'Balance, crypto wallet, ads',
  'Notifications': 'Sounds, previews, vibration',
  'Privacy & security': 'Last seen, passcode, devices, 2-step',
  'Chats': 'Theme, wallpaper, stickers, folders',
  'Data & connection': 'Downloads, backup, proxy',
  'Extras': 'Business, prayer times, bots',
  'Help': 'Support, FAQ, terms',
};

/// How each section looks on the settings hub.
const Map<String, (IconData, Color)> _sectionLook = {
  'Account': (Icons.person_rounded, Brand.sky),
  'Coins & wallet': (Icons.account_balance_wallet_rounded, Color(0xFFF5A623)),
  'Notifications': (Icons.notifications_rounded, Color(0xFFE5484D)),
  'Privacy & security': (Icons.lock_rounded, Brand.green),
  'Chats': (Icons.chat_bubble_rounded, Brand.primary),
  'Data & connection': (Icons.data_usage_rounded, Color(0xFF3C83DE)),
  'Extras': (Icons.widgets_rounded, Color(0xFF13A07E)),
  'Help': (Icons.help_rounded, Brand.amber),
};

/// One section of the settings, on its own short page.
class _SectionScreen extends StatelessWidget {
  const _SectionScreen({required this.section});
  final String section;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    final me = auth.me;
    if (me == null) return const Scaffold();
    final items = _settingsItems(context, auth, me, '${auth.appConfig['support_username'] ?? ''}').where((i) => i.section == section);
    return Scaffold(
      appBar: AppBar(title: Text(section)),
      body: ListView(padding: const EdgeInsets.only(top: 4, bottom: 24), children: [
        SettingsGroup(children: [for (final i in items) i.tile()]),
      ]),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _search = TextEditingController();
  String _q = '';
  bool _searchOpen = false;

  void _closeSearch() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _searchOpen = false;
      _search.clear();
      _q = '';
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    final me = auth.me;
    if (me == null) return const Scaffold();
    final support = '${auth.appConfig['support_username'] ?? ''}';
    void go(Widget page) => Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    final plus = auth.me?.isPremium == true;
    final items = _settingsItems(context, auth, me, support);
    final q = _q.trim().toLowerCase();

    final scheme = Theme.of(context).colorScheme;
    final searchField = Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: TextField(
        controller: _search,
        autofocus: true,
        onChanged: (v) => setState(() => _q = v),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search settings',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _q.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() {
                    _search.clear();
                    _q = '';
                  }),
                ),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );

    if (q.isNotEmpty || _searchOpen) {
      final hits = items.where((i) => i.matches(q)).toList();
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _closeSearch();
        },
        child: Scaffold(
        appBar: AppBar(
          title: const Text('Search settings'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _closeSearch,
          ),
        ),
        body: Column(children: [
          searchField,
          Expanded(child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
          if (hits.isEmpty)
            Padding(
              padding: EdgeInsets.all(40),
              child: Column(children: [
                Icon(Icons.search_off_rounded, size: 44, color: Brand.muted),
                SizedBox(height: 10),
                Text('Nothing found', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w700)),
                SizedBox(height: 6),
                Text('Try a different keyword, such as privacy or notifications.', textAlign: TextAlign.center),
              ]),
            )
          else
            for (final section in hits.map((h) => h.section).toSet())
              SettingsGroup(title: section, children: [
                for (final h in hits.where((h) => h.section == section))
                  SettingsTile(icon: h.icon, color: h.color, title: h.title, subtitle: h.subtitle, trailing: h.trailing, onTap: h.onTap),
              ]),
          ])),
        ]),
        ),
      );
    }

    final dark = Theme.of(context).brightness == Brightness.dark;
    final sections = <String>[];
    for (final i in items) {
      if (!sections.contains(i.section)) sections.add(i.section);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          // search: looks like a field, opens the search page
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Material(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => setState(() => _searchOpen = true),
                child: SizedBox(
                  height: 48,
                  child: Row(children: [
                    SizedBox(width: 12),
                    Icon(Icons.search_rounded, size: 20, color: scheme.onSurfaceVariant),
                    SizedBox(width: 8),
                    Text('Search settings', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 15)),
                  ]),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
            child: Material(
              color: scheme.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: scheme.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  leading: Avatar(id: me.id, name: me.name, url: me.avatarAbsolute, size: 48, round: true),
                  title: Row(children: [
                    Flexible(child: Text(me.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                    if (me.isVerified) Padding(padding: const EdgeInsets.only(left: 4),
                      child: Icon(Icons.verified_rounded, size: 17, color: scheme.primary)),
                    if (me.statusEmoji != null) EmojiStatusBadge(me, size: 17),
                  ]),
                  subtitle: Text((me.username ?? '').trim().isNotEmpty ? '@${me.username}' : 'Edit profile',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => go(const EditProfileScreen()),
                  trailing: IconButton(
                    tooltip: 'My QR code',
                    onPressed: () => go(const MyQrScreen()),
                    icon: const Icon(Icons.qr_code_rounded),
                  ),
                ),
                const Divider(height: 1),
                Align(alignment: AlignmentDirectional.centerStart, child: Wrap(children: [
                  TextButton.icon(icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit profile'), onPressed: () => go(const EditProfileScreen())),
                  TextButton.icon(icon: const Icon(Icons.devices_outlined, size: 18),
                    label: const Text('Devices'), onPressed: () => go(const SessionsScreen())),
                ])),
              ]),
            ),
          ),
          ListenableBuilder(
            listenable: AppUpdater.instance,
            builder: (context, _) {
              final up = AppUpdater.instance;
              return SettingsGroup(children: [
                SettingsTile(
                  icon: Icons.system_update_rounded,
                  color: Brand.primary,
                  title: up.hasUpdate ? 'Update Hushavia' : 'Check for updates',
                  subtitle: up.hasUpdate
                      ? 'Version ${up.info!.version} available'
                      : 'Installed version ${AppConfig.appVersion}',
                  onTap: () => up.hasUpdate ? showUpdateSheet(context) : _checkForUpdates(context),
                ),
              ]);
            },
          ),
          // other accounts on this phone: switch in one tap
          if (auth.otherAccounts.isNotEmpty)
            SettingsGroup(title: 'Accounts', children: [
              ...auth.otherAccounts.map((a) => ListTile(
                    leading: Avatar(id: a.id, name: a.name, url: a.avatarUrl == null ? null : AppConfig.absolute(a.avatarUrl!), size: 38),
                    title: Text(a.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(a.phone ?? 'Tap to switch'),
                    trailing: const Icon(Icons.swap_horiz_rounded),
                    onTap: () {
                      Navigator.of(context).popUntil((r) => r.isFirst);
                      auth.switchTo(a.id);
                    },
                  )),
            ]),
          if (auth.feature('premium'))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Material(
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => go(const PremiumScreen()),
                  child: Ink(
                    padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: LinearGradient(colors: dark ? const [Color(0xFF2A2312), Color(0xFF1C1A24)] : const [Color(0xFFFFF6E0), Color(0xFFFFFBF2)]),
                      border: Border.all(color: const Color(0xFFE6C987).withValues(alpha: dark ? 0.35 : 0.7)),
                    ),
                    child: Row(children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(gradient: Brand.plusGradient, borderRadius: BorderRadius.circular(12)),
                        child: const Icon(Icons.workspace_premium_rounded, color: Colors.white, size: 20),
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Hushavia Plus', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                          Text(plus ? 'Manage your membership' : (auth.plusAvailable ? 'Bigger uploads, more folders, no ads' : 'Coming soon'),
                              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                        ]),
                      ),
                      const Icon(Icons.chevron_right_rounded, color: Color(0xFFC9A45C)),
                    ]),
                  ),
                ),
              ),
            ),
          // every section is one row here and a short page of its own; three small cards instead of one long list
          for (final (heading, part) in const [
            ('Your account', ['Account', 'Coins & wallet']),
            ('Privacy & alerts', ['Privacy & security', 'Notifications']),
            ('App preferences', ['Chats', 'Data & connection']),
            ('More from Hushavia', ['Extras', 'Help']),
          ])
            if (sections.any(part.contains))
              SettingsGroup(title: heading, children: [
                for (final sec in part.where(sections.contains))
                  () {
                    final of = items.where((i) => i.section == sec).toList();
                    final look = _sectionLook[sec] ?? (of.first.icon, of.first.color);
                    return SettingsTile(
                      icon: look.$1,
                      color: look.$2,
                      title: sec,
                      subtitle: _sectionHint[sec] ?? (of.length == 1 ? of.first.subtitle : of.map((i) => i.title).join(', ')),
                      maxSubtitleLines: 1,
                      onTap: of.length == 1 ? of.first.onTap : () => go(_SectionScreen(section: sec)),
                    );
                  }(),
              ]),
          // sections not in the three cards above (if any are added later)
          if (sections.any((x) => !const ['Account', 'Coins & wallet', 'Notifications', 'Privacy & security', 'Chats', 'Data & connection', 'Extras', 'Help'].contains(x)))
            SettingsGroup(children: [
              for (final sec in sections.where((x) => !const ['Account', 'Coins & wallet', 'Notifications', 'Privacy & security', 'Chats', 'Data & connection', 'Extras', 'Help'].contains(x)))
                SettingsTile(icon: Icons.tune_rounded, color: Brand.muted, title: sec, onTap: () => go(_SectionScreen(section: sec))),
            ]),
          SettingsGroup(title: 'Account actions', children: [
            SettingsTile(
              icon: Icons.logout_rounded,
              color: const Color(0xFF5E6B8C),
              title: 'Log out',
              onTap: () async {
                if (await confirm(context, 'Log out?', 'You can log back in any time with your email.', ok: 'Log out')) {
                  if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                  await auth.logout();
                }
              },
            ),
            SettingsTile(icon: Icons.delete_forever_rounded, color: const Color(0xFFE5484D), title: 'Delete my account', danger: true, onTap: () => _deleteAccount(context)),
          ]),
          const SizedBox(height: 8),
          const Center(child: BrandMark(size: 28)),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Future<void> _deleteAccount(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete account?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Your profile is removed, you leave all groups and you are logged out everywhere. This cannot be undone.\n\nType DELETE to confirm.'),
          TextField(controller: ctrl, autofocus: true),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim() == 'DELETE'),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      final auth = context.read<AuthState>();
      Navigator.of(context).popUntil((r) => r.isFirst);
      await auth.deleteAccount();
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}

// ------------------------------------------------------------------ edit profile
class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key});

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  late final TextEditingController _first;
  late final TextEditingController _last;
  late final TextEditingController _username;
  late final TextEditingController _bio;
  String? _usernameStatus;
  Timer? _debounce;
  bool _busy = false;
  Birthday? _birthday;
  bool _birthdayChanged = false;
  final _bday = TextEditingController();

  @override
  void initState() {
    super.initState();
    final me = context.read<AuthState>().me!;
    _first = TextEditingController(text: me.firstName);
    _last = TextEditingController(text: me.lastName);
    _username = TextEditingController(text: me.username ?? '');
    _bio = TextEditingController(text: me.bio);
    _birthday = me.birthday;
    _bday.text = me.birthday?.label ?? '';
  }

  Future<void> _pickBirthday() async {
    final b = _birthday;
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: b != null ? DateTime(b.year ?? 2000, b.month, b.day) : DateTime(now.year - 20, now.month, now.day),
      firstDate: DateTime(1900),
      lastDate: now,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      helpText: 'Your birthday',
    );
    if (d == null || !mounted) return;
    setState(() {
      _birthday = Birthday(d.day, d.month, d.year);
      _bday.text = _birthday!.label;
      _birthdayChanged = true;
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _checkUsername(String v) {
    _debounce?.cancel();
    final name = v.trim().replaceFirst('@', '');
    if (name.isEmpty || name == context.read<AuthState>().me!.username) {
      setState(() => _usernameStatus = null);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        final r = await context.read<AppServices>().api.get('/me/username-check', query: {'username': name});
        if (mounted) setState(() => _usernameStatus = (r as Map)['available'] == true ? 'available' : 'taken');
      } catch (e) {
        if (mounted) setState(() => _usernameStatus = '$e');
      }
    });
  }

  Future<void> _save() async {
    if (_bday.text.trim().isNotEmpty && _birthday == null) {
      showInfo(context, 'Check your birthday: write it like 15-02-1991');
      return;
    }
    setState(() => _busy = true);
    try {
      final u = await context.read<AppServices>().api.patch('/me', {
        'first_name': _first.text.trim(),
        'last_name': _last.text.trim(),
        'username': _username.text.trim().isEmpty ? null : _username.text.trim().replaceFirst('@', ''),
        'bio': _bio.text.trim(),
        if (_birthdayChanged) 'birthday': _birthday?.api,
      });
      if (!mounted) return;
      context.read<AuthState>().setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
      Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _avatar() async {
    final auth = context.read<AuthState>();
    final api = context.read<AppServices>().api;
    final hasAvatar = auth.me!.avatarUrl != null;
    final a = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.photo), title: const Text('Choose photo'), onTap: () => Navigator.pop(ctx, 'pick')),
          ListTile(
            leading: const Icon(Icons.gif_box_rounded, color: Brand.premium),
            title: const Text('Animated photo (GIF)'),
            subtitle: const Text('Moves on your profile · Hushavia Plus ⭐'),
            onTap: () => Navigator.pop(ctx, 'gif'),
          ),
          if (hasAvatar) ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Remove photo'), onTap: () => Navigator.pop(ctx, 'remove')),
        ]),
      ),
    );
    try {
      if (a == 'pick') {
        final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1024, imageQuality: 85);
        if (x == null) return;
        final m = await api.upload(x.path, kind: 'avatar');
        final u = await api.put('/me/avatar', {'media_id': m['id']});
        auth.setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
      } else if (a == 'gif') {
        if (auth.me?.limits?['animated_avatar'] != true) {
          if (mounted) {
            await showPlusFeature(context,
                icon: Icons.gif_box_rounded,
                title: 'Animated profile photo',
                text: 'Use a GIF or animated picture as your profile photo — it moves on your profile for everyone. Part of Hushavia Plus.');
          }
          return;
        }
        final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['gif', 'webp']);
        final path = r?.files.single.path;
        if (path == null) return;
        if (mounted) showInfo(context, 'Uploading your animated photo…');
        final m = await api.upload(path, kind: 'avatar');
        final u = await api.put('/me/avatar', {'media_id': m['id']});
        auth.setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
      } else if (a == 'remove') {
        final u = await api.delete('/me/avatar');
        auth.setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AuthState>().me!;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final line = dark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE8EAF1);

    // plain fields inside a white card: no boxes, no floating labels, no counters
    InputDecoration plain(String hint, {Widget? prefix}) => InputDecoration(
          hintText: hint,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          isDense: true,
          counterText: '',
          prefixIcon: prefix,
          prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
          contentPadding: const EdgeInsets.fromLTRB(0, 3, 0, 11),
        );
    Widget labelled(IconData icon, Color color, String label, Widget field) => Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: color.withValues(alpha: dark ? 0.2 : 0.12), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Brand.muted, letterSpacing: 0.3)),
                field,
              ]),
            ),
          ),
        ]);
    Widget card(List<Widget> rows) => Material(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 0.7, indent: 62, color: line),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: rows[i]),
            ],
          ]),
        );
    Widget note(String t, {Color? color}) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 18),
          child: Text(t, style: TextStyle(fontSize: 13, height: 1.35, color: color ?? Brand.muted)),
        );
    const field = TextStyle(fontSize: 16, fontWeight: FontWeight.w500);

    final userNote = _usernameStatus == null
        ? 'People can find you by this name. 5–32 letters, digits or _.'
        : _usernameStatus == 'available'
            ? '✓ This username is available'
            : _usernameStatus == 'taken'
                ? 'This username is taken'
                : '$_usernameStatus';
    final userColor = _usernameStatus == null ? null : (_usernameStatus == 'available' ? Brand.accent : const Color(0xFFE5484D));
    final bioLeft = 140 - _bio.text.characters.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit profile'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _busy
                ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)))
                : TextButton(onPressed: _save, child: const Text('Save', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          // photo on the brand card
          BrandHeaderCard(
            plus: me.isPremium,
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
            child: Center(
              child: Column(children: [
                GestureDetector(
                  onTap: _avatar,
                  child: Stack(clipBehavior: Clip.none, children: [
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.3)),
                      child: ClipOval(child: Avatar(id: me.id, name: me.name, url: me.avatarAbsolute, size: 96)),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 8)]),
                        child: const Icon(Icons.photo_camera_rounded, size: 16, color: Brand.primary),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 12),
                HeaderChip(icon: Icons.add_a_photo_rounded, label: me.avatarUrl == null ? 'Set a photo' : 'Change photo', onTap: _avatar),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          // name
          card([
            labelled(Icons.person_rounded, Brand.primary, 'FIRST NAME', TextField(controller: _first, maxLength: 64, style: field, textCapitalization: TextCapitalization.words, decoration: plain('First name'))),
            labelled(Icons.badge_rounded, Brand.sky, 'LAST NAME', TextField(controller: _last, maxLength: 64, style: field, textCapitalization: TextCapitalization.words, decoration: plain('Optional'))),
          ]),
          note('Your name is shown in chats, groups and calls.'),
          // username
          card([
            labelled(
              Icons.alternate_email_rounded,
              Brand.green,
              'USERNAME',
              TextField(
                controller: _username,
                maxLength: 32,
                style: field,
                autocorrect: false,
                onChanged: _checkUsername,
                decoration: plain('username').copyWith(
                  suffixIcon: _usernameStatus == null
                      ? null
                      : Icon(_usernameStatus == 'available' ? Icons.check_circle_rounded : Icons.error_rounded,
                          size: 20, color: _usernameStatus == 'available' ? Brand.accent : const Color(0xFFE5484D)),
                ),
              ),
            ),
          ]),
          note(userNote, color: userColor),
          // bio
          card([
            labelled(
              Icons.notes_rounded,
              const Color(0xFFE07A2E),
              'BIO',
              TextField(
                controller: _bio,
                maxLength: 140,
                minLines: 1,
                maxLines: 4,
                style: field.copyWith(fontWeight: FontWeight.w400),
                onChanged: (_) => setState(() {}),
                decoration: plain('A few words about you'),
              ),
            ),
          ]),
          note(bioLeft <= 30 ? '$bioLeft characters left' : 'Anyone who opens your profile sees your bio.', color: bioLeft < 0 ? const Color(0xFFE5484D) : null),
          // birthday
          card([
            InkWell(
              onTap: _pickBirthday,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: Brand.rose.withValues(alpha: dark ? 0.2 : 0.12), borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.cake_rounded, size: 18, color: Brand.rose),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('BIRTHDAY', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Brand.muted, letterSpacing: 0.3)),
                      const SizedBox(height: 3),
                      Text(_birthday?.label ?? 'Add your birthday',
                          style: field.copyWith(color: _birthday == null ? Brand.primary : null, fontWeight: _birthday == null ? FontWeight.w600 : FontWeight.w500)),
                    ]),
                  ),
                  if (_birthday != null)
                    IconButton(
                      tooltip: 'Remove birthday',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 19, color: Brand.muted),
                      onPressed: () => setState(() {
                        _birthday = null;
                        _bday.text = '';
                        _birthdayChanged = true;
                      }),
                    )
                  else
                    Icon(Icons.chevron_right_rounded, color: Brand.muted),
                ]),
              ),
            ),
          ]),
          note('Contacts see the day and month (choose who in Privacy). The year stays private.'),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ privacy
class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({super.key});

  static const labels = {'everyone': 'Everybody', 'contacts': 'My contacts', 'nobody': 'Nobody'};
  static const rows = {
    'last_seen': 'Last seen & online',
    'avatar': 'Profile photo',
    'phone': 'Phone number',
    'birthday': 'Birthday',
    'bio': 'Bio',
    'messages': 'Who can message me',
    'forwards': 'Forwarded messages',
    'group_add': 'Who can add me to groups',
    'calls': 'Who can call me',
    'voice': 'Voice & video messages',
    'phone_search': 'Who can find me by my number',
  };

  /// Settings with only Everybody / My contacts.
  static const twoChoice = {'messages', 'phone_search'};
  static const noExceptions = {'phone_search'};
  static const help = {
    'last_seen': 'If you hide your last seen, you won’t see other people’s either.',
    'avatar': 'Choose who sees your profile photo.',
    'phone': 'Choose who sees your phone number on your profile.',
    'birthday': 'Choose who sees your birthday and gets a reminder.',
    'bio': 'Choose who can read the bio on your profile.',
    'messages': 'People who aren’t your contacts can’t start a chat with you. They can still reply if you write first.',
    'forwards': 'When someone forwards your messages, the name links to your profile only for the people you allow.',
    'group_add': 'Choose who can add you to groups and channels.',
    'calls': 'Choose who can call you.',
    'voice': 'Choose who can send you voice messages and round video messages in private chats. Others can still send text.',
    'phone_search': 'Choose who can find you when they search your number or sync their contacts.',
  };
  static const icons = {
    'last_seen': (Icons.visibility_rounded, Brand.green),
    'avatar': (Icons.account_circle_rounded, Brand.sky),
    'phone': (Icons.phone_rounded, Brand.violet),
    'birthday': (Icons.cake_rounded, Brand.rose),
    'group_add': (Icons.group_add_rounded, Brand.amber),
    'calls': (Icons.call_rounded, Brand.primary),
    'voice': (Icons.mic_rounded, Color(0xFF8E54E9)),
    'bio': (Icons.notes_rounded, Color(0xFF3C83DE)),
    'messages': (Icons.chat_bubble_rounded, Color(0xFF0FA3A3)),
    'forwards': (Icons.forward_rounded, Color(0xFFE07A2E)),
    'phone_search': (Icons.person_search_rounded, Color(0xFF5E6B8C)),
  };

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Map<String, dynamic> _exceptions = {};

  @override
  void initState() {
    super.initState();
    _loadExceptions();
  }

  Future<void> _loadExceptions() async {
    try {
      final r = await context.read<AppServices>().api.get('/me/privacy/exceptions');
      if (mounted) setState(() => _exceptions = Map<String, dynamic>.from(r as Map));
    } catch (_) {}
  }

  String _summary(String key, String value) {
    final e = _exceptions[key];
    final allow = e is Map ? (e['allow'] as List? ?? const []).length : 0;
    final deny = e is Map ? (e['deny'] as List? ?? const []).length : 0;
    final parts = [PrivacyScreen.labels[value] ?? '—', if (deny > 0) '−$deny', if (allow > 0) '+$allow'];
    return parts.join(' ');
  }

  static const _shieldOn = {'phone': 'nobody', 'phone_search': 'contacts', 'group_add': 'contacts', 'calls': 'contacts'};
  static const _shieldOff = {'phone': 'contacts', 'phone_search': 'everyone', 'group_add': 'everyone', 'calls': 'everyone'};

  bool _shielded(Map p) => _shieldOn.entries.every((e) => p[e.key] == e.value);

  /// One switch for the settings that keep strangers away (each can still be changed on its own below).
  Future<void> _setShield(bool on) async {
    if (on) {
      final ok = await confirm(context, 'Turn on stranger protection?',
          'Your phone number is hidden from everyone, and only your contacts can find you by number, call you or add you to groups. People can still reach you with your username.',
          ok: 'Turn on');
      if (!ok || !mounted) return;
    }
    try {
      final u = await context.read<AppServices>().api.put('/me/privacy', on ? _shieldOn : _shieldOff);
      if (!mounted) return;
      context.read<AuthState>().setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
      showInfo(context, on ? 'Stranger protection is on' : 'Stranger protection is off');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _setBool(String key, bool v) async {
    try {
      final u = await context.read<AppServices>().api.put('/me/privacy', {key: v});
      if (mounted) context.read<AuthState>().setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  String _daysLabel(Object d) {
    final n = d is num ? d.toInt() : int.tryParse('$d') ?? 0;
    if (n >= 730) return '2 years';
    if (n >= 365) return '1 year';
    if (n >= 30) return '${n ~/ 30} month${n >= 60 ? 's' : ''}';
    return '${n ~/ 7} week${n >= 14 ? 's' : ''}';
  }

  String _durationLabel(Object s, {String zero = 'Off'}) {
    final n = s is num ? s.toInt() : 0;
    if (n == 0) return zero;
    if (n >= 2592000) return '1 month';
    if (n >= 604800) return '1 week';
    return '1 day';
  }

  Future<void> _pickNumber(String title, String help, String key, Map<int, String> options, Object current) async {
    final cur = current is num ? current.toInt() : 0;
    final v = await showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(help, style: TextStyle(color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          ),
          for (final e in options.entries)
            ListTile(
              title: Text(e.value),
              trailing: e.key == cur ? const Icon(Icons.check_circle_rounded, color: Brand.primary) : null,
              onTap: () => Navigator.pop(ctx, e.key),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (v == null || v == cur || !mounted) return;
    try {
      final u = await context.read<AppServices>().api.put('/me/privacy', {key: v});
      if (mounted) context.read<AuthState>().setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AuthState>().me;
    final p = me?.privacy ?? {};
    final sec = me?.security ?? const <String, dynamic>{};
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy & security')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          SettingsGroup(title: 'Safety', children: [
            SettingsTile(
              icon: Icons.shield_rounded,
              color: Brand.accent,
              title: 'Stranger protection',
              subtitle: 'Hide my number; only contacts can call me, find me by number or add me to groups',
              maxSubtitleLines: 3,
              trailingWidget: Switch(value: _shielded(p), onChanged: _setShield),
              onTap: () => _setShield(!_shielded(p)),
            ),
          ]),
          SettingsGroup(title: 'Who can see and reach me', children: [
            for (final r in PrivacyScreen.rows.entries)
              SettingsTile(
                icon: PrivacyScreen.icons[r.key]!.$1,
                color: PrivacyScreen.icons[r.key]!.$2,
                title: r.value,
                trailing: _summary(r.key, p[r.key] ?? (r.key == 'birthday' ? 'contacts' : 'everyone')),
                onTap: () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => PrivacySettingScreen(setting: r.key)));
                  _loadExceptions();
                },
              ),
          ]),
          SettingsGroup(title: 'Security', children: [
            SettingsTile(
              icon: Icons.health_and_safety_rounded,
              color: Brand.green,
              title: 'Security checkup',
              subtitle: 'See how well your account is protected',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SecurityCheckupScreen())),
            ),
            SettingsTile(
              icon: Icons.timer_rounded,
              color: Brand.violet,
              title: 'Auto-delete messages',
              subtitle: 'Timer for new chats you start',
              trailing: _durationLabel(sec['default_disappear_sec'] ?? 0, zero: 'Off'),
              onTap: () => _pickNumber('Auto-delete messages', 'New chats and groups you create get this timer. Messages disappear for everyone after the time.', 'default_disappear_sec', const {
                0: 'Off',
                86400: '1 day',
                604800: '1 week',
                2592000: '1 month',
              }, sec['default_disappear_sec'] ?? 0),
            ),
            SettingsTile(
              icon: Icons.phonelink_erase_rounded,
              color: Brand.amber,
              title: 'Log out inactive devices',
              subtitle: 'Devices you don’t use are logged out by themselves',
              trailing: _daysLabel(sec['session_ttl_days'] ?? 180),
              onTap: () => _pickNumber('Log out inactive devices', 'A device you haven’t used for this long is logged out automatically.', 'session_ttl_days', const {
                7: '1 week',
                30: '1 month',
                90: '3 months',
                180: '6 months',
                365: '1 year',
              }, sec['session_ttl_days'] ?? 180),
            ),
            SettingsTile(
              icon: Icons.auto_delete_rounded,
              color: const Color(0xFFE5484D),
              title: 'Delete my account if away for',
              subtitle: 'Your account and messages are removed if you don’t come online',
              trailing: _daysLabel(sec['account_ttl_days'] ?? 365),
              onTap: () => _pickNumber('Delete my account if away for', 'If you don’t come online at least once in this time, your account is deleted with all messages and contacts.', 'account_ttl_days', const {
                30: '1 month',
                90: '3 months',
                180: '6 months',
                365: '1 year',
                730: '2 years',
              }, sec['account_ttl_days'] ?? 365),
            ),
            SettingsSwitchTile(
              icon: Icons.visibility_off_rounded,
              color: const Color(0xFF5E6B8C),
              title: 'Hide me from username search',
              subtitle: 'Only people who type your exact username (or your contacts) can find you',
              value: sec['hide_from_search'] == true,
              onChanged: (v) => _setBool('hide_from_search', v),
            ),
          ]),
          SettingsGroup(title: 'Messages', children: [
            SettingsSwitchTile(
              icon: Icons.done_all_rounded,
              color: Brand.sky,
              title: 'Read receipts',
              subtitle: 'Turn off and people won’t see when you read their messages — and you won’t see theirs. Groups always show them.',
              value: p['read_receipts'] != 'off',
              onChanged: (v) => _setBool('read_receipts', v),
            ),
            SettingsSwitchTile(
              icon: Icons.mark_email_unread_rounded,
              color: Brand.rose,
              title: 'Message requests',
              subtitle: 'Messages from people who are not in your contacts wait in Requests, without notifications',
              value: p['message_requests'] != 'off',
              onChanged: (v) => _setBool('message_requests', v),
            ),
            SettingsSwitchTile(
              icon: Icons.keyboard_rounded,
              color: const Color(0xFF0FA3A3),
              title: 'Show when I’m typing',
              subtitle: 'Turn off and nobody sees “typing…” or “recording…” from you',
              value: p['typing'] != 'off',
              onChanged: (v) => _setBool('typing', v),
            ),
          ]),
          Builder(builder: (context) {
            final prefs = context.watch<AppPrefs>();
            return SettingsGroup(title: 'On this phone', children: [
              SettingsSwitchTile(
                icon: Icons.vpn_lock_rounded,
                color: Brand.green,
                title: 'Hide my IP in calls',
                subtitle: 'Calls go through Hushavia’s server, so the other person can’t see your IP address. Quality may drop a little.',
                value: prefs.relayCalls,
                onChanged: prefs.setRelayCalls,
              ),
              SettingsSwitchTile(
                icon: Icons.screenshot_monitor_rounded,
                color: const Color(0xFFE5484D),
                title: 'Block screenshots',
                subtitle: 'No screenshots or screen recording anywhere in Hushavia, and chats are hidden in the recent apps view',
                value: prefs.blockScreenshots,
                onChanged: prefs.setBlockScreenshots,
              ),
              SettingsSwitchTile(
                icon: Icons.keyboard_hide_rounded,
                color: Brand.violet,
                title: 'Incognito keyboard',
                subtitle: 'Asks your keyboard not to learn or remember what you type in chats',
                value: prefs.incognitoKeyboard,
                onChanged: prefs.setIncognitoKeyboard,
              ),
            ]);
          }),
        ],
      ),
    );
  }
}

/// One privacy setting: Everybody / My contacts / Nobody, plus "Never share with" and "Always share with".
class PrivacySettingScreen extends StatefulWidget {
  const PrivacySettingScreen({super.key, required this.setting});
  final String setting;

  @override
  State<PrivacySettingScreen> createState() => _PrivacySettingScreenState();
}

class _PrivacySettingScreenState extends State<PrivacySettingScreen> {
  List<AppUser> _allow = [];
  List<AppUser> _deny = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = Map<String, dynamic>.from(await context.read<AppServices>().api.get('/me/privacy/exceptions') as Map);
      final e = Map<String, dynamic>.from((r[widget.setting] ?? const {}) as Map);
      List<AppUser> users(Object? l) => [for (final j in (l as List? ?? const [])) AppUser.fromJson(Map<String, dynamic>.from(j as Map))];
      if (mounted) {
        setState(() {
          _allow = users(e['allow']);
          _deny = users(e['deny']);
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showError(context, e);
      }
    }
  }

  Future<void> _setValue(String v) async {
    try {
      final u = await context.read<AppServices>().api.put('/me/privacy', {widget.setting: v});
      if (mounted) context.read<AuthState>().setMe(AppUser.fromJson(Map<String, dynamic>.from(u as Map)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _pick(bool allow) async {
    final picked = await Navigator.push<List<AppUser>>(
      context,
      MaterialPageRoute(builder: (_) => PickUsersScreen(title: allow ? 'Always share with' : 'Never share with', initial: allow ? _allow : _deny)),
    );
    if (picked == null || !mounted) return;
    final allowList = allow ? picked : _allow.where((u) => !picked.any((p) => p.id == u.id)).toList();
    final denyList = allow ? _deny.where((u) => !picked.any((p) => p.id == u.id)).toList() : picked;
    try {
      await context.read<AppServices>().api.put('/me/privacy/exceptions/${widget.setting}', {
        'allow': allowList.map((u) => u.id).toList(),
        'deny': denyList.map((u) => u.id).toList(),
      });
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  String _names(List<AppUser> l) => l.isEmpty ? 'Add people' : (l.length <= 2 ? l.map((u) => u.firstName.isEmpty ? u.name : u.firstName).join(', ') : '${l.length} people');

  @override
  Widget build(BuildContext context) {
    final key = widget.setting;
    final p = context.watch<AuthState>().me?.privacy ?? {};
    final current = p[key] ?? (key == 'birthday' ? 'contacts' : 'everyone');
    final icon = PrivacyScreen.icons[key]!;
    return Scaffold(
      appBar: AppBar(title: Text(PrivacyScreen.rows[key]!)),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        SettingsGroup(title: 'Who can see it', children: [
          for (final e in PrivacyScreen.labels.entries)
            if (!(PrivacyScreen.twoChoice.contains(key) && e.key == 'nobody'))
              RadioListTile<String>(value: e.key, groupValue: current, title: Text(e.value), onChanged: (v) => _setValue(v!)),
        ]),
        if (!PrivacyScreen.noExceptions.contains(key))
        SettingsGroup(title: 'Exceptions', children: [
          if (current != 'nobody')
            SettingsTile(
              icon: Icons.person_remove_rounded,
              color: Brand.rose,
              title: 'Never share with',
              subtitle: _loading ? '…' : _names(_deny),
              onTap: _loading ? null : () => _pick(false),
            ),
          if (current != 'everyone')
            SettingsTile(
              icon: Icons.person_add_alt_1_rounded,
              color: Brand.green,
              title: 'Always share with',
              subtitle: _loading ? '…' : _names(_allow),
              onTap: _loading ? null : () => _pick(true),
            ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(children: [
            Icon(icon.$1, size: 16, color: Brand.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${PrivacyScreen.help[key] ?? ''} ${PrivacyScreen.noExceptions.contains(key) ? '' : 'Exceptions win over the choice above.'} People you block never see anything.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
            ),
          ]),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ blocked users
class BlockedUsersScreen extends StatefulWidget {
  const BlockedUsersScreen({super.key});

  @override
  State<BlockedUsersScreen> createState() => _BlockedUsersScreenState();
}

class _BlockedUsersScreenState extends State<BlockedUsersScreen> {
  List<AppUser>? _users;

  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    if (_loadFailed) setState(() => _loadFailed = false);
    try {
      final data = await context.read<AppServices>().api.get('/blocks') as List;
      if (mounted) setState(() => _users = data.map((j) => AppUser.fromJson(Map<String, dynamic>.from(j as Map))).toList());
    } catch (e) {
      if (!mounted) return;
      if (_users == null) {
        setState(() => _loadFailed = true);
      } else {
        showError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final users = _users;
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked users')),
      body: _loadFailed
          ? Center(child: TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Retry loading blocked users')))
          : users == null
          ? const Center(child: CircularProgressIndicator())
          : users.isEmpty
              ? const EmptyState(pose: TaviPose.cool, title: 'Nobody blocked', subtitle: 'People you block can’t message or call you. They show up here.')
              : ListView(
                  children: users
                      .map((u) => ListTile(
                            leading: Avatar(id: u.id, name: u.name, url: u.avatarAbsolute),
                            title: Text(u.name),
                            trailing: TextButton(
                              onPressed: () async {
                                try {
                                  await context.read<AppServices>().api.delete('/blocks/${u.id}');
                                  await _load();
                                } catch (e) {
                                  if (context.mounted) showError(context, e);
                                }
                              },
                              child: const Text('Unblock'),
                            ),
                          ))
                      .toList(),
                ),
    );
  }
}

// ------------------------------------------------------------------ devices
class SessionsScreen extends StatefulWidget {
  const SessionsScreen({super.key});

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<DeviceSession>? _sessions;

  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    if (_loadFailed) setState(() => _loadFailed = false);
    try {
      final data = await context.read<AppServices>().api.get('/me/sessions') as List;
      if (mounted) setState(() => _sessions = data.map((j) => DeviceSession.fromJson(Map<String, dynamic>.from(j as Map))).toList());
    } catch (e) {
      if (!mounted) return;
      if (_sessions == null) {
        setState(() => _loadFailed = true);
      } else {
        showError(context, e);
      }
    }
  }

  Future<void> _terminate(String path, String title) async {
    if (!await confirm(context, title, 'Those devices will be logged out.', ok: 'Terminate', danger: true)) return;
    if (!mounted) return;
    try {
      final api = context.read<AppServices>().api;
      if (path.endsWith('terminate-others')) {
        await api.post(path);
      } else {
        await api.delete(path);
      }
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  IconData _icon(String p) => switch (p) {
        'android' => Icons.android,
        'ios' => Icons.phone_iphone,
        'web' => Icons.language,
        'desktop' => Icons.desktop_windows_outlined,
        _ => Icons.devices_other,
      };

  @override
  Widget build(BuildContext context) {
    final s = _sessions;
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: _loadFailed
          ? Center(child: TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Retry loading devices')))
          : s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.qr_code_scanner, color: Brand.primary),
                  title: const Text('Link a device', style: TextStyle(color: Brand.primary)),
                  subtitle: const Text('Use ${AppConfig.appName} on your computer (web or desktop app)'),
                  onTap: () async {
                    final linked = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const LinkDeviceScreen()));
                    if (linked == true) _load();
                  },
                ),
                const Divider(),
                ...s.where((x) => x.current).map((x) => ListTile(
                      leading: Icon(_icon(x.platform)),
                      title: Text(x.deviceName.isEmpty ? 'This device' : x.deviceName),
                      subtitle: const Text('This device · online'),
                    )),
                if (s.length > 1)
                  ListTile(
                    leading: const Icon(Icons.pan_tool, color: Colors.red),
                    title: const Text('Terminate all other sessions', style: TextStyle(color: Colors.red)),
                    onTap: () => _terminate('/me/sessions/terminate-others', 'Log out other devices?'),
                  ),
                const Divider(),
                ...s.where((x) => !x.current).map((x) => ListTile(
                      leading: Icon(_icon(x.platform)),
                      title: Text(x.deviceName.isEmpty ? x.platform : x.deviceName),
                      subtitle: Text([
                        if (x.appVersion.isNotEmpty) 'v${x.appVersion}',
                        if (x.ip != null) x.ip!,
                        if (x.lastActiveAt != null) chatListTime(x.lastActiveAt!),
                      ].join(' · ')),
                      trailing: IconButton(
                        icon: const Icon(Icons.logout),
                        onPressed: () => _terminate('/me/sessions/${x.id}', 'Log out this device?'),
                      ),
                    )),
              ],
            ),
    );
  }
}


/// Settings → Two-step verification: set, change or remove the account password.
class TwoStepScreen extends StatefulWidget {
  const TwoStepScreen({super.key});

  @override
  State<TwoStepScreen> createState() => _TwoStepScreenState();
}

class _TwoStepScreenState extends State<TwoStepScreen> {
  Map<String, dynamic>? _st;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = Map<String, dynamic>.from(await context.read<AppServices>().api.get('/me/password') as Map);
      if (mounted) setState(() => _st = r);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _edit({required bool change}) async {
    final api = context.read<AppServices>().api;
    final cur = TextEditingController();
    final pw = TextEditingController();
    final pw2 = TextEditingController();
    final hint = TextEditingController(text: change ? '${_st?['hint'] ?? ''}' : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(change ? 'Change password' : 'Set a password'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SecretEntryMascot(size: 110, child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (change) TextField(controller: cur, obscureText: true, decoration: const InputDecoration(labelText: 'Current password')),
            TextField(controller: pw, obscureText: true, autofocus: !change, decoration: const InputDecoration(labelText: 'New password', helperText: 'At least 6 characters')),
            TextField(controller: pw2, obscureText: true, decoration: const InputDecoration(labelText: 'Repeat new password')),
            ])),
            TextField(controller: hint, maxLength: 64, decoration: const InputDecoration(labelText: 'Hint (optional)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (pw.text != pw2.text) {
      showInfo(context, 'The passwords do not match');
      return;
    }
    try {
      final r = Map<String, dynamic>.from(await api.put('/me/password', {
        if (change) 'current_password': cur.text,
        'new_password': pw.text,
        'hint': hint.text.trim(),
      }) as Map);
      if (!mounted) return;
      setState(() => _st = r);
      showInfo(context, change ? 'Password changed' : 'Two-step verification is on');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _remove() async {
    final api = context.read<AppServices>().api;
    final cur = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Turn off two-step verification?'),
        content: SingleChildScrollView(child: SecretEntryMascot(child: TextField(controller: cur, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Current password')))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), style: FilledButton.styleFrom(backgroundColor: Colors.red), child: const Text('Turn off')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = Map<String, dynamic>.from(await api.post('/me/password/remove', {'current_password': cur.text}) as Map);
      if (mounted) setState(() => _st = r);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _cancelReset() async {
    try {
      final r = Map<String, dynamic>.from(await context.read<AppServices>().api.post('/me/password/cancel-reset') as Map);
      if (mounted) setState(() => _st = r);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = _st;
    final on = st?['enabled'] == true;
    final pending = st?['reset_pending_until'] as String?;
    return Scaffold(
      appBar: AppBar(title: const Text('Two-step verification')),
      body: st == null
          ? Center(child: _error != null ? Text(friendlyError(_error!)) : const CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: (on ? Brand.accent : Brand.amber).withValues(alpha: 0.14),
                ),
                child: Row(children: [
                  AppMascot(pose: on ? TaviPose.cool : TaviPose.hideEyes, size: 76),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(on ? 'Two-step verification is on' : 'Two-step verification is off',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                      const SizedBox(height: 4),
                      Text(on
                          ? 'Logging in on a new device needs your password as well as the code.'
                          : 'Add a password that is needed, together with the login code, on new devices.'),
                    ]),
                  ),
                ]),
              ),
              if (pending != null) ...[
                const SizedBox(height: 12),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
                    title: const Text('Someone asked to reset your password'),
                    subtitle: Text('It will be removed on ${DateTime.parse(pending).toLocal().toString().substring(0, 16)}.'),
                    trailing: TextButton(onPressed: _cancelReset, child: const Text('Cancel reset')),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (!on)
                FilledButton.icon(
                  onPressed: () => _edit(change: false),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  icon: const Icon(Icons.key_rounded),
                  label: const Text('Set password'),
                )
              else ...[
                if ('${st['hint'] ?? ''}'.isNotEmpty)
                  ListTile(leading: const Icon(Icons.lightbulb_outline), title: const Text('Hint'), subtitle: Text('${st['hint']}')),
                ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Change password'), onTap: () => _edit(change: true)),
                ListTile(
                  leading: const Icon(Icons.no_encryption_gmailerrorred_outlined, color: Colors.red),
                  title: const Text('Turn off', style: TextStyle(color: Colors.red)),
                  onTap: _remove,
                ),
              ],
            ]),
    );
  }
}


/// Settings → Passkeys: log in with the phone's fingerprint / face instead of a code.
class PasskeysScreen extends StatefulWidget {
  const PasskeysScreen({super.key});

  @override
  State<PasskeysScreen> createState() => _PasskeysScreenState();
}

class _PasskeysScreenState extends State<PasskeysScreen> {
  List<Map<String, dynamic>>? _server;
  Set<int> _local = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<AppServices>().api.get('/me/passkeys') as List;
      final local = (await Passkeys.forThisServer()).map((p) => p.credentialId).toSet();
      if (mounted) {
        setState(() {
          _server = r.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          _local = local;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _server = const []);
        showError(context, e);
      }
    }
  }

  Future<void> _create() async {
    final auth = context.read<AuthState>();
    setState(() => _busy = true);
    try {
      await Passkeys.create(context.read<AppServices>().api, userId: auth.me!.id, accountName: auth.me!.name);
      await _load();
      if (mounted) showInfo(context, 'Passkey created — next time just use your fingerprint');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(Map<String, dynamic> p) async {
    if (!await confirm(context, 'Remove passkey?', 'That device will need a login code again.', ok: 'Remove', danger: true)) return;
    if (!mounted) return;
    try {
      final id = (p['id'] as num).toInt();
      await context.read<AppServices>().api.delete('/me/passkeys/$id');
      await Passkeys.forget(id);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _server;
    final hasHere = list?.any((p) => _local.contains((p['id'] as num).toInt())) ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Passkeys')),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 24), children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), gradient: Brand.auroraSoft(Theme.of(context).brightness == Brightness.dark)),
                  child: const Row(children: [
                    Icon(Icons.fingerprint_rounded, size: 44, color: Brand.rose),
                    SizedBox(width: 14),
                    Expanded(
                      child: Text('Log in with your fingerprint, face or screen lock — no code needed. The key stays on this phone and never leaves it.',
                          style: TextStyle(height: 1.4)),
                    ),
                  ]),
                ),
              ),
              if (!hasHere)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: AuroraButton(label: 'Create a passkey on this phone', icon: Icons.add_rounded, busy: _busy, onPressed: _create),
                ),
              if (list.isNotEmpty)
                SettingsGroup(title: 'Your passkeys', children: [
                  for (final p in list)
                    ListTile(
                      leading: const Icon(Icons.phone_android_rounded),
                      title: Text('${p['name']}${_local.contains((p['id'] as num).toInt()) ? ' (this phone)' : ''}'),
                      subtitle: Text(p['last_used_at'] == null
                          ? 'Never used'
                          : 'Last used ${chatListTime(DateTime.parse('${p['last_used_at']}').toLocal())}'),
                      trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _remove(p)),
                    ),
                ]),
            ]),
    );
  }
}


/// A quick score of how well the account is protected, with one tap to fix each item.
class SecurityCheckupScreen extends StatefulWidget {
  const SecurityCheckupScreen({super.key});

  @override
  State<SecurityCheckupScreen> createState() => _SecurityCheckupScreenState();
}

class _SecurityCheckupScreenState extends State<SecurityCheckupScreen> {
  int? _devices;
  int? _passkeys;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppServices>().api;
    try {
      final s = await api.get('/me/sessions') as List;
      if (mounted) setState(() => _devices = s.length);
    } catch (_) {}
    try {
      final p = await api.get('/me/passkeys') as List;
      if (mounted) setState(() => _passkeys = p.length);
    } catch (_) {}
  }

  Future<void> _go(Widget w) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => w));
    if (!mounted) return;
    try {
      await context.read<AuthState>().refreshMe();
    } catch (_) {}
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AuthState>().me;
    final prefs = context.watch<AppPrefs>();
    final p = me?.privacy ?? {};
    final items = <(bool, IconData, String, String, Widget)>[
      (me?.hasPassword == true, Icons.key_rounded, 'Two-step verification', 'An extra password protects you if someone gets your login code', const TwoStepScreen()),
      ((me?.email ?? '').isNotEmpty, Icons.alternate_email_rounded, 'Login email', 'Lets you get back into your account', const EditProfileScreen()),
      ((_passkeys ?? 0) > 0, Icons.fingerprint_rounded, 'Passkey', 'Log in with your fingerprint — nothing to steal', const PasskeysScreen()),
      (prefs.lockEnabled, Icons.pin_rounded, 'App lock', 'A PIN or fingerprint when Hushavia opens', const AppLockSettingsScreen()),
      ((_devices ?? 1) <= 3, Icons.devices_rounded, 'Devices', _devices == null ? 'Checking…' : '$_devices device${_devices == 1 ? '' : 's'} logged in — remove ones you don’t know', const SessionsScreen()),
      (p['phone'] != 'everyone', Icons.phone_locked_rounded, 'Phone number hidden', 'Strangers can’t see your number', const PrivacySettingScreen(setting: 'phone')),
      (p['last_seen'] != 'everyone' || p['messages'] == 'contacts', Icons.shield_moon_rounded, 'Stranger protection', 'Hide last seen or allow messages only from contacts', const PrivacySettingScreen(setting: 'messages')),
    ];
    final done = items.where((i) => i.$1).length;
    final score = (done / items.length * 100).round();
    final color = score >= 80 ? Brand.green : (score >= 50 ? Brand.amber : const Color(0xFFE5484D));
    final label = score >= 80 ? 'Strong' : (score >= 50 ? 'Good — a few steps left' : 'Needs attention');
    return Scaffold(
      appBar: AppBar(title: const Text('Security checkup')),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(gradient: Brand.aurora, borderRadius: BorderRadius.circular(24)),
          child: Row(children: [
            SizedBox(
              width: 84,
              height: 84,
              child: Stack(alignment: Alignment.center, children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: score / 100,
                    strokeWidth: 8,
                    backgroundColor: Colors.white24,
                    valueColor: const AlwaysStoppedAnimation(Colors.white),
                  ),
                ),
                Text('$score', style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800)),
              ]),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('$done of ${items.length} protections are on', style: const TextStyle(color: Colors.white, fontSize: 14)),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                  child: Text(score >= 80 ? 'Well protected' : 'Tap an item to fix it', style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
                ),
              ]),
            ),
          ]),
        ),
        SettingsGroup(children: [
          for (final i in items)
            SettingsTile(
              icon: i.$2,
              color: i.$1 ? Brand.green : Brand.amber,
              title: i.$3,
              subtitle: i.$4,
              trailing: i.$1 ? 'On' : null,
              // what still needs doing looks like a button, not a grey value
              trailingWidget: i.$1
                  ? null
                  : Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(color: Brand.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                      child: const Text('Fix', style: TextStyle(color: Brand.primary, fontWeight: FontWeight.w700, fontSize: 13)),
                    ),
              onTap: () => _go(i.$5),
            ),
        ]),
      ]),
    );
  }
}


