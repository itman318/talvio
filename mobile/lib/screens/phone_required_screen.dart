import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/api_client.dart';
import '../state/auth_state.dart';
import '../theme/brand.dart';
import '../utils/format.dart';

/// (ISO code, name, calling code)
const kPhoneCountries = <(String, String, String)>[
  ('PK', 'Pakistan', '92'), ('AE', 'United Arab Emirates', '971'), ('SA', 'Saudi Arabia', '966'), ('IN', 'India', '91'),
  ('BD', 'Bangladesh', '880'), ('AF', 'Afghanistan', '93'), ('GB', 'United Kingdom', '44'), ('US', 'United States', '1'),
  ('CA', 'Canada', '1'), ('QA', 'Qatar', '974'), ('KW', 'Kuwait', '965'), ('OM', 'Oman', '968'), ('BH', 'Bahrain', '973'),
  ('TR', 'Türkiye', '90'), ('IR', 'Iran', '98'), ('IQ', 'Iraq', '964'), ('EG', 'Egypt', '20'), ('JO', 'Jordan', '962'),
  ('LB', 'Lebanon', '961'), ('MY', 'Malaysia', '60'), ('ID', 'Indonesia', '62'), ('SG', 'Singapore', '65'),
  ('TH', 'Thailand', '66'), ('PH', 'Philippines', '63'), ('VN', 'Vietnam', '84'), ('CN', 'China', '86'), ('HK', 'Hong Kong', '852'),
  ('JP', 'Japan', '81'), ('KR', 'South Korea', '82'), ('AU', 'Australia', '61'), ('NZ', 'New Zealand', '64'), ('DE', 'Germany', '49'),
  ('FR', 'France', '33'), ('IT', 'Italy', '39'), ('ES', 'Spain', '34'), ('PT', 'Portugal', '351'), ('NL', 'Netherlands', '31'),
  ('BE', 'Belgium', '32'), ('CH', 'Switzerland', '41'), ('AT', 'Austria', '43'), ('SE', 'Sweden', '46'), ('NO', 'Norway', '47'),
  ('DK', 'Denmark', '45'), ('FI', 'Finland', '358'), ('IE', 'Ireland', '353'), ('PL', 'Poland', '48'), ('GR', 'Greece', '30'),
  ('RO', 'Romania', '40'), ('UA', 'Ukraine', '380'), ('RU', 'Russia', '7'), ('KZ', 'Kazakhstan', '7'), ('UZ', 'Uzbekistan', '998'),
  ('AZ', 'Azerbaijan', '994'), ('NG', 'Nigeria', '234'), ('KE', 'Kenya', '254'), ('ZA', 'South Africa', '27'), ('MA', 'Morocco', '212'),
  ('DZ', 'Algeria', '213'), ('TN', 'Tunisia', '216'), ('ET', 'Ethiopia', '251'), ('GH', 'Ghana', '233'), ('BR', 'Brazil', '55'),
  ('MX', 'Mexico', '52'), ('AR', 'Argentina', '54'), ('CO', 'Colombia', '57'), ('CL', 'Chile', '56'), ('PE', 'Peru', '51'),
  ('NP', 'Nepal', '977'), ('LK', 'Sri Lanka', '94'), ('MV', 'Maldives', '960'),
];

String _flag(String iso) => String.fromCharCodes(iso.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 65));

/// A phone number is required. SMS codes aren't available yet, so the number is saved as
/// "pending" — the account itself was verified by email — and may be checked by SMS later.
class PhoneRequiredScreen extends StatefulWidget {
  const PhoneRequiredScreen({super.key});

  @override
  State<PhoneRequiredScreen> createState() => _PhoneRequiredScreenState();
}

