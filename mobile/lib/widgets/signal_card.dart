import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/chat_store.dart';
import '../theme/brand.dart';
import '../theme/chat_theme.dart';
import '../utils/format.dart';
import 'premium.dart';

const _buy = Color(0xFF17A061);
const _sell = Color(0xFFE0464E);

/// "3692-90" → "3690 – 3692": the entry low to high. The server sends this in summary.entry_text;
/// this copy covers a card that is still on its way.
String signalEntryText(Map<String, dynamic> s) {
  final sum = s['summary'];
  if (sum is Map && sum['entry_text'] is String && (sum['entry_text'] as String).isNotEmpty) return sum['entry_text'] as String;
  final raw = '${s['entry'] ?? ''}'.trim();
  final m = RegExp(r'^([\d.]+)\s*(?:-|–|—|~|/|to)\s*([\d.]+)$', caseSensitive: false).firstMatch(raw);
  if (m == null) return raw;
  var a = m.group(1)!, b = m.group(2)!;
  if (b.length < a.length && !b.contains('.') && !a.substring(a.length - b.length).contains('.')) b = a.substring(0, a.length - b.length) + b;
  final x = double.tryParse(a), y = double.tryParse(b);
  if (x == null || y == null) return raw;
  if (x == y) return a;
  return x < y ? '$a – $b' : '$b – $a';
}

String _signed(num v) => v > 0 ? '+${_n(v)}' : v < 0 ? '−${_n(v.abs())}' : '0';
String _n(num v) => v % 1 == 0 ? v.toInt().toString() : v.toStringAsFixed(v.abs() >= 10 ? 1 : 2).replaceFirst(RegExp(r'\.?0+$'), '');

/// "+250 pips" and "R:R 1:3.6" (or "−1R") from summary.outcome; null when there is no result yet.
(String amount, String? rr, num sign)? signalResult(Object? outcome) {
  if (outcome is! Map) return null;
  final pips = outcome['pips'], points = outcome['points'], rr = outcome['rr'];
  final v = (pips ?? points) as num?;
  if (v == null) return null;
  final amount = '${_signed(v)} ${pips != null ? 'pips' : 'points'}';
  String? ratio;
  if (rr is num && rr > 0) ratio = 'R:R 1:${_n((rr * 10).round() / 10)}';
  if (rr is num && rr < 0) ratio = '−${_n((rr.abs() * 10).round() / 10)}R';
  return (amount, ratio, v);
}

String _when(DateTime t) {
  final now = DateTime.now();
  final today = t.year == now.year && t.month == now.month && t.day == now.day;
  return today ? messageTime(t) : '${shortDate(t)}, ${messageTime(t)}';
}

String _span(Duration d) {
  if (d.inMinutes < 1) return 'under a minute';
  if (d.inHours < 1) return '${d.inMinutes}m';
  if (d.inDays < 1) return d.inMinutes % 60 == 0 ? '${d.inHours}h' : '${d.inHours}h ${d.inMinutes % 60}m';
  return d.inHours % 24 == 0 ? '${d.inDays}d' : '${d.inDays}d ${d.inHours % 24}h';
}

/// A trade signal: Buy / Sell, symbol, entry, stop loss, take profits and what happened to it.
/// The poster (or an admin) taps it to mark a TP / the SL / breakeven / closed / cancelled.
class SignalCard extends StatelessWidget {
  const SignalCard({super.key, required this.message, required this.isMine, required this.chat});
  final Message message;
  final bool isMine;
  final Chat chat;

  static Map<String, dynamic>? of(Message m) {
    final s = m.meta?['signal'];
    return s is Map ? Map<String, dynamic>.from(s) : null;
  }

