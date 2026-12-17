// Adds the permissions and SDK versions this app needs to the generated
// android/ and ios/ folders. Run once after `flutter create`:
//
//   flutter create . --org com.yourcompany --project-name chatapp --platforms=android,ios
//   dart run tool/patch_platforms.dart
//
// Safe to run more than once.
import 'dart:io';

void main() {
  _android();
  _pluginCompileSdk();
  _noMinify();
  _desugaring();
  _androidBranding();
  _iosBranding();
  _releaseSigning();
  _googleServices();
  _ios();
  stdout.writeln('\nDone. Next: flutter pub get && flutter run --dart-define=API_BASE=http://<your-server>:4000');
}

void _android() {
  final manifest = File('android/app/src/main/AndroidManifest.xml');
  if (!manifest.existsSync()) {
    stderr.writeln('android/ not found — run `flutter create` first');
    return;
  }
  var xml = manifest.readAsStringSync();
  const perms = [
    'android.permission.INTERNET',
    'android.permission.RECORD_AUDIO',
    'android.permission.POST_NOTIFICATIONS',
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.READ_CONTACTS',
    'android.permission.USE_BIOMETRIC',
    'android.permission.CAMERA',
    'android.permission.MODIFY_AUDIO_SETTINGS',
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.CHANGE_NETWORK_STATE',
    'android.permission.BLUETOOTH_CONNECT',
    'android.permission.WAKE_LOCK',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION',
    'android.permission.FOREGROUND_SERVICE_REMOTE_MESSAGING',
    'android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
    'android.permission.REQUEST_INSTALL_PACKAGES', // in-app updates
    'android.permission.USE_FULL_SCREEN_INTENT', // incoming call over the lock screen
  ];
  for (final p in perms) {
    if (!xml.contains(p)) {
      xml = xml.replaceFirst('<application', '<uses-permission android:name="$p"/>\n    <application');
    }
  }
  // hushavia:// links: "Back to the app" after paying, QR codes, invites
  if (!xml.contains('android:scheme="hushavia"')) {
    final i = xml.indexOf('</activity>');
    if (i > 0) {
      const filter = '''    <intent-filter>
                <action android:name="android.intent.action.VIEW"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.BROWSABLE"/>
                <data android:scheme="hushavia"/>
            </intent-filter>
        ''';
      xml = xml.substring(0, i) + filter + xml.substring(i);
    }
  }
  // Android resolves shared HTTPS invites directly to MainActivity after domain verification.
  if (!xml.contains('android:pathPrefix="/join/"')) {
    final activity = RegExp(r'<activity\b[^>]*android:name="\.MainActivity"[^>]*>').firstMatch(xml);
    if (activity == null) throw StateError('Missing MainActivity for invite links');
    const filter = '''
            <meta-data android:name="flutter_deeplinking_enabled" android:value="false"/>
            <intent-filter android:autoVerify="true">
                <action android:name="android.intent.action.VIEW"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.BROWSABLE"/>
                <data android:scheme="http"/>
                <data android:scheme="https"/>
                <data android:host="hushavia.com"/>
                <data android:pathPrefix="/i/"/>
                <data android:pathPrefix="/@"/>
                <data android:pathPrefix="/join/"/>
                <data android:pathPrefix="/c/"/>
                <data android:pathPrefix="/developers/login/"/>
            </intent-filter>''';
    xml = xml.replaceRange(activity.end, activity.end, filter);
  }
  // Prayer reminders (flutter_local_notifications) and the screen-share service (flutter_foreground_task)
  if (!xml.contains('ScheduledNotificationReceiver')) {
    const comps = '''
        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver" />
        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver" />
        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED"/>
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
                <action android:name="android.intent.action.QUICKBOOT_POWERON" />
                <action android:name="com.htc.intent.action.QUICKBOOT_POWERON"/>
            </intent-filter>
        </receiver>
        <service android:name="com.pravera.flutter_foreground_task.service.ForegroundService"
            android:foregroundServiceType="mediaProjection|remoteMessaging" android:exported="false" />
    ''';
    xml = xml.replaceFirst('</application>', '$comps</application>');
  }
  // Allows http:// during development. Remove once your server uses https://.
  // No Android cloud backup: the wallet's and login's keys live in the phone's Keystore, which is never
  // backed up — a restored copy of their locked data only gets in the way on the new phone.
  if (!xml.contains('android:allowBackup')) {
    xml = xml.replaceFirst('<application', '<application\n        android:allowBackup="false"\n        android:fullBackupContent="false"');
  }
  if (!xml.contains('usesCleartextTraffic')) {
    xml = xml.replaceFirst('<application', '<application\n        android:usesCleartextTraffic="true"');
  }
  // notifications drawn by Firebase itself (channel posts, notices): the white Hushavia bubble in violet
  if (!xml.contains('default_notification_icon')) {
    xml = xml.replaceFirst('</application>',
        '    <meta-data android:name="com.google.firebase.messaging.default_notification_icon" android:resource="@drawable/ic_notification" />\n'
        '    <meta-data android:name="com.google.firebase.messaging.default_notification_color" android:resource="@color/hushavia_violet" />\n    </application>');
  }
  // sticker maker: download the on-device background-removal model with the app
  if (!xml.contains('com.google.mlkit.vision.DEPENDENCIES')) {
    xml = xml.replaceFirst('</application>',
        '    <meta-data android:name="com.google.mlkit.vision.DEPENDENCIES" android:value="subject_segment" />\n    </application>');
  }
  // Name under the icon on the home screen
  xml = xml.replaceFirst(RegExp(r'android:label="[^"]*"'), 'android:label="Hushavia"');
  // calls keep playing in a small floating window when you leave the app (picture-in-picture)
  if (!xml.contains('supportsPictureInPicture')) {
    xml = xml.replaceFirstMapped(RegExp(r'<activity(\s+)android:name="\.MainActivity"'),
        (m) => '<activity${m[1]}android:name=".MainActivity"${m[1]}android:supportsPictureInPicture="true"${m[1]}android:resizeableActivity="true"');
  }
  // Keep launcher and notification opens in one Android task.
  xml = xml.replaceFirstMapped(RegExp(r'<activity\b[^>]*android:name="\.MainActivity"[^>]*>'), (m) {
    var activity = m.group(0)!;
    for (final attr in ['launchMode', 'documentLaunchMode', 'taskAffinity']) {
      activity = activity.replaceAll(RegExp('\\s+android:$attr="[^"]*"'), '');
    }
    return activity.replaceFirst('>', ' android:launchMode="singleTask" android:documentLaunchMode="never">');
  });
  manifest.writeAsStringSync(xml);
  stdout.writeln('✓ AndroidManifest.xml: permissions added, label = Hushavia');

  for (final name in ['android/app/build.gradle', 'android/app/build.gradle.kts']) {
    final f = File(name);
    if (!f.existsSync()) continue;
    var g = f.readAsStringSync();
    g = g
        .replaceAll(RegExp(r'minSdk\s*=\s*flutter\.minSdkVersion'), 'minSdk = 24')
        .replaceAll(RegExp(r'minSdkVersion\s+flutter\.minSdkVersion'), 'minSdkVersion 24');
    f.writeAsStringSync(g);
    stdout.writeln('✓ $name: minSdk 24'); // ML Kit subject segmentation needs 24
  }

  // Fingerprint unlock (local_auth) needs a FlutterFragmentActivity.
  final src = Directory('android/app/src/main');
  if (src.existsSync()) {
    for (final f in src.listSync(recursive: true).whereType<File>()) {
      final n = f.path.split(Platform.pathSeparator).last;
      if (n != 'MainActivity.kt' && n != 'MainActivity.java') continue;
      var code = f.readAsStringSync();
      if (n == 'MainActivity.kt' && !code.contains('hushavia/system')) {
        // FlutterFragmentActivity + a small channel for "don't let the phone put Hushavia to sleep" (battery optimisation)
        final pkg = RegExp(r'^package\s+[\w.]+', multiLine: true).firstMatch(code)?.group(0) ?? 'package com.hushavia.chatapp';
        code = '''$pkg

import android.app.PictureInPictureParams
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.util.Rational
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    private var autoPip = false
    private var pipW = 9
    private var pipH = 16

    private fun pipParams(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < 26) return null
        val b = PictureInPictureParams.Builder().setAspectRatio(Rational(pipW, pipH))
        if (Build.VERSION.SDK_INT >= 31) b.setAutoEnterEnabled(autoPip).setSeamlessResizeEnabled(true)
        return b.build()
    }

    private fun enterPip(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        return try { enterPictureInPictureMode(pipParams()!!) } catch (e: Exception) { false }
    }

    // An incoming call (full-screen notification) may show over the lock screen; nothing else does.
    private fun isCallIntent(i: Intent?): Boolean {
        val p = i?.getStringExtra("payload") ?: return false
        return p.contains("kind") && p.contains("call_id") && !p.contains("call_missed")
    }

    private fun overLock(on: Boolean) {
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val f = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(f) else window.clearFlags(f)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        if (isCallIntent(intent)) overLock(true)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        if (isCallIntent(intent)) overLock(true)
        super.onNewIntent(intent)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Home button during a call: keep it going in a small window (Android 12+ does it by itself)
        if (autoPip && Build.VERSION.SDK_INT in 26..30) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pipChanged", isInPictureInPictureMode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hushavia/system")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "pipAuto" -> {
                    autoPip = call.argument<Boolean>("on") ?: false
                    pipW = call.argument<Int>("w") ?: 9
                    pipH = call.argument<Int>("h") ?: 16
                    if (Build.VERSION.SDK_INT >= 26) try { setPictureInPictureParams(pipParams()!!) } catch (e: Exception) {}
                    result.success(true)
                }
                "pipEnter" -> result.success(enterPip())
                "overLock" -> {
                    overLock(call.argument<Boolean>("on") ?: false)
                    result.success(true)
                }
                "batteryRestricted" -> {
                    if (Build.VERSION.SDK_INT < 23) {
                        result.success(false)
                    } else {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(!pm.isIgnoringBatteryOptimizations(packageName))
                    }
                }
                "askBattery" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:" + packageName)))
                        result.success(true)
                    } catch (e: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            result.success(true)
                        } catch (e2: Exception) {
                            result.success(false)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
''';
        f.writeAsStringSync(code);
        stdout.writeln('✓ ${f.path}: FlutterFragmentActivity + battery channel');
      }
      if (n == 'MainActivity.kt' && code.contains('hushavia/system') && !code.contains('"callAudioOutput"')) {
        const anchor = '                "pipEnter" ->';
        if (!code.contains(anchor)) throw StateError('Missing system channel in ${f.path}');
        code = code.replaceFirst(anchor, '''                "callAudioOutput" -> {
                    val audio = getSystemService(AUDIO_SERVICE) as android.media.AudioManager
                    @Suppress("DEPRECATION")
                    val output = if (Build.VERSION.SDK_INT >= 31) {
                        when (audio.communicationDevice?.type) {
                            android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Speaker"
                            android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "Earpiece"
                            android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                            android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                            android.media.AudioDeviceInfo.TYPE_BLE_HEADSET,
                            android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER,
                            android.media.AudioDeviceInfo.TYPE_HEARING_AID -> "Bluetooth"
                            android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
                            android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                            android.media.AudioDeviceInfo.TYPE_USB_HEADSET -> "Headset"
                            null -> null
                            else -> "External"
                        }
                    } else when {
                        audio.isSpeakerphoneOn -> "Speaker"
                        audio.isBluetoothScoOn -> "Bluetooth"
                        audio.isWiredHeadsetOn -> "Headset"
                        else -> "Earpiece"
                    }
                    result.success(output)
                }
$anchor''');
        f.writeAsStringSync(code);
      }
      if (n == 'MainActivity.kt' && code.contains('hushavia/system') && !code.contains('hushavia/keyboard')) {
        // The keyboard watched the Android way (the same system Telegram uses): the moment it starts
        // to open we learn its final height, and then every step of its slide. On some phones the app
        // itself is only moved once the keyboard has finished sliding, so the message box sat under it.
        const anchor = '        channel = ch\n';
        if (!code.contains(anchor)) throw StateError('Missing system channel in ${f.path}');
        code = code.replaceFirst(anchor, '        channel = ch\n        watchKeyboard(flutterEngine)\n');
        const tail = '    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {';
        if (!code.contains(tail)) throw StateError('Missing configureFlutterEngine in ${f.path}');
        code = code.replaceFirst(tail, r'''    private var kbSink: io.flutter.plugin.common.EventChannel.EventSink? = null

    // the keyboard's top above the screen's bottom edge, and the system buttons bar under it
    // vb: how far above the screen's bottom edge the app's own view ends (some phones shrink the app
    // by the buttons bar while the keyboard is up; the keyboard's height inside the app is then h - vb)
    private var lastKbLayout: List<Int>? = null

    private fun kbSend(kind: String, px: Int, navPx: Int, extra: Map<String, Any>? = null) {
        if (kbSink == null) return
        val d = resources.displayMetrics.density
        var vb = 0; var vt = 0; var vh = 0; var sh = 0
        try {
            // the app's own drawing surface, where it really is on the phone's screen
            val content = findViewById<android.view.ViewGroup>(android.R.id.content)
            val fv: android.view.View? = if (content != null && content.childCount > 0) content.getChildAt(0) else content
            sh = if (android.os.Build.VERSION.SDK_INT >= 30) windowManager.currentWindowMetrics.bounds.height() else window.decorView.rootView.height
            if (fv != null && fv.height > 0) {
                val b = IntArray(2)
                fv.getLocationOnScreen(b)
                vt = b[1]; vh = fv.height
                vb = maxOf(0, sh - (b[1] + fv.height))
            }
        } catch (e: Exception) {}
        // A late layout can change the view bottom without changing the IME height.
        if (kind == "end") {
            val geometry = listOf(px, navPx, vb, vt, vh, sh)
            if (geometry == lastKbLayout) return
            lastKbLayout = geometry
        } else {
            lastKbLayout = null
        }
        try { kbSink?.success(mapOf("e" to kind, "h" to (px / d).toDouble(), "nav" to (navPx / d).toDouble(), "vb" to (vb / d).toDouble(), "vt" to (vt / d).toDouble(), "vh" to (vh / d).toDouble(), "sh" to (sh / d).toDouble()) + (extra ?: emptyMap())) } catch (e: Exception) {}
    }

    private fun watchKeyboard(engine: FlutterEngine) {
        io.flutter.plugin.common.EventChannel(engine.dartExecutor.binaryMessenger, "hushavia/keyboard").setStreamHandler(
            object : io.flutter.plugin.common.EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: io.flutter.plugin.common.EventChannel.EventSink?) {
                    kbSink = events
                    lastKbLayout = null
                    window.decorView.requestLayout()
                }
                override fun onCancel(arguments: Any?) { kbSink = null }
            })
        if (Build.VERSION.SDK_INT >= 30) watchKeyboard30()
    }

    @android.annotation.TargetApi(30)
    private fun watchKeyboard30() {
        val decor = window.decorView
        val ime = android.view.WindowInsets.Type.ime()
        val nav = android.view.WindowInsets.Type.navigationBars()
        var anim: android.view.WindowInsetsAnimation? = null
        fun readFinal() {
            if (anim != null || kbSink == null || !decor.isAttachedToWindow) return
            val w = decor.rootWindowInsets ?: return
            val bottom = if (w.isVisible(ime)) w.getInsets(ime).bottom else 0
            kbSend("end", bottom, w.getInsets(nav).bottom)
        }
        val settle = Runnable { readFinal() }
        val recover = Runnable {
            anim = null
            readFinal()
        }
        // A keyboard can change its toolbar or emoji row with no IME animation.
        // Read after layout, including the frame where the system bar moves.
        decor.viewTreeObserver.addOnGlobalLayoutListener {
            if (anim == null && kbSink != null) {
                decor.removeCallbacks(settle)
                decor.postOnAnimation(settle)
            }
        }
        // on the window's top view, passing every step on to Flutter's own view below it
        decor.setWindowInsetsAnimationCallback(object : android.view.WindowInsetsAnimation.Callback(android.view.WindowInsetsAnimation.Callback.DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
            override fun onStart(animation: android.view.WindowInsetsAnimation, bounds: android.view.WindowInsetsAnimation.Bounds): android.view.WindowInsetsAnimation.Bounds {
                if (animation.typeMask and ime != 0) {
                    anim = animation
                    decor.removeCallbacks(settle)
                    decor.removeCallbacks(recover)
                    decor.postDelayed(recover, 120L)
                    // the window is already laid out for the end: this is where the keyboard will stop
                    val w = decor.rootWindowInsets
                    // how the slide will go: its length and its curve (21 points), so the app can place the
                    // box where the keyboard is in the very same frame instead of a frame behind it
                    val ip = animation.interpolator
                    val curve = List(21) { i -> (ip?.getInterpolation(i / 20f) ?: (i / 20f)).toDouble() }
                    kbSend("start", w?.getInsets(ime)?.bottom ?: 0, w?.getInsets(nav)?.bottom ?: 0,
                        mapOf("dur" to animation.durationMillis.toDouble(), "curve" to curve))
                }
                return bounds
            }
            override fun onProgress(insets: android.view.WindowInsets, running: MutableList<android.view.WindowInsetsAnimation>): android.view.WindowInsets {
                val a = anim
                if (a != null && running.contains(a)) {
                    // Recover only if progress stops, never in the middle of an active slide.
                    decor.removeCallbacks(recover)
                    decor.postDelayed(recover, 120L)
                    kbSend("progress", insets.getInsets(ime).bottom, insets.getInsets(nav).bottom)
                }
                return insets
            }
            override fun onEnd(animation: android.view.WindowInsetsAnimation) {
                if (animation == anim) {
                    anim = null
                    decor.removeCallbacks(recover)
                    readFinal()
                    decor.removeCallbacks(settle)
                    decor.postOnAnimation(settle)
                    decor.postDelayed({ readFinal() }, 64L)
                }
            }
        })
    }

''' + tail);
        f.writeAsStringSync(code);
        stdout.writeln('✓ ${f.path}: keyboard watch');
      }
      if (code.contains('FlutterFragmentActivity')) continue;
      code = code
          .replaceAll('io.flutter.embedding.android.FlutterActivity', 'io.flutter.embedding.android.FlutterFragmentActivity')
          .replaceAll(RegExp(r'\bFlutterActivity\b'), 'FlutterFragmentActivity');
      f.writeAsStringSync(code);
      stdout.writeln('✓ ${f.path}: FlutterFragmentActivity (for fingerprint unlock)');
    }
  }
}

