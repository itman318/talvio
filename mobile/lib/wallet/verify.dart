import 'evm.dart';
import 'tron_api.dart';
import 'tron_crypto.dart';
import 'solana.dart';
import 'utxo.dart';

/// [unknownToken]: the transfer is real but the token isn't one we know — anyone can make a token
/// called "USDT". [testnet]: real, but on a test network (free test coins, not money).
/// [oldTransfer]: a real transfer, but made before this invoice — it can't be what paid it.
enum CardCheck { checking, confirmed, pending, failed, mismatch, unknownToken, testnet, oldTransfer }

/// A "Sent 5 USDT" card in a chat is only what the sender's phone CLAIMS. This looks the transaction
/// up on the network and says whether it really moved that amount of that coin to that address.
class CryptoVerify {
  CryptoVerify._();
  static final Map<String, (CardCheck, DateTime)> _cache = {};

  static Future<CardCheck> check(Map<String, dynamic> c) async {
    final tx = '${c['tx'] ?? ''}';
    if (tx.isEmpty) return CardCheck.mismatch;
    // the answer belongs to the WHOLE card: the same real transaction id with another amount or
    // receiver is a different (fake) card and is checked on its own
    final key = '${c['network']}|$tx|${c['to']}|${c['amount']}|${c['contract'] ?? ''}|${c['symbol']}|${c['testnet'] == true}|${c['_after'] ?? ''}'.toLowerCase();
    final hit = _cache[key];
    // final answers are kept; "pending" is asked again after 20 seconds
    if (hit != null && (hit.$1 != CardCheck.pending || DateTime.now().difference(hit.$2) < const Duration(seconds: 20))) return hit.$1;
    CardCheck r;
    try {
      final u = UtxoChain.byId('${c['network']}');
      r = '${c['network']}' == 'tron'
          ? await _tron(c, tx)
          : '${c['network']}' == 'sol'
          ? await _sol(c, tx)
          : u != null
              ? await _utxo(u, c, tx)
              : await _evm(c, tx);
      // the name on the card must be the real one: a network's own coin, or a token we know
      if (r == CardCheck.confirmed || r == CardCheck.pending) {
        final name = nameCheck(c);
        if (name != null) r = name;
      }
      // an invoice is paid only by a transfer made after it was sent
      final after = int.tryParse('${c['_after'] ?? ''}');
      if (r == CardCheck.confirmed && after != null) {
        final at = await _txTime(c, tx);
        if (at != null && at.millisecondsSinceEpoch < after - 10 * 60 * 1000) r = CardCheck.oldTransfer;
      }
      if (r == CardCheck.confirmed && c['testnet'] == true) r = CardCheck.testnet;
    } catch (_) {
      r = CardCheck.pending; // network not reachable right now
    }
    _cache[key] = (r, DateTime.now());
    return r;
  }

  static const _native = {
    'tron': 'TRX', 'eth': 'ETH', 'bsc': 'BNB', 'polygon': 'POL', 'arbitrum': 'ETH', 'base': 'ETH', 'avalanche': 'AVAX',
    'btc': 'BTC', 'ltc': 'LTC', 'doge': 'DOGE', 'sol': 'SOL',
  };

  /// Null when the card's coin name is right; otherwise why not (works without the network).
  static CardCheck? nameCheck(Map c) {
    final network = '${c['network']}';
    final contract = '${c['contract'] ?? ''}';
    final symbol = '${c['symbol']}';
    if (contract.isEmpty) return _native[network] == null || _native[network] == symbol ? null : CardCheck.mismatch;
    if (network == 'tron') {
      final usdt = c['testnet'] == true ? TronNet.nile.usdt : TronNet.main.usdt;
      if (contract != usdt) return CardCheck.unknownToken;
      return symbol == 'USDT' ? null : CardCheck.mismatch;
    }
    final known = EvmToken.builtIn.where((t) => t.chain == network && t.address.toLowerCase() == contract.toLowerCase()).firstOrNull;
    if (known == null) return CardCheck.unknownToken;
    final decimals = (c['decimals'] as num?)?.toInt();
    return known.symbol == symbol && (decimals == null || decimals == known.decimals) ? null : CardCheck.mismatch;
  }

  /// When the transfer happened (null when the network doesn't say yet).
  static Future<DateTime?> _txTime(Map<String, dynamic> c, String tx) async {
    final network = '${c['network']}';
    if (network == 'tron') {
      final t = await TronApi(c['testnet'] == true ? TronNet.nile : TronNet.main).txById(tx);
      final ms = ((t?['raw_data'] as Map?)?['timestamp'] as num?)?.toInt();
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    }
    if (network == 'sol') return SolApi().txTime(tx);
    final u = UtxoChain.byId(network);
    if (u != null) return UtxoApi(u).txTime(tx);
    final chain = EvmChain.byId(network);
    if (chain == null) return null;
    final api = EvmApi(chain);
    final rc = await api.call('eth_getTransactionReceipt', [tx]) as Map?;
    if (rc == null || rc['blockNumber'] == null) return null;
    final b = await api.call('eth_getBlockByNumber', [rc['blockNumber'], false]) as Map?;
    final sec = b == null ? null : EvmApi.q(b['timestamp']);
    return sec == null ? null : DateTime.fromMillisecondsSinceEpoch(sec.toInt() * 1000);
  }

