import 'screens/notices_screen.dart';
import 'screens/user_profile_screen.dart';
import 'screens/login_activity_screen.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'wallet/watcher.dart';
import 'core/secure_repair.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'config.dart';
import 'core/updater.dart';
import 'core/keyboard_watch.dart';
import 'widgets/update_widgets.dart';
import 'core/chat_lock.dart';
import 'core/chat_passcode.dart';
import 'core/crash_reporter.dart';
import 'core/prefs.dart';
import 'core/proxy.dart';
import 'core/prayer_reminders.dart';
import 'core/message_notifications.dart';
import 'models/models.dart';
import 'core/services.dart';
import 'core/voice_playback.dart';
import 'screens/more_screens.dart';
import 'screens/auth_screens.dart';
import 'screens/phone_required_screen.dart';
import 'screens/call_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/folder_support_screens.dart';
import 'screens/root_shell.dart';
import 'screens/settings_screens.dart' show SessionsScreen;
import 'state/auth_state.dart';
import 'state/call_manager.dart';
import 'state/chat_store.dart';
import 'state/secret_store.dart';
import 'state/voice_chat_manager.dart';
import 'theme/brand.dart';
import 'widgets/in_app_banner.dart';
import 'core/notif_prefs.dart';
import 'core/keep_alive.dart';
import 'core/pip.dart';
import 'core/screen_guard.dart';
import 'widgets/call_bubble.dart';
import 'package:flutter_ringtone_player/flutter_ringtone_player.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CrashReporter.install();
  try {
    await SecureRepair.run(); // before anything reads the login token
    await _start();
  } catch (e, st) {
    CrashReporter.report(e, st, context: 'startup');
    // Never leave the user on the launch screen: show what went wrong instead.
    debugPrint('Startup failed: $e\n$st');
    runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const Text('Hushavia could not start', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            SelectableText('$e\n\n$st', style: const TextStyle(fontSize: 12)),
          ]),
        ),
      ),
    ));
  }
}

