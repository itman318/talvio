import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/services.dart';
import '../theme/brand.dart';
import '../utils/format.dart';

final _invoiceLink = RegExp(r'^https?://(?:www\.)?hushavia\.com/developers/store/?#pay=([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})$');

/// The invoice id in a bot's checkout link (https://hushavia.com/developers/store/#pay=<id>), or null.
String? invoiceIdFromLink(String link) => _invoiceLink.firstMatch(link.trim())?.group(1);

/// A bot's coin invoice, paid right here in the app: what it is, from which bot, how much, one
/// confirm. (On the web the same link opens the store page.) Returns how it ended: "paid",
/// "cancelled" (closed unpaid), "expired", "refunded" or "failed".
Future<String> showBotInvoice(BuildContext context, String id) async {
  var last = 'cancelled';
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _InvoiceSheet(id: id, onStatus: (s) => last = s),
  );
  return last == 'pending' ? 'cancelled' : last;
}

class _InvoiceSheet extends StatefulWidget {
  const _InvoiceSheet({required this.id, required this.onStatus});
  final String id;
  final ValueChanged<String> onStatus;
  @override
  State<_InvoiceSheet> createState() => _InvoiceSheetState();
}

class _InvoiceSheetState extends State<_InvoiceSheet> {
  Map<String, dynamic>? _r;
  String? _error;
  bool _paying = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = Map<String, dynamic>.from(await context.read<AppServices>().api.get('/bots/invoices/${widget.id}') as Map);
      widget.onStatus('${r['status']}');
      if (mounted) setState(() => _r = r);
    } catch (e) {
      widget.onStatus('failed');
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _pay() async {
    final r = _r!;
    setState(() => _paying = true);
    try {
      final paid = Map<String, dynamic>.from(await context.read<AppServices>().api.post('/bots/invoices/${widget.id}/pay', {'amount': r['amount'], 'confirm': true}) as Map);
      widget.onStatus('${paid['status']}');
      if (mounted) setState(() => _r = paid);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final status = '${r?['status'] ?? ''}';
    final amount = (r?['amount'] as num?)?.toInt() ?? 0;
    Widget line(String a, String b) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Text(a, style: TextStyle(color: Theme.of(context).hintColor)),
            const SizedBox(width: 12),
            Expanded(child: Text(b, textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
        );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: r == null
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Center(child: _error != null ? Text(_error!, textAlign: TextAlign.center) : const CircularProgressIndicator()),
              )
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('${r['title'] ?? 'Order'}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('A bot is asking you to pay in Hushavia Coins', style: TextStyle(color: Theme.of(context).hintColor)),
                const SizedBox(height: 12),
                line('Bot', '@${r['bot'] ?? ''}'),
                if (r['recipient'] != null) line('Paid to', '@${r['recipient']}'),
                line('Order', '${r['reference'] ?? ''}'),
                line('Total', '$amount coins'),
                const SizedBox(height: 14),
                if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: const TextStyle(color: Brand.rose))),
                if (status == 'pending')
                  FilledButton(
                    onPressed: _paying ? null : _pay,
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
                    child: _paying ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)) : Text('Pay $amount coins'),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: (status == 'paid' ? Brand.green : Brand.amber).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      switch (status) {
                        'paid' => '✓ Paid. The bot will confirm your order.',
                        'refunded' => 'Refunded — the coins are back in your balance.',
                        'expired' => 'This invoice expired. Ask the bot for a new one.',
                        _ => status,
                      },
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                const SizedBox(height: 8),
                Text('Coins go to the bot’s developer. Hushavia doesn’t sell this item — ask the bot about the order.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
              ]),
      ),
    );
  }
}
