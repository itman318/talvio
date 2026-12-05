import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import '../lib/core/call_audio_output.dart';

void main() {
  test('a rejected speaker request keeps the actual earpiece selected', () async {
    final audio = CallAudioOutput(readOutput: () async => 'Earpiece',
        setSpeaker: (_) async => throw StateError('routing unavailable'));
    await audio.refresh();
    expect(await audio.switchTo(true), isNotNull);
    expect(audio.output, 'Earpiece');
    expect(audio.busy, isFalse);
  });

  test('video default respects Bluetooth and refresh follows an unplug', () async {
    var actual = 'Bluetooth';
    var writes = 0;
    final audio = CallAudioOutput(readOutput: () async => actual,
        setSpeaker: (on) async { writes++; actual = on ? 'Speaker' : 'Earpiece'; });
    await audio.switchTo(true, keepExternal: true);
    expect(audio.output, 'Bluetooth');
    expect(writes, 0);
    actual = 'Earpiece';
    await audio.refresh();
    expect(audio.output, 'Earpiece');
    expect(await audio.switchTo(true), isNull);
    expect(audio.output, 'Speaker');
    expect(writes, 1);
  });

  test('an accepted but ignored request does not highlight speaker', () async {
    final audio = CallAudioOutput(readOutput: () async => 'Headset', setSpeaker: (_) async {});
    expect(await audio.switchTo(true), isNotNull);
    expect(audio.output, 'Headset');
  });

  test('a delayed result from a finished call cannot overwrite a new route', () async {
    final write = Completer<void>();
    final audio = CallAudioOutput(readOutput: () async => 'Bluetooth', setSpeaker: (_) => write.future);
    final pending = audio.switchTo(true);
    audio.reset();
    await audio.refresh();
    write.complete();
    await pending;
    expect(audio.output, 'Bluetooth');
    expect(audio.busy, isFalse);
  });
}
