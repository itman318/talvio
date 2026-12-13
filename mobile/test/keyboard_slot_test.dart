import 'package:chatapp/widgets/emoji_tab.dart';
import 'package:chatapp/widgets/premium.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _newest = ValueKey('newest');
const _composer = ValueKey('composer');

/// The chat screen's arrangement: a reversed message list under a floating message bar whose
/// measured height pads the list, and the space under the bar (KeyboardPanelSlot) either below the
/// chat (now) or inside the measured bar (before).
Widget _chat({required bool slotBelow, required ValueNotifier<double> bottomN}) {
  final composer = Container(key: _composer, height: 56, color: Colors.white);
  final slot = KeyboardPanelSlot(open: false, toKeyboard: false, builder: (h, _) => SizedBox(height: h));
  return MaterialApp(
    home: Scaffold(
      body: Column(children: [
        Expanded(
          child: Stack(children: [
            Positioned.fill(
              child: CustomScrollView(reverse: true, slivers: [
                ValueListenableBuilder<double>(
                  valueListenable: bottomN,
                  builder: (_, b, __) => SliverToBoxAdapter(child: SizedBox(height: b + 6)),
                ),
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => Container(key: i == 0 ? _newest : null, height: 40, margin: const EdgeInsets.all(2), color: Colors.blue),
                    childCount: 40,
                  ),
                ),
              ]),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MeasureHeight(
                onHeight: (h) {
                  if ((h - bottomN.value).abs() > 0.5) bottomN.value = h;
                },
                child: slotBelow ? composer : Column(mainAxisSize: MainAxisSize.min, children: [composer, slot]),
              ),
            ),
          ]),
        ),
        if (slotBelow) slot,
      ]),
    ),
  );
}

/// The keyboard slides up and down frame by frame; returns how far the gap between the newest
/// message and the message box moved away from its resting size on any frame.
Future<double> _slide(WidgetTester tester, {required bool slotBelow}) async {
  final bottomN = ValueNotifier<double>(72);
  tester.view.viewInsets = const FakeViewPadding(bottom: 0);
  await tester.pumpWidget(_chat(slotBelow: slotBelow, bottomN: bottomN));
  await tester.pumpAndSettle();
  double gap() => tester.getRect(find.byKey(_composer)).top - tester.getRect(find.byKey(_newest)).bottom;
  final rest = gap();
  var worst = 0.0;
  final frames = [for (var i = 1; i <= 12; i++) i * 25.0, for (var i = 11; i >= 0; i--) i * 25.0];
  for (final kb in frames) {
    tester.view.viewInsets = FakeViewPadding(bottom: kb * tester.view.devicePixelRatio);
    await tester.pump(const Duration(milliseconds: 16));
    final d = (gap() - rest).abs();
    if (d > worst) worst = d;
  }
  return worst;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('messages stay glued to the message box while the keyboard slides', (tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    tester.view.viewPadding = const FakeViewPadding(bottom: 48 * 2); // the phone's own bottom bar
    addTearDown(tester.view.reset);

    final before = await _slide(tester, slotBelow: false);
    final now = await _slide(tester, slotBelow: true);
    // ignore: avoid_print
    print('largest shake while the keyboard slides: slot in the bar ${before.toStringAsFixed(1)} px, slot below ${now.toStringAsFixed(1)} px');
    expect(now, lessThan(0.5));
  });

  testWidgets('the box jumps ahead of the keyboard only on phones that move the app at the end', (tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    tester.view.viewPadding = const FakeViewPadding(bottom: 24 * 2);
    addTearDown(tester.view.reset);
    const dpr = 2.0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Column(children: [
          const Expanded(child: SizedBox()),
          KeyboardPanelSlot(key: const ValueKey('slot'), open: false, toKeyboard: false, builder: (h, _) => SizedBox(height: h)),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    double slot() => tester.getSize(find.byKey(const ValueKey('slot'))).height;
    Future<void> kb(double h) async {
      tester.view.viewInsets = FakeViewPadding(bottom: h * dpr);
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(slot(), 24); // idle: clear of the phone's bottom bar

    // a phone that slides the app along with the keyboard
    for (var h = 30.0; h <= 300; h += 30) {
      await kb(h);
    }
    for (var h = 270.0; h >= 0; h -= 30) {
      await kb(h);
    }
    KeyboardPanelSlot.expectKeyboard();
    await tester.pump();
    expect(slot(), 24, reason: 'no early jump where the box already follows the keyboard');
    await tester.pump(const Duration(seconds: 1));

    // a phone that moves the app only once the keyboard is fully up
    await kb(300);
    await kb(0);
    KeyboardPanelSlot.expectKeyboard();
    await tester.pump();
    expect(slot(), 300, reason: 'the box goes up ahead of the keyboard');
    await kb(290); // the keyboard came up a little shorter than last time
    expect(slot(), 0, reason: 'the kept space is let go in the frame the keyboard arrives');
    await kb(0);
    await tester.pump(const Duration(seconds: 1));
    expect(slot(), 24);
  });
}
