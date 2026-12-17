import 'package:flutter_test/flutter_test.dart';
import '../lib/models/models.dart';
import '../lib/state/chat_store.dart';

Message msg(int id) => Message(id: id, chatId: 7, type: 'text', createdAt: DateTime.utc(2026));
int byNewest(Message a, Message b) {
  if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
  if (a.isLocal) return b.createdAt.compareTo(a.createdAt);
  return b.id.compareTo(a.id);
}

void main() {
  test('ordered message insertion cost with identical output', () {
    for (final size in [1000, 5000, 10000]) {
      final oldUs = <int>[];
      final newUs = <int>[];
      final base = List.generate(size, (i) => msg(size - i));
      final incoming = List.generate(200, (i) => msg(size + 1 + i));
      for (var round = 0; round < 8; round++) {
        final old = [...base];
        final fresh = [...base];
        final watch = Stopwatch()..start();
        for (final m in incoming) {
          if (old.any((x) => x.id == m.id)) continue;
          old.add(m);
          old.sort(byNewest);
        }
        watch.stop();
        if (round > 0) oldUs.add(watch.elapsedMicroseconds);
        watch.reset();
        watch.start();
        for (final m in incoming) {
          final slot = ChatStore.benchmarkSlot(fresh,m.id);
          if (slot < fresh.length && fresh[slot].id == m.id) continue;
          fresh.insert(ChatStore.benchmarkSlot(fresh,m.id),m);
        }
        watch.stop();
        if (round > 0) newUs.add(watch.elapsedMicroseconds);
        expect(fresh, orderedEquals(old));
      }
      oldUs.sort();
      newUs.sort();
      print('TIMELINE rows=$size events=200 sort_us=${oldUs[3]} insert_us=${newUs[3]}');
    }
  });
}