  @override
  Widget build(BuildContext context) {
    final s = of(message);
    if (s == null) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    // a light-tinted "my" bubble (the default Hushavia look) keeps the normal card; only a strongly
    // coloured bubble gets the glass panel with white text
    final isMine = this.isMine && !softMineOf(context);
    final sell = s['side'] == 'sell';
    final side = sell ? _sell : _buy;
    final tps = (s['tps'] as List? ?? const []).map((t) => Map<String, dynamic>.from(t as Map)).toList();
    final closed = s['status'] == 'closed';
    final summary = s['summary'] is Map ? Map<String, dynamic>.from(s['summary'] as Map) : null;
    final outcome = summary?['outcome'] is Map ? Map<String, dynamic>.from(summary!['outcome'] as Map) : null;
    final result = signalResult(outcome);
    final closedRaw = summary?['closed_at'] ?? (closed ? s['closed_at'] ?? s['updated_at'] : null);
    final closedAt = closedRaw is String ? DateTime.tryParse(closedRaw)?.toLocal() : null;
    // inside my own (coloured) bubble the card is a light glass panel with white text
    final ink = isMine ? Colors.white : dark ? const Color(0xFFF1EEF6) : const Color(0xFF23212B);
    final soft = isMine ? Colors.white.withValues(alpha: 0.72) : dark ? const Color(0xFFA9A4B8) : const Color(0xFF6D6879);
    final store = context.read<ChatStore>();
    // who the server lets update it: the poster, or an admin (in a channel: one who may post);
    // a forwarded copy only shows the original's result
    final canManage = message.id > 0 &&
        message.forwardedFromName == null &&
        (message.senderId == store.myId || (chat.isChannel ? chat.can('post_messages') : chat.isAdmin));

    Widget row(String label, String value, {Widget? mark, bool struck = false, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(width: 74, child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: soft))),
            Expanded(
              child: Text(value,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: color ?? ink,
                    decoration: struck ? TextDecoration.lineThrough : null,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  )),
            ),
            if (mark != null) mark,
          ]),
        );

    final (statusText, statusColor) = switch ((s['status'], s['result'])) {
      ('closed', 'win') => ('Won', _buy),
      ('closed', 'loss') => ('Lost', _sell),
      ('closed', 'be') => ('Breakeven', Brand.amber),
      ('closed', 'cancelled') => ('Cancelled', soft),
      ('running', _) => ('Running', Brand.sky),
      _ => ('Open', Brand.primary),
    };

    return GestureDetector(
      onTap: canManage ? () => _manage(context, s) : null,
      child: Container(
        // fills the bubble (a channel post is wide), but never wider than reads well
        width: double.infinity,
        constraints: const BoxConstraints(maxWidth: 380),
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: isMine ? Colors.white.withValues(alpha: 0.13) : dark ? const Color(0xFF211F2B) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: isMine ? Colors.white.withValues(alpha: 0.25) : side.withValues(alpha: 0.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(color: side, borderRadius: BorderRadius.circular(8)),
              child: Text(sell ? 'SELL' : 'BUY', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12, letterSpacing: 0.6)),
            ),
            const SizedBox(width: 9),
            Expanded(child: Text('${s['symbol']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: ink))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              // on dark cards the chip is lighter and stronger so "Won" / "Lost" stays readable
              decoration: BoxDecoration(color: isMine ? Colors.white.withValues(alpha: 0.22) : statusColor.withValues(alpha: dark ? 0.24 : 0.14), borderRadius: BorderRadius.circular(20)),
              child: Text(statusText,
                  style: TextStyle(color: isMine ? Colors.white : dark ? Color.lerp(statusColor, Colors.white, 0.35) : statusColor, fontWeight: FontWeight.w700, fontSize: 12)),
            ),
          ]),
          const SizedBox(height: 8),
          Divider(height: 1, color: soft.withValues(alpha: 0.2)),
          const SizedBox(height: 6),
          row('Entry', signalEntryText(s)),
          row('Stop loss', s['sl_original'] != null && '${s['sl_original']}' != '${s['sl']}' ? '${s['sl']}  (was ${s['sl_original']})' : '${s['sl']}',
              color: isMine ? const Color(0xFFFFB3B6) : _sell, struck: s['sl_hit'] == true, mark: s['sl_hit'] == true ? const Icon(Icons.cancel_rounded, color: _sell, size: 18) : null),
          for (var i = 0; i < tps.length; i++)
            row('TP${i + 1}', '${tps[i]['price']}',
                color: tps[i]['hit'] == true ? (isMine ? const Color(0xFF9CF2C4) : _buy) : ink,
                mark: tps[i]['hit'] == true ? const Icon(Icons.check_circle_rounded, color: _buy, size: 18) : null),
          if (result != null) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: soft.withValues(alpha: 0.2)),
            const SizedBox(height: 6),
            Row(children: [
              SizedBox(
                width: 74,
                child: Text(outcome?['final'] == true ? 'Result' : 'So far', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: soft)),
              ),
              Expanded(
                child: Text(result.$1,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: result.$3 > 0 ? (isMine ? const Color(0xFF9CF2C4) : _buy) : result.$3 < 0 ? (isMine ? const Color(0xFFFFB3B6) : _sell) : ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )),
              ),
              if (result.$2 != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: (isMine ? Colors.white : ink).withValues(alpha: isMine ? 0.18 : 0.07), borderRadius: BorderRadius.circular(8)),
                  child: Text(result.$2!, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ink, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
            ]),
          ],
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.schedule_rounded, size: 13, color: soft),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                closedAt == null
                    ? 'Opened ${_when(message.createdAt)}'
                    : 'Opened ${_when(message.createdAt)} · Closed ${_when(closedAt)} · ${_span(closedAt.difference(message.createdAt))}',
                style: TextStyle(fontSize: 12, color: soft),
              ),
            ),
          ]),
          if (canManage && !closed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Icon(Icons.touch_app_rounded, size: 14, color: soft),
                const SizedBox(width: 4),
                Text('Tap to mark a target or the stop loss', style: TextStyle(fontSize: 12, color: soft)),
              ]),
            ),
        ]),
      ),
    );
  }

  Future<void> _manage(BuildContext context, Map<String, dynamic> s) async {
    final store = context.read<ChatStore>();
    final tps = (s['tps'] as List? ?? const []).map((t) => Map<String, dynamic>.from(t as Map)).toList();
    final closed = s['status'] == 'closed';
    var announce = true;
    final pick = await showModalBottomSheet<(String, int?)>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('${'${s['side']}'.toUpperCase()} ${s['symbol']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              if (!closed) ...[
                for (var i = 0; i < tps.length; i++)
                  if (tps[i]['hit'] != true)
                    ListTile(
                      leading: const Icon(Icons.check_circle_rounded, color: _buy),
                      title: Text('TP${i + 1} hit'),
                      subtitle: Text('${tps[i]['price']}${i == tps.length - 1 ? ' · closes the signal as a win' : ''}'),
                      onTap: () => Navigator.pop(ctx, ('tp', i)),
                    ),
                ListTile(
                  leading: const Icon(Icons.cancel_rounded, color: _sell),
                  title: const Text('Stop loss hit'),
                  subtitle: Text(tps.any((t) => t['hit'] == true) ? 'Counts as a win — targets were already hit' : '${s['sl']}'),
                  onTap: () => Navigator.pop(ctx, ('sl', null)),
                ),
                ListTile(
                  leading: const Icon(Icons.shield_outlined, color: Brand.sky),
                  title: const Text('Move stop loss'),
                  subtitle: const Text('To entry, into profit, or a new level'),
                  onTap: () => Navigator.pop(ctx, ('edit_sl', null)),
                ),
                ListTile(
                  leading: Icon(Icons.edit_note_rounded, color: Brand.primary),
                  title: const Text('Edit targets'),
                  subtitle: const Text('Targets already hit stay as they are'),
                  onTap: () => Navigator.pop(ctx, ('edit_tps', null)),
                ),
                ListTile(leading: const Icon(Icons.verified_rounded, color: _buy), title: const Text('Closed in profit'), onTap: () => Navigator.pop(ctx, ('close', null))),
                ListTile(leading: Icon(Icons.horizontal_rule_rounded, color: Brand.amber), title: const Text('Closed at breakeven'), onTap: () => Navigator.pop(ctx, ('be', null))),
                ListTile(leading: const Icon(Icons.block_rounded), title: const Text('Cancel signal'), subtitle: const Text('The entry was never reached'), onTap: () => Navigator.pop(ctx, ('cancel', null))),
                SwitchListTile(
                  value: announce,
                  onChanged: (v) => set(() => announce = v),
                  title: const Text('Post an update in the chat'),
                  subtitle: const Text('A short reply to the signal, so everyone gets notified'),
                ),
              ] else
                ListTile(
                  leading: const Icon(Icons.undo_rounded),
                  title: const Text('Reopen signal'),
                  subtitle: const Text('Clears the result if it was marked by mistake'),
                  onTap: () => Navigator.pop(ctx, ('reopen', null)),
                ),
              const SizedBox(height: 8),
            ]),
          ),
        ),
      ),
    );
    if (pick == null || !context.mounted) return;
    Map<String, dynamic>? edit;
    if (pick.$1 == 'edit_sl') edit = await _askStop(context, s);
    if (pick.$1 == 'edit_tps') edit = await _askTargets(context, tps);
    if (pick.$1.startsWith('edit_') && (edit == null || !context.mounted)) return;
    try {
      await store.updateSignal(message, edit != null ? 'edit' : pick.$1, index: pick.$2, announce: announce && pick.$1 != 'reopen', extra: edit);
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}

