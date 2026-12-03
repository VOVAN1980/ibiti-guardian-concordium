import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/concordium/agent_payment_policy.dart';
import 'package:ibiti_guardian/services/concordium/concordium_agent_tools.dart';
import 'package:ibiti_guardian/services/concordium/concordium_bridge.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_signer.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/theme/guardian_text_styles.dart';
import 'package:ibiti_guardian/widgets/guardian_glass_card.dart';
import 'package:url_launcher/url_launcher.dart';

/// «Concordium Trust»: Guardian's registered AI agent, the owner's
/// zero-knowledge proof, the agent payment limits, badge checks of other
/// agents, a paid risk reading, and the hash-chained audit log anchored on
/// Concordium.
class ConcordiumTrustScreen extends StatefulWidget {
  const ConcordiumTrustScreen({super.key});

  @override
  State<ConcordiumTrustScreen> createState() => _ConcordiumTrustScreenState();
}

/// The English default is used as is when the key is missing, so the values
/// are filled in here as well.
String _l(String key, String en, [Map<String, Object> args = const {}]) {
  var s = LocalizationService.instance.t('ct_$key', {...args, 'default': en});
  args.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  return s;
}

/// The five badge checks, in the order the registry runs them.
const _checkLabels = <String, String>{
  'trustedRegistry': 'Registered in the trusted registry',
  'active': 'Active',
  'sameUrl': 'Agent card at the registered URL',
  'sameBytes': 'Card bytes match the on-chain hash',
  'sameOwner': 'Card owner = on-chain owner',
};

/// A sample wallet request for the oracle: an unlimited USDT approval on BNB
/// Chain to an unknown spender, the classic drainer setup.
const _demoRequest = {
  'to': '0x55d398326f99059fF775485246999027B3197955',
  'data': '0x095ea7b3'
      '000000000000000000000000000000000000000000000000000000000000dead'
      'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
  'chain_id': 56,
};

class _ConcordiumTrustScreenState extends State<ConcordiumTrustScreen> {
  final _bridge = ConcordiumBridge.instance;
  final _policy = AgentPaymentPolicy.instance;
  final _badgeCtrl = TextEditingController();

  ConcordiumStatus? _status;
  AgentAudit? _audit;
  String? _error;
  bool _loading = true;

  BadgeVerdict? _checked;
  bool _checking = false;
  String? _checkError;

  bool _buying = false;
  Map<String, dynamic>? _purchase;

  bool _anchoring = false;
  bool _linking = false;
  String? _linkError;

  @override
  void initState() {
    super.initState();
    _policy.addListener(_onPolicy);
    _refresh();
  }

  @override
  void dispose() {
    _policy.removeListener(_onPolicy);
    _badgeCtrl.dispose();
    super.dispose();
  }

