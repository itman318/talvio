import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/prayer_times.dart';
import '../core/prefs.dart';
import '../screens/prayer_screen.dart';
import '../state/auth_state.dart';

/// Countries where most people pray: the strip is on by default there (Settings → Prayer times can change it).
const _muslimCountries = {
  'PK', 'AE', 'SA', 'QA', 'KW', 'OM', 'BH', 'EG', 'JO', 'IQ', 'IR', 'AF', 'BD', 'TR', 'MY', 'ID', 'MA', 'DZ', 'TN', 'LY', 'SD',
  'YE', 'SY', 'AZ', 'UZ', 'TJ', 'TM', 'KG', 'MR', 'SN', 'ML', 'NE', 'TD', 'SO', 'DJ', 'MV', 'BN', 'PS', 'KZ', 'GM', 'GN', 'SL',
};
const _muslimDialCodes = [
  '+92', '+971', '+966', '+974', '+965', '+968', '+973', '+20', '+962', '+964', '+98', '+93', '+880', '+90', '+60', '+62', '+212',
  '+213', '+216', '+218', '+249', '+967', '+963', '+994', '+998', '+992', '+993', '+996', '+222', '+221', '+223', '+227', '+235',
  '+252', '+253', '+960', '+673', '+970',
];

/// Is the strip on? The person's own choice, else on in countries where most people pray.
bool prayerStripOn(AppPrefs prefs, {String? phone}) {
  if (prefs.prayerStrip != null) return prefs.prayerStrip!;
  final cc = PlatformDispatcher.instance.locale.countryCode?.toUpperCase();
  if (cc != null && _muslimCountries.contains(cc)) return true;
  final p = phone ?? '';
  return p.isNotEmpty && _muslimDialCodes.any(p.startsWith);
}

String _hm(DateTime t) => '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';

String _inTime(Duration d) {
  final m = d.inMinutes + (d.inSeconds % 60 > 0 ? 1 : 0);
  if (m < 60) return 'in $m min';
  return 'in ${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
}

/// Top of the chat list: the next prayer (in Ramadan: Iftar / Suhoor). Tap → Prayer times.
class PrayerStrip extends StatefulWidget {
  const PrayerStrip({super.key});

  @override
  State<PrayerStrip> createState() => _PrayerStripState();
}

class _PrayerStripState extends State<PrayerStrip> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _open() => Navigator.push(context, MaterialPageRoute(builder: (_) => const PrayerScreen()));

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPrefs>();
    final me = context.select<AuthState, String?>((a) => a.me?.phone ?? a.me?.pendingPhone);
    if (!prayerStripOn(prefs, phone: me)) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final green = dark ? const Color(0xFF5FD8B0) : const Color(0xFF0B7A5A);
    final bg = dark ? const Color(0xFF15342B) : const Color(0xFFE3F5EE);

    String icon;
    String label;
    String? when;
    if (prefs.prayerLat == null || prefs.prayerLng == null) {
      icon = '🕌';
      label = 'Prayer times — set your city';
    } else {
      final now = DateTime.now();
      final method = CalcMethod.values[prefs.prayerMethod];
      final today = prayerTimes(now, lat: prefs.prayerLat!, lng: prefs.prayerLng!, method: method, hanafiAsr: prefs.hanafiAsr);
      final tomorrow = prayerTimes(now.add(const Duration(days: 1)), lat: prefs.prayerLat!, lng: prefs.prayerLng!, method: method, hanafiAsr: prefs.hanafiAsr);
      final ramadanToday = hijriFor(now, adjustDays: prefs.hijriAdjust).isRamadan;
      final ramadanTomorrow = hijriFor(now.add(const Duration(days: 1)), adjustDays: prefs.hijriAdjust).isRamadan;
      if (ramadanToday && now.isAfter(today.fajr) && now.isBefore(today.maghrib)) {
        icon = '🌙';
        label = 'Iftar ${_hm(today.maghrib)}';
        when = _inTime(today.maghrib.difference(now));
      } else if ((ramadanToday && now.isBefore(today.fajr)) || (ramadanTomorrow && now.isAfter(today.maghrib))) {
        final fajr = now.isBefore(today.fajr) ? today.fajr : tomorrow.fajr;
        icon = '🌙';
        label = 'Suhoor ends ${_hm(fajr)}';
        when = _inTime(fajr.difference(now));
      } else {
        (String, DateTime)? next;
        for (final p in today.prayers) {
          if (p.$2.isAfter(now)) {
            next = p;
            break;
          }
        }
        next ??= ('Fajr', tomorrow.fajr);
        final friday = next.$2.weekday == DateTime.friday && next.$1 == 'Dhuhr';
        icon = '🕌';
        label = '${friday ? 'Friday prayer' : next.$1} ${_hm(next.$2)}';
        when = _inTime(next.$2.difference(now));
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
            child: Row(children: [
              Text(icon, style: const TextStyle(fontSize: 17)),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: label, style: TextStyle(fontWeight: FontWeight.w700, color: green)),
                    if (when != null) TextSpan(text: '  ·  $when', style: TextStyle(color: green.withValues(alpha: 0.85))),
                  ]),
                  style: const TextStyle(fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: green),
            ]),
          ),
        ),
      ),
    );
  }
}
