import 'package:chatapp/core/keyboard_watch.dart';
import 'package:chatapp/widgets/emoji_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('emoji height is released on the first keyboard frame', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('hushavia/keyboard');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
    const panel = ValueKey('emoji-panel');
    Widget screen(bool open) => MaterialApp(home: Align(
      alignment: Alignment.bottomCenter,
      child: KeyboardPanelSlot(
        open: open, toKeyboard: !open,
        builder: (h, safe) => const SizedBox.expand(key: panel),
      ),
    ));
    void report(String kind, int h, {int vb = 0}) =>
        KeyboardWatch.simulateInsets({'e': kind, 'h': h, 'nav': 40, 'vb': vb});
    double height() => tester.getSize(find.byType(KeyboardPanelSlot)).height;
    await tester.pumpWidget(screen(true));
    report('end', 0);
    await tester.pumpWidget(screen(false));
    expect(find.byKey(panel), findsNothing);
    report('start', 328);
    report('progress', 184);
    await tester.pump();
    expect(height(), 184);
    report('progress', 328);
    await tester.pump();
    expect(height(), 328);
    report('progress', 328, vb: 40);
    await tester.pump();
    expect(height(), 288);
    report('end', 328, vb: 40);
    await tester.pump();
    expect(height(), 288);
    report('end', 0);
    await tester.pumpWidget(screen(true));
    await tester.pumpWidget(screen(false));
    await tester.pump(const Duration(milliseconds: 125));
    expect(height(), 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a slide is followed by its announced curve, and dropped when it goes another way', () {
    KeyboardWatch.simulateInsets({'e': 'end', 'h': 0, 'nav': 40});
    final linear = List<double>.generate(21, (i) => i / 20);
    KeyboardWatch.simulateInsets({'e': 'start', 'h': 328, 'nav': 40, 'dur': 300.0, 'curve': linear});
    final p = KeyboardWatch.predicted;
    expect(p, isNotNull);
    expect(p!, greaterThan(0)); // a frame ahead of the start
    expect(p, lessThan(60));
    // Android's steps don't match the announced curve: follow the steps instead
    KeyboardWatch.simulateInsets({'e': 'progress', 'h': 300, 'nav': 40});
    expect(KeyboardWatch.predicted, isNull);
    KeyboardWatch.simulateInsets({'e': 'end', 'h': 328, 'nav': 40});
    expect(KeyboardWatch.predicted, isNull);
  });
}
