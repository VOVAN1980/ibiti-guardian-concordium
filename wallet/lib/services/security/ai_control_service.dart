import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:flutter/material.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ibiti_guardian/models/autonomy_mandate.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/market/automation_engine.dart'
    as market_auto;
import 'package:ibiti_guardian/services/market/automation_dispatch_service.dart';
import 'dart:convert';

enum AiMode { manual, guarded, fullAutonomy }

enum AiAction {
  revoke,
  send,
  swap,
  approve,
  policyUpdate,
  contactPayments,
  scheduledActions,

  /// Can open any modal / screen (wallet, market, safe, panic, etc.)
  openWindows,

  /// Can close / dismiss any modal or screen
  closeWindows,

  /// Can pay other verified AI agents for services (Concordium, x402),
  /// within the agent payment limits.
  agentPayments,
}

enum AiTrustedScope { trustedOnly, trustedPlusApproved, anyTarget }

enum AiPermissionDuration { oneHour, oneDay, oneWeek, untilRevoked }

class AiControlSettings {
  final AiMode mode;
  final List<AiAction> allowedActions;
  final double dailyLimit;
  final double minTradeBalance;
  final AiTrustedScope trustedScope;
  final AiPermissionDuration duration;
  final DateTime? permissionsExpiry;
  final AutonomyMandate mandate;

  /// Selected funding source network key (e.g. 'bsc', 'eth').
  /// Empty string means no source selected.
  final String fundingNetwork;

  /// List of active funding/trading source keys (e.g. 'bsc', 'mexc', 'binance', 'gateio', 'bybit').
  final List<String> activeSources;

  /// «Подтверждать действия ИИ ПИН-кодом» — used only in Full Autonomy.
  /// ON (the default): every AI money action shows a card (what, amount,
  /// fee) and asks for the PIN. OFF: the AI acts by itself, but still only
  /// within the daily limit, the AI mandate, EPK and to trusted addresses
  /// (see AiActionGate). Reset to ON when the mode leaves Full Autonomy and
  /// on emergency stop. The AI has no way to change it.
  final bool aiPinConfirm;

  const AiControlSettings({
    this.mode = AiMode.guarded,
    this.allowedActions = const [
      AiAction.openWindows,
      AiAction.closeWindows,
      AiAction.revoke,
      AiAction.send,
      AiAction.swap,
      AiAction.approve,
      AiAction.contactPayments,
      AiAction.agentPayments,
    ],
    this.dailyLimit = 500.0,
    this.minTradeBalance = 10.0,
    this.trustedScope = AiTrustedScope.trustedPlusApproved,
    this.duration = AiPermissionDuration.oneDay,
    this.permissionsExpiry,
    this.mandate = const AutonomyMandate(),
    this.fundingNetwork = '',
    this.activeSources = const ['bsc'],
    this.aiPinConfirm = true,
  });

  /// Human-readable funding source label for the Market card.
  String get fundingSourceLabel {
    if (activeSources.isEmpty) {
      return LocalizationService.instance
          .t('fundingFromPolicy', {'default': 'from policy'});
    }
    return activeSources.map((s) {
      if (s == 'gateio') return 'GATE.IO';
      return s.toUpperCase();
    }).join(', ');
  }

  bool get isActive =>
      mode != AiMode.manual &&
      (permissionsExpiry == null ||
          DateTime.now().isBefore(permissionsExpiry!));

  /// Whether an AI money action needs the card + PIN. Always outside Full
  /// Autonomy (there the user confirms in the window); in Full Autonomy
  /// unless the owner turned «Подтверждать действия ИИ ПИН-кодом» off.
  bool get pinRequiredForAi => mode != AiMode.fullAutonomy || aiPinConfirm;

