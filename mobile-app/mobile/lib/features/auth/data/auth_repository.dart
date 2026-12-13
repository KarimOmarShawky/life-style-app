import 'package:lifestyle_mobile/core/archive/archive_cancellation.dart';
import 'package:flutter/foundation.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';

/// Outcome of a registration attempt, parsed from the response body
/// before any token is written. In verification-first mode the server
/// issues no session: the account exists only as pending until the
/// emailed token is confirmed, so there is nothing to store.
sealed class RegisterOutcome {
  const RegisterOutcome();
}

/// Registration issued a session; [user] is signed in and its tokens are
/// already persisted.
final class AuthenticatedRegisterOutcome extends RegisterOutcome {
  const AuthenticatedRegisterOutcome(this.user);

  final AppUser user;
}

/// Registration is pending email verification for [email]. No tokens were
/// issued or written; the UI routes to the check-email screen.
final class VerificationRequiredRegisterOutcome extends RegisterOutcome {
  const VerificationRequiredRegisterOutcome(this.email);

  final String email;
}

class AuthRepository {
  const AuthRepository({required ApiClient api, required TokenStore tokens})
      : _api = api,
        _tokens = tokens;

  final ApiClient _api;
  final TokenStore _tokens;

  /// Prevent this API client's old requests from retrying on another session.
  void invalidateSessionRetries() => _api.invalidateSessionRetries();

  static ApiException get _stale => ApiException(
        statusCode: 401,
        code: 'SESSION_CHANGED',
        message: AppLocalizations.device.sessionChangedRetry,
      );

  void _check(bool Function() valid) {
    if (!valid()) throw _stale;
  }

  Future<void> _writeForGeneration(
      SessionTokens tokens, bool Function() valid) async {
    _check(valid);
    final store = _tokens;
    if (store is! SessionBoundTokenStore) throw _stale;
    try {
      await store.writeForSession(tokens, valid);
    } on StaleCredentialOperation {
      throw _stale;
    }
    _check(valid);
  }

  Future<void> _clearForGeneration(bool Function() valid) async {
    _check(valid);
    final store = _tokens;
    if (store is! SessionBoundTokenStore) throw _stale;
    try {
      await store.clearForSession(valid);
    } on StaleCredentialOperation {
      throw _stale;
    }
    _check(valid);
  }

  Future<void> _clearIfMatches(
      SessionTokens expected, bool Function() valid) async {
    _check(valid);
    final store = _tokens;
    if (store is! SessionBoundTokenStore) throw _stale;
    try {
      if (!await store.clearIfMatches(expected, valid)) throw _stale;
    } on StaleCredentialOperation {
      throw _stale;
    }
    _check(valid);
  }

  Future<AppUser?> restoreSession() async {
    final valid = _api.captureCredentialGeneration();
    final session = await _api.restoreSession();
    _check(valid);
    if (session == null) return null;
    try {
      final response =
          await _api.request('GET', 'users/me', sessionIsCurrent: valid);
      _check(valid);
      if (response is! Map<String, dynamic> ||
          response['user'] is! Map<String, dynamic>) {
        throw ApiException(
            statusCode: 502,
            code: 'INVALID_API_RESPONSE',
            message: AppLocalizations.device.invalidProfileResponse);
      }
      return AppUser.fromJson(response['user'] as Map<String, dynamic>);
    } on ApiException catch (error) {
      // Only a definitive authentication rejection discards the pair;
      // transient failures (429/5xx/network) keep it retryable (G3).
      if (error.isAuthenticationFailure) {
        await _clearIfMatches(session, valid);
      }
      rethrow;
    }
  }

  Future<AppUser> login({
    required String email,
    required String password,
  }) async {
    invalidateSessionRetries();
    final valid = _api.captureCredentialGeneration();
    // Do not leave the prior identity's credentials restorable when a new
    // authentication attempt fails. A newer transition fences this clear.
    await _clearForGeneration(valid);
    _check(valid);
    final response = await _api.post(
      'auth/login',
      authenticated: false,
      body: {'email': email.trim(), 'password': password, 'device': _device()},
    );
    _check(valid);
    return _saveAuthentication(response, valid);
  }

  Future<RegisterOutcome> register({
    required String email,
    required String password,
    required String displayName,
  }) async {
    invalidateSessionRetries();
    final valid = _api.captureCredentialGeneration();
    await _clearForGeneration(valid);
    _check(valid);
    final response = await _api.post(
      'auth/register',
      authenticated: false,
      body: {
        'email': email.trim(),
        'password': password,
        'displayName': displayName.trim(),
        'timezone': 'Africa/Cairo',
        'defaultCurrency': 'USD',
        'device': _device(),
      },
    );
    _check(valid);
    // Parse the sealed outcome before any token write: a
    // verificationRequired response must never persist credentials, even
    // if a (buggy or future) body also carried tokens.
    if (response is Map<String, dynamic> &&
        response['verificationRequired'] == true) {
      return VerificationRequiredRegisterOutcome(email.trim());
    }
    return AuthenticatedRegisterOutcome(
        await _saveAuthentication(response, valid));
  }

