import 'package:flutter_test/flutter_test.dart';
import '../lib/models/models.dart';
import '../lib/core/voice_playback.dart';
import '../lib/widgets/message_bubble.dart';

MediaInfo audio(String name, {String mime = 'audio/mpeg'}) => MediaInfo(id: 1, kind: 'file', mime: mime, size: 100, name: name, url: '/api/media/1');

void main() {
  test('voice queue follows incoming and outgoing notes in the same conversation', () {
    Message note(int id, int sender, {bool once = false, int chat = 1, int? topic, String type = 'voice', bool played = false}) =>
        Message(id: id, chatId: chat, senderId: sender, type: type, media: audio('note.m4a'), createdAt: DateTime.utc(2026),
            topicId: topic, viewOnce: once, played: played);
    final incoming = note(10, 2);
    final outgoing = note(16, 1, played: true);
    final reply = note(20, 2);
    final messages = [reply, outgoing, note(15, 2, once: true), note(14, 2, topic: 5), note(13, 2, chat: 2),
      note(12, 1, type: 'file'), note(11, 2, type: 'text'), incoming];
    expect(VoicePlayback.nextVoice(incoming, messages), same(outgoing));
    expect(VoicePlayback.nextVoice(outgoing, messages), same(reply));
    expect(VoicePlayback.nextVoice(reply, messages), isNull);
    expect(VoicePlayback.nextVoice(note(1, 2, once: true), messages), isNull);
    expect(VoicePlayback.nextVoice(note(1, 2, type: 'file'), messages), isNull);
  });
  test('audio replies identify the attachment by media metadata', () {
    expect(replyLabel('file', '', media: audio('Track.mp3')), '🎵 Track');
    expect(replyLabel('file', '', media: audio('Track.ogg', mime: 'application/octet-stream')), '🎵 Track');
    expect(replyLabel('file', '', media: audio('7ea5741106f70f74fad123456.mp3')), '🎵 Audio');
    expect(replyLabel('file', '', media: audio('notes.pdf', mime: 'application/pdf')), '📄 File');
    expect(replyLabel('file', '', deleted: true, media: audio('Track.mp3')), 'Deleted message');
  });
}
