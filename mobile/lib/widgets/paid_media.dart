import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/chat_store.dart';
import '../theme/brand.dart';
import '../utils/format.dart';

/// A bot's paid photo or video that I haven't paid for: a blurred preview and "Unlock for N coins".
class PaidMediaLocked extends StatefulWidget {
  const PaidMediaLocked({super.key, required this.message});
  final Message message;

  @override
  State<PaidMediaLocked> createState() => _PaidMediaLockedState();
}

class _PaidMediaLockedState extends State<PaidMediaLocked> {
  bool _busy = false;

  Map<String, dynamic> get _preview => Map<String, dynamic>.from((widget.message.paid?['preview'] as Map?) ?? const {});

  Uint8List? get _thumb {
    final t = _preview['thumb'];
    if (t is! String || t.isEmpty) return null;
    try {
      return base64Decode(t);
    } catch (_) {
      return null;
    }
  }

  Future<void> _unlock() async {
    final m = widget.message;
    final price = m.paidPrice;
    final what = _preview['kind'] == 'video' ? 'video' : 'photo';
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Unlock this $what?'),
        content: Text('You pay $price coin${price == 1 ? '' : 's'} to ${m.sender?.name ?? 'the bot'}. It stays unlocked for you.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text('Pay $price 🪙')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<ChatStore>().unlockPaid(m);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    final w = (p['width'] as num?)?.toDouble() ?? 0;
    final h = (p['height'] as num?)?.toDouble() ?? 0;
    final ratio = w > 0 && h > 0 ? (w / h).clamp(0.6, 1.8) : 1.0;
    final thumb = _thumb;
    final video = p['kind'] == 'video';
    final price = widget.message.paidPrice;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 240,
        child: AspectRatio(
          aspectRatio: ratio.toDouble(),
          child: Stack(fit: StackFit.expand, children: [
            if (thumb != null)
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18, tileMode: TileMode.decal),
                child: Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true),
              )
            else
              const DecoratedBox(decoration: BoxDecoration(gradient: Brand.aurora)),
            Container(color: Colors.black.withValues(alpha: 0.28)),
            Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.lock_rounded, color: Colors.white, size: 30),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black87, visualDensity: VisualDensity.compact),
                  onPressed: _busy ? null : _unlock,
                  icon: _busy
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(video ? Icons.play_arrow_rounded : Icons.photo_rounded, size: 18),
                  label: Text('Unlock for $price 🪙', style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