void _ios() {
  final plist = File('ios/Runner/Info.plist');
  if (!plist.existsSync()) {
    stderr.writeln('ios/ not found — skipping iOS');
    return;
  }
  var s = plist.readAsStringSync();
  const keys = {
    'NSCameraUsageDescription': 'Take photos to send in chats.',
    'NSPhotoLibraryUsageDescription': 'Choose photos and videos to send in chats.',
    'NSMicrophoneUsageDescription': 'Record voice messages.',
    'NSLocationWhenInUseUsageDescription': 'Share your location in a chat when you choose to.',
    'NSContactsUsageDescription': 'Find friends from your contacts who use the app.',
    'NSFaceIDUsageDescription': 'Unlock the app with Face ID.',
  };
  final add = StringBuffer();
  keys.forEach((k, v) {
    if (!s.contains(k)) add.write('\t<key>$k</key>\n\t<string>$v</string>\n');
  });
  if (!s.contains('CFBundleURLSchemes')) {
    add.write('\t<key>CFBundleURLTypes</key>\n\t<array>\n\t\t<dict>\n\t\t\t<key>CFBundleURLSchemes</key>\n\t\t\t<array><string>hushavia</string></array>\n\t\t</dict>\n\t</array>\n');
  }
  if (!s.contains('UIBackgroundModes')) {
    // keeps the call audio running when the screen locks / the app goes to the background
    add.write('\t<key>UIBackgroundModes</key>\n\t<array>\n\t\t<string>audio</string>\n\t\t<string>remote-notification</string>\n\t</array>\n');
  }
  if (!s.contains('NSAllowsArbitraryLoads')) {
    // Development only (http://). Remove once your server uses https://.
    add.write('\t<key>NSAppTransportSecurity</key>\n\t<dict>\n\t\t<key>NSAllowsArbitraryLoads</key>\n\t\t<true/>\n\t</dict>\n');
  }
  // Name under the icon on the home screen
  s = s.replaceFirstMapped(RegExp(r'(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)'), (m) => '${m[1]}Hushavia${m[2]}');
  if (!s.contains('CFBundleDisplayName')) add.write('\t<key>CFBundleDisplayName</key>\n\t<string>Hushavia</string>\n');
  {
    final i = s.lastIndexOf('</dict>');
    s = s.substring(0, i) + add.toString() + s.substring(i);
    plist.writeAsStringSync(s);
  }
  stdout.writeln('✓ Info.plist: camera, photos, microphone, location, contacts, Face ID');

  final podfile = File('ios/Podfile');
  if (podfile.existsSync()) {
    var p = podfile.readAsStringSync();
    p = p.replaceFirst(RegExp(r"#?\s*platform :ios, '[0-9.]+'"), "platform :ios, '13.0'");
    podfile.writeAsStringSync(p);
    stdout.writeln('✓ Podfile: iOS 13.0');
  }
}

