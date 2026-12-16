import 'dart:async';
import 'dart:ui' show FlutterView;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:chatapp/core/keyboard_watch.dart';
import 'package:chatapp/widgets/emoji_tab.dart';

void main() => runApp(const MaterialApp(home: Probe()));

class Probe extends StatefulWidget {
  const Probe({super.key});
  @override
  State<Probe> createState() => _ProbeState();
}

class _ProbeState extends State<Probe> {
  final composer = GlobalKey();
  final field = FocusNode();
  Timer? timer;
  Timer? openTimer;
  @override
  void initState() {
    super.initState();
    KeyboardWatch.start();
    openTimer = Timer(const Duration(seconds: 3), () async {
      if (!mounted) return;
      field.requestFocus();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (mounted) await SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    });
    timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      final box = composer.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final FlutterView v = View.of(context);
      final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
      debugPrint('IME_PROBE focus=${field.hasFocus} composerBottom=$bottom '
          'raw=${v.viewInsets.bottom / v.devicePixelRatio} '
          'viewHeight=${v.physicalSize.height / v.devicePixelRatio} '
          'safe=${v.viewPadding.bottom / v.devicePixelRatio} '
          'native=${KeyboardWatch.chatIme} '
          'nativeView=${KeyboardWatch.viewTop},${KeyboardWatch.viewH},${KeyboardWatch.screenH}');
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    openTimer?.cancel();
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: false,
    body: Column(children: [
      const Expanded(child: Center(child: Text('Hushavia keyboard geometry probe'))),
      ColoredBox(
        key: composer,
        color: Colors.white,
        child: TextField(focusNode: field, decoration: const InputDecoration(hintText: 'Probe')),
      ),
      KeyboardPanelSlot(open: false, toKeyboard: false, builder: (height, safe) => const SizedBox()),
    ]),
  );
}
