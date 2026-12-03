import 'dart:convert';

import 'package:ibiti_guardian/services/adapters/wallet_adapter.dart';
import 'package:ibiti_guardian/services/concordium/agent_payment_policy.dart';
import 'package:ibiti_guardian/services/concordium/concordium_bridge.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The assistant's Concordium tools.
//
//   check_agent_badge     read-only: verify another AI agent's Concordium badge
//   get_concordium_agent  read-only: Guardian's own agent, owner proof, limits, audit
//   buy_risk_reading      money: pay the IBITI Risk Oracle (a registered agent)
//                         for a risk reading, through AiActionGate:
//                         «Советник» never pays, «Ручной» = card + PIN every time,
//                         «Автономный» = within the agent payment limits.
// ─────────────────────────────────────────────────────────────────────────────

class ConcordiumAgentTools {
  ConcordiumAgentTools._();
  static const _log = GuardianLogger('ConcordiumTools');

  static const readOnlyTools = {'check_agent_badge', 'get_concordium_agent'};
  static const actionTools = {'buy_risk_reading'};

  /// The oracle's answer is produced by another agent: untrusted content.
  static const untrustedTools = {'buy_risk_reading'};

  static bool handles(String name) =>
      readOnlyTools.contains(name) || actionTools.contains(name);

