import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/chat_theme.dart';

/// Device-local preferences: appearance, drafts and app lock.
class AppPrefs extends ChangeNotifier {
  SharedPreferences? _p;

  bool softLilac = true;
  ThemeMode themeMode = ThemeMode.system;
  double textScale = 1.0;
  final Map<int, String> _drafts = {};

  bool lockEnabled = false;
  bool biometric = false;
  int lockAfterMinutes = 1; // 0 = immediately
  String? _pinHash;
  /// How many digits the PIN has (4–6), so the lock screen shows that many dots; null for PINs set
  /// before this was saved — learnt at the next unlock.
  int? pinLength;

  /// Auto-download, per network: which kinds ('photos', 'videos', 'files') download by themselves.
  Set<String> autoWifi = {'photos', 'videos', 'files'};
  Set<String> autoMobile = {'photos'};

  /// Data saver (for slow or costly internet): photos/videos only on tap, smaller uploads,
  /// no link-preview pictures, lower call video quality.
  bool dataSaver = false;

  // privacy on this phone
  bool relayCalls = false; // calls always through Hushavia's server: the other person never sees my IP
  bool blockScreenshots = false; // no screenshots / screen recording anywhere in the app
  bool incognitoKeyboard = false; // ask the keyboard not to learn or remember what I type