class _PhoneRequiredScreenState extends State<PhoneRequiredScreen> {
  final _number = TextEditingController();
  (String, String, String) _country = kPhoneCountries.first;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final local = PlatformDispatcher.instance.locale.countryCode;
    _pick(local);
    context.read<AuthState>().detectCountry().then((c) {
      if (mounted && c != null) setState(() => _pick(c));
    });
  }

  void _pick(String? iso) {
    if (iso == null) return;
    for (final c in kPhoneCountries) {
      if (c.$1 == iso.toUpperCase()) {
        _country = c;
        return;
      }
    }
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  String get _e164 {
    var n = _number.text.replaceAll(RegExp(r'\D'), '');
    if (n.startsWith(_country.$3) && n.length > 10) n = n.substring(_country.$3.length); // typed with the code
    n = n.replaceFirst(RegExp(r'^0+'), ''); // 0300… → 300…
    return '+${_country.$3}$n';
  }

  Future<void> _chooseCountry() async {
    final q = ValueNotifier('');
    final picked = await showModalBottomSheet<(String, String, String)>(
      context: context,
      isScrollControlled: true,
      sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.75,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                autofocus: true,
                onChanged: (v) => q.value = v.trim().toLowerCase(),
                decoration: const InputDecoration(hintText: 'Search country', prefixIcon: Icon(Icons.search_rounded)),
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: q,
                builder: (_, s, __) {
                  final list = kPhoneCountries.where((c) => s.isEmpty || c.$2.toLowerCase().contains(s) || '+${c.$3}'.contains(s)).toList();
                  return ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) => ListTile(
                      leading: Text(_flag(list[i].$1), style: const TextStyle(fontSize: 24)),
                      title: Text(list[i].$2),
                      trailing: Text('+${list[i].$3}', style: TextStyle(color: Brand.muted, fontWeight: FontWeight.w600)),
                      onTap: () => Navigator.pop(ctx, list[i]),
                    ),
                  );
                },
              ),
            ),
          ]),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _country = picked);
  }

  Future<void> _continue() async {
    final digits = _number.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 6) {
      showInfo(context, 'Enter your phone number');
      return;
    }
    final phone = _e164;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Is this your number?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${_flag(_country.$1)}  $phone', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 0.3)),
          const SizedBox(height: 12),
          const Text('It can’t be changed until it has been verified.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Edit')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes, continue')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<AuthState>().savePhone(phone);
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your phone number'),
        actions: [TextButton(onPressed: () => context.read<AuthState>().logout(), child: const Text('Log out'))],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Text('Add the phone number you use on this phone.', style: TextStyle(fontSize: 15.5, color: scheme.onSurface)),
          const SizedBox(height: 20),
          InkWell(
            onTap: _busy ? null : _chooseCountry,
            borderRadius: BorderRadius.circular(14),
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'Country'),
              child: Row(children: [
                Text(_flag(_country.$1), style: const TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(child: Text(_country.$2, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                Text('+${_country.$3}', style: TextStyle(color: Brand.muted, fontWeight: FontWeight.w700)),
                const Icon(Icons.expand_more_rounded),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _number,
            enabled: !_busy,
            autofocus: true,
            keyboardType: TextInputType.phone,
            autofillHints: const [AutofillHints.telephoneNumberNational],
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]')), LengthLimitingTextInputFormatter(18)],
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, letterSpacing: 0.5),
            decoration: InputDecoration(
              labelText: 'Phone number',
              hintText: _country.$1 == 'PK' ? '300 1234567' : null,
              prefixText: '+${_country.$3}  ',
            ),
            onSubmitted: (_) => _continue(),
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF2B2616) : const Color(0xFFFFF6E0),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: dark ? const Color(0xFF5A4A1E) : const Color(0xFFF0D9A0)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, size: 20, color: dark ? const Color(0xFFF2C46B) : const Color(0xFF8A5A12)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'SMS verification isn’t available in your country yet, so your account is verified by email.\n\n'
                  'Please enter your real number — Hushavia may ask you to verify it by SMS at any time. '
                  'Your number can’t be changed until it has been verified.',
                  style: TextStyle(fontSize: 13.5, height: 1.45, color: dark ? const Color(0xFFF3E6C4) : const Color(0xFF5C4210)),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 22),
          FilledButton(
            onPressed: _busy ? null : _continue,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            child: _busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Continue'),
          ),
          const SizedBox(height: 12),
          Text('Your number stays private: it isn’t shown on your profile or used to find you until it’s verified.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: Brand.muted)),
        ],
      ),
    );
  }
}