String _plain(num n) => n == n.roundToDouble() ? n.toInt().toString() : n.toString();

/// New stop loss: typed, or "Move to entry" (the middle of the entry).
Future<Map<String, dynamic>?> _askStop(BuildContext context, Map<String, dynamic> s) async {
  final ctl = TextEditingController(text: '${s['sl'] ?? ''}');
  final sum = s['summary'] is Map ? Map<String, dynamic>.from(s['summary'] as Map) : const <String, dynamic>{};
  final lo = sum['entry_low'], hi = sum['entry_high'];
  final entry = lo is num && hi is num ? _plain((lo + hi) / 2) : null;
  final out = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Move stop loss'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
          decoration: const InputDecoration(labelText: 'Stop loss'),
        ),
        if (entry != null) ...[
          const SizedBox(height: 10),
          ActionChip(avatar: const Icon(Icons.shield_rounded, size: 18), label: Text('Move to entry ($entry)'), onPressed: () => ctl.text = entry),
        ],
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
      ],
    ),
  );
  Future.delayed(const Duration(milliseconds: 500), ctl.dispose);
  if (out == null || out.isEmpty || out == '${s['sl']}') return null;
  return {'sl': out};
}

/// New targets: the ones already hit can't change; up to 6.
Future<Map<String, dynamic>?> _askTargets(BuildContext context, List<Map<String, dynamic>> tps) async {
  final ctls = [for (final t in tps) TextEditingController(text: '${t['price']}')];
  final hit = tps.where((t) => t['hit'] == true).length;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('Edit targets'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < ctls.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: ctls[i],
                  enabled: i >= hit,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  decoration: InputDecoration(labelText: 'TP${i + 1}${i < hit ? ' · hit' : ''}', isDense: true),
                ),
              ),
            if (ctls.length < 6)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(onPressed: () => set(() => ctls.add(TextEditingController())), icon: const Icon(Icons.add_rounded), label: const Text('Add a target')),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    ),
  );
  final list = ctls.map((c) => c.text.trim()).where((t) => t.isNotEmpty).toList();
  Future.delayed(const Duration(milliseconds: 500), () {
    for (final c in ctls) {
      c.dispose();
    }
  });
  if (ok != true || list.isEmpty) return null;
  return {'tps': list};
}

