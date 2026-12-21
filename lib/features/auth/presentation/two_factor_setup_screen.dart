import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../data/two_factor_service.dart';
import 'package:church_on_app/core/providers/auth_provider.dart';
import 'package:church_on_app/core/widgets/qr_code_with_logo.dart';

class TwoFactorSetupScreen extends ConsumerStatefulWidget {
  const TwoFactorSetupScreen({super.key});

  @override
  ConsumerState<TwoFactorSetupScreen> createState() => _TwoFactorSetupScreenState();
}

class _TwoFactorSetupScreenState extends ConsumerState<TwoFactorSetupScreen> {
  String? _factorId;
  String? _qrData;
  String? _manualSecret;
  String _verificationCode = '';
  bool _isVerified = false;
  bool _isLoading = true;
  bool _totpUnavailable = false;

  /// No usable user session yet (token empty / mid-refresh / expired). The MFA
  /// API cannot be called at all in that state, so show that instead of a raw
  /// 403 or a QR code that can never be verified.
  bool _sessionRequired = false;

  /// The real `otpauth://totp/...` URI the authenticator app needs.
  ///
  /// The enroll response's `totp.qrCode` is an **SVG data URI** of the QR image,
  /// NOT that URI. Feeding it to `QrImageView` encodes the whole SVG markup as
  /// QR content: a dense, unscannable code that contains none of the secret.
  String _otpAuthUri(String secret) {
    final email = ref.read(authProvider).user?.email ?? 'account';
    final label = Uri.encodeComponent('ChurchOnApp:$email');
    return 'otpauth://totp/$label'
        '?secret=$secret&issuer=ChurchOnApp&algorithm=SHA1&digits=6&period=30';
  }

  /// Base32 secret split in 4-character groups so it can be read aloud or
  /// typed without losing the place.
  String get _groupedSecret {
    final s = _manualSecret ?? '';
    if (s.isEmpty) return 'Key unavailable';
    final out = <String>[];
    for (var i = 0; i < s.length; i += 4) {
      out.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
    }
    return out.join(' ');
  }

  @override
  void initState() {
    super.initState();
    _init2fa();
  }

