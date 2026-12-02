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
  // One calm system: read = the brand violet (white on a dark or coloured bubble),
  // sent / delivered = a quiet grey (soft white on dark). No neon colours.
  final color = read
      ? (onDark ? const Color(0xFFFFFFFF) : const Color(0xFF5B45D6))
      : (onDark ? const Color(0x99FFFFFF) : const Color(0xFF8A8FA0));
  return Icon(
    delivered ? Icons.done_all_rounded : Icons.done_rounded,
    size: 19,
    color: color,
    semanticLabel: read ? 'Read' : delivered ? 'Delivered' : 'Sent',
  );
}