/// The form for a new signal; posts it to [chatId].
Future<void> composeSignal(BuildContext context, int chatId) async {
  final store = context.read<ChatStore>();
  final symbol = TextEditingController(text: 'XAUUSD');
  final entry = TextEditingController();
  final sl = TextEditingController();
  final note = TextEditingController();
  final tps = [TextEditingController(), TextEditingController(), TextEditingController()];
  var side = 'buy';
  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      InputDecoration dec(String label, {String? hint}) => InputDecoration(labelText: label, hintText: hint, isDense: true);
      final numbers = <TextInputFormatter>[FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\- ]'))];
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              const Text('New trade signal', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'buy', label: Text('Buy'), icon: Icon(Icons.trending_up_rounded)),
                  ButtonSegment(value: 'sell', label: Text('Sell'), icon: Icon(Icons.trending_down_rounded)),
                ],
                selected: {side},
                onSelectionChanged: (v) => set(() => side = v.first),
                style: ButtonStyle(
                  backgroundColor: WidgetStateProperty.resolveWith((st) => st.contains(WidgetState.selected) ? (side == 'sell' ? _sell : _buy) : Colors.transparent),
                ),
              ),
              const SizedBox(height: 12),
              TextField(controller: symbol, textCapitalization: TextCapitalization.characters, decoration: dec('Symbol', hint: 'XAUUSD, EURUSD, BTC/USDT')),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: TextField(controller: entry, inputFormatters: numbers, keyboardType: TextInputType.text, decoration: dec('Entry', hint: '3750-3752'))),
                const SizedBox(width: 10),
                Expanded(child: TextField(controller: sl, inputFormatters: numbers, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: dec('Stop loss'))),
              ]),
              const SizedBox(height: 10),
              for (var i = 0; i < tps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(controller: tps[i], inputFormatters: numbers, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: dec('Take profit ${i + 1}')),
                ),
              if (tps.length < 6)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(onPressed: () => set(() => tps.add(TextEditingController())), icon: const Icon(Icons.add_rounded), label: const Text('Add a target')),
                ),
              TextField(controller: note, minLines: 1, maxLines: 4, maxLength: 1024, decoration: dec('Note (optional)', hint: 'Reason, timeframe, risk…')),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () {
                  if (symbol.text.trim().length < 2 || entry.text.trim().isEmpty || sl.text.trim().isEmpty || tps.every((t) => t.text.trim().isEmpty)) {
                    showInfo(ctx, 'Fill in the symbol, entry, stop loss and at least one target');
                    return;
                  }
                  // what the server takes, so the card isn't left behind as "not sent"
                  if (!RegExp(r'^[A-Z0-9./_-]{2,20}$').hasMatch(symbol.text.trim().toUpperCase().replaceAll(' ', ''))) {
                    showInfo(ctx, 'Use a symbol like XAUUSD or BTC/USDT');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('Post signal'),
              ),
            ]),
          ),
        ),
      );
    }),
  );
  if (sent == true) {
    final targets = tps.map((t) => t.text.trim()).where((t) => t.isNotEmpty).toList();
    final card = {'symbol': symbol.text.trim().toUpperCase().replaceAll(' ', ''), 'side': side, 'entry': entry.text.trim(), 'sl': sl.text.trim(), 'tps': targets};
    final shown = {
      ...card,
      'tps': [for (final t in targets) {'price': t, 'hit': false}],
      'status': 'open',
    };
    await store.sendSpecial(chatId, 'signal', {'signal': card}, meta: {'signal': shown}, text: note.text.trim());
  }
  // the sheet is still sliding away with its fields: let go of the controllers after that
  Future.delayed(const Duration(milliseconds: 500), () {
    for (final c in [symbol, entry, sl, note, ...tps]) {
      c.dispose();
    }
  });
}

