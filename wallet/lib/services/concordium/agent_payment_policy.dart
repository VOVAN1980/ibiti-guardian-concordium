import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'concordium_bridge.dart' show agentPayTokens, formatToken, microCcdPerCcd;

// ─────────────────────────────────────────────────────────────────────────────
// AgentPaymentPolicy — the owner's rules for payments the AI makes to other
// AI agents (Concordium, x402). Separate from the trading limits: these are
// small per-call payments for services such as a risk reading.
//
// The rules map onto a Protocol-Level Lock: which agents may be paid
// (allowed agents), with which asset (CCD or the EUDemo stablecoin), how much
// (per payment and per day, for each asset), until when (the AI permissions
// expiry set in AI Center).
//
// Raising a limit or allowing an agent needs the PIN (the screen asks before
// calling); lowering a limit or removing an agent does not. The bridge
// enforces the same rules plus its own hard caps.
// ─────────────────────────────────────────────────────────────────────────────

/// Limits for one asset, in millionths of it (microCCD for CCD; EUDemo also has
/// 6 decimals). The field names keep "MicroCcd" from the CCD-only version.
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

/// An agent the owner allows the AI to pay, by its Concordium badge.
class AllowedAgent {
  const AllowedAgent({required this.badge, this.name = ''});

  final String badge;

  /// The agent's name as the registry gives it; may be empty.
  final String name;

  Map<String, dynamic> toJson() => {'badge': badge, 'name': name};

  static AllowedAgent? fromJson(Object? j) {
    if (j is! Map) return null;
    final badge = (j['badge'] ?? '').toString().trim();
    if (!AgentPaymentPolicy.isBadgeId(badge)) return null;
    return AllowedAgent(badge: badge, name: (j['name'] ?? '').toString());
  }
}

class AgentPaymentPolicy extends ChangeNotifier {
  AgentPaymentPolicy._();
  static final AgentPaymentPolicy instance = AgentPaymentPolicy._();

  /// The owner allows at most this many agents.
  static const maxAllowedAgents = 20;

  /// A Concordium badge id: the registry's token address, base58.
  static bool isBadgeId(String s) => RegExp(r'^[A-Za-z0-9]{1,64}$').hasMatch(s);

  static bool isPayToken(String t) => agentPayTokens.contains(t);

  static BigInt _units(num v) => BigInt.from((v * microCcdPerCcd).round());

  /// The same hard caps as the bridge, per asset.
  static final Map<String, AgentPaymentLimits> hardCaps = {
    'CCD': AgentPaymentLimits(maxPerPaymentMicroCcd: _units(5), dailyMicroCcd: _units(20)),
    'EUDemo': AgentPaymentLimits(maxPerPaymentMicroCcd: _units(1), dailyMicroCcd: _units(5)),
  };

  static final Map<String, AgentPaymentLimits> defaultsByToken = {
    'CCD': AgentPaymentLimits(maxPerPaymentMicroCcd: _units(2), dailyMicroCcd: _units(10)),
    'EUDemo': AgentPaymentLimits(maxPerPaymentMicroCcd: _units(0.5), dailyMicroCcd: _units(2)),
  };

  /// CCD hard caps: 5 CCD per payment, 20 CCD a day.
  static BigInt get hardMaxPerPayment => hardCaps['CCD']!.maxPerPaymentMicroCcd;
  static BigInt get hardDailyCap => hardCaps['CCD']!.dailyMicroCcd;

  /// CCD defaults: 2 CCD per payment, 10 CCD a day.
  static AgentPaymentLimits get defaults => defaultsByToken['CCD']!;

  // Storage keys. CCD keeps the keys of the CCD-only version.
  static const _kMaxPer = {'CCD': 'agent_pay_max_per_micro_ccd', 'EUDemo': 'agent_pay_max_per_eudemo'};
  static const _kDaily = {'CCD': 'agent_pay_daily_micro_ccd', 'EUDemo': 'agent_pay_daily_eudemo'};
  static const _kSpent = 'agent_pay_spent_today';
  static const _kAllowed = 'agent_pay_allowed_agents';
  static const _kToken = 'agent_pay_token';

  Map<String, AgentPaymentLimits> _limits = Map.of(defaultsByToken);
  String _spentDay = '';
  Map<String, BigInt> _spent = {};
  String _payToken = 'CCD';
  bool _loaded = false;
  List<AllowedAgent> _allowed = const [];

  /// False until the list was saved once: [seedIfUnset] then starts it.
  bool _allowedSet = false;