  // prayer times
  double? prayerLat;
  double? prayerLng;
  String prayerPlace = '';
  int prayerMethod = 0; // CalcMethod index (0 = Karachi)
  bool hanafiAsr = true;
  bool prayerReminders = false;
  bool ramadanReminders = false;
  int hijriAdjust = 0;
  bool? prayerStrip; // next prayer on the chat list (null = on in countries where most people pray)
  bool jummahReminder = false;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    final p = _p!;
    softLilac = p.getBool('soft_lilac') ?? true;
    themeMode = ThemeMode.values[(p.getInt('theme_mode') ?? 0).clamp(0, 2).toInt()];
    textScale = p.getDouble('text_scale') ?? 1.0;
    final drafts = p.getString('drafts');
    if (drafts != null) {
      try {
        (jsonDecode(drafts) as Map).forEach((k, v) => _drafts[int.parse('$k')] = '$v');
      } catch (_) {}
    }
    _pinHash = p.getString('pin_hash');
    pinLength = p.getInt('pin_len');
    lockEnabled = _pinHash != null && (p.getBool('lock_enabled') ?? false);
    biometric = p.getBool('lock_biometric') ?? false;
    lockAfterMinutes = p.getInt('lock_after') ?? 1;
    final w = p.getStringList('auto_wifi');
    final m = p.getStringList('auto_mobile');
    if (w != null) autoWifi = w.toSet();
    if (m != null) autoMobile = m.toSet();
    if (w == null && m == null) {
      // older setting: photos 'always' | 'wifi' | 'never'
      final old = p.getString('auto_photos');
      if (old == 'wifi') autoMobile = {};
      if (old == 'never') {
        autoMobile = {};
        autoWifi = {'videos', 'files'};
      }
    }
    dataSaver = p.getBool('data_saver') ?? false;
    relayCalls = p.getBool('relay_calls') ?? false;
    blockScreenshots = p.getBool('block_screenshots') ?? false;
    incognitoKeyboard = p.getBool('incognito_keyboard') ?? false;
    prayerLat = p.getDouble('prayer_lat');
    prayerLng = p.getDouble('prayer_lng');
    prayerPlace = p.getString('prayer_place') ?? '';
    prayerMethod = p.getInt('prayer_method') ?? 0;
    hanafiAsr = p.getBool('prayer_hanafi') ?? true;
    prayerReminders = p.getBool('prayer_reminders') ?? false;
    ramadanReminders = p.getBool('ramadan_reminders') ?? false;
    hijriAdjust = p.getInt('hijri_adjust') ?? 0;
    prayerStrip = p.getBool('prayer_strip');
    jummahReminder = p.getBool('jummah_reminder') ?? false;
    notifyListeners();
  }

  // ------------------------------------------------------------------ appearance
  void setSoftLilac(bool enabled) {
    if (softLilac == enabled) return;
    softLilac = enabled;
    _p?.setBool('soft_lilac', enabled);
    notifyListeners();
  }

  void setThemeMode(ThemeMode m) {
    themeMode = m;
    _p?.setInt('theme_mode', m.index);
    notifyListeners();
  }

  void setTextScale(double v) {
    textScale = v;
    _p?.setDouble('text_scale', v);
    notifyListeners();
  }

  /// [network] 'wifi' | 'mobile'; [kind] 'photos' | 'videos' | 'files'.
  void setAutoDownload(String network, String kind, bool on) {
    final set = network == 'wifi' ? autoWifi : autoMobile;
    on ? set.add(kind) : set.remove(kind);
    _p?.setStringList(network == 'wifi' ? 'auto_wifi' : 'auto_mobile', set.toList());
    notifyListeners();
  }

  void setPrayerPlace(String name, double lat, double lng) {
    prayerPlace = name;
    prayerLat = lat;
    prayerLng = lng;
    _p?.setString('prayer_place', name);
    _p?.setDouble('prayer_lat', lat);
    _p?.setDouble('prayer_lng', lng);
    notifyListeners();
  }

  void setPrayerOptions({int? method, bool? hanafi, bool? reminders, bool? ramadan, int? hijri, bool? strip, bool? jummah}) {
    if (strip != null) _p?.setBool('prayer_strip', prayerStrip = strip);
    if (jummah != null) _p?.setBool('jummah_reminder', jummahReminder = jummah);
    if (method != null) _p?.setInt('prayer_method', prayerMethod = method);
    if (hanafi != null) _p?.setBool('prayer_hanafi', hanafiAsr = hanafi);
    if (reminders != null) _p?.setBool('prayer_reminders', prayerReminders = reminders);
    if (ramadan != null) _p?.setBool('ramadan_reminders', ramadanReminders = ramadan);
    if (hijri != null) _p?.setInt('hijri_adjust', hijriAdjust = hijri);
    notifyListeners();
  }

  // ------------------------------------------------------------------ chat theme & wallpaper
  /// The look of a chat: its own choice, else the global one, else the default.
  ChatAppearance chatAppearance(int? chatId) {
    if (chatId != null) {
      final own = _p?.getString('chat_look_$chatId');
      if (own != null) return ChatAppearance.fromJson(own);
    }
    final saved = _p?.getString('chat_look');
    if (saved == null && softLilac) return const ChatAppearance(themeId: 'soft_lilac', pattern: 'none');
    return ChatAppearance.fromJson(saved);
  }

  bool hasOwnChatAppearance(int chatId) => _p?.containsKey('chat_look_$chatId') ?? false;

  /// [chatId] null = all chats. [look] null = back to default (or to the global look for one chat).
  void setChatAppearance(int? chatId, ChatAppearance? look) {
    final key = chatId == null ? 'chat_look' : 'chat_look_$chatId';
    if (look == null) {
      _p?.remove(key);
    } else {
      _p?.setString(key, look.toJson());
    }
    notifyListeners();
  }

  void setRelayCalls(bool v) {
    relayCalls = v;
    _p?.setBool('relay_calls', v);
    notifyListeners();
  }

  void setBlockScreenshots(bool v) {
    blockScreenshots = v;
    _p?.setBool('block_screenshots', v);
    notifyListeners();
  }

  void setIncognitoKeyboard(bool v) {
    incognitoKeyboard = v;
    _p?.setBool('incognito_keyboard', v);
    notifyListeners();
  }

  void setDataSaver(bool v) {
    dataSaver = v;
    _p?.setBool('data_saver', v);
    notifyListeners();
  }

  /// Image quality (1-100) and longest side for photos we upload.
  int get uploadQuality => dataSaver ? 60 : 85;
  double get uploadMaxSide => dataSaver ? 1280 : 2560;

  /// Should a photo download by itself right now?
  Future<bool> autoDownloadPhotos() => autoDownload('photos');

  /// Should media of [kind] ('photos' | 'videos' | 'files') download by itself on the current network?
  Future<bool> autoDownload(String kind) async {
    if (dataSaver) return false;
    final onWifi = autoWifi.contains(kind), onMobile = autoMobile.contains(kind);
    if (onWifi && onMobile) return true;
    if (!onWifi && !onMobile) return false;
    try {
      final r = await Connectivity().checkConnectivity();
      final wifi = r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
      return wifi ? onWifi : onMobile;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------ drafts
  String? draft(int chatId) => _drafts[chatId];

  void setDraft(int chatId, String text) {
    final t = text.trim();
    final had = _drafts.containsKey(chatId);
    if (t.isEmpty) {
      _drafts.remove(chatId);
    } else {
      _drafts[chatId] = text;
    }
    _p?.setString('drafts', jsonEncode(_drafts.map((k, v) => MapEntry('$k', v))));
    if (had != _drafts.containsKey(chatId) || t.isNotEmpty) notifyListeners();
  }

  // ------------------------------------------------------------------ app lock
  static String _hash(String pin) => sha256.convert(utf8.encode('chatapp-lock:$pin')).toString();

  bool checkPin(String pin) {
    final ok = _pinHash != null && _hash(pin) == _pinHash;
    if (ok && pinLength != pin.length) {
      pinLength = pin.length;
      _p?.setInt('pin_len', pin.length);
    }
    return ok;
  }

  Future<void> enableLock(String pin) async {
    _pinHash = _hash(pin);
    pinLength = pin.length;
    lockEnabled = true;
    await _p?.setString('pin_hash', _pinHash!);
    await _p?.setInt('pin_len', pin.length);
    await _p?.setBool('lock_enabled', true);
    notifyListeners();
  }

  Future<void> disableLock() async {
    _pinHash = null;
    pinLength = null;
    lockEnabled = false;
    biometric = false;
    await _p?.remove('pin_hash');
    await _p?.remove('pin_len');
    await _p?.setBool('lock_enabled', false);
    await _p?.setBool('lock_biometric', false);
    notifyListeners();
  }

  void setBiometric(bool v) {
    biometric = v;
    _p?.setBool('lock_biometric', v);
    notifyListeners();
  }

  void setLockAfter(int minutes) {
    lockAfterMinutes = minutes;
    _p?.setInt('lock_after', minutes);
    notifyListeners();
  }

  /// Clears device-only data on logout (keeps appearance settings).
  Future<void> clearAccountData() async {
    _drafts.clear();
    await _p?.remove('drafts');
    await disableLock();
  }
}