/// A chat's signal record (win rate), shown on its info page once it has signals.
class SignalStatsTile extends StatefulWidget {
  const SignalStatsTile({super.key, required this.chatId});
  final int chatId;

  @override
  State<SignalStatsTile> createState() => _SignalStatsTileState();
}

class _SignalStatsTileState extends State<SignalStatsTile> {
  late final Future<Object?> _load = context.read<ChatStore>().api.get('/chats/${widget.chatId}/signals').then<Object?>((v) => v).catchError((_) => null);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Object?>(
      future: _load,
      builder: (context, snap) {
        final d = snap.data;
        if (d is! Map || ((d['total'] as num?) ?? 0) == 0) return const SizedBox.shrink();
        final rate = d['win_rate'] as num?;
        final parts = [
          '${d['won']} won',
          '${d['lost']} lost',
          if (((d['breakeven'] as num?) ?? 0) > 0) '${d['breakeven']} breakeven',
          if (((d['open'] as num?) ?? 0) > 0) '${d['open']} open',
        ];
        return SettingsGroup(title: 'Signals', children: [
          SettingsTile(
            icon: Icons.insights_rounded,
            color: _buy,
            title: rate == null ? 'No closed signals yet' : 'Win rate ${rate % 1 == 0 ? rate.toInt() : rate}%',
            subtitle: parts.join(' · '),
            onTap: () => _recent(context, d),
          ),
        ]);
      },
    );
  }

  void _recent(BuildContext context, Map d) {
    final recent = (d['recent'] as List? ?? const []).map((r) => Map<String, dynamic>.from(r as Map)).toList();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Latest closed signals', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          if (recent.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('None yet')),
          for (final r in recent)
            ListTile(
              dense: true,
              leading: Icon(
                switch (r['result']) { 'win' => Icons.check_circle_rounded, 'loss' => Icons.cancel_rounded, 'be' => Icons.horizontal_rule_rounded, _ => Icons.block_rounded },
                color: switch (r['result']) { 'win' => _buy, 'loss' => _sell, 'be' => Brand.amber, _ => Brand.muted },
              ),
              title: Text('${'${r['side']}'.toUpperCase()} ${r['symbol']}'),
              trailing: Text(switch (r['result']) { 'win' => 'Won', 'loss' => 'Lost', 'be' => 'Breakeven', _ => 'Cancelled' }),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }
}

/// A TP / SL / close update posted under a signal: drawn in the card's colours instead of a plain
/// line of text. Tapping it jumps to the signal.
class SignalUpdateView extends StatelessWidget {
  const SignalUpdateView({super.key, required this.data, required this.isMine, this.onTap});
  final Map<String, dynamic> data;
  final bool isMine;
  final VoidCallback? onTap;

