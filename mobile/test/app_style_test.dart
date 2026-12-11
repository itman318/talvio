import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/prefs.dart';
import '../lib/theme/brand.dart';
import '../lib/theme/chat_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Soft Lilac is the default and Original survives a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = AppPrefs();
    await prefs.load();
    expect(prefs.chatAppearance(7).def.id, 'soft_lilac');
    expect(prefs.chatAppearance(7).pattern, 'none');
    prefs.setSoftLilac(false);
    final restored = AppPrefs();
    await restored.load();
    expect(restored.softLilac, isFalse);
    expect(restored.chatAppearance(7).def.id, 'hush');
    expect(Brand.light(softLilac: false), same(Brand.light()));
    expect(Brand.light(softLilac: true).scaffoldBackgroundColor,
        isNot(Brand.light().scaffoldBackgroundColor));
    expect(Brand.dark(softLilac: true).brightness, Brightness.dark);
  });

  test('switching styles preserves saved global and per-chat wallpapers', () async {
    SharedPreferences.setMockInitialValues({
      'chat_look': const ChatAppearance(themeId: 'ocean').toJson(),
      'chat_look_7': const ChatAppearance(themeId: 'teal').toJson(),
    });
    final prefs = AppPrefs();
    await prefs.load();
    for (final soft in [true, false, true]) {
      prefs.setSoftLilac(soft);
      expect(prefs.chatAppearance(8).def.id, 'ocean');
      expect(prefs.chatAppearance(7).def.id, 'teal');
    }
  });
}