  void _onPolicy() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _policy.ensureLoaded();
      final results = await Future.wait([_bridge.status(), _bridge.audit()]);
      final status = results[0] as ConcordiumStatus;
      for (final t in agentPayTokens) {
        await _policy.syncSpentTodayFor(t, status.spentFor(t));
      }
      await _policy.seedIfUnset(status.oracleBadge, 'IBITI Risk Oracle');
      if (!mounted) return;
      setState(() {
        _status = status;
        _audit = results[1] as AgentAudit;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ConcordiumBridgeException ? e.message : '$e';
        _loading = false;
      });
    }
  }

  Future<void> _open(String? url) async {
    if (url == null || url.isEmpty) return;
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _checkBadge() async {
    final badge = _badgeCtrl.text.trim();
    if (badge.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _checked = null;
      _checkError = null;
    });
    try {
      final v = await _bridge.checkBadge(badge);
      if (mounted) setState(() => _checked = v);
    } catch (e) {
      if (mounted) {
        setState(() => _checkError = e is ConcordiumBridgeException ? e.message : '$e');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _buyReading() async {
    setState(() {
      _buying = true;
      _purchase = null;
    });
    try {
      final out = await ConcordiumAgentTools.execute(
          'buy_risk_reading', jsonEncode(_demoRequest),
          source: 'ui');
      if (!mounted) return;
      setState(() => _purchase = Map<String, dynamic>.from(jsonDecode(out) as Map));
      await _refresh();
    } finally {
      if (mounted) setState(() => _buying = false);
    }
  }

  Future<void> _anchor() async {
    setState(() => _anchoring = true);
    try {
      final a = await _bridge.anchor();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(a == null
            ? _l('nothingToAnchor', 'The audit log is empty: nothing to anchor.')
            : _l('anchored', 'Audit log anchored on Concordium (entry #{seq}).', {'seq': a.seq})),
      ));
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e is ConcordiumBridgeException ? e.message : '$e')));
    } finally {
      if (mounted) setState(() => _anchoring = false);
    }
  }

  /// Links the wallet's EVM address to the agent: PIN, then two message signatures by the wallet's own key
  /// (no transaction, no funds), then the bridge writes the link on Concordium.
  Future<void> _linkEvm() async {
    // The primary EVM address: the one the embedded wallet signs with.
    final address = IBITIVaultService.instance.addressForChain('bsc');
    if (address.isEmpty) {
      setState(() => _linkError = _l('evmNoWallet', 'No wallet address yet.'));
      return;
    }
    if (!await VaultUnlockScreen.requireAuth(context, forceSetup: true)) return;
    setState(() {
      _linking = true;
      _linkError = null;
    });
    try {
      final signer = IBITIVaultSigner.instance;
      final message = await _bridge.evmLinkMessage(address);
      final messageHex = '0x${utf8.encode(message).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
      final sig1 = await signer.signDappMessageHex(messageHex, expectedAddress: address, canProceed: () => mounted);
      if (sig1 == null) throw ConcordiumBridgeException(_l('evmSignFailed', 'The wallet did not sign.'));
      final canonical = await _bridge.evmLinkPrepare(address, sig1);
      final sig2 = await signer.signDappMessageHex(canonical, expectedAddress: address, canProceed: () => mounted);
      if (sig2 == null) throw ConcordiumBridgeException(_l('evmSignFailed', 'The wallet did not sign.'));
      await _bridge.evmLinkComplete(address, sig2);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_l('evmLinked', 'Wallet address linked to the agent on Concordium.'))));
      }
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _linkError = e is ConcordiumBridgeException ? e.message : '$e');
    } finally {
      if (mounted) setState(() => _linking = false);
    }
  }

  /// Edits the limits of the asset the agent pays with now.
  Future<void> _editLimits() async {
    final token = _policy.payToken;
    final current = _policy.limitsFor(token);
    final next = await showDialog<AgentPaymentLimits>(
      context: context,
      builder: (_) => _LimitsDialog(current: current, token: token),
    );
    if (next == null || !mounted) return;
    // Raising a limit needs the PIN; lowering does not.
    if (next.loosens(current) &&
        !await VaultUnlockScreen.requireAuth(context, forceSetup: true)) {
      return;
    }
    await _policy.setLimitsFor(token, next);
    final saved = _policy.limitsFor(token);
    await _bridge.reportPolicyChange('limits_changed', asset: token, limits: {
      'perPayment': saved.maxPerPaymentMicroCcd.toString(),
      'daily': saved.dailyMicroCcd.toString(),
    });
    await _refresh();
  }

  /// CCD or EUDemo: each keeps its own limits, both set by the owner, so no PIN.
  Future<void> _setPayToken(String token) async {
    if (token == _policy.payToken) return;
    await _policy.setPayToken(token);
    await _bridge.reportPolicyChange('asset_changed', asset: token);
    await _refresh();
  }

  /// Allowing an agent loosens the rules: PIN first. Only a badge that passed all five checks.
  Future<void> _allowChecked() async {
    final v = _checked;
    if (v == null || !v.ok) return;
    if (!await VaultUnlockScreen.requireAuth(context, forceSetup: true)) return;
    final ok = await _policy.allowAgent(v.badge, v.name ?? '');
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_l('allowFull', 'The list is full ({n} agents). Remove one first.',
              {'n': AgentPaymentPolicy.maxAllowedAgents}))));
      return;
    }
    await _bridge.reportPolicyChange('agent_allowed', badge: v.badge);
    await _refresh();
  }

  /// Removing an agent only tightens the rules: no PIN.
  Future<void> _removeAgent(String badge) async {
    await _policy.removeAgent(badge);
    await _bridge.reportPolicyChange('agent_removed', badge: badge);
    await _refresh();
  }

  /// When the AI permissions set in AI Center run out; agent payments stop then too.
  String _expiryText() {
    final e = AiControlService.instance.settings.permissionsExpiry?.toLocal();
    if (e == null) return _l('noExpiry', 'No expiry');
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(e.day)}.${two(e.month)}.${e.year} ${two(e.hour)}:${two(e.minute)}';
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GuardianColors.background,
      appBar: AppBar(
        backgroundColor: GuardianColors.background,
        title: Text(_l('title', 'Concordium Trust'), style: GuardianTextStyles.titleMedium),
        actions: [
          IconButton(
            tooltip: _l('refresh', 'Refresh'),
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            if (_loading && _status == null)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _status == null)
              _offline()
            else ...[
              if (_error != null) _staleBanner(),
              _agentCard(),
              const SizedBox(height: 12),
              _ownerCard(),
              const SizedBox(height: 12),
              _evmCard(),
              const SizedBox(height: 12),
              _limitsCard(),
              const SizedBox(height: 12),
              _checkCard(),
              const SizedBox(height: 12),
              _oracleCard(),
              const SizedBox(height: 12),
              _auditCard(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _offline() => GuardianGlassCard(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.link_off_rounded, color: GuardianColors.warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_l('offline', 'Bridge not reachable'), style: GuardianTextStyles.headline),
            ),
          ]),
          const SizedBox(height: 10),
          Text(_error ?? '', style: GuardianTextStyles.bodySecondary),
          const SizedBox(height: 10),
          Text(
            _l('offlineHint',
                'Start the bridge on the PC (npm start in bridge/) and connect the phone over USB: adb reverse tcp:8787 tcp:8787'),
            style: GuardianTextStyles.caption,
          ),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _refresh, child: Text(_l('retry', 'Try again'))),
        ]),
      );

  /// The last refresh failed: what is shown may be out of date.
  Widget _staleBanner() => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: GuardianColors.warning.withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          const Icon(Icons.warning_amber_rounded, color: GuardianColors.warning, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${_l('stale', 'Could not refresh; this may be out of date.')} ${_error ?? ''}',
              style: GuardianTextStyles.caption.copyWith(color: GuardianColors.warning),
            ),
          ),
        ]),
      );

  Widget _section(IconData icon, String title, List<Widget> children, {Widget? trailing}) =>
      GuardianGlassCard(
        padding: const EdgeInsets.all(16),
        borderRadius: 18,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, color: GuardianColors.accent, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: GuardianTextStyles.headline)),
            if (trailing != null) trailing,
          ]),
          const SizedBox(height: 12),
          ...children,
        ]),
      );

  Widget _row(String label, String value, {VoidCallback? onTap, bool mono = false}) => InkWell(
        onTap: onTap,
        onLongPress: () => Clipboard.setData(ClipboardData(text: value)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 120,
              child: Text(label, style: GuardianTextStyles.caption),
            ),
            Expanded(
              child: Text(
                value,
                style: (mono ? GuardianTextStyles.mono : GuardianTextStyles.bodyPrimary).copyWith(
                  fontSize: 13,
                  color: onTap != null ? GuardianColors.accent : null,
                ),
              ),
            ),
          ]),
        ),
      );

  Widget _check(bool ok, String label) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.cancel_rounded,
              size: 18, color: ok ? GuardianColors.success : GuardianColors.danger),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: GuardianTextStyles.bodyPrimary.copyWith(fontSize: 13))),
        ]),
      );

  Widget _verdict(BadgeVerdict v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final e in _checkLabels.entries)
          _check(v.checks[e.key] ?? false, _l('check_${e.key}', e.value)),
        if (v.issues.isNotEmpty) ...[
          const SizedBox(height: 6),
          for (final i in v.issues)
            Text('• $i', style: GuardianTextStyles.caption.copyWith(color: GuardianColors.danger)),
        ],
      ]);

  Widget _chip(bool ok, String yes, String no) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (ok ? GuardianColors.success : GuardianColors.danger).withOpacity(0.15),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(ok ? yes : no,
            style: GuardianTextStyles.caption.copyWith(
                color: ok ? GuardianColors.success : GuardianColors.danger, fontWeight: FontWeight.w700)),
      );

  static String _short(String s) => s.length > 16 ? '${s.substring(0, 8)}…${s.substring(s.length - 6)}' : s;

  Widget _agentCard() {
    final s = _status!;
    final v = s.guardian;
    return _section(
      Icons.smart_toy_outlined,
      _l('agentTitle', 'Guardian agent'),
      trailing: _chip(v?.ok ?? false, _l('verified', 'Verified'), _l('notVerified', 'Not verified')),
      [
        _row(_l('badge', 'Badge'), s.guardianBadge, mono: true),
        _row(_l('network', 'Network'), s.network),
        _row(_l('agentWallet', 'Agent wallet'), _short(s.agentAddress),
            onTap: () => _open(s.agentUrl)),
        _row(_l('balance', 'Balance'), [
          s.agentBalanceMicroCcd == null ? '—' : formatCcd(s.agentBalanceMicroCcd!),
          for (final e in s.agentTokens.entries)
            if (e.value != null) formatToken(e.value!, e.key),
        ].join(' · ')),
        const SizedBox(height: 8),
        if (v != null) _verdict(v),
      ],
    );
  }

  Widget _ownerCard() {
    final p = _status!.ownerProof;
    final ok = p?.verified ?? false;
    return _section(
      Icons.fingerprint_rounded,
      _l('ownerTitle', 'Owner proof'),
      trailing: _chip(ok, _l('proven', 'Proven'), _l('missing', 'Missing')),
      [
        _row(_l('owner', 'Owner'), _short(_status!.ownerAddress)),
        if (ok) ...[
          for (final st in p!.statements) _check(true, _statement(st)),
          const SizedBox(height: 6),
          Text(
            _l('zkNote',
                'Zero-knowledge proof from the Concordium wallet: nothing else about the owner is shared.'),
            style: GuardianTextStyles.caption,
          ),
          if (p.pinTxUrl != null)
            _row(_l('pinned', 'Pinned on chain'), _l('openTx', 'Open transaction'),
                onTap: () => _open(p.pinTxUrl)),
          if (p.recordUrl != null)
            _row(_l('record', 'Public record'), _l('openRecord', 'Open record'),
                onTap: () => _open(p.recordUrl)),
        ] else
          Text(
            _l('ownerHint',
                'On the PC, open http://127.0.0.1:8787/owner/prove and approve the proof in the Concordium wallet.'),
            style: GuardianTextStyles.bodySecondary,
          ),
      ],
    );
  }

  Widget _evmCard() {
    final link = _status!.evmLink;
    final linked = link != null;
    return _section(
      Icons.link_rounded,
      _l('evmTitle', 'Wallet address on EVM chains'),
      trailing: _chip(linked, _l('linked', 'Linked'), _l('notLinked', 'Not linked')),
      [
        Text(
          _l('evmText',
              'Links this wallet\'s EVM address to the agent in Concordium\'s External Key Registry (CIS-8). Apps on Ethereum, BNB Chain and other chains can then find the verified agent from the address alone.'),
          style: GuardianTextStyles.bodySecondary.copyWith(fontSize: 13),
        ),
        const SizedBox(height: 8),
        if (linked) ...[
          _row(_l('evmAddress', 'Address'), _short(link.address), mono: true),
          _row(_l('evmRegistry', 'Key registry'), _l('openTx', 'Open transaction'), onTap: () => _open(link.registerUrl)),
          _row(_l('evmAgent', 'Set on the agent'), _l('openTx', 'Open transaction'), onTap: () => _open(link.referenceUrl)),
        ] else ...[
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _linking ? null : _linkEvm,
              icon: _linking
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.link_rounded),
              label: Text(_l('evmLink', 'Link my wallet address')),
            ),
          ),
          const SizedBox(height: 6),
          Text(_l('evmNote', 'Your PIN, then two signatures by your wallet. No transaction, no funds.'),
              style: GuardianTextStyles.caption),
        ],
        if (_linkError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_linkError!, style: GuardianTextStyles.caption.copyWith(color: GuardianColors.danger)),
          ),
      ],
    );
  }

  String _statement(String st) => switch (st) {
        'age >= 18' => _l('stAge', 'Owner is 18 or older'),
        'nationality not in a sanctions list' =>
          _l('stNationality', 'Owner is not from a sanctioned country'),
        _ => st,
      };

  Widget _limitsCard() {
    final token = _policy.payToken;
    final l = _policy.limitsFor(token);
    return _section(
      Icons.tune_rounded,
      _l('limitsTitle', 'Agent payment limits'),
      trailing: TextButton(onPressed: _editLimits, child: Text(_l('edit', 'Edit'))),
      [
        Row(children: [
          Expanded(child: Text(_l('payIn', 'Pay agents in'), style: GuardianTextStyles.bodySecondary)),
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              for (final t in agentPayTokens) ButtonSegment<String>(value: t, label: Text(t)),
            ],
            selected: {token},
            onSelectionChanged: (s) => _setPayToken(s.first),
          ),
        ]),
        if (token != 'CCD')
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Text(
              _l('stableNote',
                  'EUDemo: Concordium\'s test euro stablecoin, built into the protocol. Only identity-verified accounts can hold it.'),
              style: GuardianTextStyles.caption,
            ),
          ),
        _row(_l('perPayment', 'Per payment'), formatToken(l.maxPerPaymentMicroCcd, token)),
        _row(_l('daily', 'Per day'), formatToken(l.dailyMicroCcd, token)),
        _row(_l('paidToday', 'Paid today'), formatToken(_policy.spentTodayFor(token), token)),
        _row(_l('expires', 'AI permissions expire'), _expiryText()),
        const SizedBox(height: 10),
        Text(_l('allowedTitle', 'Allowed agents'), style: GuardianTextStyles.bodyPrimary.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        if (_policy.allowedAgents.isEmpty)
          Text(_l('allowedEmpty', 'No agent is allowed, so the AI pays nobody.'),
              style: GuardianTextStyles.caption.copyWith(color: GuardianColors.warning))
        else
          for (final a in _policy.allowedAgents)
            Row(children: [
              const Icon(Icons.verified_user_outlined, size: 16, color: GuardianColors.success),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  a.name.isEmpty ? _short(a.badge) : '${a.name} · ${_short(a.badge)}',
                  style: GuardianTextStyles.bodySecondary.copyWith(fontSize: 13),
                ),
              ),
              IconButton(
                tooltip: _l('remove', 'Remove'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => _removeAgent(a.badge),
              ),
            ]),
        const SizedBox(height: 6),
        Text(
          _l('limitsNote',
              'Advisor: the AI never pays. Manual: every payment needs your PIN. Autonomous: the AI pays within these limits. Raising a limit needs your PIN.'),
          style: GuardianTextStyles.caption,
        ),
      ],
    );
  }

  Widget _checkCard() => _section(
        Icons.verified_outlined,
        _l('checkTitle', 'Check another agent'),
        [
          Row(children: [
            Expanded(
              child: TextField(
                controller: _badgeCtrl,
                style: GuardianTextStyles.mono.copyWith(fontSize: 13),
                decoration: InputDecoration(
                  hintText: _l('badgeHint', 'Concordium badge id'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _checkBadge(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _checking ? null : _checkBadge,
              child: _checking
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_l('check', 'Check')),
            ),
          ]),
          TextButton(
            onPressed: () {
              _badgeCtrl.text = _status!.oracleBadge;
              _checkBadge();
            },
            child: Text(_l('tryOracle', 'Try the IBITI Risk Oracle badge')),
          ),
          if (_checkError != null)
            Text(_checkError!, style: GuardianTextStyles.caption.copyWith(color: GuardianColors.danger)),
          if (_checked != null) ...[
            Row(children: [
              Expanded(child: Text(_checked!.badge, style: GuardianTextStyles.mono.copyWith(fontSize: 12))),
              _chip(_checked!.ok, _l('trusted', 'Trusted'), _l('untrusted', 'Do not trust')),
            ]),
            const SizedBox(height: 6),
            _verdict(_checked!),
            if (_checked!.ok) ...[
              const SizedBox(height: 6),
              if (_policy.isAllowed(_checked!.badge))
                Text(_l('allowedAlready', 'On your list of allowed agents.'),
                    style: GuardianTextStyles.caption.copyWith(color: GuardianColors.success))
              else
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _allowChecked,
                    icon: const Icon(Icons.add_moderator_outlined),
                    label: Text(_l('allow', 'Allow payments to this agent')),
                  ),
                ),
            ],
          ],
        ],
      );

  Widget _oracleCard() {
    final s = _status!;
    final p = _purchase;
    final reading = p?['reading'] is Map ? p!['reading'] as Map : null;
    final rawWarnings = reading?['warnings'];
    final warnings = rawWarnings is List ? rawWarnings : const [];
    return _section(
      Icons.radar_rounded,
      _l('oracleTitle', 'IBITI Risk Oracle'),
      [
        Text(
          _l('oracleText',
              'A second registered agent. It sells risk readings of wallet requests over x402 and serves only agents with a valid badge. Fees are paid by a sponsor.'),
          style: GuardianTextStyles.bodySecondary.copyWith(fontSize: 13),
        ),
        const SizedBox(height: 8),
        _row(_l('price', 'Price'), [
          for (final t in agentPayTokens)
            if (s.priceFor(t) != null) formatToken(s.priceFor(t)!, t),
        ].join(' · ')),
        _row(_l('badge', 'Badge'), s.oracleBadge, mono: true),
        if (!_policy.isAllowed(s.oracleBadge))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_l('oracleNotAllowed', 'Not on your list of allowed agents: the AI will not pay it.'),
                style: GuardianTextStyles.caption.copyWith(color: GuardianColors.warning)),
          ),
        const SizedBox(height: 8),
        Text(
          _l('demoRequest',
              'Sample request: unlimited USDT approval on BNB Chain to an unknown address. The agent pays under your AI mode and limits.'),
          style: GuardianTextStyles.caption,
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _buying ? null : _buyReading,
            icon: _buying
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.payments_outlined),
            label: Text(_l('buy', 'Let the agent buy a risk reading')),
          ),
        ),
        if (p != null) ...[
          const SizedBox(height: 10),
          if (p['paid'] == true) ...[
            _row(_l('risk', 'Risk'), '${reading?['risk'] ?? '?'}'.toUpperCase()),
            if (reading?['headline'] != null) _row(_l('finding', 'Finding'), '${reading!['headline']}'),
            for (final w in warnings.take(3))
              Text('• $w', style: GuardianTextStyles.caption.copyWith(color: GuardianColors.warning)),
            _row(_l('paid', 'Paid'), '${p['amount']}${p['confirmed_with_pin'] == true ? ' · PIN' : ''}'),
            _row(_l('paymentTx', 'Payment'), _l('openTx', 'Open transaction'),
                onTap: () => _open(p['payment_tx']?.toString())),
          ] else
            Text(
              '${p['paid'] == 'unknown' ? _l('unknownPaid', 'Payment outcome unknown') : _l('notPaid', 'Not paid')}: ${p['refused'] ?? p['error'] ?? ''}',
              style: GuardianTextStyles.bodySecondary.copyWith(color: GuardianColors.warning),
            ),
        ],
      ],
    );
  }

  Widget _auditCard() {
    final s = _status!;
    final entries = _audit?.entries.reversed.take(12).toList() ?? const <AgentAuditEntry>[];
    final last = s.lastAnchor;
    return _section(
      Icons.receipt_long_rounded,
      _l('auditTitle', 'Audit log'),
      trailing: _chip(s.auditIntact, _l('intact', 'Intact'), _l('broken', 'Broken')),
      [
        _row(_l('entries', 'Entries'), '${s.auditEntries}'),
        if (last != null)
          _row(_l('anchor', 'Last anchor'), _l('anchorAt', 'entry #{seq}', {'seq': last.seq}),
              onTap: () => _open(last.url)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _anchoring ? null : _anchor,
          icon: _anchoring
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.anchor_rounded),
          label: Text(_l('anchorNow', 'Anchor on Concordium')),
        ),
        const SizedBox(height: 8),
        for (final e in entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 34, child: Text('#${e.seq}', style: GuardianTextStyles.caption)),
              Expanded(
                child: Text(_describe(e), style: GuardianTextStyles.bodyPrimary.copyWith(fontSize: 12)),
              ),
              Text(_localTime(e.ts), style: GuardianTextStyles.caption),
            ]),
          ),
      ],
    );
  }

  /// "2026-11-30T20:54:10Z" → "21:54" in the phone's time zone.
  static String _localTime(String ts) {
    final t = DateTime.tryParse(ts)?.toLocal();
    if (t == null) return ts;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}';
  }

  String _describe(AgentAuditEntry e) {
    final d = e.details;
    switch (e.type) {
      case 'payment':
        final amount = BigInt.tryParse('${d['amount'] ?? d['amountMicroCcd']}');
        final asset = '${d['asset'] ?? 'CCD'}';
        return '${_l('aPayment', 'Paid')} ${amount == null ? '' : formatToken(amount, asset)} · ${d['service'] ?? ''}';
      case 'payment_refused':
        return '${_l('aRefused', 'Refused')}: ${d['reason'] ?? ''}';
      case 'badge_check':
        return '${_l('aBadge', 'Badge check')} ${_short('${d['counterparty'] ?? ''}')}: ${d['ok'] == true ? 'OK' : 'FAILED'}';
      case 'policy_decision':
        return '${_l('aPolicy', 'Policy allowed')} (${d['mode'] ?? ''})';
      case 'owner_proof':
        return _l('aOwner', 'Owner proof verified');
      case 'owner_proof_pinned':
        return _l('aOwnerPinned', 'Owner proof pinned on chain');
      case 'policy_change':
        final what = switch ('${d['change']}') {
          'agent_allowed' => _l('pAllowed', 'agent allowed'),
          'agent_removed' => _l('pRemoved', 'agent removed'),
          'limits_changed' => _l('pLimits', 'limits changed'),
          'asset_changed' => _l('pAsset', 'pays in'),
          final other => other,
        };
        final badge = '${d['badge'] ?? ''}';
        final asset = '${d['asset'] ?? ''}';
        return '${_l('aPolicyChange', 'Owner changed the rules')}: $what'
            '${asset.isEmpty ? '' : ' $asset'}${badge.isEmpty ? '' : ' ${_short(badge)}'}';
      default:
        return e.type;
    }
  }
}