  /// What the agent pays other agents with: CCD or EUDemo (the stablecoin).
  String get payToken => _payToken;

  AgentPaymentLimits limitsFor(String token) => _limits[token] ?? hardCaps['CCD']!;

  /// CCD limits.
  AgentPaymentLimits get limits => limitsFor('CCD');

  /// The agents the AI may pay ("recipients" of a Protocol-Level Lock). The
  /// AI pays no agent that is not on this list, whatever the mode.
  List<AllowedAgent> get allowedAgents => List.unmodifiable(_allowed);

  bool isAllowed(String badge) => _allowed.any((a) => a.badge == badge.trim());

  /// The gate refuses agent payments until the limits and today's spend
  /// are loaded (otherwise it could undercount today's payments).
  bool get isLoaded => _loaded;

  static String _today() => DateTime.now().toUtc().toIso8601String().substring(0, 10);

  /// What the AI paid to agents today in [token] (UTC day, as the bridge counts).
  BigInt spentTodayFor(String token) =>
      _spentDay == _today() ? (_spent[token] ?? BigInt.zero) : BigInt.zero;

  BigInt remainingTodayFor(String token) {
    final left = limitsFor(token).dailyMicroCcd - spentTodayFor(token);
    return left < BigInt.zero ? BigInt.zero : left;
  }

  /// CCD paid today / left today.
  BigInt get spentToday => spentTodayFor('CCD');
  BigInt get remainingToday => remainingTodayFor('CCD');

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final p = await SharedPreferences.getInstance();
    _limits = {
      for (final t in agentPayTokens)
        t: AgentPaymentLimits(
          maxPerPaymentMicroCcd: _clamp(
              BigInt.tryParse(p.getString(_kMaxPer[t]!) ?? '') ?? defaultsByToken[t]!.maxPerPaymentMicroCcd,
              hardCaps[t]!.maxPerPaymentMicroCcd),
          dailyMicroCcd: _clamp(
              BigInt.tryParse(p.getString(_kDaily[t]!) ?? '') ?? defaultsByToken[t]!.dailyMicroCcd,
              hardCaps[t]!.dailyMicroCcd),
        ),
    };
    _spent = {};
    try {
      final s = jsonDecode(p.getString(_kSpent) ?? '{}');
      if (s is Map) {
        _spentDay = (s['day'] ?? '').toString();
        // CCD is stored under "micro", as in the CCD-only version.
        _spent['CCD'] = BigInt.tryParse('${s['micro']}') ?? BigInt.zero;
        _spent['EUDemo'] = BigInt.tryParse('${s['EUDemo']}') ?? BigInt.zero;
      }
    } catch (_) {
      _spentDay = '';
      _spent = {};
    }
    final token = p.getString(_kToken) ?? 'CCD';
    _payToken = isPayToken(token) ? token : 'CCD';
    final rawAllowed = p.getString(_kAllowed);
    _allowedSet = rawAllowed != null;
    _allowed = const [];
    if (rawAllowed != null) {
      try {
        final list = jsonDecode(rawAllowed);
        if (list is List) {
          _allowed = [
            for (final j in list.take(maxAllowedAgents))
              if (AllowedAgent.fromJson(j) case final a?) a,
          ];
        }
      } catch (_) {
        // A damaged list allows nobody (fail closed); the owner adds agents again.
        _allowed = const [];
      }
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _saveAllowed() async {
    _allowedSet = true;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAllowed, jsonEncode([for (final a in _allowed) a.toJson()]));
    notifyListeners();
  }

