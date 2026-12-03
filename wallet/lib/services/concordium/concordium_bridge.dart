import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/utils/guardian_logger.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ConcordiumBridge — the wallet's link to its Concordium agent.
//
// The bridge (repo ibiti-guardian-concordium, folder bridge/) holds the agent's
// testnet keys, checks Concordium badges, pays other agents over x402 with
// sponsored fees, keeps the hash-chained audit log and anchors it on chain.
// The wallet decides WHETHER to pay (AI mode, PIN, limits); the bridge re-checks
// the limits and refuses on its own when the policy says no.
//
// On a phone the bridge is reached over USB: `adb reverse tcp:8787 tcp:8787`.
// ─────────────────────────────────────────────────────────────────────────────

/// 1 CCD = 1,000,000 microCCD.
const int microCcdPerCcd = 1000000;

String formatCcd(BigInt micro) => formatToken(micro, 'CCD');

/// What the agent can pay other agents with: native CCD, or EUDemo, Concordium's
/// allow-listed test euro stablecoin (a protocol-level token). Both use 6 decimals,
/// so every amount is in millionths of its asset.
const List<String> agentPayTokens = ['CCD', 'EUDemo'];

/// "1500000" millionths of [token] → "1.5 EUDemo".
String formatToken(BigInt units, String token) {
  final whole = units ~/ BigInt.from(microCcdPerCcd);
  final frac = (units % BigInt.from(microCcdPerCcd)).toInt();
  if (frac == 0) return '$whole $token';
  final digits = frac.toString().padLeft(6, '0').replaceFirst(RegExp(r'0+$'), '');
  return '$whole.$digits $token';
}

/// The five checks a Concordium badge must pass before Guardian deals with an
/// agent: registered in the trusted registry, active, card at the registered
/// URL, card bytes match the on-chain hash, card owner = on-chain owner.
class BadgeVerdict {
  BadgeVerdict({
    required this.badge,
    required this.ok,
    required this.checks,
    required this.issues,
    this.owner,
    this.agentWallet,
    this.name,
  });

  final String badge;
  final bool ok;
  final Map<String, bool> checks;
  final List<String> issues;
  final String? owner;
  final String? agentWallet;

  /// The agent's name in the registry, when the bridge could read it.
  final String? name;

  int get passed => checks.values.where((v) => v).length;

  factory BadgeVerdict.fromJson(Map<String, dynamic> j) => BadgeVerdict(
        badge: (j['badge'] ?? '').toString(),
        ok: j['ok'] == true,
        checks: {
          for (final e in ((j['checks'] as Map?) ?? const {}).entries)
            e.key.toString(): e.value == true,
        },
        issues: [for (final i in (j['issues'] as List?) ?? const []) i.toString()],
        owner: j['owner']?.toString(),
        agentWallet: j['agentWallet']?.toString(),
        name: (j['name'] == null || '${j['name']}'.trim().isEmpty) ? null : '${j['name']}'.trim(),
      );

  Map<String, dynamic> toJson() => {
        'badge': badge,
        'ok': ok,
        'checks': checks,
        'issues': issues,
        'owner': owner,
        'agentWallet': agentWallet,
        if (name != null) 'name': name,
      };
}

class OwnerProofStatus {
  OwnerProofStatus({
    required this.verified,
    required this.statements,
    this.at,
    this.recordUrl,
    this.pinTxUrl,
  });

  final bool verified;
  final List<String> statements;
  final String? at;
  final String? recordUrl;
  final String? pinTxUrl;
}

class AuditAnchor {
  AuditAnchor({required this.seq, required this.head, required this.url, this.ts});
  final int seq;
  final String head;
  final String url;
  final String? ts;

  static AuditAnchor? fromJson(Object? j) {
    if (j is! Map) return null;
    return AuditAnchor(
      seq: (j['seq'] as num?)?.toInt() ?? 0,
      head: (j['head'] ?? '').toString(),
      url: (j['url'] ?? '').toString(),
      ts: j['ts']?.toString(),
    );
  }
}

class ConcordiumStatus {
  ConcordiumStatus({
    required this.network,
    required this.guardianBadge,
    required this.guardian,
    required this.oracleBadge,
    required this.oraclePriceMicroCcd,
    required this.agentAddress,
    required this.agentBalanceMicroCcd,
    required this.agentUrl,
    required this.spentTodayMicroCcd,
    required this.ownerAddress,
    required this.ownerProof,
    required this.auditEntries,
    required this.auditIntact,
    required this.lastAnchor,
    this.evmLink,
    this.oraclePrices = const {},
    this.agentTokens = const {},
    this.spentTodayByToken = const {},
  });