  static BigInt _amount(Map c) => BigInt.tryParse('${c['amount']}') ?? BigInt.zero;

  static Future<CardCheck> _tron(Map<String, dynamic> c, String tx) async {
    for (final net in [c['testnet'] == true ? TronNet.nile : TronNet.main]) {
      final api = TronApi(net);
      final t = await api.txById(tx);
      if (t == null) continue;
      final contract = ((t['raw_data'] as Map?)?['contract'] as List?)?.firstOrNull as Map?;
      if (contract == null) return CardCheck.mismatch;
      final v = Map<String, dynamic>.from((contract['parameter'] as Map)['value'] as Map);
      final ret = '${((t['ret'] as List?)?.firstOrNull as Map?)?['contractRet'] ?? ''}';
      if (contract['type'] == 'TransferContract') {
        if (c['contract'] != null) return CardCheck.mismatch;
        if ('${v['to_address']}' != '${c['to']}' || BigInt.from((v['amount'] as num?) ?? 0) != _amount(c)) return CardCheck.mismatch;
        return ret == 'SUCCESS' ? CardCheck.confirmed : (ret.isEmpty ? CardCheck.pending : CardCheck.failed);
      }
      if (contract['type'] == 'TriggerSmartContract') {
        final data = '${v['data'] ?? ''}'.toLowerCase();
        if (c['contract'] == null || '${v['contract_address']}' != '${c['contract']}') return CardCheck.mismatch;
        if (!data.startsWith('a9059cbb') || data.length < 136) return CardCheck.mismatch;
        final to = TronCrypto.addressFromHex(data.substring(32, 72));
        final amt = BigInt.parse(data.substring(72, 136), radix: 16);
        if (to != '${c['to']}' || amt != _amount(c)) return CardCheck.mismatch;
        final info = await api.txInfo(tx);
        final res = '${(info['receipt'] as Map?)?['result'] ?? ''}';
        if (info.isEmpty) return CardCheck.pending;
        return res == 'SUCCESS' ? CardCheck.confirmed : CardCheck.failed;
      }
      return CardCheck.mismatch;
    }
    return CardCheck.pending;
  }

  static Future<CardCheck> _sol(Map<String, dynamic> c, String tx) async {
    final r = await SolApi().checkPayment(tx, '${c['to']}', _amount(c));
    if (r == null) return CardCheck.pending;
    return r.$1 ? CardCheck.confirmed : CardCheck.mismatch;
  }

  static Future<CardCheck> _utxo(UtxoChain chain, Map<String, dynamic> c, String tx) async {
    final r = await UtxoApi(chain).checkPayment(tx, '${c['to']}', _amount(c));
    if (r == null) return CardCheck.pending;
    final (paid, confirmed) = r;
    if (!paid) return CardCheck.mismatch;
    return confirmed ? CardCheck.confirmed : CardCheck.pending;
  }

  static const _transferTopic = '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';

  static Future<CardCheck> _evm(Map<String, dynamic> c, String tx) async {
    final chain = EvmChain.byId('${c['network']}');
    if (chain == null) return CardCheck.mismatch;
    final api = EvmApi(chain);
    final t = await api.call('eth_getTransactionByHash', [tx]);
    if (t == null) return CardCheck.pending;
    final rc = await api.call('eth_getTransactionReceipt', [tx]);
    final to = '${c['to']}'.toLowerCase();
    if (c['contract'] == null) {
      if ('${(t as Map)['to']}'.toLowerCase() != to || EvmApi.q(t['value']) != _amount(c)) return CardCheck.mismatch;
    } else if (rc != null) {
      // the token's own Transfer event must say: to this address, this amount
      final logs = ((rc as Map)['logs'] as List?) ?? const [];
      final ok = logs.any((l) {
        final m = l as Map;
        final topics = (m['topics'] as List?) ?? const [];
        return '${m['address']}'.toLowerCase() == '${c['contract']}'.toLowerCase() &&
            topics.length == 3 &&
            '${topics[0]}'.toLowerCase() == _transferTopic &&
            '0x${'${topics[2]}'.substring(26)}'.toLowerCase() == to &&
            EvmApi.q(m['data']) == _amount(c);
      });
      if (!ok && EvmApi.q(rc['status']) == BigInt.one) return CardCheck.mismatch;
    }
    if (rc == null) return CardCheck.pending;
    return EvmApi.q((rc as Map)['status']) == BigInt.one ? CardCheck.confirmed : CardCheck.failed;
  }
}
