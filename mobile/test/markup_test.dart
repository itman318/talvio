import 'package:chatapp/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('blocks: text, quote and code are split apart', () {
    final b = markupBlocks('Gold update\n> Entry 3640\n> SL 3634\nAfter\n```\nx = 1\n```\nEnd');
    expect(b.map((x) => x.kind).toList(), ['text', 'quote', 'text', 'code', 'text']);
    expect(b[1].text, 'Entry 3640\nSL 3634');
    expect(b[3].text, 'x = 1');
    expect(b.last.text, 'End');
  });

  test('an unclosed fence stays text', () {
    final b = markupBlocks('```\nnot closed');
    expect(b.length, 1);
    expect(b.first.kind, 'text');
  });

  test('stripFormatting takes off nested marks, links, quotes and fences', () {
    expect(stripFormatting('**_both_** and ++under++'), 'both and under');
    expect(stripFormatting('Join [our channel](https://hushavia.com/@news) now'), 'Join our channel now');
    expect(stripFormatting('> **Entry:** 3640\n> SL 3634'), 'Entry: 3640\nSL 3634');
    expect(stripFormatting('```\ncode\n```'), 'code');
    expect(stripFormatting('a ||secret|| b'), 'a ▒▒▒▒ b');
    expect(stripFormatting('2 > 1 stays'), '2 > 1 stays');
    // plus signs in normal writing are not underline marks
    expect(stripFormatting('C++ and C++ code'), 'C++ and C++ code');
    expect(stripFormatting('a ++ b ++ c'), 'a ++ b ++ c');
  });
}