  final String network;
  final String guardianBadge;
  final BadgeVerdict? guardian;
  final String oracleBadge;
  final BigInt oraclePriceMicroCcd;

  /// The oracle's price per asset (millionths), e.g. {CCD: 1000000, EUDemo: 100000}.
  final Map<String, BigInt> oraclePrices;

  /// The agent wallet's protocol-level token balances (millionths), e.g. {EUDemo: …}.
  final Map<String, BigInt?> agentTokens;

  /// What the bridge counted as paid today per asset (millionths).
  final Map<String, BigInt> spentTodayByToken;

  /// The oracle's price in [token]; CCD falls back to the single price older bridges send.
  BigInt? priceFor(String token) =>
      oraclePrices[token] ?? (token == 'CCD' && oraclePriceMicroCcd > BigInt.zero ? oraclePriceMicroCcd : null);

  /// What the bridge counted as paid today in [token].
  BigInt? spentFor(String token) =>
      spentTodayByToken[token] ?? (token == 'CCD' ? spentTodayMicroCcd : null);
  final String agentAddress;

  /// Null when the bridge could not read it from the node just now.
  final BigInt? agentBalanceMicroCcd;
  final String agentUrl;

  /// What the bridge counted as paid today (UTC), including unconfirmed payments.
  final BigInt? spentTodayMicroCcd;
  final String ownerAddress;
  final OwnerProofStatus? ownerProof;
  final int auditEntries;
  final bool auditIntact;
  final AuditAnchor? lastAnchor;

  /// The wallet's EVM address linked to the agent (CIS-8), or null.
  final EvmLinkStatus? evmLink;

  factory ConcordiumStatus.fromJson(Map<String, dynamic> j) {
    final g = (j['guardian'] as Map?) ?? const {};
    final o = (j['oracle'] as Map?) ?? const {};
    final w = (j['agentWallet'] as Map?) ?? const {};
    final own = (j['owner'] as Map?) ?? const {};
    final p = own['proof'] as Map?;
    final pin = p?['pinned'] as Map?;
    final a = (j['audit'] as Map?) ?? const {};
    return ConcordiumStatus(
      network: (j['network'] ?? '').toString(),
      guardianBadge: (g['badge'] ?? '').toString(),
      guardian: g['verdict'] is Map
          ? BadgeVerdict.fromJson(Map<String, dynamic>.from(g['verdict'] as Map))
          : null,
      oracleBadge: (o['badge'] ?? '').toString(),
      oraclePriceMicroCcd: BigInt.tryParse('${o['price']}') ?? BigInt.zero,
      agentAddress: (w['address'] ?? '').toString(),
      agentBalanceMicroCcd: BigInt.tryParse('${w['balanceMicroCcd']}'),
      agentUrl: (w['url'] ?? '').toString(),
      spentTodayMicroCcd: BigInt.tryParse('${j['spentTodayMicroCcd']}'),
      ownerAddress: (own['address'] ?? '').toString(),
      ownerProof: p == null
          ? null
          : OwnerProofStatus(
              verified: p['verified'] == true,
              statements: [for (final s in (p['statements'] as List?) ?? const []) s.toString()],
              at: p['at']?.toString(),
              recordUrl: pin?['recordUrl']?.toString(),
              pinTxUrl: pin?['tx']?.toString(),
            ),
      auditEntries: (a['entries'] as num?)?.toInt() ?? 0,
      auditIntact: a['intact'] == true,
      lastAnchor: AuditAnchor.fromJson(a['lastAnchor']),
      evmLink: EvmLinkStatus.fromJson(j['evmLink']),
      oraclePrices: _amounts(o['prices']),
      agentTokens: {
        for (final e in ((w['tokens'] as Map?) ?? const {}).entries)
          if (agentPayTokens.contains('${e.key}')) '${e.key}': BigInt.tryParse('${e.value}'),
      },
      spentTodayByToken: _amounts(j['spentToday']),
    );
  }

  /// {"CCD": "1000000", "EUDemo": "100000"} → amounts of the assets the wallet knows.
  static Map<String, BigInt> _amounts(Object? m) => {
        if (m is Map)
          for (final e in m.entries)
            if (agentPayTokens.contains('${e.key}') && BigInt.tryParse('${e.value}') != null)
              '${e.key}': BigInt.parse('${e.value}'),
      };
}

