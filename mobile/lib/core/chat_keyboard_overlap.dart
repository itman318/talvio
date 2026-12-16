import 'dart:math' as math;

/// The part of the Flutter surface covered by a docked keyboard. Android
/// reports in window coordinates; the chat lays out in Flutter coordinates.
double chatKeyboardOverlap({
  required double rawInset,
  required double flutterHeight,
  required double? nativeIme,
  required double windowHeight,
  required double surfaceTop,
  required double surfaceHeight,
}) {
  if (nativeIme == null || windowHeight <= 0 || surfaceHeight <= 0 || flutterHeight <= 0) {
    return rawInset;
  }
  if (nativeIme <= 0) return 0;
  final keyboardTop = windowHeight - nativeIme;
  final surfaceBottom = surfaceTop + surfaceHeight;
  final covered = math.max(0.0, surfaceBottom - keyboardTop);
  return (covered * flutterHeight / surfaceHeight).clamp(0.0, flutterHeight).toDouble();
}