class _LimitsDialog extends StatefulWidget {
  const _LimitsDialog({required this.current, required this.token});
  final AgentPaymentLimits current;

  /// The asset these limits are for: CCD or EUDemo (both in millionths).
  final String token;

  @override
  State<_LimitsDialog> createState() => _LimitsDialogState();
}

class _LimitsDialogState extends State<_LimitsDialog> {
  late final TextEditingController _per;
  late final TextEditingController _daily;
  String? _error;

  String get _token => widget.token;

  /// Exact: "0.124" stays 0.124, so saving an untouched field never changes it.
  String _plain(BigInt units) => formatToken(units, _token).replaceFirst(' $_token', '');

  static BigInt? _micro(String s) {
    final v = double.tryParse(s.trim().replaceAll(',', '.'));
    if (v == null || v < 0 || v.isNaN || v.isInfinite) return null;
    return BigInt.from((v * microCcdPerCcd).round());
  }

  @override
  void initState() {
    super.initState();
    _per = TextEditingController(text: _plain(widget.current.maxPerPaymentMicroCcd));
    _daily = TextEditingController(text: _plain(widget.current.dailyMicroCcd));
  }

  @override
  void dispose() {
    _per.dispose();
    _daily.dispose();
    super.dispose();
  }

  void _save() {
    final per = _micro(_per.text);
    final daily = _micro(_daily.text);
    if (per == null || daily == null) {
      setState(() => _error = _l('badNumberToken', 'Enter amounts in {token}, e.g. 0.5.', {'token': _token}));
      return;
    }
    final cap = AgentPaymentPolicy.hardCaps[_token]!;
    if (per > cap.maxPerPaymentMicroCcd || daily > cap.dailyMicroCcd) {
      setState(() => _error = _l('overCap', 'Testnet caps: {per} per payment, {daily} per day.', {
            'per': formatToken(cap.maxPerPaymentMicroCcd, _token),
            'daily': formatToken(cap.dailyMicroCcd, _token),
          }));
      return;
    }
    Navigator.pop(context, AgentPaymentLimits(maxPerPaymentMicroCcd: per, dailyMicroCcd: daily));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: GuardianColors.surfaceElevated,
        title: Text(_l('limitsTitle', 'Agent payment limits')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: _per,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
                labelText: _l('perPaymentToken', 'Per payment, {token}', {'token': _token})),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _daily,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: _l('dailyToken', 'Per day, {token}', {'token': _token})),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: GuardianTextStyles.caption.copyWith(color: GuardianColors.danger)),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(_l('cancel', 'Cancel'))),
          FilledButton(onPressed: _save, child: Text(_l('save', 'Save'))),
        ],
      );
}
