import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'concordium_bridge.dart' show formatCcd, microCcdPerCcd;

// ─────────────────────────────────────────────────────────────────────────────
// AgentPaymentPolicy — the owner's limits for payments the AI makes to other
// AI agents (Concordium, x402). Separate from the trading limits: these are
// small per-call payments for services such as a risk reading.
//
// Raising a limit needs the PIN (the screen asks before calling [setLimits]);
// lowering does not. The bridge enforces the same limits plus its own hard caps.
// ─────────────────────────────────────────────────────────────────────────────

class AgentPaymentLimits {
  const AgentPaymentLimits({
    required this.maxPerPaymentMicroCcd,
    required this.dailyMicroCcd,
  });

  final BigInt maxPerPaymentMicroCcd;
  final BigInt dailyMicroCcd;

  bool loosens(AgentPaymentLimits before) =>
      maxPerPaymentMicroCcd > before.maxPerPaymentMicroCcd ||
      dailyMicroCcd > before.dailyMicroCcd;
}

class AgentPaymentPolicy extends ChangeNotifier {
  AgentPaymentPolicy._();
  static final AgentPaymentPolicy instance = AgentPaymentPolicy._();

  /// The same hard caps as the bridge: 5 CCD per payment, 20 CCD a day.
  static final BigInt hardMaxPerPayment = BigInt.from(5 * microCcdPerCcd);
  static final BigInt hardDailyCap = BigInt.from(20 * microCcdPerCcd);

  static final AgentPaymentLimits defaults = AgentPaymentLimits(
    maxPerPaymentMicroCcd: BigInt.from(2 * microCcdPerCcd),
    dailyMicroCcd: BigInt.from(10 * microCcdPerCcd),
  );

  static const _kMaxPer = 'agent_pay_max_per_micro_ccd';
  static const _kDaily = 'agent_pay_daily_micro_ccd';
  static const _kSpent = 'agent_pay_spent_today';

  AgentPaymentLimits _limits = defaults;
  String _spentDay = '';
  BigInt _spent = BigInt.zero;
  bool _loaded = false;

  AgentPaymentLimits get limits => _limits;

  /// The gate refuses agent payments until the limits and today's spend
  /// are loaded (otherwise it could undercount today's payments).
  bool get isLoaded => _loaded;

  static String _today() => DateTime.now().toUtc().toIso8601String().substring(0, 10);

  /// What the AI paid to agents today (UTC day, as the bridge counts).
  BigInt get spentToday => _spentDay == _today() ? _spent : BigInt.zero;

  BigInt get remainingToday {
    final left = _limits.dailyMicroCcd - spentToday;
    return left < BigInt.zero ? BigInt.zero : left;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final p = await SharedPreferences.getInstance();
    final per = BigInt.tryParse(p.getString(_kMaxPer) ?? '');
    final daily = BigInt.tryParse(p.getString(_kDaily) ?? '');
    _limits = AgentPaymentLimits(
      maxPerPaymentMicroCcd: _clamp(per ?? defaults.maxPerPaymentMicroCcd, hardMaxPerPayment),
      dailyMicroCcd: _clamp(daily ?? defaults.dailyMicroCcd, hardDailyCap),
    );
    try {
      final s = jsonDecode(p.getString(_kSpent) ?? '{}');
      if (s is Map) {
        _spentDay = (s['day'] ?? '').toString();
        _spent = BigInt.tryParse('${s['micro']}') ?? BigInt.zero;
      }
    } catch (_) {
      _spentDay = '';
      _spent = BigInt.zero;
    }
    _loaded = true;
    notifyListeners();
  }

  static BigInt _clamp(BigInt v, BigInt cap) {
    if (v < BigInt.zero) return BigInt.zero;
    return v > cap ? cap : v;
  }

  /// The caller asks for the PIN first when [AgentPaymentLimits.loosens].
  Future<void> setLimits(AgentPaymentLimits next) async {
    await ensureLoaded();
    _limits = AgentPaymentLimits(
      maxPerPaymentMicroCcd: _clamp(next.maxPerPaymentMicroCcd, hardMaxPerPayment),
      dailyMicroCcd: _clamp(next.dailyMicroCcd, hardDailyCap),
    );
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMaxPer, _limits.maxPerPaymentMicroCcd.toString());
    await p.setString(_kDaily, _limits.dailyMicroCcd.toString());
    notifyListeners();
  }

  Future<void> recordPayment(BigInt micro) async {
    await ensureLoaded();
    final day = _today();
    if (_spentDay != day) {
      _spentDay = day;
      _spent = BigInt.zero;
    }
    _spent += micro;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSpent, jsonEncode({'day': _spentDay, 'micro': _spent.toString()}));
    notifyListeners();
  }

  /// Takes the bridge's count of today's payments when it is higher (a payment
  /// whose answer never reached the app, or one made before a reinstall).
  Future<void> syncSpentToday(BigInt? bridgeSpent) async {
    if (bridgeSpent == null) return;
    await ensureLoaded();
    if (bridgeSpent <= spentToday) return;
    _spentDay = _today();
    _spent = bridgeSpent;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSpent, jsonEncode({'day': _spentDay, 'micro': _spent.toString()}));
    notifyListeners();
  }

  /// English reason when [price] is over a limit; null when it fits.
  String? blockReason(BigInt price) {
    if (price > _limits.maxPerPaymentMicroCcd) {
      return 'Over the agent payment limit: ${formatCcd(price)}, the limit is '
          '${formatCcd(_limits.maxPerPaymentMicroCcd)} per payment.';
    }
    if (spentToday + price > _limits.dailyMicroCcd) {
      return 'Over the daily agent payment limit: ${formatCcd(price)} needed, '
          '${formatCcd(remainingToday)} left today.';
    }
    return null;
  }

  @visibleForTesting
  void resetForTest({AgentPaymentLimits? limits, bool loaded = true}) {
    _limits = limits ?? defaults;
    _spentDay = '';
    _spent = BigInt.zero;
    _loaded = loaded;
  }
}