/// Some plugins still compile against an old Android SDK, while current AndroidX
/// libraries require compileSdk 36. Raise every plugin module to 36 (minSdk/targetSdk unchanged).
void _pluginCompileSdk() {
  const marker = 'hushavia-compileSdk';
  final kts = File('android/build.gradle.kts');
  final groovy = File('android/build.gradle');
  if (kts.existsSync()) {
    final s = kts.readAsStringSync();
    if (!s.contains(marker)) {
      kts.writeAsStringSync('''// $marker: plugins compiled against an old SDK break newer AndroidX
subprojects {
    afterEvaluate {
        (extensions.findByName("android") as? com.android.build.gradle.BaseExtension)?.compileSdkVersion(36)
    }
}

$s''');
    }
  } else if (groovy.existsSync()) {
    final s = groovy.readAsStringSync();
    if (!s.contains(marker)) {
      groovy.writeAsStringSync('''// $marker: plugins compiled against an old SDK break newer AndroidX
subprojects {
    afterEvaluate { p ->
        if (p.hasProperty('android')) { p.android.compileSdkVersion 36 }
    }
}

$s''');
    }
  } else {
    return;
  }
  stdout.writeln('✓ android/build.gradle: plugins compile against SDK 36');
}

/// R8 strips plugin classes that are only reached through JNI (e.g. shared_preferences'
/// SharedPreferencesApiRegistrar), which crashes the release app on launch. Keep all code.
/// flutter_local_notifications needs Java 8+ APIs on older Androids (core library desugaring).
void _desugaring() {
  for (final name in ['android/app/build.gradle.kts', 'android/app/build.gradle']) {
    final f = File(name);
    if (!f.existsSync()) continue;
    var s = f.readAsStringSync();
    if (s.contains('desugar_jdk_libs')) return;
    final kts = name.endsWith('.kts');
    final co = s.indexOf(RegExp(r'compileOptions\s*\{'));
    if (co < 0) {
      stderr.writeln('! $name: compileOptions not found — enable desugaring by hand');
      return;
    }
    final brace = s.indexOf('{', co) + 1;
    s = s.substring(0, brace) + (kts ? '\n        isCoreLibraryDesugaringEnabled = true' : '\n        coreLibraryDesugaringEnabled true') + s.substring(brace);
    final dep = kts ? 'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")' : "coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'";
    final d = s.indexOf(RegExp(r'^dependencies\s*\{', multiLine: true));
    if (d >= 0) {
      final b = s.indexOf('{', d) + 1;
      s = s.substring(0, b) + '\n    $dep' + s.substring(b);
    } else {
      s += '\ndependencies {\n    $dep\n}\n';
    }
    f.writeAsStringSync(s);
    stdout.writeln('✓ $name: core library desugaring');
    return;
  }
}