  static final List<Map<String, dynamic>> schemas = [
    {
      'type': 'function',
      'function': {
        'name': 'check_agent_badge',
        'description':
            'READ-ONLY. Verify another AI agent before dealing with it: checks its Concordium badge '
                'against the on-chain CIS-8004 Agent Registry (trusted registry, active, card at the '
                'registered URL, card bytes match the on-chain hash, card owner = on-chain owner). '
                'Use when the user asks whether an agent / AI service / badge can be trusted, '
                '"проверь агента", "проверь бейдж", "можно ли доверять этому агенту".',
        'parameters': {
          'type': 'object',
          'properties': {
            'badge': {
              'type': 'string',
              'description': 'The agent\'s Concordium badge id, e.g. JyP9UZq1sLSKtgrt5NhHA',
            },
          },
          'required': ['badge'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'get_concordium_agent',
        'description':
            'READ-ONLY. Guardian\'s own Concordium agent: its badge and checks, the owner\'s '
                'zero-knowledge proof (18+, not from a sanctioned country), the agent wallet balance, '
                'the agent payment limits and what was paid today, and the on-chain audit anchor. '
                'Use for: "мой агент", "Concordium", "доказательство владельца", "лимиты агента", '
                '"аудит агента", "agent status".',
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'buy_risk_reading',
        'description':
            'MONEY ACTION. Pay the IBITI Risk Oracle, a registered and verified AI agent on Concordium, '
                'for a risk reading of an EVM wallet request (a transaction the user is about to sign). '
                'Payment: a small amount per reading in the asset the owner chose (CCD, or EUDemo, '
                'Concordium\'s test euro stablecoin), fees paid by a sponsor (x402). Guardian checks '
                'the oracle\'s badge first and pays only within the owner\'s agent payment limits and AI '
                'mode. Use when the user asks to have a transaction or contract call checked by the '
                'risk oracle / another agent: "проверь эту транзакцию у оракула", "купи оценку риска". '
                'CALL it in «Ручной» (Manual) and «Автономный» (Autonomous) alike: the app shows the '
                'confirmation card and asks for the PIN itself when needed. Do not refuse it yourself '
                'because of the mode or the limits; the tool reports any refusal.',
        'parameters': {
          'type': 'object',
          'properties': {
            'to': {'type': 'string', 'description': 'The contract or address the transaction goes to (0x…). For a token approval: the TOKEN contract.'},
            'data': {'type': 'string', 'description': 'Call data, 0x-hex. Omit for a plain transfer or when approve_spender is given.'},
            'approve_spender': {
              'type': 'string',
              'description': 'For an ERC-20 approval: the spender address (0x…). The app builds the call data; do not build it yourself.',
            },
            'approve_amount': {
              'type': 'string',
              'description': 'For an ERC-20 approval: "unlimited" or an amount in the token\'s smallest units. Default "unlimited".',
            },
            'value': {'type': 'string', 'description': 'Native amount in wei (decimal or 0x-hex). Optional.'},
            'chain_id': {'type': 'integer', 'description': 'EVM chain id, e.g. 1, 56, 8453. Optional.'},
          },
          'required': ['to'],
        },
      },
    },
  ];

  static Future<String> execute(String name, String argumentsJson,
      {String source = 'generalChat'}) async {
    Map<String, dynamic> args;
    try {
      final decoded = argumentsJson.trim().isEmpty ? const {} : jsonDecode(argumentsJson);
      args = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
    } catch (_) {
      args = <String, dynamic>{};
    }
    try {
      switch (name) {
        case 'check_agent_badge':
          final badge = (args['badge'] ?? '').toString().trim();
          if (badge.isEmpty) return jsonEncode({'error': 'No badge given.'});
          final v = await ConcordiumBridge.instance.checkBadge(badge);
          return jsonEncode({
            'badge': v.badge,
            'trusted': v.ok,
            'checks_passed': '${v.passed}/${v.checks.length}',
            'checks': v.checks,
            'issues': v.issues,
            'owner': v.owner,
            'agent_wallet': v.agentWallet,
          });
        case 'get_concordium_agent':
          return jsonEncode(await _agentStatus());
        case 'buy_risk_reading':
          return jsonEncode(await _buyRiskReading(args, source));
      }
      return jsonEncode({'error': 'Unknown tool: $name'});
    } on ConcordiumBridgeException catch (e) {
      return jsonEncode({'error': e.message});
    } catch (e) {
      _log.e('$name failed', e);
      return jsonEncode({'error': 'The Concordium tool failed.'});
    }
  }

  static Future<Map<String, dynamic>> _agentStatus() async {
    final policy = AgentPaymentPolicy.instance;
    await policy.ensureLoaded();
    final s = await ConcordiumBridge.instance.status();
    await policy.seedIfUnset(s.oracleBadge, 'IBITI Risk Oracle');
    final expiry = AiControlService.instance.settings.permissionsExpiry;
    return {
      'network': s.network,
      'guardian_agent': {
        'badge': s.guardianBadge,
        'trusted': s.guardian?.ok ?? false,
        'checks_passed': s.guardian == null ? null : '${s.guardian!.passed}/${s.guardian!.checks.length}',
      },
      'owner_proof': s.ownerProof == null
          ? {'verified': false}
          : {
              'verified': s.ownerProof!.verified,
              'statements': s.ownerProof!.statements,
              'pinned_on_chain': s.ownerProof!.pinTxUrl != null,
            },
      'agent_wallet': {
        'address': s.agentAddress,
        'balance': s.agentBalanceMicroCcd == null ? 'unknown right now' : formatCcd(s.agentBalanceMicroCcd!),
        for (final e in s.agentTokens.entries)
          'balance_${e.key}': e.value == null ? 'unknown right now' : formatToken(e.value!, e.key),
      },
      'limits': {
        'pays_with': policy.payToken,
        for (final t in agentPayTokens)
          t: {
            'per_payment': formatToken(policy.limitsFor(t).maxPerPaymentMicroCcd, t),
            'daily': formatToken(policy.limitsFor(t).dailyMicroCcd, t),
            'paid_today': formatToken(policy.spentTodayFor(t), t),
          },
        'allowed_agents': [
          for (final a in policy.allowedAgents) {'badge': a.badge, if (a.name.isNotEmpty) 'name': a.name},
        ],
        'ai_permissions_expire': expiry == null ? 'no expiry' : expiry.toUtc().toIso8601String(),
      },
      'risk_oracle': {
        'badge': s.oracleBadge,
        'price': formatCcd(s.oraclePriceMicroCcd),
        for (final t in agentPayTokens)
          if (s.priceFor(t) != null) 'price_$t': formatToken(s.priceFor(t)!, t),
      },
      'audit': {
        'entries': s.auditEntries,
        'intact': s.auditIntact,
        'last_anchor': s.lastAnchor?.url,
      },
    };
  }

  static Map<String, dynamic>? _evmRequest(Map<String, dynamic> args) {
    final to = (args['to'] ?? '').toString().trim();
    if (!RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(to)) return null;
    final tx = <String, dynamic>{'to': to};
    final spender = (args['approve_spender'] ?? '').toString().trim();
    var data = (args['data'] ?? '').toString().trim();
    if (spender.isNotEmpty) {
      // ERC-20 approve(spender, amount), built here rather than by the model.
      if (!RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(spender)) return null;
      final rawAmount = (args['approve_amount'] ?? 'unlimited').toString().trim().toLowerCase();
      final max = (BigInt.one << 256) - BigInt.one;
      final amount = (rawAmount.isEmpty || rawAmount == 'unlimited' || rawAmount == 'max')
          ? max
          : BigInt.tryParse(rawAmount);
      if (amount == null || amount < BigInt.zero || amount > max) return null;
      data = '0x095ea7b3'
          '${spender.substring(2).toLowerCase().padLeft(64, '0')}'
          '${amount.toRadixString(16).padLeft(64, '0')}';
    }
    if (data.isNotEmpty) {
      if (!RegExp(r'^0x([0-9a-fA-F]{2})*$').hasMatch(data)) return null;
      tx['data'] = data;
    }
    final value = (args['value'] ?? '').toString().trim();
    if (value.isNotEmpty) {
      final wei = value.startsWith('0x')
          ? BigInt.tryParse(value.substring(2), radix: 16)
          : BigInt.tryParse(value);
      if (wei == null || wei < BigInt.zero) return null;
      tx['value'] = '0x${wei.toRadixString(16)}';
    }
    final wallet = WalletAdapter.instance;
    if (wallet.isConnected && wallet.address.isNotEmpty) tx['from'] = wallet.address;
    final chainArg = args['chain_id'];
    final chainId = chainArg is num
        ? chainArg.toInt()
        : int.tryParse('${chainArg ?? ''}') ?? (wallet.isConnected ? wallet.chainId : null);
    return {
      'method': 'eth_sendTransaction',
      'params': [tx],
      if (chainId != null) 'chainId': chainId,
    };
  }

  static String _t(String key, String en, [Map<String, Object> args = const {}]) {
    var s = LocalizationService.instance.t(key, {...args, 'default': en});
    args.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
    return s;
  }

  /// The wallet's AI mode as the bridge names it.
  static String _modeName() => switch (AiControlService.instance.settings.mode) {
        AiMode.manual => 'advisor',
        AiMode.guarded => 'manual',
        AiMode.fullAutonomy => 'autonomous',
      };

  static Future<Map<String, dynamic>> _buyRiskReading(
      Map<String, dynamic> args, String source) async {
    final request = _evmRequest(args);
    if (request == null) {
      return {'error': 'Give the transaction: "to" as a 0x address, optional "data" as 0x-hex and "value" in wei.'};
    }
    final policy = AgentPaymentPolicy.instance;
    await policy.ensureLoaded();
    final bridge = ConcordiumBridge.instance;
    final status = await bridge.status();
    // The bridge's count wins when it is higher (e.g. a payment whose answer was lost).
    for (final t in agentPayTokens) {
      await policy.syncSpentTodayFor(t, status.spentFor(t));
    }
    // The asset the owner chose to pay agents with: CCD or EUDemo (the stablecoin).
    final token = policy.payToken;
    final price = status.priceFor(token) ?? BigInt.zero;
    if (status.oracleBadge.isEmpty || price <= BigInt.zero) {
      return {
        'error': token == 'CCD'
            ? 'The risk oracle is not available.'
            : 'The risk oracle does not take $token through this bridge. Pay with CCD instead.',
      };
    }
    await policy.seedIfUnset(status.oracleBadge, 'IBITI Risk Oracle');

    // Know who we pay before anything else: the five badge checks.
    final verdict = await bridge.checkBadge(status.oracleBadge);
    if (!verdict.ok) {
      return {
        'paid': false,
        'refused': 'The risk oracle does not carry a valid Concordium badge, so Guardian does not pay it.',
        'issues': verdict.issues,
      };
    }

    final passed = '${verdict.passed}/${verdict.checks.length}';
    final summary = AiActionSummary(
      kind: AiActionKind.agentPayment,
      title: _t('ctPayOracleTitle', 'Pay IBITI Risk Oracle for a risk reading'),
      amountLabel: formatToken(price, token),
      valueUsd: null,
      feeLabel: _t('ctPayOracleFee',
          'Fee paid by the sponsor (x402) · badge checks {passed}', {'passed': passed}),
      toAddress: status.oracleBadge,
      network: 'concordium',
      venue: 'x402',
      assetSymbol: token,
      source: source,
      agentPriceMicroCcd: price,
    );
    final gate = AiActionGate.instance;
    final decision = await gate.confirm(summary);
    if (!decision.mayExecute) {
      // Every refusal goes into the same audit log as the payments.
      await bridge.reportRefusal(
        reason: decision.reason ?? decision.outcome.name,
        mode: _modeName(),
        priceMicroCcd: price,
        asset: token,
      );
      return {
        'paid': false,
        'outcome': decision.outcome.name,
        'refused': decision.reason ?? 'Not allowed by the wallet policy.',
      };
    }

    // From here on the AI lock is held: every path below reports exactly once.
    var reported = false;
    Future<void> report(bool success, String? detail) async {
      if (reported) return;
      reported = true;
      await gate.reportExecuted(summary, decision, success: success, detail: detail);
    }

    try {
      // The mode, limits or EPK may have changed while the card was open.
      if (!decision.matches(summary) || !gate.precheck(summary).mayExecute) {
        await report(false, 'policy changed before payment');
        await bridge.reportRefusal(
            reason: 'the wallet policy changed before the payment', mode: _modeName(), priceMicroCcd: price, asset: token);
        return {'paid': false, 'refused': 'The wallet policy changed before the payment. Nothing was paid.'};
      }
      final settings = AiControlService.instance.settings;
      final limits = policy.limitsFor(token);
      final policyDecision = AgentPaymentPolicyDecision(
        mode: _modeName(),
        pinRequired: settings.pinRequiredForAi,
        pinConfirmed: decision.pinConfirmed,
        maxPerPaymentMicroCcd: limits.maxPerPaymentMicroCcd,
        dailyLimitMicroCcd: limits.dailyMicroCcd,
        confirmedPriceMicroCcd: price,
        allowedAgents: [for (final a in policy.allowedAgents) a.badge],
        asset: token,
      );

      final RiskReadingResult result;
      try {
        result = await bridge.buyRiskReading(request, policyDecision);
      } on ConcordiumBridgeTimeout catch (e) {
        // The bridge may still pay: do not claim either way, and do not retry.
        await report(false, 'outcome unknown: ${e.message}');
        return {
          'paid': 'unknown',
          'refused': 'No answer from the bridge in time. The payment may still go through: '
              'check the audit log on Security → Concordium Trust before asking again. Do not retry now.',
        };
      }
      if (!result.paid) {
        await report(false, result.refusedReason);
        return {'paid': false, 'refused': result.refusedReason};
      }
      // Count what the bridge reports; warn below if it is more than the owner confirmed.
      final amount = result.amountMicroCcd ?? price;
      final reading = result.reading ?? const {};
      try {
        await policy.recordPaymentFor(token, amount);
      } catch (e) {
        _log.e('recording the agent payment failed', e);
      }
      await report(true, 'risk ${reading['risk'] ?? '?'}');
      return {
        'paid': true,
        'amount': formatToken(amount, token),
        'asset': token,
        if (result.asset != token) 'warning_asset': 'The bridge reported ${result.asset}, the wallet asked for $token.',
        if (amount > price) 'warning': 'The bridge reported more than the confirmed price.',
        'payment_tx': result.txUrl,
        'confirmed_with_pin': decision.pinConfirmed,
        'reading': {
          'risk': reading['risk'],
          'headline': reading['headline'],
          'warnings': reading['warnings'] is List ? reading['warnings'] : const [],
          'facts': reading['facts'] is List ? reading['facts'] : const [],
        },
      };
    } catch (e) {
      await report(false, e is ConcordiumBridgeException ? e.message : 'bridge error');
      rethrow;
    }
  }
}