  Future<void> _init2fa() async {
    final service = ref.read(twoFactorServiceProvider);
    if (mounted) {
      setState(() {
        _isLoading = true;
        _sessionRequired = false;
      });
    }
    try {
      final enabled = await service.is2faEnabled();

      if (enabled) {
        setState(() {
          _isVerified = true;
          _isLoading = false;
        });
      } else {
        // Enroll server-side — the secret never touches the client DB.
        final enrollResponse = await service.enroll();
        if (!mounted) return;
        final secret = enrollResponse.totp?.secret ?? '';
        setState(() {
          _factorId = enrollResponse.id;
          _manualSecret = secret.isEmpty ? null : secret;
          _qrData = secret.isEmpty ? null : _otpAuthUri(secret);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      // No user token (or an expired one): nothing can be enrolled. Offer a
      // retry (the session may still be recovering) plus a sign-in path.
      if (TwoFactorService.isSessionError(e)) {
        setState(() {
          _sessionRequired = true;
          _isLoading = false;
        });
        return;
      }
      // TOTP is disabled at the project level — this is not a user error.
      if (TwoFactorService.isTotpUnavailableError(e)) {
        setState(() {
          _totpUnavailable = true;
          _isLoading = false;
        });
        return;
      }
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Could not start 2FA setup: $e"), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _verifyAndEnable() async {
    final code = _verificationCode.trim();
    if (code.length != 6 || _factorId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Enter a valid 6-digit code"), backgroundColor: Colors.red),
      );
      return;
    }

    try {
      // Server-side verification: challenge + verify in one call.
      await ref
          .read(twoFactorServiceProvider)
          .verifyAndActivate(factorId: _factorId!, code: code);
      ref.invalidate(mfaEnrolledProvider);
      setState(() => _isVerified = true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("2FA enabled successfully!"), backgroundColor: Colors.green),
        );
        context.go('/');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(TwoFactorService.isSessionError(e)
                ? MfaSessionRequiredException.userMessage
                : "Invalid code. Try again."),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _disable2fa() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Disable 2FA?"),
        content: const Text("This will make your account less secure."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("Cancel")),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text("Disable", style: TextStyle(color: Colors.red))),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await ref.read(twoFactorServiceProvider).disable2fa();
      } catch (e) {
        if (!mounted) return;
        if (TwoFactorService.isSessionError(e)) {
          setState(() => _sessionRequired = true);
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not disable 2FA: $e'), backgroundColor: Colors.red),
        );
        return;
      }
      // Re-enroll a fresh factor for the setup flow.
      try {
        final enrollResponse =
            await ref.read(twoFactorServiceProvider).enroll();
        if (!mounted) return;
        final secret = enrollResponse.totp?.secret ?? '';
        setState(() {
          _isVerified = false;
          _factorId = enrollResponse.id;
          _manualSecret = secret.isEmpty ? null : secret;
          _qrData = secret.isEmpty ? null : _otpAuthUri(secret);
          _verificationCode = '';
        });
      } catch (e) {
        if (!mounted) return;
        if (TwoFactorService.isSessionError(e)) {
          setState(() => _sessionRequired = true);
          return;
        }
        if (TwoFactorService.isTotpUnavailableError(e)) {
          setState(() {
            _isVerified = false;
            _totpUnavailable = true;
          });
          return;
        }
        rethrow;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        title: Text("Two-Factor Auth", style: TextStyle(fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.onSurface)),
        backgroundColor: Colors.transparent,
        iconTheme: IconThemeData(color: Theme.of(context).colorScheme.onSurface),
        actions: [
          TextButton(
            onPressed: () async {
              await ref.read(authProvider.notifier).signOut();
              if (context.mounted) context.go('/login');
            },
            child: const Text('Sign out'),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                _isVerified ? LucideIcons.shieldCheck : LucideIcons.shield,
                color: _isVerified ? Colors.green : Colors.amber,
                size: 48,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              _isVerified ? "PROTECTED" : "SETUP REQUIRED",
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: Theme.of(context).colorScheme.onSurface,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _isVerified
                  ? "Your account is secured with two-factor authentication."
                  : "Scan the QR code with Google Authenticator or Authy, then enter the 6-digit code below.",
              textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4), fontSize: 13),
            ),
            const SizedBox(height: 40),
            if (_sessionRequired) ...[
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
                ),
                child: Column(
                  children: [
                    const Icon(LucideIcons.lock, color: Colors.amber, size: 40),
                    const SizedBox(height: 12),
                    const Text(
                      MfaSessionRequiredException.userMessage,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Your session may still be restoring. Retry in a moment, or sign in again.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: _init2fa,
                icon: const Icon(LucideIcons.refreshCw),
                label: const Text('RETRY'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  await ref.read(authProvider.notifier).signOut();
                  if (context.mounted) context.go('/login');
                },
                icon: const Icon(LucideIcons.logIn),
                label: const Text('SIGN IN AGAIN'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ] else if (_totpUnavailable) ...[
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
                ),
                child: Column(
                  children: [
                    const Icon(LucideIcons.lock, color: Colors.orange, size: 40),
                    const SizedBox(height: 12),
                    Text(
                      TotpUnavailableException.userMessage,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'A superadmin must enable TOTP in Supabase → Authentication → Multi-Factor Auth. This cannot be turned on from inside the app.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (!_isVerified) ...[
              if (_qrData != null)
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: QrCodeWithLogo(
                    data: _qrData!,
                    size: 200,
                    logoSize: 40,
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    'Could not get a setup key. Tap RETRY to try again.',
                    textAlign: TextAlign.center,
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                "Can't scan this screen with the same phone? Open your authenticator app, choose \"Enter a setup key\" and type this:",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.6),
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.15),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        _groupedSecret,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy key',
                      icon: Icon(
                        LucideIcons.copy,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                      onPressed: () async {
                        final secret = _manualSecret;
                        if (secret == null || secret.isEmpty) return;
                        // Capture before the async gap: `context` here is the
                        // build parameter, so a State `mounted` check alone
                        // does not satisfy use_build_context_synchronously.
                        final messenger = ScaffoldMessenger.of(context);
                        await Clipboard.setData(ClipboardData(text: secret));
                        if (!mounted) return;
                        messenger.showSnackBar(
                          const SnackBar(content: Text('Setup key copied')),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 30),
              TextField(
                onChanged: (val) => _verificationCode = val,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 24,
                  letterSpacing: 8,
                ),
                decoration: InputDecoration(
                  hintText: "000000",
                  hintStyle: TextStyle(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.25),
                    fontSize: 24,
                    letterSpacing: 8,
                  ),
                  counterText: '',
                  filled: true,
                  fillColor: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.05),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: _verifyAndEnable,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: const Text(
                  "VERIFY & ENABLE",
                  style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.5),
                ),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
                ),
                child: const Column(
                  children: [
                    Icon(LucideIcons.checkCircle, color: Colors.green, size: 40),
                    SizedBox(height: 12),
                    Text(
                      "Two-factor authentication is active",
                      style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 30),
              OutlinedButton.icon(
                onPressed: _disable2fa,
                icon: const Icon(LucideIcons.shieldOff),
                label: const Text("DISABLE 2FA"),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red,
                  side: const BorderSide(color: Colors.red),
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}