  Future<void> _saveSpent() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSpent, jsonEncode({
      'day': _spentDay,
      'micro': (_spent['CCD'] ?? BigInt.zero).toString(),
      'EUDemo': (_spent['EUDemo'] ?? BigInt.zero).toString(),
    }));
  }

  /// The first time the list is needed, it starts with the agent this build
  /// already pays (the IBITI Risk Oracle). After that only the owner changes it.
  Future<void> seedIfUnset(String badge, String name) async {
    await ensureLoaded();
    final b = badge.trim();
    if (_allowedSet || !isBadgeId(b)) return;
    _allowed = [AllowedAgent(badge: b, name: name)];
    await _saveAllowed();
  }

  /// The caller asks for the PIN first: allowing an agent loosens the policy.
  /// Returns false when the badge is not valid or the list is full.
  Future<bool> allowAgent(String badge, String name) async {
    await ensureLoaded();
    final b = badge.trim();
    if (!isBadgeId(b)) return false;
    if (isAllowed(b)) return true;
    if (_allowed.length >= maxAllowedAgents) return false;
    _allowed = [..._allowed, AllowedAgent(badge: b, name: name)];
    await _saveAllowed();
    return true;
  }

  /// Removing an agent only tightens the policy: no PIN.
  Future<void> removeAgent(String badge) async {
    await ensureLoaded();
    final b = badge.trim();
    if (!isAllowed(b)) return;
    _allowed = [for (final a in _allowed) if (a.badge != b) a];
    await _saveAllowed();
  }

  /// Which asset the agent pays with. Each asset keeps its own limits, both set
  /// by the owner, so switching needs no PIN.
  Future<void> setPayToken(String token) async {
    await ensureLoaded();
    if (!isPayToken(token) || token == _payToken) return;
    _payToken = token;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kToken, token);
    notifyListeners();
  }

  static BigInt _clamp(BigInt v, BigInt cap) {
    if (v < BigInt.zero) return BigInt.zero;
    return v > cap ? cap : v;
  }

  /// The caller asks for the PIN first when [AgentPaymentLimits.loosens].
  Future<void> setLimitsFor(String token, AgentPaymentLimits next) async {
    await ensureLoaded();
    if (!isPayToken(token)) return;
    final cap = hardCaps[token]!;
    _limits = {
      ..._limits,
      token: AgentPaymentLimits(
        maxPerPaymentMicroCcd: _clamp(next.maxPerPaymentMicroCcd, cap.maxPerPaymentMicroCcd),
        dailyMicroCcd: _clamp(next.dailyMicroCcd, cap.dailyMicroCcd),
      ),
    };
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMaxPer[token]!, _limits[token]!.maxPerPaymentMicroCcd.toString());
    await p.setString(_kDaily[token]!, _limits[token]!.dailyMicroCcd.toString());
    notifyListeners();
  }

  /// CCD limits.
  Future<void> setLimits(AgentPaymentLimits next) => setLimitsFor('CCD', next);

  Future<void> recordPaymentFor(String token, BigInt units) async {
    await ensureLoaded();
    final day = _today();
    if (_spentDay != day) {
      _spentDay = day;
      _spent = {};
    }
    _spent[token] = (_spent[token] ?? BigInt.zero) + units;
    await _saveSpent();
    notifyListeners();
  }

  Future<void> recordPayment(BigInt micro) => recordPaymentFor('CCD', micro);

  /// Takes the bridge's count of today's payments when it is higher (a payment
  /// whose answer never reached the app, or one made before a reinstall).
  Future<void> syncSpentTodayFor(String token, BigInt? bridgeSpent) async {
    if (bridgeSpent == null) return;
    await ensureLoaded();
    if (bridgeSpent <= spentTodayFor(token)) return;
    if (_spentDay != _today()) {
      _spentDay = _today();
      _spent = {};
    }
    _spent[token] = bridgeSpent;
    await _saveSpent();
    notifyListeners();
  }

  Future<void> syncSpentToday(BigInt? bridgeSpent) => syncSpentTodayFor('CCD', bridgeSpent);

  /// English reason when [price] (in [token]) is over a limit; null when it fits.
  String? blockReasonFor(String token, BigInt price) {
    final l = limitsFor(token);
    if (price > l.maxPerPaymentMicroCcd) {
      return 'Over the agent payment limit: ${formatToken(price, token)}, the limit is '
          '${formatToken(l.maxPerPaymentMicroCcd, token)} per payment.';
    }
    if (spentTodayFor(token) + price > l.dailyMicroCcd) {
      return 'Over the daily agent payment limit: ${formatToken(price, token)} needed, '
          '${formatToken(remainingTodayFor(token), token)} left today.';
    }
    return null;
  }

  String? blockReason(BigInt price) => blockReasonFor('CCD', price);

  @visibleForTesting
  void resetForTest({
    AgentPaymentLimits? limits,
    AgentPaymentLimits? stableLimits,
    bool loaded = true,
    List<String>? allowedBadges,
    String payToken = 'CCD',
  }) {
    _limits = {
      'CCD': limits ?? defaultsByToken['CCD']!,
      'EUDemo': stableLimits ?? defaultsByToken['EUDemo']!,
    };
    _spentDay = '';
    _spent = {};
    _payToken = payToken;
    _loaded = loaded;
    _allowed = [for (final b in allowedBadges ?? const <String>[]) AllowedAgent(badge: b)];
    _allowedSet = allowedBadges != null;
  }
}
