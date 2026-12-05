import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Keeps the button in sync with the device that carries call audio.
class CallAudioOutput extends ChangeNotifier {
  CallAudioOutput({this.readOutput, required this.setSpeaker});

  factory CallAudioOutput.platform() => CallAudioOutput(
        readOutput: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
            ? () => const MethodChannel('hushavia/system').invokeMethod<String>('callAudioOutput')
            : null,
        setSpeaker: Helper.setSpeakerphoneOn,
      );

  final Future<String?> Function()? readOutput;
  final Future<void> Function(bool) setSpeaker;
  String? output;
  bool busy = false;
  bool _reading = false;
  int _generation = 0;

  Future<String?> _read() async {
    try {
      return await readOutput?.call();
    } catch (_) {
      return null;
    }
  }

  Future<void> refresh() async {
    if (readOutput == null || busy || _reading) return;
    final generation = _generation;
    _reading = true;
    final actual = await _read();
    if (generation != _generation) return;
    _reading = false;
    if (actual != output) {
      output = actual;
      notifyListeners();
    }
  }

  Future<String?> switchTo(bool speaker, {bool keepExternal = false}) async {
    if (busy) return null;
    final generation = ++_generation;
    _reading = false;
    busy = true;
    notifyListeners();
    try {
      if (keepExternal && readOutput != null) {
        final actual = await _read();
        if (generation != _generation) return null;
        output = actual;
        if (actual != 'Earpiece' && actual != 'Speaker') return null;
      }
      await setSpeaker(speaker);
      if (generation != _generation) return null;
      if (readOutput == null) {
        output = speaker ? 'Speaker' : null;
        return null;
      }
      // Android may acknowledge the request before the audio device actually changes.
      for (var attempt = 0; attempt < 6; attempt++) {
        final actual = await _read();
        if (generation != _generation) return null;
        output = actual;
        if (actual != null && (actual == 'Speaker') == speaker) return null;
        if (attempt < 5) await Future<void>.delayed(const Duration(milliseconds: 120));
        if (generation != _generation) return null;
      }
      return 'Could not confirm the audio output';
    } catch (_) {
      if (generation != _generation) return null;
      if (readOutput != null) {
        final actual = await _read();
        if (generation != _generation) return null;
        output = actual;
      }
      return 'Could not switch the audio output';
    } finally {
      if (generation == _generation) {
        busy = false;
        notifyListeners();
      }
    }
  }

  void reset() {
    _generation++;
    _reading = false;
    busy = false;
    output = null;
  }
}
