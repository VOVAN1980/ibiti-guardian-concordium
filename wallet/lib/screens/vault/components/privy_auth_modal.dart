import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/app/guardian_app_shell.dart';

Future<void> showPrivyLoginModal(BuildContext context) async {
  return showDialog(
    context: context,
    useSafeArea: true,
    builder: (context) => const _PrivyAuthModal(),
  );
}

/// Ensures a live Privy session before signing. If it has expired, asks the
/// user to sign in again with the account that owns the current wallet.
/// Returns true when signing can proceed.
Future<bool> ensurePrivySession(BuildContext context) async {
  if (await IBITIVaultService.instance.hasPrivySession()) return true;
  if (!context.mounted) return false;
  final t = LocalizationService.instance;
  final signIn = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: GuardianColors.surface,
      title: Text(t.t('privyReauthTitle', {'default': 'Sign in again'}),
          style: const TextStyle(color: Colors.white)),
      content: Text(
        t.t('privyReauthBody', {
          'default': 'Your sign-in session has expired. To sign the '
              'transaction, sign in again with the same Google account or '
              'email you used to create the wallet.',
        }),
        style: const TextStyle(color: GuardianColors.textSecondary),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(t.t('privyReauthBack', {'default': 'Back'})),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(t.t('privyReauthSignIn', {'default': 'Sign in'})),
        ),
      ],
    ),
  );
  if (signIn != true || !context.mounted) return false;
  return showPrivyReauthModal(context);
}

/// Sign-in for an existing wallet whose Privy session expired. Accepts only
/// the account that owns the stored wallet. Returns true on success.
Future<bool> showPrivyReauthModal(BuildContext context) async {
  final restored = await showDialog<bool>(
    context: context,
    useSafeArea: true,
    builder: (context) => const _PrivyAuthModal(reauth: true),
  );
  return restored == true;
}

class _PrivyAuthModal extends StatefulWidget {
  const _PrivyAuthModal({this.reauth = false});

  /// Session expired on an existing wallet: close with `true` on success
  /// instead of replacing the app shell.
  final bool reauth;

  @override
  State<_PrivyAuthModal> createState() => _PrivyAuthModalState();
}

class _PrivyAuthModalState extends State<_PrivyAuthModal> {
  bool _isEmailMode = false;
  bool _isVerifyMode = false;
  bool _isLoading = false;

  final _emailController = TextEditingController();
  final _codeController = TextEditingController();