  /// Confirms the emailed verification [token], setting [newPassword] as
  /// the account password (the registration password was discarded in
  /// verification-first mode), then signs in with it so the user lands
  /// authenticated. If the confirm response itself ever carries a session
  /// it is saved directly instead of a second login round-trip.
  Future<AppUser> confirmEmailVerification({
    required String email,
    required String token,
    required String newPassword,
  }) async {
    invalidateSessionRetries();
    final valid = _api.captureCredentialGeneration();
    await _clearForGeneration(valid);
    _check(valid);
    final response = await _api.post(
      'auth/email-verification/confirm',
      authenticated: false,
      body: {'token': token.trim(), 'newPassword': newPassword},
    );
    _check(valid);
    if (response is Map<String, dynamic> &&
        response['tokens'] is Map<String, dynamic> &&
        response['user'] is Map<String, dynamic>) {
      return _saveAuthentication(response, valid);
    }
    return login(email: email, password: newPassword);
  }

  /// Asks the server to re-send the verification email. The response is
  /// generic by design (identical whether or not a pending account exists
  /// for [email]); callers must not surface account existence from it.
  Future<void> resendEmailVerification(String email) async {
    await _api.post(
      'auth/email-verification/resend',
      authenticated: false,
      body: {'email': email.trim()},
    );
  }

