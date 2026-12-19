import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lifestyle_mobile/core/security/sensitive_window.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

/// Verification-first landing screen: the account for [email] exists only
/// as pending. The user pastes the emailed token and chooses the account
/// password (the registration password was discarded server-side);
/// confirming signs them in automatically. Resend is generic — its
/// outcome never reveals whether a pending account exists.
class CheckEmailScreen extends ConsumerStatefulWidget {
  const CheckEmailScreen({super.key, required this.email});

  final String email;

  @override
  ConsumerState<CheckEmailScreen> createState() => _CheckEmailScreenState();
}

class _CheckEmailScreenState extends ConsumerState<CheckEmailScreen>
    with SensitiveWindowMixin {
  final _formKey = GlobalKey<FormState>();
  final _tokenController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _busy = false;
  bool _resending = false;
  String? _formError;
  String? _notice;

  @override
  void dispose() {
    _tokenController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _formError = null;
      _notice = null;
    });
    try {
      await ref.read(authProvider.notifier).confirmEmailVerification(
            email: widget.email,
            token: _tokenController.text,
            newPassword: _passwordController.text,
          );
      if (!mounted) return;
      final state = ref.read(authProvider);
      if (state.hasError) {
        setState(() => _formError = _safeError(state.error!));
      }
      // On success the root page swaps to the authenticated shell and
      // this screen is discarded; nothing else to do here.
    } catch (error) {
      if (mounted) setState(() => _formError = _safeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resend() async {
    setState(() {
      _resending = true;
      _formError = null;
      _notice = null;
    });
    try {
      await ref
          .read(authProvider.notifier)
          .resendEmailVerification(widget.email);
      if (!mounted) return;
      // Generic wording regardless of whether a pending account exists.
      setState(
          () => _notice = AppLocalizations.of(context).verificationEmailResent);
    } catch (error) {
      if (mounted) setState(() => _formError = _safeError(error));
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  String _safeError(Object error) {
    if (error is ApiException) return error.message;
    return AppLocalizations.of(context).networkError;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.mark_email_unread_outlined,
                        size: 64,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.checkEmailTitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.checkEmailBody(widget.email),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 24),
                      TextFormField(
                        controller: _tokenController,
                        autocorrect: false,
                        enableSuggestions: false,
                        autofillHints: const [AutofillHints.oneTimeCode],
                        keyboardType: TextInputType.visiblePassword,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.verificationToken,
                          prefixIcon: const Icon(Icons.key_outlined),
                        ),
                        validator: (value) =>
                            (value == null || value.trim().isEmpty)
                                ? l10n.enterVerificationTokenPrompt
                                : null,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.checkEmailChoosePassword,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _passwordController,
                        obscureText: true,
                        autofillHints: const [AutofillHints.newPassword],
                        decoration: InputDecoration(
                          labelText: l10n.newPassword,
                          prefixIcon: const Icon(Icons.lock_outline),
                        ),
                        validator: (value) {
                          final password = value ?? '';
                          if (password.isEmpty) {
                            return l10n.enterPasswordPrompt;
                          }
                          if (password.length < 10) {
                            return l10n.passwordLengthError;
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _confirmController,
                        obscureText: true,
                        autofillHints: const [AutofillHints.newPassword],
                        decoration: InputDecoration(
                          labelText: l10n.confirmNewPassword,
                          prefixIcon: const Icon(Icons.lock_reset_outlined),
                        ),
                        validator: (value) => value != _passwordController.text
                            ? l10n.passwordsDoNotMatch
                            : null,
                        onFieldSubmitted: (_) => _confirm(),
                      ),
                      if (_formError != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _formError!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                      if (_notice != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _notice!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: theme.colorScheme.primary),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: _busy ? null : _confirm,
                        child: _busy
                            ? const SizedBox.square(
                                dimension: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Text(l10n.verifyAndSignIn),
                      ),
                      TextButton(
                        onPressed: _busy || _resending ? null : _resend,
                        child: Text(l10n.resendVerificationEmail),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => ref
                                .read(authProvider.notifier)
                                .clearPendingVerification(),
                        child: Text(l10n.backToSignIn),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