void _noMinify() {
  const marker = 'hushavia-no-minify';
  for (final name in ['android/app/build.gradle.kts', 'android/app/build.gradle']) {
    final f = File(name);
    if (!f.existsSync()) continue;
    var s = f.readAsStringSync();
    if (s.contains(marker)) return;
    final kts = name.endsWith('.kts');
    final bt = s.indexOf('buildTypes');
    final i = bt < 0 ? -1 : s.indexOf(RegExp(r'release\s*\{'), bt);
    if (i < 0) {
      stderr.writeln('! $name: release build type not found — disable minify by hand');
      return;
    }
    final at = s.indexOf('{', i) + 1;
    final add = kts
        ? '\n            // $marker\n            isMinifyEnabled = false\n            isShrinkResources = false'
        : '\n            // $marker\n            minifyEnabled false\n            shrinkResources false';
    s = s.substring(0, at) + add + s.substring(at);
    f.writeAsStringSync(s);
    stdout.writeln('✓ $name: R8 minify/shrink off for release');
    return;
  }
}

/// Hushavia launcher icons (legacy + adaptive + themed), and the launch/splash screen in brand ink.
/// The PNGs come from branding/ (regenerate with: node tool/branding/render.js branding).
void _androidBranding() {
  final res = Directory('android/app/src/main/res');
  final src = Directory('branding/android');
  if (!res.existsSync() || !src.existsSync()) return;
  for (final f in src.listSync(recursive: true).whereType<File>()) {
    final rel = f.path.substring(src.path.length + 1);
    final dst = File('${res.path}/$rel');
    dst.parent.createSync(recursive: true);
    f.copySync(dst.path);
  }
  void write(String rel, String body) {
    final f = File('${res.path}/$rel');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(body);
  }

  const adaptive = '''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_background"/>
    <foreground android:drawable="@drawable/ic_launcher_foreground"/>
    <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>
</adaptive-icon>
''';
  write('drawable/ic_launcher_background.xml', '''<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android">
    <gradient android:angle="315" android:startColor="#8F72FF" android:endColor="#4E2FE0"/>
</shape>
''');
  write('mipmap-anydpi-v26/ic_launcher.xml', adaptive);
  write('mipmap-anydpi-v26/ic_launcher_round.xml', adaptive);
  write('values/hushavia_colors.xml', '''<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="hushavia_ink">#F8F9FC</color>
    <color name="hushavia_window">#F8F9FC</color>
    <color name="hushavia_violet">#6D4AFF</color>
</resources>
''');
  const launch = '''<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/hushavia_ink"/>
    <item><bitmap android:gravity="center" android:src="@drawable/splash_logo"/></item>
</layer-list>
''';
  write('drawable/launch_background.xml', launch);
  write('drawable-v21/launch_background.xml', launch);
  const v31 = '''<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="LaunchTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:forceDarkAllowed">false</item>
        <item name="android:windowSplashScreenBackground">@color/hushavia_ink</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_icon</item>
        <item name="android:windowSplashScreenIconBackgroundColor">@color/hushavia_violet</item>
        <item name="android:windowBackground">@drawable/launch_background</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Black.NoTitleBar">
        <item name="android:windowBackground">@color/hushavia_window</item>
    </style>
</resources>
''';
  write('values-v31/styles.xml', v31);
  // after the splash, the window behind the app (and the system navigation bar) is calm, not brand midnight
  // start-up uses exactly the app's background (light #F8F9FC, dark #191820): the launch screen, the
  // first frame and the chat list follow each other without a flash
  write('values-night-v31/styles.xml', v31);
  write('values-night/hushavia_window.xml',
      '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n    <color name="hushavia_window">#191820</color>\n    <color name="hushavia_ink">#191820</color>\n</resources>\n');
  stdout.writeln('✓ Android: Hushavia launcher icons + splash screen');
}

