import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/widgets/chat_composer_spacing.dart';
import '../lib/widgets/emoji_tab.dart';

void main() {
  testWidgets('history stays still as the composer grows and shrinks', (tester) async {
    final controller = ScrollController();
    final gap = ValueNotifier<double>(60);
    addTearDown(controller.dispose);
    addTearDown(gap.dispose);

    await tester.pumpWidget(MaterialApp(
      home: CustomScrollView(
        controller: controller,
        reverse: true,
        slivers: [
          ValueListenableBuilder<double>(
            valueListenable: gap,
            builder: (context, height, child) =>
                ChatComposerSpacing(child: SizedBox(height: height)),
          ),
          SliverFixedExtentList(
            itemExtent: 50,
            delegate: SliverChildBuilderDelegate(
              (_, i) => Text('Message $i'),
              childCount: 80,
            ),
          ),
        ],
      ),
    ));
    controller.jumpTo(500);
    await tester.pump();
    final anchor = find.text('Message 12');
    final original = tester.getTopLeft(anchor).dy;

    gap.value = 98;
    await tester.pump();
    expect(tester.getTopLeft(anchor).dy, closeTo(original, 0.1));
    expect(controller.offset, closeTo(538, 0.1));

    gap.value = 60;
    await tester.pump();
    expect(tester.getTopLeft(anchor).dy, closeTo(original, 0.1));
    expect(controller.offset, closeTo(500, 0.1));

    controller.jumpTo(0);
    await tester.pump();
    final newest = find.text('Message 0');
    final newestY = tester.getTopLeft(newest).dy;
    gap.value = 98;
    await tester.pump();
    expect(tester.getTopLeft(newest).dy, closeTo(newestY - 38, 0.1));
    expect(controller.offset, 0);
  });

  testWidgets('composer follows only the real insets when opening a differently sized keyboard', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const composer = ValueKey('composer');
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetViewPadding);
    tester.view.viewPadding = FakeViewPadding(bottom: 24 * tester.view.devicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        resizeToAvoidBottomInset: true,
        body: Align(
          alignment: Alignment.bottomCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(key: composer, height: 50),
              KeyboardPanelSlot(
                open: false,
                toKeyboard: false,
                builder: (height, bottomSafe) => throw StateError('Emoji panel is closed'),
              ),
            ],
          ),
        ),
      ),
    ));

    final baseline = tester.getBottomLeft(find.byKey(composer)).dy;
    for (final inset in [320.0, 0.0, 8.0, 80.0, 170.0, 260.0, 235.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * tester.view.devicePixelRatio);
      await tester.pump();
      expect(tester.getBottomLeft(find.byKey(composer)).dy, closeTo(baseline - (inset > 24 ? inset - 24 : 0), 0.1));
    }
  });
}