/// The wallet's EVM address registered for the agent in the CIS-8 External Key Registry.
class EvmLinkStatus {
  EvmLinkStatus({required this.address, required this.namespace, this.registerUrl, this.referenceUrl});
  final String address;
  final String namespace;
  final String? registerUrl;
  final String? referenceUrl;

  static EvmLinkStatus? fromJson(Object? j) {
    if (j is! Map || j['address'] == null) return null;
    return EvmLinkStatus(
      address: j['address'].toString(),
      namespace: (j['namespace'] ?? '').toString(),
      registerUrl: (j['register'] ?? (j['urls'] is Map ? (j['urls'] as Map)['register'] : null))?.toString(),
      referenceUrl: (j['reference'] ?? (j['urls'] is Map ? (j['urls'] as Map)['reference'] : null))?.toString(),
    );
  }
}

/// One entry of the agent's hash-chained audit log.
class AgentAuditEntry {
  AgentAuditEntry({
    required this.seq,
    required this.ts,
    required this.type,
    required this.details,
    required this.hash,
  });

  final int seq;
  final String ts;
  final String type;
  final Map<String, dynamic> details;
  final String hash;

  factory AgentAuditEntry.fromJson(Map<String, dynamic> j) => AgentAuditEntry(
        seq: (j['seq'] as num?)?.toInt() ?? 0,
        ts: (j['ts'] ?? '').toString(),
        type: (j['type'] ?? '').toString(),
        details: Map<String, dynamic>.from((j['details'] as Map?) ?? const {}),
        hash: (j['hash'] ?? '').toString(),
      );
}

class AgentAudit {
  AgentAudit({required this.entries, required this.anchors, required this.intact});
  final List<AgentAuditEntry> entries;
  final List<AuditAnchor> anchors;
  final bool intact;
}

/// The wallet's policy decision sent with a paid call; the bridge re-checks it.
class AgentPaymentPolicyDecision {
  const AgentPaymentPolicyDecision({
    required this.mode,
    required this.pinRequired,
    required this.pinConfirmed,
    required this.maxPerPaymentMicroCcd,
    required this.dailyLimitMicroCcd,
    required this.confirmedPriceMicroCcd,
    required this.allowedAgents,
    this.asset = 'CCD',
  });

  /// advisor | manual | autonomous
  final String mode;
  final bool pinRequired;
  final bool pinConfirmed;

  /// The limits of [asset], in millionths of it (microCCD for CCD).
  final BigInt maxPerPaymentMicroCcd;
  final BigInt dailyLimitMicroCcd;

  /// The price the owner (or the autonomous policy) approved: the bridge pays
  /// nothing above it.
  final BigInt confirmedPriceMicroCcd;

  /// Badges of the agents the owner allows the AI to pay; the bridge pays no other.
  final List<String> allowedAgents;

  /// What the agent pays with: CCD or EUDemo (the stablecoin).
  final String asset;

  Map<String, dynamic> toJson() => {
        'mode': mode,
        'pinRequired': pinRequired,
        'pinConfirmed': pinConfirmed,
        'asset': asset,
        'maxPerPayment': maxPerPaymentMicroCcd.toString(),
        'dailyLimit': dailyLimitMicroCcd.toString(),
        'confirmedPrice': confirmedPriceMicroCcd.toString(),
        // The same values under the names bridges before the stablecoin read (CCD only).
        'maxPerPaymentMicroCcd': maxPerPaymentMicroCcd.toString(),
        'dailyLimitMicroCcd': dailyLimitMicroCcd.toString(),
        'confirmedPriceMicroCcd': confirmedPriceMicroCcd.toString(),
        'allowedAgents': allowedAgents,
      };
}

class RiskReadingResult {
  RiskReadingResult({
    required this.paid,
    this.refusedReason,
    this.reading,
    this.amountMicroCcd,
    this.asset = 'CCD',
    this.txHash,
    this.txUrl,
  });

  final bool paid;
  final String? refusedReason;
  final Map<String, dynamic>? reading;

  /// The amount paid, in millionths of [asset] (microCCD for CCD).
  final BigInt? amountMicroCcd;
  final String asset;
  final String? txHash;
  final String? txUrl;
}

class ConcordiumBridgeException implements Exception {
  ConcordiumBridgeException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The request may have reached the bridge: for a payment the outcome is unknown.
class ConcordiumBridgeTimeout extends ConcordiumBridgeException {
  ConcordiumBridgeTimeout(super.message);
}

class ConcordiumBridge {
  ConcordiumBridge._();
  static final ConcordiumBridge instance = ConcordiumBridge._();
  static const _log = GuardianLogger('Concordium');