void _iosBranding() {
  final set = Directory('ios/Runner/Assets.xcassets/AppIcon.appiconset');
  final src = Directory('branding/ios');
  if (!set.existsSync() || !src.existsSync()) return;
  for (final f in set.listSync().whereType<File>()) {
    if (f.path.endsWith('.png')) f.deleteSync();
  }
  final images = <String>[];
  void add(String idiom, double size, int scale) {
    final px = (size * scale).round();
    final name = 'Icon-$px.png';
    final file = File('${src.path}/$name');
    if (!file.existsSync()) return;
    file.copySync('${set.path}/$name');
    final sz = size == size.roundToDouble() ? size.toInt().toString() : size.toString();
    images.add('{"idiom":"$idiom","size":"${sz}x$sz","scale":"${scale}x","filename":"$name"}');
  }

  for (final s in [20.0, 29.0, 40.0, 60.0]) {
    add('iphone', s, 2);
    add('iphone', s, 3);
  }
  for (final s in [20.0, 29.0, 40.0, 76.0]) {
    add('ipad', s, 1);
    add('ipad', s, 2);
  }
  add('ipad', 83.5, 2);
  add('ios-marketing', 1024, 1);
  File('${set.path}/Contents.json').writeAsStringSync('{"images":[${images.join(',')}],"info":{"version":1,"author":"hushavia"}}');
  stdout.writeln('✓ iOS: Hushavia app icon');
}

