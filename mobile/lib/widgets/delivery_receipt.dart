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
  final color = read
      ? (onDark ? const Color(0xFF7DFFFF) : const Color(0xFF0075D9))
      : (onDark ? const Color(0xFFFFFFFF) : const Color(0xFF626775));
  return Icon(
    delivered ? Icons.done_all_rounded : Icons.done_rounded,
    size: 22,
    color: color,
    semanticLabel: read ? 'Read' : delivered ? 'Delivered' : 'Sent',
  );
}