  /// Override with --dart-define=CONCORDIUM_BRIDGE=http://host:port
  static const String baseUrl = String.fromEnvironment(
    'CONCORDIUM_BRIDGE',
    defaultValue: 'http://127.0.0.1:8787',
  );

  /// Pairs this build with the owner's bridge (bridge/data/app-token.txt):
  /// --dart-define=CONCORDIUM_BRIDGE_TOKEN=...
  static const String _token = String.fromEnvironment('CONCORDIUM_BRIDGE_TOKEN');

  static Map<String, String> get _headers => {
        if (_token.isNotEmpty) 'X-Guardian-Token': _token,
      };

  /// Tests replace the transport.
  http.Client client = http.Client();

  static const _timeout = Duration(seconds: 20);

  /// A paid call waits for the payment to settle on chain.
  static const _payTimeout = Duration(seconds: 90);

  Future<Map<String, dynamic>> _get(String path) async {
    final http.Response res;
    try {
      res = await client.get(Uri.parse('$baseUrl$path'), headers: _headers).timeout(_timeout);
    } catch (e) {
      _log.w('GET $path failed: $e');
      throw ConcordiumBridgeException(
          'The Concordium bridge is not reachable at $baseUrl.');
    }
    return _decode(res, path);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body,
      {Duration timeout = _timeout,
      bool allowRefusal = false,
      bool moneyMoves = false}) async {
    final j = await _postAny(path, body,
        timeout: timeout, allowRefusal: allowRefusal, moneyMoves: moneyMoves);
    if (j is Map) return Map<String, dynamic>.from(j);
    throw ConcordiumBridgeException('Unexpected answer from the bridge on $path.');
  }

  /// POST whose answer may also be JSON null (nothing to anchor).
  /// [moneyMoves]: a payment. Once the request may have left, a lost answer
  /// means "outcome unknown", never "not paid"; only a refused connection
  /// (nothing was sent) is a plain "not reachable".
  Future<Object?> _postAny(String path, Map<String, dynamic> body,
      {Duration timeout = _timeout,
      bool allowRefusal = false,
      bool moneyMoves = false}) async {
    final http.Response res;
    try {
      res = await client
          .post(Uri.parse('$baseUrl$path'),
              headers: {..._headers, 'Content-Type': 'application/json'},
              body: jsonEncode(body))
          .timeout(timeout);
    } on TimeoutException {
      throw ConcordiumBridgeTimeout(
          'The Concordium bridge did not answer in time. Check the audit log '
          'before trying again.');
    } catch (e) {
      _log.w('POST $path failed: $e');
      final refused = '$e'.toLowerCase().contains('connection refused');
      if (moneyMoves && !refused) {
        throw ConcordiumBridgeTimeout(
            'The connection to the Concordium bridge broke during the payment. '
            'Check the audit log before trying again.');
      }
      throw ConcordiumBridgeException(
          'The Concordium bridge is not reachable at $baseUrl.');
    }
    if (res.statusCode != 200 && !(allowRefusal && (res.statusCode == 403 || res.statusCode == 400))) {
      throw ConcordiumBridgeException(_statusMessage(res.statusCode, path));
    }
    return _parse(res.body, path);
  }

  static String _statusMessage(int code, String path) => code == 401
      ? 'The Concordium bridge does not know this app: build it with the '
          'bridge\'s app token (bridge/data/app-token.txt).'
      : 'The Concordium bridge answered $code on $path.';

  Map<String, dynamic> _decode(http.Response res, String path) {
    if (res.statusCode != 200) {
      throw ConcordiumBridgeException(_statusMessage(res.statusCode, path));
    }
    final j = _parse(res.body, path);
    if (j is Map) return Map<String, dynamic>.from(j);
    throw ConcordiumBridgeException('Unexpected answer from the bridge on $path.');
  }

  Object? _parse(String body, String path) {
    try {
      return jsonDecode(body);
    } catch (_) {
      throw ConcordiumBridgeException('Unexpected answer from the bridge on $path.');
    }
  }

  Future<ConcordiumStatus> status() async =>
      ConcordiumStatus.fromJson(await _get('/status'));

  /// Checks a Concordium badge against the CIS-8004 registry (five checks).
  Future<BadgeVerdict> checkBadge(String badge) async =>
      BadgeVerdict.fromJson(await _post('/badge/check', {'badge': badge.trim()}));

