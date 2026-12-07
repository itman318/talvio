import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tasbeeh counter: tap anywhere on the big circle to count; a gentle buzz at the target, a strong one at each round.
class TasbeehScreen extends StatefulWidget {
  const TasbeehScreen({super.key});

  @override
  State<TasbeehScreen> createState() => _TasbeehScreenState();
}

const _dhikr = <(String, String, int, String)>[
  ('سُبْحَانَ ٱللَّٰهِ', 'SubhanAllah', 33, 'Glory be to God'),
  ('ٱلْحَمْدُ لِلَّٰهِ', 'Alhamdulillah', 33, 'Praise be to God'),
  ('ٱللَّٰهُ أَكْبَرُ', 'Allahu Akbar', 34, 'God is greatest'),
  ('لَا إِلَٰهَ إِلَّا ٱللَّٰهُ', 'La ilaha illallah', 100, 'There is no god but God'),
  ('أَسْتَغْفِرُ ٱللَّٰهَ', 'Astaghfirullah', 100, 'I seek God’s forgiveness'),
  ('ٱللَّٰهُمَّ صَلِّ عَلَىٰ مُحَمَّدٍ', 'Durood', 100, 'Blessings upon the Prophet'),
];

class _TasbeehScreenState extends State<TasbeehScreen> {
  int _pick = 0;
  int _count = 0;
  int _rounds = 0;
  int _total = 0;
  SharedPreferences? _p;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _p = p;
        _pick = (p.getInt('tasbeeh_pick') ?? 0).clamp(0, _dhikr.length - 1);
        _count = p.getInt('tasbeeh_count') ?? 0;
        _rounds = p.getInt('tasbeeh_rounds') ?? 0;
        _total = p.getInt('tasbeeh_total_${_dhikr[_pick].$2}') ?? 0;
      });
    });
  }

  void _save() {
    _p?.setInt('tasbeeh_pick', _pick);
    _p?.setInt('tasbeeh_count', _count);
    _p?.setInt('tasbeeh_rounds', _rounds);
    _p?.setInt('tasbeeh_total_${_dhikr[_pick].$2}', _total);
  }

  void _tap() {
    final target = _dhikr[_pick].$3;
    setState(() {
      _count++;
      _total++;
      if (_count >= target) {
        _count = 0;
        _rounds++;
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.selectionClick();
      }
    });
    _save();
  }

  void _reset() {
    setState(() {
      _count = 0;
      _rounds = 0;
    });
    _save();
  }

  void _choose(int i) {
    setState(() {
      _pick = i;
      _count = 0;
      _rounds = 0;
      _total = _p?.getInt('tasbeeh_total_${_dhikr[i].$2}') ?? 0;
    });
    _save();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final green = dark ? const Color(0xFF5FD8B0) : const Color(0xFF0B7A5A);
    final d = _dhikr[_pick];
    final progress = _count / d.$3;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tasbeeh'),
        actions: [IconButton(tooltip: 'Start again', onPressed: _reset, icon: const Icon(Icons.restart_alt_rounded))],
      ),
      body: SafeArea(
        child: Column(children: [
          SizedBox(
            height: 48,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _dhikr.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => ChoiceChip(label: Text(_dhikr[i].$4), selected: i == _pick, onSelected: (_) => _choose(i)),
            ),
          ),
          const SizedBox(height: 24),
          Text(d.$1, textDirection: TextDirection.rtl, style: TextStyle(fontSize: 32, color: green, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('${d.$4} · ${d.$3} times', style: TextStyle(color: Theme.of(context).hintColor)),
          Expanded(
            child: Center(
              child: GestureDetector(
                onTap: _tap,
                child: SizedBox(
                  width: 250,
                  height: 250,
                  child: Stack(alignment: Alignment.center, children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 10,
                        strokeCap: StrokeCap.round,
                        color: green,
                        backgroundColor: green.withValues(alpha: 0.15),
                      ),
                    ),
                    Container(
                      width: 210,
                      height: 210,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: green.withValues(alpha: dark ? 0.18 : 0.10)),
                      alignment: Alignment.center,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('$_count', style: TextStyle(fontSize: 64, fontWeight: FontWeight.w800, color: green)),
                        Text('Tap to count', style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13)),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _stat('Rounds', '$_rounds'),
              _stat('All time', '$_total'),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _stat(String label, String value) => Column(children: [
        Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
        Text(label, style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12.5)),
      ]);
}