  AiControlSettings copyWith({
    AiMode? mode,
    List<AiAction>? allowedActions,
    double? dailyLimit,
    double? minTradeBalance,
    AiTrustedScope? trustedScope,
    AiPermissionDuration? duration,
    DateTime? permissionsExpiry,
    AutonomyMandate? mandate,
    String? fundingNetwork,
    List<String>? activeSources,
    bool? aiPinConfirm,
    bool clearExpiry = false,
  }) {
    return AiControlSettings(
      mode: mode ?? this.mode,
      allowedActions: allowedActions ?? this.allowedActions,
      dailyLimit: dailyLimit ?? this.dailyLimit,
      minTradeBalance: minTradeBalance ?? this.minTradeBalance,
      trustedScope: trustedScope ?? this.trustedScope,
      duration: duration ?? this.duration,
      mandate: mandate ?? this.mandate,
      fundingNetwork: fundingNetwork ?? this.fundingNetwork,
      activeSources: activeSources ?? this.activeSources,
      aiPinConfirm: aiPinConfirm ?? this.aiPinConfirm,
      permissionsExpiry:
          clearExpiry ? null : (permissionsExpiry ?? this.permissionsExpiry),
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        'allowedActions': allowedActions.map((e) => e.name).toList(),
        'dailyLimit': dailyLimit,
        'minTradeBalance': minTradeBalance,
        'trustedScope': trustedScope.name,
        'duration': duration.name,
        'permissionsExpiry': permissionsExpiry?.toIso8601String(),
        'mandate': mandate.toJson(),
        'fundingNetwork': fundingNetwork,
        'activeSources': activeSources,
        'aiPinConfirm': aiPinConfirm,
      };

  factory AiControlSettings.fromJson(Map<String, dynamic> json) {
    return AiControlSettings(
      mode: AiMode.values.firstWhere(
        (e) => e.name == json['mode'],
        orElse: () => AiMode.guarded,
      ),
      // Unknown names (removed/renamed actions) are dropped, never mapped to
      // a money-moving permission.
      allowedActions: (json['allowedActions'] as List?)
              ?.map((e) => AiAction.values
                  .cast<AiAction?>()
                  .firstWhere((a) => a?.name == e, orElse: () => null))
              .whereType<AiAction>()
              .toList() ??
          const [AiAction.send, AiAction.approve, AiAction.revoke],
      dailyLimit: (json['dailyLimit'] ?? 500.0).toDouble(),
      minTradeBalance: (json['minTradeBalance'] ?? 10.0).toDouble(),
      trustedScope: AiTrustedScope.values.firstWhere(
          (e) => e.name == json['trustedScope'],
          orElse: () => AiTrustedScope.trustedPlusApproved),
      duration: AiPermissionDuration.values.firstWhere(
          (e) => e.name == json['duration'],
          orElse: () => AiPermissionDuration.oneDay),
      mandate: json['mandate'] is Map<String, dynamic>
          ? AutonomyMandate.fromJson(json['mandate'] as Map<String, dynamic>)
          : json['mandate'] is Map
              ? AutonomyMandate.fromJson(
                  (json['mandate'] as Map).cast<String, dynamic>())
              : const AutonomyMandate(),
      permissionsExpiry: json['permissionsExpiry'] != null
          ? DateTime.tryParse(json['permissionsExpiry'])
          : null,
      fundingNetwork: (() {
        final net = json['fundingNetwork'] as String?;
        if (net == 'gate.io') return 'gateio';
        if (net == 'bybit') return 'okx';
        return net ?? '';
      })(),
      activeSources: (json['activeSources'] as List?)
              ?.cast<String>()
              .map((s) {
                final name = s == 'gate.io' ? 'gateio' : s;
                return name == 'bybit' ? 'okx' : name;
              })
              .toList() ??
          (json['fundingNetwork'] != null && (json['fundingNetwork'] as String).isNotEmpty
              ? [(() {
                  final net = json['fundingNetwork'] as String;
                  final mapped = net == 'gate.io' ? 'gateio' : net;
                  return mapped == 'bybit' ? 'okx' : mapped;
                })()]
              : const ['bsc']),
      // A missing key (older builds, backups) means ON: only an explicit
      // false turns the PIN confirmation off.
      aiPinConfirm: json['aiPinConfirm'] != false,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// AiControlService
// ─────────────────────────────────────────────────────────────────────────────

class AiControlService extends ChangeNotifier {
  static final AiControlService instance = AiControlService._internal();
  AiControlService._internal();

  final _storage = const FlutterSecureStorage();
  static const _key = 'ai_control_settings';
  static const _modeBackupKey = 'ai_control_mode_backup';
  static const _permModelVersionKey = 'ai_control_perm_model_v';

  AiControlSettings _settings = const AiControlSettings();
  AiControlSettings get settings => _settings;

  void setSettingsForTest(AiControlSettings settings) {
    _settings = settings;
    notifyListeners();
  }

  static const _log = GuardianLogger('AiControl');

  bool _isLoaded = false;
  bool get isLoaded => _isLoaded;

  Future<void> init() async {
    // ── Step 1: Read full settings blob from SecureStorage ──────────────────
    String? secureData;
    try {
      secureData = await _storage.read(key: _key);
    } catch (e) {
      _log.e('SecureStorage read error', e);
    }

    // Settings read from the plaintext SharedPreferences mirror (or rebuilt
    // from the mode backup) cannot be trusted to turn a safety off.
    var fromPlaintext = false;
    if (secureData == null || secureData.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        secureData = prefs.getString(_key);
        if (secureData != null && secureData.isNotEmpty) {
          fromPlaintext = true;
          _log.i('Restored settings from SharedPreferences backup');
        }
      } catch (e) {
        _log.e('Prefs settings backup read error', e);
      }
    }

    if (secureData != null && secureData.isNotEmpty) {
      try {
        _settings = AiControlSettings.fromJson(
          Map<String, dynamic>.from(jsonDecode(secureData) as Map),
        );
      } catch (e) {
        _log.e('Failed to parse AiControlSettings', e);
      }
    }

    // ── Step 2: Apply SharedPreferences mode backup ──────────────────────────
    // If SecureStorage failed (null/empty) and SharedPreferences settings backup also failed,
    // restore mode from the fast backup.
    try {
      final prefs = await SharedPreferences.getInstance();
      final modeBackup = prefs.getString(_modeBackupKey);
      if (modeBackup != null && modeBackup.isNotEmpty) {
        final backedUpMode = AiMode.values.firstWhere(
          (e) => e.name == modeBackup,
          orElse: () => _settings.mode, // keep current if backup unrecognised
        );
        // Only override when SecureStorage was empty/failed — avoids overwriting
        // a fully valid SecureStorage read with a potentially older backup value.
        if (secureData == null || secureData.isEmpty) {
          _settings = _settings.copyWith(mode: backedUpMode);
          fromPlaintext = true;
          _log.i('Restored mode from backup: ${backedUpMode.name}');
        }
      }
    } catch (e) {
      _log.e('Prefs backup read error', e);
    }

    // «Подтверждать действия ИИ ПИН-кодом» may only be OFF when it came
    // from the encrypted store; the plaintext mirror always restores ON.
    if (fromPlaintext && !_settings.aiPinConfirm) {
      _settings = _settings.copyWith(aiPinConfirm: true);
      _log.i('AI PIN confirmation forced ON (settings from plaintext backup)');
    }

    _isLoaded = true;

    // ── Step 3: One-time permission model migration ─────────────────────────
    // v3: Window permissions now respected via allowedActions only.
    // Removes stale legacy presets from pre-v3 model.
    try {
      final prefs = await SharedPreferences.getInstance();
      final currentVersion = prefs.getInt(_permModelVersionKey) ?? 0;
      if (currentVersion < 3) {
        final preset = _defaultActionsFor(_settings.mode);
        _settings = _settings.copyWith(allowedActions: preset);
        await _save();
        await prefs.setInt(_permModelVersionKey, 3);
        _log.i('Migrated permissions to v3 for mode=${_settings.mode.name}');
      }
    } catch (e) {
      _log.e('Permission migration error', e);
    }

    notifyListeners();
  }

  Future<void> _save() async {
    final settingsJson = jsonEncode(_settings.toJson());
    // Write full settings to SecureStorage.
    try {
      await _storage.write(key: _key, value: settingsJson);
    } catch (e) {
      _log.e('SecureStorage write error', e);
    }
    // Always mirror full settings to SharedPreferences backup so the next init() can
    // recover even if SecureStorage fails on the next boot.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, settingsJson);
      await prefs.setString(_modeBackupKey, _settings.mode.name);
    } catch (e) {
      _log.e('Prefs backup write error', e);
    }
    notifyListeners();
  }

  Future<void> updateMode(AiMode mode) async {
    // Auto-preset allowed actions whenever mode changes.
    final presetActions = _defaultActionsFor(mode);
    _settings = _settings.copyWith(
      mode: mode,
      allowedActions: presetActions,
      // Leaving Full Autonomy turns the PIN confirmation back on, so coming
      // back to Full always starts with the card + PIN.
      aiPinConfirm: mode == AiMode.fullAutonomy ? null : true,
    );
    await _save();
  }

  /// Stores «Подтверждать действия ИИ ПИН-кодом». No auth here: the AI
  /// Center screen asks for the PIN (or biometrics) before turning it OFF,
  /// the same as [toggleAction]. Turning it OFF only applies in Full
  /// Autonomy; turning it ON is always allowed.
  Future<void> setAiPinConfirm(bool on) async {
    if (!on && _settings.mode != AiMode.fullAutonomy) return;
    if (_settings.aiPinConfirm == on) return;
    _settings = _settings.copyWith(aiPinConfirm: on);
    await _save();
  }

  /// Default allowed actions for each mode (preset on mode switch).
  static List<AiAction> _defaultActionsFor(AiMode mode) {
    switch (mode) {
      case AiMode.manual:
        // Read-only: no window management, no execution
        return const [];
      case AiMode.guarded:
        // UI control + prepare/confirm execution, user must confirm.
        // AiAction.approve = ERC-20 token approval preparation (not auto-signing).
        return const [
          AiAction.openWindows,
          AiAction.closeWindows,
          AiAction.revoke,
          AiAction.send,
          AiAction.swap,
          AiAction.approve,
          AiAction.contactPayments,
          // Each agent payment still shows the card and asks for the PIN.
          AiAction.agentPayments,
        ];
      case AiMode.fullAutonomy:
        // Everything — still bounded by policy/EPK
        return AiAction.values;
    }
  }

  /// Maximum actions allowed by each mode (ceiling).
  /// User can toggle OFF within ceiling, but never ON above it.
  static List<AiAction> _ceilingFor(AiMode mode) {
    switch (mode) {
      case AiMode.manual:
        return const []; // Nothing allowed
      case AiMode.guarded:
        // Everything except scheduled & policyUpdate.
        // approve = ERC-20 token approval preparation, NOT autonomous signing.
        return const [
          AiAction.openWindows,
          AiAction.closeWindows,
          AiAction.revoke,
          AiAction.send,
          AiAction.swap,
          AiAction.approve,
          AiAction.contactPayments,
          // Each agent payment still shows the card and asks for the PIN.
          AiAction.agentPayments,
        ];
      case AiMode.fullAutonomy:
        return AiAction.values; // No ceiling
    }
  }

  Future<void> toggleAction(AiAction action, bool allowed) async {
    // Enforce mode ceiling: cannot enable above what the mode allows
    if (allowed) {
      final ceiling = _ceilingFor(_settings.mode);
      if (!ceiling.contains(action)) return;
    }
    final actions = List<AiAction>.from(_settings.allowedActions);
    if (allowed && !actions.contains(action)) {
      actions.add(action);
    } else if (!allowed) {
      actions.remove(action);
    }
    _settings = _settings.copyWith(allowedActions: actions);
    await _save();
  }

  Future<void> updateLimits({
    double? daily,
  }) async {
    _settings = _settings.copyWith(
      dailyLimit: daily,
    );
    await _save();
    _syncEpkLimits();
  }

  Future<void> updateMinTradeBalance(double balance) async {
    _settings = _settings.copyWith(minTradeBalance: balance);
    await _save();
  }

  Future<void> updateScope(AiTrustedScope scope) async {
    _settings = _settings.copyWith(trustedScope: scope);
    await _save();
  }

  Future<void> updateMandate(AutonomyMandate mandate) async {
    _settings = _settings.copyWith(mandate: mandate);
    await _save();
  }

  /// Update the selected funding source network and optionally clamp
  /// dailyLimit to the available USDT balance.
  Future<void> updateFundingSource({
    required String network,
    double? clampDailyLimitTo,
  }) async {
    var newDailyLimit = _settings.dailyLimit;
    if (clampDailyLimitTo != null && newDailyLimit > clampDailyLimitTo) {
      newDailyLimit = clampDailyLimitTo;
    }
    _settings = _settings.copyWith(
      fundingNetwork: network,
      dailyLimit: newDailyLimit,
    );
    await _save();
    _syncEpkLimits();
  }

  /// Update the active funding sources list.
  Future<void> updateActiveSources(List<String> sources) async {
    _settings = _settings.copyWith(
      activeSources: sources,
      fundingNetwork: sources.isNotEmpty ? sources.first : '',
    );
    await _save();
    _syncEpkLimits();
  }

  Future<void> updateDuration(AiPermissionDuration duration) async {
    DateTime? expiry;
    final now = DateTime.now();
    switch (duration) {
      case AiPermissionDuration.oneHour:
        expiry = now.add(const Duration(hours: 1));
        break;
      case AiPermissionDuration.oneDay:
        expiry = now.add(const Duration(days: 1));
        break;
      case AiPermissionDuration.oneWeek:
        expiry = now.add(const Duration(days: 7));
        break;
      case AiPermissionDuration.untilRevoked:
        expiry = null;
        break;
    }
    _settings = _settings.copyWith(
      duration: duration,
      permissionsExpiry: expiry,
      clearExpiry: expiry == null,
    );
    await _save();
  }

  Future<void> emergencyStop() async {
    _settings = _settings.copyWith(
      mode: AiMode.manual,
      allowedActions: [],
      permissionsExpiry: null,
      clearExpiry: true,
      aiPinConfirm: true,
    );
    await _save();
    _syncEpkLimits();

    // ── Cascade: stop all autonomous subsystems ─────────────────────────────
    try {
      market_auto.AutomationEngine.instance.stop();
      _log.i('Emergency stop activated — AI manual, automation stopped');
    } catch (e) {
      _log.e('Emergency stop cascade error', e);
    }
    // «Делегировать AI» queue: cancel every item that has not finished. The
    // processor timer keeps running (it is started once per app shell), so
    // delegation works again after the owner re-enables Full Autonomy;
    // nothing new can be queued meanwhile (enqueue needs Full Autonomy).
    try {
      final dispatch = AutomationDispatchService.instance;
      for (final item in dispatch.pendingItems) {
        dispatch.cancelItem(item.id);
      }
    } catch (e) {
      _log.e('Emergency stop dispatch cancel error', e);
    }
  }

  /// Pushes AI limits into EPKPolicyManager so on-chain enforcement
  /// always matches the values visible in AI Center and EPK Center.
  void _syncEpkLimits() {
    EPKPolicyManager.instance.updateLimits(
      daily: _settings.dailyLimit,
    );
  }
}
