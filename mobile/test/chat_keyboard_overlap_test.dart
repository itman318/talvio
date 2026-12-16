import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chatapp/widgets/emoji_tab.dart';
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
  testWidgets('the chat slot consumes the inset once and restores navigation space', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetViewPadding);
    const composer = ValueKey('composer');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Column(children: [
          const Spacer(),
          const SizedBox(key: composer, height: 48),
          KeyboardPanelSlot(
            open: false,
            toKeyboard: false,
            builder: (height, safe) => const SizedBox(),
          ),
        ]),
      ),
    ));
    await tester.pump();
    final bottom = tester.view.physicalSize.height;
    for (final keyboard in [0.0, 70.0, 280.0, 320.0, 320.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump();
      expect(
        tester.getBottomLeft(find.byKey(composer)).dy,
        closeTo(bottom - (keyboard > 24 ? keyboard : 24), 0.5),
      );
    }
  });
}