  static Map<String, dynamic>? of(Message m) {
    final u = m.meta?['signal_update'];
    return m.type == 'text' && u is Map ? Map<String, dynamic>.from(u) : null;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final mine = isMine && !softMineOf(context);
    final ink = mine ? Colors.white : dark ? const Color(0xFFF1EEF6) : const Color(0xFF23212B);
    final soft = mine ? Colors.white.withValues(alpha: 0.72) : dark ? const Color(0xFFA9A4B8) : const Color(0xFF6D6879);
    final green = mine ? const Color(0xFF9CF2C4) : _buy;
    final red = mine ? const Color(0xFFFFB3B6) : _sell;
    final sell = data['side'] == 'sell';
    final index = data['index'] is num ? (data['index'] as num).toInt() : null;
    final hit = data['hit'] is num ? (data['hit'] as num).toInt() : 0;
    final targets = data['targets'] is num ? (data['targets'] as num).toInt() : 0;
    final price = data['price'] == null ? null : '${data['price']}';
    final event = '${data['event'] ?? ''}';
    // one short title, one colour, one icon per event
    final (IconData icon, Color tone, String title) = switch (event) {
      'tp' => (Icons.check_rounded, green, 'TP${(index ?? 0) + 1} hit'),
      'sl' => (Icons.close_rounded, red, 'Stop loss hit'),
      'sl_after_tp' => (Icons.check_rounded, green, 'Closed in profit'),
      'be' => (Icons.drag_handle_rounded, Brand.amber, 'Breakeven'),
      'close' => (Icons.check_rounded, green, 'Closed in profit'),
      'cancel' => (Icons.block_rounded, soft, 'Cancelled'),
      'sl_moved' => (Icons.shield_rounded, Brand.sky, 'Stop loss moved'),
      'edited' => (Icons.edit_rounded, Brand.primary, 'Targets updated'),
      _ => (Icons.insights_rounded, Brand.primary, 'Updated'),
    };
    final result = signalResult(data['outcome']);
    final showResult = result != null && result.$3 != 0 && event != 'cancel';
    // the targets as a row of steps: filled up to the last one hit
    final showSteps = targets > 1 && (event == 'tp' || event == 'sl_after_tp' || event == 'close' || (event == 'sl' && hit > 0));
    final line = [
      '${data['symbol'] ?? ''}',
      sell ? 'Sell' : 'Buy',
      if (price != null && (event == 'tp' || event == 'sl')) '@ $price',
      if (event == 'sl_moved' && price != null) data['from'] != null ? '${data['from']} → $price' : 'SL $price',
      if (event == 'edited' && data['tps'] is List) (data['tps'] as List).join(' / '),
    ].where((x) => x.isNotEmpty).join(' · ');

    return GestureDetector(
      onTap: onTap,
      child: Container(
        // fills the bubble (a channel post is wide), but never wider than reads well
        width: double.infinity,
        constraints: const BoxConstraints(maxWidth: 380),
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
        decoration: BoxDecoration(
          color: mine ? Colors.white.withValues(alpha: 0.12) : tone.withValues(alpha: dark ? 0.14 : 0.07),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
              child: Icon(icon, color: mine && tone != soft ? const Color(0xFF1E1A33) : Colors.white, size: 18),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: ink))),
                  if (showResult)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: (result.$3 > 0 ? green : red).withValues(alpha: mine ? 0.2 : 0.14), borderRadius: BorderRadius.circular(8)),
                      child: Text(result.$1,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: result.$3 > 0 ? green : red, fontFeatures: const [FontFeature.tabularFigures()])),
                    ),
                ]),
                const SizedBox(height: 2),
                Text(line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: soft, fontFeatures: const [FontFeature.tabularFigures()])),
              ]),
            ),
          ]),
          if (showSteps) ...[
            const SizedBox(height: 9),
            Row(children: [
              for (var k = 0; k < targets; k++) ...[
                if (k > 0) const SizedBox(width: 4),
                Expanded(
                  child: Container(
                    height: 5,
                    decoration: BoxDecoration(color: k < hit ? green : soft.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(4)),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Text(hit >= targets ? 'All targets' : '$hit of $targets', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: hit >= targets ? green : soft)),
            ]),
          ],
        ]),
      ),
    );
  }
}
