import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/services/concordium/agent_payment_policy.dart';
import 'package:ibiti_guardian/services/concordium/concordium_agent_tools.dart';
import 'package:ibiti_guardian/services/concordium/concordium_bridge.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// buy_risk_reading end to end against a fake bridge: what the wallet sends
/// (mode, PIN, confirmed price), what it counts, and that the AI lock is
/// always released.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const self = '0x9999999999999999999999999999999999999999';
  const oracleBadge = 'JyP9UZq1sLSKtgrt5NhHA';
  final gate = AiActionGate.instance;
  final policy = AgentPaymentPolicy.instance;
  late int cardsShown;
  late List<Map<String, dynamic>> payBodies;
  late Future<http.Response> Function(Map<String, dynamic>) payAnswer;
  late String spentOnBridge;
  Map<String, String>? oraclePrices;
  late List<Map<String, dynamic>> refusals;

  const args = {
    'to': '0x55d398326f99059fF775485246999027B3197955',
    'data': '0x095ea7b3',
    'chain_id': 56,
  };

  http.Response json(Object body, [int code = 200]) => http.Response(jsonEncode(body), code);

  void setMode(AiMode mode, {bool pin = false}) {
    AiControlService.instance.setSettingsForTest(
        AiControlSettings(mode: mode, allowedActions: AiAction.values, aiPinConfirm: pin));
  }

  Future<Map<String, dynamic>> buy() async => Map<String, dynamic>.from(
      jsonDecode(await ConcordiumAgentTools.execute('buy_risk_reading', jsonEncode(args))) as Map);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    IBITIVaultService.instance.setVaultCreatedForTest(evmAddress: self, evmCardAddresses: [self]);
    await EPKPolicyManager.instance.resumeProtection();
    policy.resetForTest();
    gate.resetForTest();
    gate.notifyOverride = (_, __) {};
    gate.foregroundOverride = () => true;
    cardsShown = 0;
    gate.confirmUiOverride = (_) async {
      cardsShown++;
      return true;
    };
    payBodies = [];
    refusals = [];
    spentOnBridge = '0';
    oraclePrices = null;
    payAnswer = (_) async => json({
          'reading': {'risk': 'danger', 'headline': 'Unlimited approval', 'warnings': ['w1']},
          'payment': {'amountMicroCcd': '1000000', 'tx': 'abc', 'url': 'https://x/abc'},
        });
    ConcordiumBridge.instance.client = MockClient((req) async {
      switch (req.url.path) {
        case '/status':
          return json({
            'oracle': {'badge': oracleBadge, 'price': '1000000', if (oraclePrices != null) 'prices': oraclePrices},
            'spentTodayMicroCcd': spentOnBridge,
          });
        case '/badge/check':
          return json({
            'badge': oracleBadge,
            'ok': true,
            'checks': {'trustedRegistry': true, 'active': true, 'sameUrl': true, 'sameBytes': true, 'sameOwner': true},
            'issues': [],
          });
        case '/audit/refusal':
          refusals.add(Map<String, dynamic>.from(jsonDecode(req.body) as Map));
          return json({'seq': refusals.length});
        case '/pay/risk-reading':
          final body = Map<String, dynamic>.from(jsonDecode(req.body) as Map);
          payBodies.add(body);
          return payAnswer(body);
      }
      return json({}, 404);
    });
  });

  tearDown(() => gate.resetForTest());

  test('«Ручной»: card + PIN, then the bridge gets manual + PIN + the confirmed price', () async {
    setMode(AiMode.guarded);
    final out = await buy();
    expect(out['paid'], isTrue);
    expect(cardsShown, 1);
    final p = payBodies.single['policy'] as Map;
    expect(p['mode'], 'manual');
    expect(p['pinConfirmed'], isTrue);
    expect(p['confirmedPriceMicroCcd'], '1000000');
    // The list starts with the oracle (first run) and goes to the bridge with the payment.
    expect(p['allowedAgents'], [oracleBadge]);
    expect((payBodies.single['request'] as Map)['method'], 'eth_sendTransaction');
    expect(policy.spentToday, BigInt.from(1000000));
    expect(gate.isBusy, isFalse, reason: 'the AI lock is released');
  });

  test('«Автономный», PIN off: pays without a card; the bridge is told so', () async {
    setMode(AiMode.fullAutonomy);
    final out = await buy();
    expect(out['paid'], isTrue);
    expect(cardsShown, 0);
    final p = payBodies.single['policy'] as Map;
    expect(p['mode'], 'autonomous');
    expect(p['pinRequired'], isFalse);
    expect(p['pinConfirmed'], isFalse);
    expect(gate.isBusy, isFalse);
  });

  test('the owner removed the oracle from the allowed list: nothing is paid, refusal logged', () async {
    setMode(AiMode.fullAutonomy);
    policy.resetForTest(allowedBadges: const []); // the owner's list, saved, without the oracle
    final out = await buy();
    expect(out['paid'], isFalse);
    expect('${out['refused']}', contains('allowed agents'));
    expect(payBodies, isEmpty);
    expect(cardsShown, 0);
    expect(refusals.single['reason'], contains('allowed agents'));
  });

  test('EUDemo chosen: the card shows EUDemo, the bridge gets the asset and EUDemo limits', () async {
    setMode(AiMode.guarded);
    oraclePrices = {'CCD': '1000000', 'EUDemo': '100000'};
    policy.resetForTest(payToken: 'EUDemo');
    AiActionSummary? shown;
    gate.confirmUiOverride = (s) async {
      cardsShown++;
      shown = s;
      return true;
    };
    payAnswer = (_) async => json({
          'reading': {'risk': 'danger', 'headline': 'Unlimited approval'},
          'payment': {'asset': 'EUDemo', 'amount': '100000', 'tx': 'def', 'url': 'https://x/def'},
        });
    final out = await buy();
    expect(out['paid'], isTrue);
    expect(out['amount'], '0.1 EUDemo');
    expect(shown?.assetSymbol, 'EUDemo');
    expect(shown?.amountLabel, '0.1 EUDemo');
    final p = payBodies.single['policy'] as Map;
    expect(p['asset'], 'EUDemo');
    expect(p['confirmedPrice'], '100000');
    expect(p['maxPerPayment'], '500000'); // the EUDemo default: 0.5 per payment
    expect(policy.spentTodayFor('EUDemo'), BigInt.from(100000));
    expect(policy.spentToday, BigInt.zero, reason: 'nothing counted in CCD');
  });

  test('EUDemo chosen but the bridge takes only CCD: nothing is paid', () async {
    setMode(AiMode.fullAutonomy);
    policy.resetForTest(payToken: 'EUDemo');
    final out = await buy();
    expect('${out['error']}', contains('EUDemo'));
    expect(payBodies, isEmpty);
    expect(cardsShown, 0);
  });

  test('EUDemo over its own limit: refused even though CCD limits would fit', () async {
    setMode(AiMode.fullAutonomy);
    oraclePrices = {'CCD': '1000000', 'EUDemo': '100000'};
    policy.resetForTest(
      payToken: 'EUDemo',
      stableLimits: AgentPaymentLimits(maxPerPaymentMicroCcd: BigInt.from(50000), dailyMicroCcd: BigInt.from(1000000)),
    );
    final out = await buy();
    expect(out['paid'], isFalse);
    expect('${out['refused']}', contains('EUDemo'));
    expect(payBodies, isEmpty);
    expect(refusals.single['asset'], 'EUDemo');
  });

  test('«Советник»: nothing is paid; the refusal goes into the audit log', () async {
    setMode(AiMode.manual);
    final out = await buy();
    expect(out['paid'], isFalse);
    expect(payBodies, isEmpty);
    expect(cardsShown, 0);
    expect(refusals.single['mode'], 'advisor');
    expect(refusals.single['priceMicroCcd'], '1000000');
  });

  test('over the agent limit: the wallet refuses and records it', () async {
    setMode(AiMode.fullAutonomy);
    policy.resetForTest(
        limits: AgentPaymentLimits(maxPerPaymentMicroCcd: BigInt.from(500000), dailyMicroCcd: BigInt.from(10000000)));
    final out = await buy();
    expect(out['paid'], isFalse);
    expect(payBodies, isEmpty);
    expect(refusals.single['mode'], 'autonomous');
    expect(refusals.single['reason'], contains('limit'));
  });

  test('a declined card sends nothing', () async {
    setMode(AiMode.guarded);
    gate.confirmUiOverride = (_) async => false;
    final out = await buy();
    expect(out['paid'], isFalse);
    expect(payBodies, isEmpty);
    expect(gate.isBusy, isFalse);
  });

  test('a refusal by the bridge counts nothing and releases the lock', () async {
    setMode(AiMode.fullAutonomy);
    payAnswer = (_) async => json({'refused': true, 'reason': 'daily limit reached'}, 403);
    final out = await buy();
    expect(out['paid'], isFalse);
    expect(out['refused'], 'daily limit reached');
    expect(policy.spentToday, BigInt.zero);
    expect(gate.isBusy, isFalse);
  });

  test('no answer in time: outcome unknown, nothing counted, lock released', () async {
    setMode(AiMode.fullAutonomy);
    payAnswer = (_) async => throw TimeoutException('slow');
    final out = await buy();
    expect(out['paid'], 'unknown');
    expect(policy.spentToday, BigInt.zero);
    expect(gate.isBusy, isFalse);
  });

  test("the bridge's higher count of today's payments wins", () async {
    setMode(AiMode.fullAutonomy);
    spentOnBridge = '10000000'; // the whole default daily limit, paid earlier
    final out = await buy();
    expect(out['paid'], isFalse, reason: 'the daily limit is already used up');
    expect(payBodies, isEmpty);
    expect(policy.spentToday, BigInt.from(10000000));
  });

  test('an approval is built by the app from spender and amount', () async {
    setMode(AiMode.fullAutonomy);
    final out = Map<String, dynamic>.from(jsonDecode(await ConcordiumAgentTools.execute(
        'buy_risk_reading',
        jsonEncode({
          'to': '0x55d398326f99059fF775485246999027B3197955',
          'approve_spender': '0x000000000000000000000000000000000000dEaD',
        }))) as Map);
    expect(out['paid'], isTrue);
    final tx = ((payBodies.single['request'] as Map)['params'] as List).single as Map;
    expect(
        tx['data'],
        '0x095ea7b3'
        '000000000000000000000000000000000000000000000000000000000000dead'
        'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff');
  });

  test('a bad transaction is refused before any payment', () async {
    setMode(AiMode.fullAutonomy);
    final out = Map<String, dynamic>.from(jsonDecode(await ConcordiumAgentTools.execute(
        'buy_risk_reading', jsonEncode({'to': 'not-an-address'}))) as Map);
    expect(out['error'], isNotNull);
    expect(payBodies, isEmpty);
  });
}