  /// Changes the signed-in account's password. When the API returns a
  /// rotated token pair (session rotation on password change) it replaces
  /// the stored pair under the current generation fence; a bare success
  /// response leaves the existing pair untouched. Returns the refreshed
  /// user when the response carries one.
  Future<AppUser?> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final valid = _api.captureCredentialGeneration();
    final response = await _api.request(
      'POST',
      'auth/change-password',
      body: {
        'currentPassword': currentPassword,
        'newPassword': newPassword,
      },
      sessionIsCurrent: valid,
    );
    _check(valid);
    // The API returns the rotated TokensDto at the top level; accept a
    // nested `tokens` object too so either envelope persists the pair.
    final tokensJson = response is Map<String, dynamic>
        ? (response['tokens'] is Map<String, dynamic>
            ? response['tokens'] as Map<String, dynamic>
            : (response['accessToken'] is String &&
                    response['refreshToken'] is String
                ? response
                : null))
        : null;
    if (tokensJson != null) {
      await _writeForGeneration(
        SessionTokens(
          accessToken: tokensJson['accessToken'] as String,
          accessTokenExpiresAt:
              DateTime.parse(tokensJson['accessTokenExpiresAt'] as String),
          refreshToken: tokensJson['refreshToken'] as String,
          refreshTokenExpiresAt:
              DateTime.parse(tokensJson['refreshTokenExpiresAt'] as String),
        ),
        valid,
      );
    }
    if (response is Map<String, dynamic> &&
        response['user'] is Map<String, dynamic>) {
      return AppUser.fromJson(response['user'] as Map<String, dynamic>);
    }
    return null;
  }

  /// Discards stored credentials without a server round-trip (local
  /// sign-out after e.g. a password reset revoked the sessions).
  Future<void> clearStoredCredentials() async {
    invalidateSessionRetries();
    final valid = _api.captureCredentialGeneration();
    await _clearForGeneration(valid);
  }

  Future<void> requestPasswordReset(String email) async {
    await _api.post(
      'auth/forgot-password',
      authenticated: false,
      body: {'email': email.trim()},
    );
  }

  Future<void> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    await _api.post(
      'auth/reset-password',
      authenticated: false,
      body: {
        'email': email.trim(),
        'code': code.trim(),
        'newPassword': newPassword,
      },
    );
  }

  Future<AppUser> getProfile() async {
    final response = await _api.get('users/me');
    if (response is! Map<String, dynamic> ||
        response['user'] is! Map<String, dynamic>) {
      throw ApiException(
        statusCode: 502,
        code: 'INVALID_API_RESPONSE',
        message: AppLocalizations.device.invalidProfileResponse,
      );
    }
    return AppUser.fromJson(response['user'] as Map<String, dynamic>);
  }

  /// [onboardingCompleted] can only be set, never cleared (the server
  /// accepts `true` only); [productEventsEnabled] `false` also deletes the
  /// account's recorded usage events on the server.
  Future<AppUser> updateProfile({
    String? displayName,
    String? timezone,
    String? defaultCurrency,
    bool? productEventsEnabled,
    bool onboardingCompleted = false,
  }) async {
    final response = await _api.patch(
      'users/me',
      body: {
        if (displayName != null) 'displayName': displayName.trim(),
        if (timezone != null) 'timezone': timezone,
        if (defaultCurrency != null) 'defaultCurrency': defaultCurrency,
        if (productEventsEnabled != null)
          'productEventsEnabled': productEventsEnabled,
        if (onboardingCompleted) 'onboardingCompleted': true,
      },
    );
    if (response is! Map<String, dynamic> ||
        response['user'] is! Map<String, dynamic>) {
      throw ApiException(
        statusCode: 502,
        code: 'INVALID_API_RESPONSE',
        message: AppLocalizations.device.invalidProfileResponse,
      );
    }
    return AppUser.fromJson(response['user'] as Map<String, dynamic>);
  }

  Future<void> logout() async {
    invalidateSessionRetries();
    final valid = _api.captureCredentialGeneration();
    // Include the refresh token so the server can revoke this session
    // even when the access token has already expired (G7); the access
    // token alone cannot identify the session then. Read it before the
    // request, while the generation fence still owns the pair.
    String? refreshToken;
    final store = _tokens;
    if (store is SessionBoundTokenStore) {
      try {
        refreshToken = (await store.readForSession(valid))?.refreshToken;
      } on StaleCredentialOperation {
        throw _stale;
      }
    }
    _check(valid);
    try {
      await _api.request('POST', 'auth/logout',
          // With a refresh token in the body the session is identified by
          // it alone; sending the bearer too could trigger a TOKEN_EXPIRED
          // rotation that revokes the very token named in the body.
          authenticated: refreshToken == null,
          body: {
            if (refreshToken != null) 'refreshToken': refreshToken,
          },
          sessionIsCurrent: valid);
    } finally {
      await _clearForGeneration(valid);
    }
  }

  Stream<List<int>> streamAccountArchive(
          String currentPassword, ArchiveCancellation cancel,
          {required AuthSessionContext session}) =>
      _api.streamAccountArchive(currentPassword, cancel, session: session);

  Future<Map<String, dynamic>> exportUserData(String currentPassword) async {
    final response = await _api
        .post('users/me/export', body: {'currentPassword': currentPassword});
    if (response is! Map<String, dynamic>) {
      throw ApiException(
        statusCode: 502,
        code: 'INVALID_API_RESPONSE',
        message: AppLocalizations.device.invalidExportResponse,
      );
    }
    return response;
  }

  Future<DateTime?> scheduleAccountDeletion(String currentPassword) async {
    final response = await _api.post(
      'users/me/deletion',
      body: {'currentPassword': currentPassword},
    );
    if (response is Map<String, dynamic>) {
      final raw = response['deletionScheduledFor'];
      if (raw is String) {
        return DateTime.tryParse(raw)?.toLocal();
      }
    }
    return null;
  }

  Future<void> cancelAccountDeletion() async {
    await _api.delete('users/me/deletion');
  }

  Future<AppUser> _saveAuthentication(
      dynamic response, bool Function() valid) async {
    _check(valid);
    if (response is! Map<String, dynamic> ||
        response['tokens'] is! Map<String, dynamic> ||
        response['user'] is! Map<String, dynamic>) {
      throw ApiException(
        statusCode: 502,
        code: 'INVALID_API_RESPONSE',
        message: AppLocalizations.device.invalidAuthResponse,
      );
    }

    final tokensJson = response['tokens'] as Map<String, dynamic>;
    final sessionTokens = SessionTokens(
      accessToken: tokensJson['accessToken'] as String,
      accessTokenExpiresAt: DateTime.parse(
        tokensJson['accessTokenExpiresAt'] as String,
      ),
      refreshToken: tokensJson['refreshToken'] as String,
      refreshTokenExpiresAt: DateTime.parse(
        tokensJson['refreshTokenExpiresAt'] as String,
      ),
    );

    await _writeForGeneration(sessionTokens, valid);
    return AppUser.fromJson(response['user'] as Map<String, dynamic>);
  }

  // No device name is sent: the app has no source for a real one, and a fixed
  // placeholder made every device look the same in Signed-in devices (G6).
  Map<String, Object?> _device() => {
        'platform': _platformName(),
        'appVersion': '1.0.1',
      };

  String _platformName() {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.iOS:
        return 'ios';
      default:
        return 'unknown';
    }
  }
}