Future<void> _start() async {
  final prefs = AppPrefs();
  try {
    // read side by side: a faster start than one after another
    await Future.wait([
      prefs.load().timeout(const Duration(seconds: 5)),
      NotifPrefs.instance.load(),
      BackgroundKeepAlive.load(),
      ChatPasscode.load(),
      ProxyManager.instance.load().timeout(const Duration(seconds: 10)).catchError((_) {}),
    ]);
  } catch (e) {
    debugPrint('Prefs not loaded: $e');
  }
  // proxy settings (read above, side by side with the rest): even the first request goes through it
  final services = AppServices();
  ProxyManager.instance.onChanged = () {
    services.api.resetConnections();
    if (services.socket.wanted) services.socket.connect();
  };
  CrashReporter.tokenProvider = () => services.api.accessToken;
  final chats = ChatStore(services);
  final auth = AuthState(services, chats)..prefs = prefs;
  final calls = CallManager(services);
  calls.lowData = prefs.dataSaver;
  calls.relayOnly = prefs.relayCalls;
  ScreenGuard.setAlways(prefs.blockScreenshots);
  // keeps the 7-day window of prayer reminders topped up
  if (prefs.prayerReminders || prefs.ramadanReminders) unawaited(PrayerReminders.reschedule(prefs));
  prefs.addListener(() {
    calls.lowData = prefs.dataSaver;
    calls.relayOnly = prefs.relayCalls;
    ScreenGuard.setAlways(prefs.blockScreenshots);
  });
  // video calls go to a small floating window when you leave the app (Android)
  Pip.init();
  var wasInCall = false;
  calls.addListener(() {
    Pip.setAuto(calls.video && (calls.phase == CallPhase.connected || calls.phase == CallPhase.reconnecting));
    if (wasInCall && !calls.active) Pip.leaveLockScreen(); // shown over the lock screen only for the call
    wasInCall = calls.active;
  });
  calls.onShowCallScreen = () {
    navigatorKey.currentState?.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const CallScreen()));
  };
  final secrets = SecretStore(services);
  final voiceChats = VoiceChatManager(services)
    ..myId = (() => chats.myId)
    ..relayOnly = prefs.relayCalls;
  prefs.addListener(() => voiceChats.relayOnly = prefs.relayCalls);
  // drafts follow me to my other devices
  chats.onDraftSynced = (chatId, text, live) {
    final local = prefs.draft(chatId) ?? '';
    if (live || local.trim().isEmpty) prefs.setDraft(chatId, text);
  };
  final voice = VoicePlayback(services)
    ..messagesOf = chats.messagesOf
    ..myId = (() => chats.myId);
  auth.onSessionCleared = () {
    voiceChats.leave();
    voice.stop();
    calls.endLocal();
    secrets.wipeAll();
  };
  auth.onAccountSwitch = () {
    voice.stop();
    calls.endLocal();
    secrets.suspend();
  };
  // the call notification (app closed / in the background): Answer, open, or Call back from a missed call
  MessageNotifications.onCallAction = (action, p) {
    void run() async {
      final callId = int.tryParse('${p['call_id']}');
      if (action == 'answer' && callId != null) calls.answerWhenRinging(callId);
      if (action == 'answer' || action == 'open') {
        await calls.checkActive();
        return;
      }
      final uid = int.tryParse('${p['caller_id']}');
      final chatId = int.tryParse('${p['chat_id']}');
      if (action == 'callback' && uid != null && !calls.active) {
        try {
          final u = AppUser.fromJson(Map<String, dynamic>.from(await services.api.get('/users/$uid') as Map));
          await calls.start(u, video: p['video'] == true);
        } catch (_) {
          if (chatId != null) navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
        }
        return;
      }
      if (chatId != null) navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
    }

    if (auth.status == AuthStatus.loggedIn) {
      run();
    } else {
      void wait() {
        if (auth.status == AuthStatus.loggedIn) {
          auth.removeListener(wait);
          run();
        }
      }
      auth.addListener(wait);
    }
  };
  services.push.onOpenCall = () {
    if (auth.status == AuthStatus.loggedIn) calls.checkActive();
  };
  services.push.onForegroundMessage = (_) {
    if (auth.status == AuthStatus.loggedIn) chats.catchUp().catchError((_) {});
  };
  services.push.onOpenChat = (chatId) {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
  };
  // our own message notifications (Reply / Mark as read): tapping one opens the chat
  MessageNotifications.onOpenChat = (chatId) {
    if (auth.status == AuthStatus.loggedIn) {
      navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
    } else {
      // still starting up: wait for the session
      void wait() {
        if (auth.status == AuthStatus.loggedIn) {
          auth.removeListener(wait);
          navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
        }
      }
      auth.addListener(wait);
    }
  };
  unawaited(MessageNotifications.handleLaunch());
  services.push.onOpenDevices = () {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const SessionsScreen()));
  };
  MessageNotifications.onOpenDevices = () {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const SessionsScreen()));
  };
  // blocked login attempt → explain and offer the activity list
  chats.onSecurityAlert = (a) {
    final ctx = navigatorKey.currentContext;
    if (ctx == null || auth.status != AuthStatus.loggedIn) return;
    final wrong = a['kind'] == 'wrong_password';
    showDialog<void>(
      context: ctx,
      builder: (d) => AlertDialog(
        icon: Icon(Icons.gpp_maybe_rounded, color: wrong ? const Color(0xFFE5484D) : Brand.amber, size: 38),
        title: const Text('Security alert'),
        content: Text(wrong
            ? 'Someone on ${a['device'] ?? 'another device'} entered a wrong two-step password for your account.'
            : 'Someone on ${a['device'] ?? 'another device'} entered your login code, but your two-step password stopped them. Never share your codes.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK')),
          FilledButton(
            onPressed: () {
              Navigator.pop(d);
              navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const LoginActivityScreen()));
            },
            child: const Text('Review'),
          ),
        ],
      ),
    );
  };
  // message in another chat while the app is open → small banner on top
  chats.onInAppMessage = (chat, m) {
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null || auth.status != AuthStatus.loggedIn) return;
    final np = NotifPrefs.instance;
    if (np.inAppSound) FlutterRingtonePlayer().playNotification().catchError((_) {});
    if (np.inAppVibrate) HapticFeedback.mediumImpact();
    if (!np.inAppBanner) return;
    InAppBanner.show(overlay, chat: chat, message: m, onTap: () {
      navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
    });
  };
  // "New login — was this you?" on my other devices
  chats.onNewLogin = (s) {
    final ctx = navigatorKey.currentContext;
    if (ctx == null || auth.status != AuthStatus.loggedIn) return;
    final device = [s['device_name'], s['platform']].where((x) => x != null && '$x'.isNotEmpty).join(' · ');
    showDialog<void>(
      context: ctx,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.shield_rounded, color: Brand.primary, size: 36),
        title: const Text('New login to your account'),
        content: Text('${device.isEmpty ? 'A new device' : device} just logged in to your Hushavia account. Was this you?'),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(d);
              try {
                await services.api.delete('/me/sessions/${s['session_id']}');
                final c2 = navigatorKey.currentContext;
                if (c2 != null && c2.mounted) {
                  ScaffoldMessenger.of(c2).showSnackBar(const SnackBar(content: Text('That device was logged out. Consider turning on two-step verification.')));
                }
              } catch (_) {}
            },
            child: const Text('No, log it out', style: TextStyle(color: Color(0xFFE5484D))),
          ),
          FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Yes, it’s me')),
        ],
      ),
    );
  };
  services.push.onOpenUser = (uid) {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => UserProfileScreen(userId: uid)));
  };
  services.push.onOpenNotices = () {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const NoticesScreen()));
  };
  services.push.onOpenSupport = () {
    if (auth.status != AuthStatus.loggedIn) return;
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const SupportListScreen()));
  };
  auth.init();

  runApp(
    MultiProvider(
      providers: [
        Provider<AppServices>.value(value: services),
        ChangeNotifierProvider<AppPrefs>.value(value: prefs),
        ChangeNotifierProvider<ProxyManager>.value(value: ProxyManager.instance),
        ChangeNotifierProvider<NotifPrefs>.value(value: NotifPrefs.instance),
        ChangeNotifierProvider<ChatStore>.value(value: chats),
        ChangeNotifierProvider<AuthState>.value(value: auth),
        ChangeNotifierProvider<CallManager>.value(value: calls),
        ChangeNotifierProvider<SecretStore>.value(value: secrets),
        ChangeNotifierProvider<VoiceChatManager>.value(value: voiceChats),
        ChangeNotifierProvider<VoicePlayback>.value(value: voice),
      ],
      child: const HushaviaApp(),
    ),
  );
}

