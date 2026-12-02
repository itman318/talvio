import 'package:flutter/material.dart';

/// A read receipt can arrive before the delivery watermark catches up.
Icon deliveryReceipt({
  required int messageId,
  required int deliveredUpTo,
  required int readUpTo,
  required bool onDark,
}) {
  final read = messageId <= readUpTo;
  final delivered = read || messageId <= deliveredUpTo;
  // Seen must be obvious at a glance: seen = a strong colour (brand violet on light, brand mint on a dark or
  // coloured bubble); sent / delivered = a quiet grey that clearly isn't "seen".
  final color = read
      ? (onDark ? const Color(0xFF7CF2CF) : const Color(0xFF4F35E0))
      : (onDark ? const Color(0x8CFFFFFF) : const Color(0xFF9DA2B0));
  return Icon(
    delivered ? Icons.done_all_rounded : Icons.done_rounded,
    size: 19,
    color: color,
    semanticLabel: read ? 'Read' : delivered ? 'Delivered' : 'Sent',
  );
}
