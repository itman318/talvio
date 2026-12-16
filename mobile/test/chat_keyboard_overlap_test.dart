import 'package:flutter_test/flutter_test.dart';
import 'package:chatapp/core/chat_keyboard_overlap.dart';

void main() {
  double overlap({
    double? ime = 320,
    double raw = 320,
    double top = 0,
    double surface = 800,
    double flutter = 800,
    double window = 800,
  }) => chatKeyboardOverlap(
    rawInset: raw, flutterHeight: flutter, nativeIme: ime,
    windowHeight: window, surfaceTop: top, surfaceHeight: surface,
  );

  test('full surface reserves the native overlap once', () {
    expect(overlap(raw: 360), 320);
    expect(overlap(raw: 280), 320);
  });
  test('navigation space already outside the surface is not counted again', () {
    expect(overlap(top: 24, surface: 736, flutter: 736), 280);
  });
  test('an already resized surface gets no additional keyboard padding', () {
    expect(overlap(top: 24, surface: 456, flutter: 456), 0);
  });
  test('projects nonmatching surface units and handles typing inset changes', () {
    expect(overlap(surface: 760, flutter: 380), 140);
    expect(overlap(surface: 760, flutter: 380, ime: 340), 150);
  });
  test('floating keyboard, closed keyboard, and missing native geometry', () {
    expect(overlap(ime: 0), 0);
    expect(overlap(ime: null, raw: 177), 177);
    expect(overlap(window: 0, raw: 177), 177);
  });
}