class HushaviaApp extends StatefulWidget {
  const HushaviaApp({super.key});

  @override
  State<HushaviaApp> createState() => _HushaviaAppState();
}

class _HushaviaAppState extends State<HushaviaApp> with WidgetsBindingObserver {
  late bool _locked;
  bool _modeSeen = false; // the light/dark mode was applied once already
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locked = context.read<AppPrefs>().lockEnabled; // lock on cold start
    KeyboardWatch.start();
    KeyboardWatch.gapN.addListener(_onKeyboardGap);
    KeyboardWatch.settled.addListener(_onKeyboardGap);
  }

  // the keyboard's shortfall on this phone was measured: every screen gets the right height
  void _onKeyboardGap() {
    // it can be measured while a frame is being built: redraw after it
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    KeyboardWatch.gapN.removeListener(_onKeyboardGap);
    KeyboardWatch.settled.removeListener(_onKeyboardGap);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final store = context.read<ChatStore>();
    final services = context.read<AppServices>();
    final auth = context.read<AuthState>();
    final prefs = context.read<AppPrefs>();
    if (state == AppLifecycleState.resumed) {
      final pausedAt = _pausedAt;
      _pausedAt = null;
      // locked chats lock again after the app was in the background for a while
      if (pausedAt != null && DateTime.now().difference(pausedAt) > const Duration(seconds: 30)) {
        ChatLock.close();
        ChatPasscode.closeAll();
      }
      if (pausedAt != null && prefs.lockEnabled && !_locked && DateTime.now().difference(pausedAt) >= Duration(minutes: prefs.lockAfterMinutes)) {
        setState(() => _locked = true);
      }
      store.setForeground(true);
      services.socket.setForeground(true);
      if (auth.status == AuthStatus.loggedIn) {
        // after a minute in the background the old connection is often dead without knowing it:
        // start a fresh one at once instead of waiting for it to time out (messages showed up late)
        final away = pausedAt == null ? Duration.zero : DateTime.now().difference(pausedAt);
        if (away > const Duration(seconds: 60)) {
          // often still alive (Android kept the app running): keep it if it answers within a moment
          // — starting over every time cost a whole new handshake and showed "Connecting…"
          unawaited(services.socket.verify(timeout: const Duration(milliseconds: 1200)));
        } else {
          // a short break: keep the connection if it answers, start a fresh one at once if it doesn't
          unawaited(services.socket.verify());
        }
      }
      if (auth.status == AuthStatus.loggedIn) {
        context.read<CallManager>().checkActive();
        store.loadStories().catchError((_) {});
        store.loadAnnouncements().catchError((_) {});
        final uid = auth.me?.id;
        if (uid != null && auth.feature('wallet')) WalletWatcher.check(uid);
      }
    } else if (state == AppLifecycleState.paused) {
      store.setForeground(false);
      services.socket.setForeground(false);
      // Not while the lock screen is up: the fingerprint prompt itself pauses the app on some phones.
      if (!_locked) _pausedAt = DateTime.now();
    }
  }

  AuthStatus? _lastStatus;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    // only what the app shell uses: a draft or any other setting changing must not rebuild every screen
    final (themeMode, textScale, lockEnabled) = context.select<AppPrefs, (ThemeMode, double, bool)>((p) => (p.themeMode, p.textScale, p.lockEnabled));
    if (_lastStatus != auth.status && auth.status == AuthStatus.loggedIn) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        context.read<CallManager>().checkActive();
        final meId = context.read<AuthState>().me?.id;
        if (meId != null) context.read<SecretStore>().start(meId);
      });
    }
    if (_lastStatus != null && _lastStatus != auth.status) {
      // Login state changed (e.g. logged out from another device): drop any pushed screens.
      WidgetsBinding.instance.addPostFrameCallback((_) => navigatorKey.currentState?.popUntil((r) => r.isFirst));
    }
    _lastStatus = auth.status;
    final Widget home = switch (auth.status) {
      AuthStatus.loading => const SplashScreen(),
      AuthStatus.loggedOut => const PhoneScreen(),
      AuthStatus.needsProfile => const ProfileSetupScreen(),
      AuthStatus.needsPhone => const PhoneRequiredScreen(),
      AuthStatus.loggedIn => const RootShell(),
      AuthStatus.maintenance => MessageScreen(
          icon: Icons.build_circle_outlined,
          title: 'Under maintenance',
          body: '${auth.appConfig['maintenance_message'] ?? 'Please try again soon.'}',
          action: FilledButton(onPressed: auth.init, child: const Text('Try again')),
        ),
      AuthStatus.updateRequired => MessageScreen(
          icon: Icons.system_update,
          title: 'Update required',
          body: 'This version of Hushavia is no longer supported. Get the new one — it takes a minute.',
          action: Builder(
            builder: (ctx) => FilledButton.icon(
              icon: const Icon(Icons.download_rounded),
              label: const Text('Update now'),
              onPressed: () async {
                final up = AppUpdater.instance;
                await up.check(ctx.read<AppServices>().api, force: true);
                if (ctx.mounted && up.hasUpdate) await showUpdateSheet(ctx);
              },
            ),
          ),
        ),
    };

    return MaterialApp(
      title: AppConfig.appName,
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: Brand.light(),
      darkTheme: Brand.dark(),
      themeMode: themeMode,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        // the app's own text size works on top of the phone's font size setting, not instead of it
        final system = mq.textScaler.scale(100) / 100;
        // the keyboard's height as Flutter gives it falls short on some phones (the buttons bar under
        // the keyboard isn't counted): every screen gets the right one, so boxes sit on the keyboard
        KeyboardWatch.measure(mq.viewInsets.bottom);
        final kb = KeyboardWatch.corrected(mq.viewInsets.bottom);
        final scaled = MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear((system * textScale).clamp(0.8, 2.0).toDouble()),
            viewInsets: kb == mq.viewInsets.bottom ? mq.viewInsets : mq.viewInsets.copyWith(bottom: kb),
          ),
          child: child ?? const SizedBox(),
        );
        final showLock = _locked && lockEnabled && auth.status == AuthStatus.loggedIn;
        final dark = Theme.of(context).brightness == Brightness.dark;
        if (Brand.darkNow != dark) {
          final first = !_modeSeen;
          _modeSeen = true;
          Brand.darkNow = dark;
          // the readable grey depends on the mode: redraw what was built with the other one
          if (!first) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              void mark(Element e) {
                e.markNeedsBuild();
                e.visitChildren(mark);
              }
              (context as Element).visitChildren(mark);
            });
          }
        }
        _modeSeen = true;
        // system buttons bar at the bottom: same colour as the app (never the splash pink)
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            systemNavigationBarColor: Theme.of(context).colorScheme.surface,
            systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
          ),
          child: Stack(textDirection: TextDirection.ltr, children: [
            scaled,
            if (auth.status == AuthStatus.loggedIn) const CallBubble(),
            if (showLock) Positioned.fill(child: LockScreen(onUnlocked: () => setState(() => _locked = false))),
            ValueListenableBuilder<bool>(
              valueListenable: Pip.active,
              builder: (_, pip, __) => pip && context.read<CallManager>().phase != CallPhase.idle ? const Positioned.fill(child: PipCallView()) : const SizedBox.shrink(),
            ),
          ]),
        );
      },
      // Rebuilding the key resets navigation when the login state changes.
      home: KeyedSubtree(key: ValueKey(auth.status), child: home),
    );
  }
}
