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
      ? (onDark ? const Color(0xFFE2D2FF) : const Color(0xFF5934A0))
      : (onDark ? const Color(0xFFF5F4F7) : const Color(0xFF514E5A));
  return Icon(
    delivered ? Icons.done_all_rounded : Icons.done_rounded,
    size: 20,
    color: color,
    semanticLabel: read ? 'Read' : delivered ? 'Delivered' : 'Sent',
  );
}