  Future<void> _handleEmailSubmit() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) return;

    setState(() => _isLoading = true);
    final ok = await IBITIVaultService.instance.sendEmailCode(email);
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (ok) {
      setState(() => _isVerifyMode = true);
    } else {
      _showError(LocalizationService.instance.t('privyAuthSendCodeFailed',
          {'default': 'Could not send the code to this email.'}));
    }
  }

  Future<void> _handleCodeSubmit() async {
    final code = _codeController.text.trim();
    final email = _emailController.text.trim();
    if (code.isEmpty) return;

    setState(() => _isLoading = true);
    final ok = await IBITIVaultService.instance
        .loginWithEmailCode(email: email, code: code, reauth: widget.reauth);
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (ok && widget.reauth) {
      Navigator.of(context).pop(true);
    } else if (ok) {
      final nav = Navigator.of(context, rootNavigator: true);
      Navigator.of(context).pop(); // Close modal
      nav.pushReplacement(
        MaterialPageRoute(builder: (_) => const GuardianAppShell()),
      );
    } else {
      _showError(widget.reauth
          ? _reauthFailedMessage
          : LocalizationService.instance.t('privyAuthInvalidCode',
              {'default': 'Invalid verification code.'}));
    }
  }

  String get _reauthFailedMessage =>
      LocalizationService.instance.t('privyReauthFailed', {
        'default': 'Could not sign in. Use the same account you used to '
            'create this wallet.',
      });

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: const Color(0xFFFF3B30)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            elevation: 0,
            child: Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxWidth: 400),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              decoration: BoxDecoration(
                color: const Color(0xFF131315),
                borderRadius: BorderRadius.circular(32),
                border: Border.all(
                    color: GuardianColors.glassBorder.withOpacity(0.5)),
                boxShadow: [
                  BoxShadow(
                    color: GuardianColors.accent.withOpacity(0.12),
                    blurRadius: 60,
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.bolt_rounded,
                            size: 48, color: GuardianColors.accent)
                        .animate()
                        .scale(duration: 400.ms, curve: Curves.easeOutBack),
                    const SizedBox(height: 16),
                    Text(
                      LocalizationService.instance.t('privyAuthTitle'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (widget.reauth) ...[
                      const SizedBox(height: 12),
                      Text(
                        LocalizationService.instance.t('privyReauthHint', {
                          'default': 'Your session has expired. Sign in '
                              'again to sign the transaction.',
                        }),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: GuardianColors.textSecondary, fontSize: 14),
                      ),
                    ],
                    const SizedBox(height: 32),
                    if (_isLoading)
                      const SizedBox(
                        height: 150,
                        child: Center(
                            child: CircularProgressIndicator(
                                color: GuardianColors.accent)),
                      )
                    else if (_isVerifyMode)
                      _buildVerifyView()
                    else if (_isEmailMode)
                      _buildEmailInputView()
                    else
                      _buildSocialOptionsView(),
                    const SizedBox(height: 32),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                            LocalizationService.instance
                                .t('privyAuthProtectedBy'),
                            style: const TextStyle(
                                color: GuardianColors.textTertiary,
                                fontSize: 12)),
                        Text('privy',
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.9),
                                fontSize: 14,
                                fontWeight: FontWeight.bold)),
                      ],
                    )
                  ],
                ),
              ),
            ))
        .animate()
        .fadeIn(duration: 300.ms, curve: Curves.easeOut)
        .scale(
            begin: const Offset(0.95, 0.95),
            duration: 400.ms,
            curve: Curves.easeOutBack);
  }

  Widget _buildSocialOptionsView() {
    return Column(
      children: [
        _buildSocialButton(
          label: LocalizationService.instance.t('privyAuthGoogle'),
          icon: Icons.g_mobiledata_rounded,
          onTap: () async {
            const log = GuardianLogger('PrivyAuth');
            log.d('Google login click');
            try {
              log.d('Google login start');
              setState(() => _isLoading = true);

              // Real Privy SDK sign-in.
              final ok = await IBITIVaultService.instance
                  .loginWithGoogle(reauth: widget.reauth);

              if (!mounted) return;
              setState(() => _isLoading = false);

              if (ok && widget.reauth) {
                log.d('Google re-auth success');
                Navigator.of(context).pop(true);
              } else if (ok) {
                log.d('Google login success');
                final nav = Navigator.of(context, rootNavigator: true);
                Navigator.of(context).pop();
                nav.pushReplacement(
                  MaterialPageRoute(builder: (_) => const GuardianAppShell()),
                );
              } else {
                _showError(widget.reauth
                    ? _reauthFailedMessage
                    : LocalizationService.instance.t('privyAuthGoogleFailed', {
                        'default':
                            'Could not sign in with Google. Please try again.',
                      }));
              }
            } on PlatformException catch (e) {
              if (!mounted) return;
              setState(() => _isLoading = false);
              log.e('PlatformException code=${e.code}', e);
              // stacktrace suppressed in production
              _showError(LocalizationService.instance.t('privyAuthPlatformError', {
                'msg': e.message ?? e.code,
                'default': 'Platform error: ${e.message ?? e.code}',
              }));
            } catch (e) {
              if (!mounted) return;
              setState(() => _isLoading = false);
              log.e('Google login error', e);
              _showError(LocalizationService.instance.t('privyAuthUnknownError',
                  {'msg': e, 'default': 'Unexpected error: $e'}));
            }
          },
        ).animate().fadeIn(delay: 100.ms),
        _buildSocialButton(
          label: LocalizationService.instance.t('privyAuthApple'),
          icon: Icons.apple_rounded,
          onTap: () {
            _showError(
                LocalizationService.instance.t('privyAuthAppleNotConfigured'));
          },
        ).animate().fadeIn(delay: 150.ms),
        const SizedBox(height: 12),
        _buildSocialButton(
          label: LocalizationService.instance.t('privyAuthEmail'),
          icon: Icons.email_outlined,
          onTap: () => setState(() => _isEmailMode = true),
        ).animate().fadeIn(delay: 200.ms),
      ],
    );
  }

  Widget _buildEmailInputView() {
    return Column(
      children: [
        TextField(
          controller: _emailController,
          autofocus: true,
          keyboardType: TextInputType.emailAddress,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'your@email.com',
            hintStyle: const TextStyle(color: GuardianColors.textTertiary),
            filled: true,
            fillColor: const Color(0xFF1E1E20),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _handleEmailSubmit,
            style: ElevatedButton.styleFrom(
              backgroundColor: GuardianColors.accent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: Text(LocalizationService.instance.t('privyAuthSendCode'),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
          ),
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: () => setState(() => _isEmailMode = false),
          child: Text(LocalizationService.instance.t('privyAuthBackToOptions'),
              style: const TextStyle(color: GuardianColors.textSecondary)),
        )
      ],
    ).animate().fadeIn();
  }

  Widget _buildVerifyView() {
    return Column(
      children: [
        Text(
          LocalizationService.instance
              .t('privyAuthCodeSent', {'email': _emailController.text}),
          textAlign: TextAlign.center,
          style: const TextStyle(
              color: GuardianColors.textSecondary, fontSize: 14),
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _codeController,
          autofocus: true,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          style: const TextStyle(
              color: Colors.white,
              fontSize: 24,
              letterSpacing: 8,
              fontWeight: FontWeight.bold),
          decoration: InputDecoration(
            hintText: '000000',
            hintStyle: const TextStyle(color: GuardianColors.textTertiary),
            filled: true,
            fillColor: const Color(0xFF1E1E20),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _handleCodeSubmit,
            style: ElevatedButton.styleFrom(
              backgroundColor: GuardianColors.accent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: Text(
                LocalizationService.instance
                    .t('privyAuthVerify', {'default': 'Verify'}),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
          ),
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: () => setState(() => _isVerifyMode = false),
          child: Text(LocalizationService.instance.t('privyAuthWrongEmail'),
              style: const TextStyle(color: GuardianColors.textSecondary)),
        )
      ],
    ).animate().fadeIn();
  }

  Widget _buildSocialButton(
      {required String label,
      required IconData icon,
      required VoidCallback onTap}) {
    return Material(
      color: const Color(0xFF1E1E20),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Row(
            children: [
              Icon(icon, color: Colors.white, size: 24),
              const SizedBox(width: 16),
              Text(
                label,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