/// Release signing: when android/key.properties exists (written by CI from the encrypted upload key),
/// sign release builds with it instead of the debug key. Also sets the Play Store application id.
void _releaseSigning() {
  const appId = 'com.hushavia.app';
  for (final name in ['android/app/build.gradle.kts', 'android/app/build.gradle']) {
    final f = File(name);
    if (!f.existsSync()) continue;
    var s = f.readAsStringSync();
    final kts = name.endsWith('.kts');
    s = s.replaceFirst(RegExp(r'applicationId\s*=?\s*"[^"]*"'), kts ? 'applicationId = "$appId"' : 'applicationId "$appId"');
    if (File('android/key.properties').existsSync() && !s.contains('hushavia-release-signing')) {
      final block = kts
          ? '''
    // hushavia-release-signing
    signingConfigs {
        create("release") {
            val props = Properties()
            rootProject.file("key.properties").inputStream().use { props.load(it) }
            keyAlias = props.getProperty("keyAlias")
            keyPassword = props.getProperty("keyPassword")
            storeFile = rootProject.file(props.getProperty("storeFile"))
            storePassword = props.getProperty("storePassword")
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
        }
    }
'''
          : '''
    // hushavia-release-signing
    signingConfigs {
        release {
            def props = new Properties()
            props.load(rootProject.file("key.properties").newInputStream())
            keyAlias props["keyAlias"]
            keyPassword props["keyPassword"]
            storeFile rootProject.file(props["storeFile"])
            storePassword props["storePassword"]
            v1SigningEnabled true
            v2SigningEnabled true
        }
    }
''';
      final i = s.indexOf('buildTypes');
      if (i > 0) s = s.substring(0, i) + block.trimLeft() + '\n    ' + s.substring(i);
      // Kotlin DSL: inside android { } the name "java" means the java extension, so import Properties
      if (kts && !s.contains('import java.util.Properties')) s = 'import java.util.Properties\n' + s;
      s = kts
          ? s.replaceAll('signingConfig = signingConfigs.getByName("debug")', 'signingConfig = signingConfigs.getByName("release")')
          : s.replaceAll('signingConfig signingConfigs.debug', 'signingConfig signingConfigs.release');
      stdout.writeln('✓ $name: release builds signed with the upload key');
    }
    f.writeAsStringSync(s);
    return;
  }
}