  /// Buys one risk reading of an EVM wallet request from the IBITI Risk Oracle.
  /// [request] is an EIP-1193 request: {method, params, chainId}.
  Future<RiskReadingResult> buyRiskReading(
    Map<String, dynamic> request,
    AgentPaymentPolicyDecision policy,
  ) async {
    final j = await _post(
      '/pay/risk-reading',
      {'request': request, 'policy': policy.toJson()},
      timeout: _payTimeout,
      allowRefusal: true,
      moneyMoves: true,
    );
    if (j['refused'] == true) {
      return RiskReadingResult(paid: false, refusedReason: j['reason']?.toString());
    }
    final pay = (j['payment'] as Map?) ?? const {};
    final tx = pay['tx']?.toString();
    if (tx == null || tx.isEmpty) {
      // The bridge never answers a paid call without a settlement; treat it as refused.
      return RiskReadingResult(paid: false, refusedReason: 'no settlement proof');
    }
    return RiskReadingResult(
      paid: true,
      reading: j['reading'] is Map ? Map<String, dynamic>.from(j['reading'] as Map) : null,
      amountMicroCcd: BigInt.tryParse('${pay['amount'] ?? pay['amountMicroCcd']}'),
      asset: (pay['asset'] ?? 'CCD').toString(),
      txHash: tx,
      txUrl: pay['url']?.toString(),
    );
  }

  Future<AgentAudit> audit() async {
    final j = await _get('/audit');
    return AgentAudit(
      entries: [
        for (final e in (j['entries'] as List?) ?? const [])
          if (e is Map) AgentAuditEntry.fromJson(Map<String, dynamic>.from(e)),
      ],
      anchors: [
        for (final a in (j['anchors'] as List?) ?? const [])
          if (AuditAnchor.fromJson(a) case final anchor?) anchor,
      ],
      intact: j['intact'] == true,
    );
  }

  /// Anchors the current audit-log head on chain (RegisterData).
  /// Records a payment the wallet refused on its own (mode, PIN declined, over a limit, EPK paused)
  /// in the bridge's hash-chained audit log. Best effort: never throws.
  Future<void> reportRefusal({
    required String reason,
    required String mode,
    BigInt? priceMicroCcd,
    String asset = 'CCD',
  }) async {
    try {
      await _postAny('/audit/refusal', {
        'service': 'risk-reading',
        'reason': reason,
        'mode': mode,
        'asset': asset,
        if (priceMicroCcd != null) 'price': priceMicroCcd.toString(),
        if (priceMicroCcd != null && asset == 'CCD') 'priceMicroCcd': priceMicroCcd.toString(),
      });
    } catch (e) {
      _log.w('refusal not recorded: $e');
    }
  }

  /// The owner changed the agent payment rules (an agent allowed or removed, limits
  /// changed): the change goes into the same hash-chained audit log. Best effort.
  Future<void> reportPolicyChange(String change,
      {String? badge, String? asset, Map<String, String>? limits}) async {
    try {
      await _postAny('/audit/policy', {
        'change': change,
        if (badge != null) 'badge': badge,
        if (asset != null) 'asset': asset,
        if (limits != null) 'limits': limits,
      });
    } catch (e) {
      _log.w('policy change not recorded: $e');
    }
  }

  /// Link the wallet's EVM address to the agent, step 1: the message that reveals the public key.
  Future<String> evmLinkMessage(String address) async {
    final j = await _post('/evm-link/message', {'address': address});
    return (j['message'] ?? '').toString();
  }

  /// Step 2: the signed message → the CIS-8 canonical bytes (0x-hex) to sign next.
  Future<String> evmLinkPrepare(String address, String signature) async {
    final j = await _post('/evm-link/prepare', {'address': address, 'signature': signature}, allowRefusal: true);
    final hex = j['canonicalHex']?.toString();
    if (hex == null) throw ConcordiumBridgeException((j['error'] ?? 'The bridge refused the signature.').toString());
    return hex;
  }

  /// Step 3: the signed canonical bytes → registered in CIS-8 and set on the agent (two transactions).
  Future<EvmLinkStatus> evmLinkComplete(String address, String signature) async {
    final j = await _post('/evm-link/complete', {'address': address, 'signature': signature},
        timeout: _payTimeout, allowRefusal: true);
    final link = EvmLinkStatus.fromJson(j);
    if (link == null) throw ConcordiumBridgeException((j['error'] ?? 'The link was not recorded.').toString());
    return link;
  }

  /// Null when there is nothing new to anchor.
  Future<AuditAnchor?> anchor() async =>
      AuditAnchor.fromJson(await _postAny('/audit/anchor', const {}, timeout: _payTimeout));
}
