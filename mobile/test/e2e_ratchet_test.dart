import 'dart:convert';

import 'package:chatapp/core/e2e.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two sides of one secret chat, ready to talk.
Future<(RatchetState, RatchetState)> _pair() async {
  final (aPriv, aPub) = await E2E.newKeyPair();
  final (bPriv, bPub) = await E2E.newKeyPair();
  final ka = await E2E.derive(chatId: 7, isInitiator: true, myPrivate: aPriv, myPublic: aPub, theirPublic: bPub);
  final kb = await E2E.derive(chatId: 7, isInitiator: false, myPrivate: bPriv, myPublic: bPub, theirPublic: aPub);
  final a = RatchetState(chatId: 7, isInitiator: true, myPrivate: aPriv, myPublic: aPub, theirPublic: bPub, sendChain: ka.sendChain, recvChain: ka.recvChain);
  final b = RatchetState(chatId: 7, isInitiator: false, myPrivate: bPriv, myPublic: bPub, theirPublic: aPub, sendChain: kb.sendChain, recvChain: kb.recvChain);
  return (a, b);
}

String _forged(int n) => base64Encode(utf8.encode(jsonEncode({
      'v': 1,
      'n': n,
      'iv': base64Encode(E2E.randomBytes(12)),
      'ct': base64Encode(E2E.randomBytes(40)),
    })));

String _tampered(String ciphertext) {
  final env = jsonDecode(utf8.decode(base64Decode(ciphertext))) as Map<String, dynamic>;
  final ct = base64Decode(env['ct'] as String);
  ct[0] ^= 0xff;
  env['ct'] = base64Encode(ct);
  return base64Encode(utf8.encode(jsonEncode(env)));
}

void main() {
  test('a forged message with a high counter does not break the chat', () async {
    final (a, b) = await _pair();
    final m0 = await E2E.encrypt(a, {'t': 'one'});
    final m1 = await E2E.encrypt(a, {'t': 'two'});

    await expectLater(E2E.decrypt(b, _forged(900)), throwsA(anything));
    expect(b.recvN, 0);
    expect(b.skipped, isEmpty);

    expect((await E2E.decrypt(b, m0))!['t'], 'one');
    expect((await E2E.decrypt(b, m1))!['t'], 'two');
    expect(b.recvN, 2);
  });

  test('a damaged copy of a delayed message leaves its saved key in place', () async {
    final (a, b) = await _pair();
    final m0 = await E2E.encrypt(a, {'t': 'first'});
    final m1 = await E2E.encrypt(a, {'t': 'second'});

    expect((await E2E.decrypt(b, m1))!['t'], 'second'); // arrives first, m0's key is kept
    await expectLater(E2E.decrypt(b, _tampered(m0)), throwsA(anything));
    expect((await E2E.decrypt(b, m0))!['t'], 'first');
    expect(await E2E.decrypt(b, m0), isNull); // a repeat is ignored
  });

  test('the key check shows 8 emoji, the same on both phones', () async {
    final (a, b) = await _pair();
    final ka = await E2E.derive(chatId: 7, isInitiator: true, myPrivate: a.myPrivate, myPublic: a.myPublic, theirPublic: b.myPublic);
    final kb = await E2E.derive(chatId: 7, isInitiator: false, myPrivate: b.myPrivate, myPublic: b.myPublic, theirPublic: a.myPublic);
    expect(E2E.fingerprintEmoji(ka.fingerprint), hasLength(8));
    expect(E2E.fingerprintEmoji(ka.fingerprint), E2E.fingerprintEmoji(kb.fingerprint));
  });
}
