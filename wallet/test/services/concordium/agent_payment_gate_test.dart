import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/concordium/agent_payment_policy.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Paying another AI agent (Concordium, x402) through AiActionGate:
/// «Советник» never pays, «Ручной» = card + PIN every time, «Автономный» =
/// by itself within the agent payment limits unless the PIN setting is on;
/// over a limit or without the permission: blocked, no card.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const self = '0x9999999999999999999999999999999999999999';
  const oracleBadge = 'JyP9UZq1sLSKtgrt5NhHA';
  final oneCcd = BigInt.from(1000000);

  final gate = AiActionGate.instance;
  final policy = AgentPaymentPolicy.instance;
  late int cardsShown;

  AiActionSummary pay([BigInt? price]) => AiActionSummary(
        kind: AiActionKind.agentPayment,
        title: 'Pay IBITI Risk Oracle for a risk reading',
        amountLabel: '1 CCD',
        valueUsd: null,
        toAddress: oracleBadge,
        network: 'concordium',
        venue: 'x402',
        assetSymbol: 'CCD',
        source: 'generalChat',
        agentPriceMicroCcd: price ?? oneCcd,
      );

  void setMode(AiMode mode, {bool pin = false, List<AiAction>? actions}) {
    AiControlService.instance.setSettingsForTest(AiControlSettings(
      mode: mode,
      allowedActions: actions ?? AiAction.values,
      aiPinConfirm: pin,
    ));
  }

  void cardAnswers(bool yes) {
    gate.confirmUiOverride = (_) async {
      cardsShown++;
      return yes;
    };
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    IBITIVaultService.instance.setVaultCreatedForTest(
      evmAddress: self,
      evmCardAddresses: [self],
    );
    await EPKPolicyManager.instance.resumeProtection();
    policy.resetForTest(allowedBadges: [oracleBadge]);
    gate.resetForTest();
    gate.notifyOverride = (_, __) {};
    gate.foregroundOverride = () => true;
    cardsShown = 0;
  });

  tearDown(() => gate.resetForTest());

  test('«Советник»: advice only, no card', () async {
    setMode(AiMode.manual);
    cardAnswers(true);
    final d = await gate.confirm(pay());
    expect(d.outcome, AiGateOutcome.adviseOnly);
    expect(d.mayExecute, isFalse);
    expect(cardsShown, 0);
  });

  test('«Ручной»: every payment shows the card and needs the PIN', () async {
    setMode(AiMode.guarded);
    cardAnswers(true);
    final d = await gate.confirm(pay());
    expect(d.mayExecute, isTrue);
    expect(d.pinConfirmed, isTrue);
    expect(cardsShown, 1);
    expect(d.matches(pay()), isTrue);
    expect(d.matches(pay(oneCcd * BigInt.two)), isFalse,
        reason: 'a higher price than confirmed never runs');
    gate.release(d);
  });

  test('«Ручной»: a declined card pays nothing', () async {
    setMode(AiMode.guarded);
    cardAnswers(false);
    final d = await gate.confirm(pay());
    expect(d.mayExecute, isFalse);
    expect(d.outcome, AiGateOutcome.cancelled);
  });

  test('«Автономный» with the PIN setting on: card + PIN', () async {
    setMode(AiMode.fullAutonomy, pin: true);
    cardAnswers(true);
    final d = await gate.confirm(pay());
    expect(d.mayExecute, isTrue);
    expect(d.pinConfirmed, isTrue);
    expect(cardsShown, 1);
    gate.release(d);
  });

  test('«Автономный» with the PIN off: pays by itself within the limits', () async {
    setMode(AiMode.fullAutonomy, pin: false);
    cardAnswers(true);
    final d = await gate.confirm(pay());
    expect(d.mayExecute, isTrue);
    expect(d.pinConfirmed, isFalse);
    expect(cardsShown, 0);
    gate.release(d);
  });

  test('over the per-payment limit: blocked in every mode, no card', () async {
    policy.resetForTest(
      limits: AgentPaymentLimits(
          maxPerPaymentMicroCcd: oneCcd ~/ BigInt.two, dailyMicroCcd: oneCcd * BigInt.from(10)),
      allowedBadges: [oracleBadge],
    );
    cardAnswers(true);
    for (final mode in [AiMode.guarded, AiMode.fullAutonomy]) {
      setMode(mode);
      final d = await gate.confirm(pay());
      expect(d.outcome, AiGateOutcome.blocked, reason: mode.name);
      expect(d.reason, contains('Concordium Trust'));
    }
    expect(cardsShown, 0);
  });

  test('over the daily limit: blocked', () async {
    policy.resetForTest(
      limits: AgentPaymentLimits(maxPerPaymentMicroCcd: oneCcd * BigInt.two, dailyMicroCcd: oneCcd * BigInt.two),
      allowedBadges: [oracleBadge],
    );
    await policy.recordPayment(oneCcd * BigInt.two);
    setMode(AiMode.fullAutonomy);
    cardAnswers(true);
    final d = await gate.confirm(pay());
    expect(d.outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
  });

  test('without the «Pay verified AI agents» permission: blocked', () async {
    setMode(AiMode.fullAutonomy,
        actions: AiAction.values.where((a) => a != AiAction.agentPayments).toList());
    cardAnswers(true);
    expect((await gate.confirm(pay())).outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
  });

  test('unknown price or limits not loaded: blocked', () async {
    setMode(AiMode.fullAutonomy);
    cardAnswers(true);
    expect((await gate.confirm(pay(BigInt.zero))).outcome, AiGateOutcome.blocked);
    policy.resetForTest(loaded: false, allowedBadges: [oracleBadge]);
    expect((await gate.confirm(pay())).outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
  });

  test('an EPK emergency pause stops agent payments too', () async {
    await EPKPolicyManager.instance.emergencyPause();
    setMode(AiMode.fullAutonomy);
    cardAnswers(true);
    expect((await gate.confirm(pay())).outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
    await EPKPolicyManager.instance.resumeProtection();
    final d = await gate.confirm(pay());
    expect(d.mayExecute, isTrue);
    gate.release(d);
  });

  test('raising a limit is a loosening; lowering is not', () {
    final base = AgentPaymentPolicy.defaults;
    expect(
        AgentPaymentLimits(
                maxPerPaymentMicroCcd: base.maxPerPaymentMicroCcd + BigInt.one,
                dailyMicroCcd: base.dailyMicroCcd)
            .loosens(base),
        isTrue);
    expect(
        AgentPaymentLimits(
                maxPerPaymentMicroCcd: base.maxPerPaymentMicroCcd,
                dailyMicroCcd: base.dailyMicroCcd - BigInt.one)
            .loosens(base),
        isFalse);
  });

  test('an agent not on the allowed list: blocked in every mode, no card', () async {
    policy.resetForTest(allowedBadges: ['SomeOtherAgentBadge1']);
    cardAnswers(true);
    for (final mode in [AiMode.guarded, AiMode.fullAutonomy]) {
      setMode(mode);
      final d = await gate.confirm(pay());
      expect(d.outcome, AiGateOutcome.blocked, reason: mode.name);
      expect(d.reason, contains('allowed agents'));
    }
    // An empty list allows nobody.
    policy.resetForTest(allowedBadges: []);
    setMode(AiMode.fullAutonomy);
    expect((await gate.confirm(pay())).outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
  });

  test('allowed agents: seeded once, kept across loads, removed without a trace', () async {
    SharedPreferences.setMockInitialValues({});
    policy.resetForTest(loaded: false);
    await policy.seedIfUnset(oracleBadge, 'IBITI Risk Oracle');
    expect(policy.isAllowed(oracleBadge), isTrue);
    expect(policy.allowedAgents.single.name, 'IBITI Risk Oracle');

    // The owner removes it: a later seed must not bring it back.
    await policy.removeAgent(oracleBadge);
    await policy.seedIfUnset(oracleBadge, 'IBITI Risk Oracle');
    expect(policy.isAllowed(oracleBadge), isFalse);

    expect(await policy.allowAgent('BadgeTwo', 'Second agent'), isTrue);
    expect(await policy.allowAgent('not a badge!', ''), isFalse);
    policy.resetForTest(loaded: false); // forget the memory copy, read it back from storage
    await policy.ensureLoaded();
    expect([for (final a in policy.allowedAgents) a.badge], ['BadgeTwo']);
  });

  test('a damaged allowed list allows nobody', () async {
    SharedPreferences.setMockInitialValues({'agent_pay_allowed_agents': '{oops'});
    policy.resetForTest(loaded: false);
    await policy.ensureLoaded();
    expect(policy.allowedAgents, isEmpty);
    await policy.seedIfUnset(oracleBadge, 'IBITI Risk Oracle');
    expect(policy.isAllowed(oracleBadge), isFalse);
  });

  test('EUDemo payments use the EUDemo limits; an unknown asset is blocked', () async {
    setMode(AiMode.fullAutonomy);
    cardAnswers(true);
    AiActionSummary stable(BigInt price, [String asset = 'EUDemo']) => AiActionSummary(
          kind: AiActionKind.agentPayment,
          title: 'Pay IBITI Risk Oracle for a risk reading',
          amountLabel: '0.1 EUDemo',
          valueUsd: null,
          toAddress: oracleBadge,
          network: 'concordium',
          venue: 'x402',
          assetSymbol: asset,
          source: 'generalChat',
          agentPriceMicroCcd: price,
        );
    // 0.1 EUDemo fits the EUDemo default (0.5 per payment).
    final ok = await gate.confirm(stable(BigInt.from(100000)));
    expect(ok.mayExecute, isTrue);
    gate.release(ok);
    // 0.8 EUDemo: over the EUDemo per-payment limit, though 0.8 CCD would fit the CCD one.
    final over = await gate.confirm(stable(BigInt.from(800000)));
    expect(over.outcome, AiGateOutcome.blocked);
    expect(over.reason, contains('EUDemo'));
    // An asset the wallet does not pay with.
    expect((await gate.confirm(stable(BigInt.from(1), 'BTC'))).outcome, AiGateOutcome.blocked);
    expect(cardsShown, 0);
  });

  test('stablecoin limits are kept apart and clamped to their own caps', () async {
    await policy.setLimitsFor('EUDemo',
        AgentPaymentLimits(maxPerPaymentMicroCcd: oneCcd * BigInt.from(9), dailyMicroCcd: oneCcd * BigInt.from(99)));
    expect(policy.limitsFor('EUDemo').maxPerPaymentMicroCcd, oneCcd); // 1 EUDemo cap
    expect(policy.limitsFor('EUDemo').dailyMicroCcd, oneCcd * BigInt.from(5)); // 5 EUDemo cap
    expect(policy.limits.maxPerPaymentMicroCcd, AgentPaymentPolicy.defaults.maxPerPaymentMicroCcd,
        reason: 'CCD limits unchanged');
    await policy.recordPaymentFor('EUDemo', BigInt.from(100000));
    expect(policy.spentTodayFor('EUDemo'), BigInt.from(100000));
    expect(policy.spentToday, BigInt.zero);
    await policy.setPayToken('EUDemo');
    expect(policy.payToken, 'EUDemo');
    await policy.setPayToken('BTC');
    expect(policy.payToken, 'EUDemo', reason: 'unknown assets are ignored');
  });

  test('limits are clamped to the testnet hard caps', () async {
    await policy.setLimits(AgentPaymentLimits(
        maxPerPaymentMicroCcd: oneCcd * BigInt.from(100), dailyMicroCcd: oneCcd * BigInt.from(1000)));
    expect(policy.limits.maxPerPaymentMicroCcd, AgentPaymentPolicy.hardMaxPerPayment);
    expect(policy.limits.dailyMicroCcd, AgentPaymentPolicy.hardDailyCap);
  });
}
