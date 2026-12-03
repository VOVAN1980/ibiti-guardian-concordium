import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/services/concordium/concordium_bridge.dart';

/// The wallet's client for the Concordium bridge: parsing, refusals, and
/// failing closed when a paid call has no settlement.
void main() {
  final bridge = ConcordiumBridge.instance;
  const policy = {
    'mode': 'manual',
    'pinRequired': true,
    'pinConfirmed': true,
  };
  AgentPaymentPolicyDecision decision() => AgentPaymentPolicyDecision(
        mode: policy['mode'] as String,
        pinRequired: true,
        pinConfirmed: true,
        maxPerPaymentMicroCcd: BigInt.from(2000000),
        dailyLimitMicroCcd: BigInt.from(10000000),
        confirmedPriceMicroCcd: BigInt.from(1000000),
        allowedAgents: const ['JyP9UZq1sLSKtgrt5NhHA'],
      );
  const request = {
    'method': 'eth_sendTransaction',
    'params': [
      {'to': '0x55d398326f99059fF775485246999027B3197955'}
    ],
  };

  test('formatCcd', () {
    expect(formatCcd(BigInt.from(1000000)), '1 CCD');
    expect(formatCcd(BigInt.from(1500000)), '1.5 CCD');
    expect(formatCcd(BigInt.from(19999000000)), '19999 CCD');
    expect(formatCcd(BigInt.from(250)), '0.00025 CCD');
  });

  test('status: badge checks, owner proof and audit anchor', () async {
    bridge.client = MockClient((req) async {
      expect(req.url.path, '/status');
      return http.Response(
          jsonEncode({
            'network': 'Concordium testnet',
            'guardian': {
              'badge': 'JyP9UYjXwJwQ4Zd3rRsYy',
              'verdict': {
                'badge': 'JyP9UYjXwJwQ4Zd3rRsYy',
                'ok': true,
                'checks': {
                  'trustedRegistry': true,
                  'active': true,
                  'sameUrl': true,
                  'sameBytes': true,
                  'sameOwner': true
                },
                'issues': [],
              }
            },
            'oracle': {'badge': 'JyP9UZq1sLSKtgrt5NhHA', 'price': '1000000'},
            'agentWallet': {'address': '3ge8a', 'balanceMicroCcd': '19999000000', 'url': 'https://x'},
            'owner': {
              'address': '4n9f',
              'proof': {
                'verified': true,
                'statements': ['age >= 18'],
                'at': '2026-11-30T00:30:11Z',
                'pinned': {'recordUrl': 'https://r', 'tx': 'https://t'}
              }
            },
            'audit': {
              'entries': 14,
              'intact': true,
              'lastAnchor': {'seq': 11, 'head': 'ab', 'url': 'https://a'}
            },
          }),
          200);
    });
    final s = await bridge.status();
    expect(s.guardian!.ok, isTrue);
    expect(s.guardian!.passed, 5);
    expect(s.oraclePriceMicroCcd, BigInt.from(1000000));
    expect(s.ownerProof!.verified, isTrue);
    expect(s.ownerProof!.pinTxUrl, 'https://t');
    expect(s.lastAnchor!.seq, 11);
    expect(s.auditIntact, isTrue);
  });

  test('a refused payment (403) is a refusal, not an error', () async {
    bridge.client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map;
      expect(body['policy']['mode'], 'manual');
      expect(body['policy']['maxPerPaymentMicroCcd'], '2000000');
      expect(req.headers['Content-Type'], startsWith('application/json'));
      return http.Response(
          jsonEncode({'refused': true, 'reason': 'daily limit reached'}), 403);
    });
    final r = await bridge.buyRiskReading(Map<String, dynamic>.from(request), decision());
    expect(r.paid, isFalse);
    expect(r.refusedReason, 'daily limit reached');
  });

  test('a paid call without a settlement hash counts as not paid', () async {
    bridge.client = MockClient((_) async => http.Response(
        jsonEncode({
          'reading': {'risk': 'danger'},
          'payment': {'amountMicroCcd': '1000000'}
        }),
        200));
    final r = await bridge.buyRiskReading(Map<String, dynamic>.from(request), decision());
    expect(r.paid, isFalse);
  });

  test('a settled payment carries the reading and the tx', () async {
    bridge.client = MockClient((_) async => http.Response(
        jsonEncode({
          'reading': {'risk': 'danger', 'headline': 'Unlimited approval'},
          'payment': {'amountMicroCcd': '1000000', 'tx': 'abc', 'url': 'https://ccdexplorer.io/testnet/transaction/abc'}
        }),
        200));
    final r = await bridge.buyRiskReading(Map<String, dynamic>.from(request), decision());
    expect(r.paid, isTrue);
    expect(r.reading!['risk'], 'danger');
    expect(r.txHash, 'abc');
    expect(r.amountMicroCcd, BigInt.from(1000000));
  });

  test('other HTTP errors and an unreachable bridge throw', () async {
    bridge.client = MockClient((_) async => http.Response('boom', 500));
    expect(() => bridge.status(), throwsA(isA<ConcordiumBridgeException>()));
    expect(() => bridge.buyRiskReading(Map<String, dynamic>.from(request), decision()),
        throwsA(isA<ConcordiumBridgeException>()));
    bridge.client = MockClient((_) async => throw http.ClientException('refused'));
    expect(() => bridge.checkBadge('x'), throwsA(isA<ConcordiumBridgeException>()));
  });

  test('an unpaired app gets a clear message (401)', () async {
    bridge.client = MockClient((_) async => http.Response('{"error":"x"}', 401));
    expect(
        () => bridge.status(),
        throwsA(isA<ConcordiumBridgeException>()
            .having((e) => e.message, 'message', contains('app token'))));
  });

  test('a payment whose connection broke is "unknown"; a refused connection is not', () async {
    bridge.client = MockClient((_) async => throw http.ClientException('Connection reset by peer'));
    expect(() => bridge.buyRiskReading(Map<String, dynamic>.from(request), decision()),
        throwsA(isA<ConcordiumBridgeTimeout>()));
    bridge.client = MockClient((_) async => throw http.ClientException('Connection refused'));
    expect(
        () => bridge.buyRiskReading(Map<String, dynamic>.from(request), decision()),
        throwsA(isA<ConcordiumBridgeException>()
            .having((e) => e is ConcordiumBridgeTimeout, 'unknown outcome', isFalse)));
  });

  test('EVM link: message, canonical bytes, completion and a refused signature', () async {
    bridge.client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map;
      switch (req.url.path) {
        case '/evm-link/message':
          return http.Response(jsonEncode({'message': 'IBITI Guardian: link wallet ${body['address']}'}), 200);
        case '/evm-link/prepare':
          return body['signature'] == '0xbad'
              ? http.Response(jsonEncode({'error': 'the signature is not from this address'}), 400)
              : http.Response(jsonEncode({'canonicalHex': '0xabcd'}), 200);
        case '/evm-link/complete':
          return http.Response(
              jsonEncode({
                'address': body['address'],
                'namespace': 'eip155:56',
                'urls': {'register': 'https://x/r', 'reference': 'https://x/f'}
              }),
              200);
      }
      return http.Response('{}', 404);
    });
    const a = '0x7376000000000000000000000000000000009015';
    expect(await bridge.evmLinkMessage(a), contains(a));
    expect(await bridge.evmLinkPrepare(a, '0xgood'), '0xabcd');
    expect(
        () => bridge.evmLinkPrepare(a, '0xbad'),
        throwsA(isA<ConcordiumBridgeException>()
            .having((e) => e.message, 'message', contains('not from this address'))));
    final link = await bridge.evmLinkComplete(a, '0xsig');
    expect(link.address, a);
    expect(link.registerUrl, 'https://x/r');
    expect(link.referenceUrl, 'https://x/f');
  });

  test('status: the EVM link is read when present', () async {
    bridge.client = MockClient((_) async => http.Response(
        jsonEncode({
          'evmLink': {'address': '0xabc', 'namespace': 'eip155:56', 'register': 'https://r', 'reference': 'https://f'}
        }),
        200));
    final s = await bridge.status();
    expect(s.evmLink!.address, '0xabc');
    expect(s.evmLink!.referenceUrl, 'https://f');
  });

  test('status: prices, the EUDemo balance and today\'s spend per asset', () async {
    bridge.client = MockClient((_) async => http.Response(
        jsonEncode({
          'oracle': {'badge': 'b', 'price': '1000000', 'prices': {'CCD': '1000000', 'EUDemo': '100000', 'XYZ': '5'}},
          'agentWallet': {'address': 'a', 'balanceMicroCcd': '5', 'tokens': {'EUDemo': '99900000'}},
          'spentTodayMicroCcd': '1000000',
          'spentToday': {'CCD': '1000000', 'EUDemo': '200000'},
        }),
        200));
    final s = await bridge.status();
    expect(s.priceFor('EUDemo'), BigInt.from(100000));
    expect(s.priceFor('CCD'), BigInt.from(1000000));
    expect(s.oraclePrices.containsKey('XYZ'), isFalse, reason: 'only assets the wallet knows');
    expect(s.agentTokens['EUDemo'], BigInt.from(99900000));
    expect(s.spentFor('EUDemo'), BigInt.from(200000));
    expect(formatToken(BigInt.from(99900000), 'EUDemo'), '99.9 EUDemo');
  });

  test('status from a bridge before the stablecoin: CCD only', () async {
    bridge.client = MockClient((_) async => http.Response(
        jsonEncode({'oracle': {'badge': 'b', 'price': '1000000'}, 'spentTodayMicroCcd': '3'}), 200));
    final s = await bridge.status();
    expect(s.priceFor('CCD'), BigInt.from(1000000));
    expect(s.priceFor('EUDemo'), isNull);
    expect(s.spentFor('CCD'), BigInt.from(3));
  });

  test('the payment decision names the asset and keeps the CCD field names', () {
    final j = AgentPaymentPolicyDecision(
      mode: 'autonomous',
      pinRequired: false,
      pinConfirmed: false,
      maxPerPaymentMicroCcd: BigInt.from(500000),
      dailyLimitMicroCcd: BigInt.from(2000000),
      confirmedPriceMicroCcd: BigInt.from(100000),
      allowedAgents: const ['b'],
      asset: 'EUDemo',
    ).toJson();
    expect(j['asset'], 'EUDemo');
    expect(j['maxPerPayment'], '500000');
    expect(j['confirmedPrice'], '100000');
    expect(j['allowedAgents'], ['b']);
  });

  test('anchor: null when there is nothing to anchor', () async {
    bridge.client = MockClient((_) async => http.Response('null', 200));
    expect(await bridge.anchor(), isNull);
  });
}