/// Push notifications: when android/app/google-services.json exists (CI writes it from the
/// GOOGLE_SERVICES_JSON secret), apply the Google Services Gradle plugin so Firebase works.
void _googleServices() {
  if (!File('android/app/google-services.json').existsSync()) return;
  final settings = File('android/settings.gradle.kts').existsSync() ? File('android/settings.gradle.kts') : File('android/settings.gradle');
  final app = File('android/app/build.gradle.kts').existsSync() ? File('android/app/build.gradle.kts') : File('android/app/build.gradle');
  if (!settings.existsSync() || !app.existsSync()) return;
  final kts = settings.path.endsWith('.kts');
  var s = settings.readAsStringSync();
  if (!s.contains('com.google.gms.google-services')) {
    s = s.replaceFirst(RegExp(r'plugins\s*\{'),
        kts ? 'plugins {\n    id("com.google.gms.google-services") version "4.4.2" apply false' : 'plugins {\n    id "com.google.gms.google-services" version "4.4.2" apply false');
    settings.writeAsStringSync(s);
  }
  var a = app.readAsStringSync();
  if (!a.contains('com.google.gms.google-services')) {
    a = a.replaceFirst(RegExp(r'plugins\s*\{'), kts ? 'plugins {\n    id("com.google.gms.google-services")' : 'plugins {\n    id "com.google.gms.google-services"');
    app.writeAsStringSync(a);
  }
  stdout.writeln('✓ Firebase (push notifications) enabled');
}
