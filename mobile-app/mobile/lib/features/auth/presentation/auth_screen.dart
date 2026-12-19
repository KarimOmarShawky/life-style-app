import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/features/auth/presentation/forgot_password_screen.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/core/branding/dayshield_logo.dart';
import 'package:lifestyle_mobile/core/security/sensitive_window.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, this.errorMessage});

  final String? errorMessage;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen>
    with SensitiveWindowMixin {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _nameController = TextEditingController();
  bool _creatingAccount = false;
  bool _busy = false;
  String? _formError;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _formError = null;
    });
    try {
      final auth = ref.read(authProvider.notifier);
      if (_creatingAccount) {
        await auth.register(
          email: _emailController.text,
          password: _passwordController.text,
          displayName: _nameController.text,
        );
      } else {
        await auth.signIn(
          email: _emailController.text,
          password: _passwordController.text,
        );
      }
      if (!mounted) return;
      final state = ref.read(authProvider);
      if (state.hasError) {
        setState(() => _formError = _getSafeErrorMessage(state.error!));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _formError = _getSafeErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _getSafeErrorMessage(Object error) {
    if (error is ApiException) return error.message;
    final l10n = AppLocalizations.of(context);
    return l10n.networkError;
  }

  void _showPasswordReset() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ForgotPasswordScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final localization = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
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
                      const DayshieldLogo(size: 72),
                      const SizedBox(height: 12),
                      Text(
                        localization.appTitle,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _creatingAccount
                            ? localization.createAccount
                            : localization.signIn,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 24),
                      if (_creatingAccount) ...[
                        TextFormField(
                          controller: _nameController,
                          textCapitalization: TextCapitalization.words,
                          autofillHints: const [AutofillHints.name],
                          decoration: InputDecoration(
                            labelText: localization.displayName,
                          ),
                          validator: (value) =>
                              (value == null || value.trim().isEmpty)
                                  ? localization.enterNamePrompt
                                  : null,
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        controller: _emailController,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [
                          AutofillHints.username,
                          AutofillHints.email,
                        ],
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: localization.email,
                        ),
                        validator: (value) {
                          final email = value?.trim() ?? '';
                          return email.contains('@')
                              ? null
                              : localization.enterValidEmailPrompt;
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _passwordController,
                        obscureText: true,
                        autofillHints: _creatingAccount
                            ? const [AutofillHints.newPassword]
                            : const [AutofillHints.password],
                        decoration: InputDecoration(
                          labelText: localization.password,
                        ),
                        validator: (value) {
                          final password = value ?? '';
                          if (password.isEmpty) {
                            return localization.enterPasswordPrompt;
                          }
                          if (_creatingAccount && password.length < 10) {
                            return localization.passwordLengthError;
                          }
                          return null;
                        },
                        onFieldSubmitted: (_) => _submit(),
                      ),
                      if (_formError != null ||
                          widget.errorMessage != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _formError ?? widget.errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colorScheme.error),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: _busy
                            ? const SizedBox.square(
                                dimension: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Text(
                                _creatingAccount
                                    ? localization.createAccount
                                    : localization.signIn,
                              ),
                      ),
                      if (!_creatingAccount)
                        TextButton(
                          onPressed: _busy ? null : _showPasswordReset,
                          child: Text(localization.forgotPassword),
                        ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                  _creatingAccount = !_creatingAccount;
                                  _formError = null;
                                }),
                        child: Text(
                          _creatingAccount
                              ? '${localization.alreadyHaveAccount} ${localization.signIn}'
                              : '${localization.newToApp} ${localization.createAccount}',
                        ),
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
