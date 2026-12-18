import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/presentation/check_email_screen.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('email verification repository', () {
    test('verificationRequired register writes no tokens', () async {
      final store = _MemoryTokens(_pair('old-access', 'old-refresh'));
      final repo = _repo(store, (request) async {
        expect(request.url.path, endsWith('/auth/register'));
        // Even a body that (incorrectly) carries tokens must not persist
        // them once the outcome parses as verificationRequired.
        return _json({
          'verificationRequired': true,
          'tokens': _tokensJson('new-access', 'new-refresh'),
          'user': _userJson(),
        }, 201);
      });
      final outcome = await repo.register(
        email: ' pending@example.test ',
        password: 'discarded-password',
        displayName: 'Pending',
      );
      expect(outcome, isA<VerificationRequiredRegisterOutcome>());
      expect((outcome as VerificationRequiredRegisterOutcome).email,
          'pending@example.test');
      expect(store.tokens, isNull);
    });

    test('authenticated register saves tokens and parses emailVerified',
        () async {
      final store = _MemoryTokens(null);
      final repo = _repo(store, (request) async {
        return _json({
          'tokens': _tokensJson('access', 'refresh'),
          'user': _userJson(emailVerified: true),
        }, 201);
      });
      final outcome = await repo.register(
        email: 'user@example.test',
        password: 'password-1234',
        displayName: 'User',
      );
      expect(outcome, isA<AuthenticatedRegisterOutcome>());
      final user = (outcome as AuthenticatedRegisterOutcome).user;
      expect(user.emailVerified, isTrue);
      expect(store.tokens?.refreshToken, 'refresh');
    });

    test('emailVerified defaults to false when absent or non-bool', () {
      expect(AppUser.fromJson(_userJson()).emailVerified, isFalse);
      final json = _userJson()..['emailVerified'] = 'yes';
      expect(AppUser.fromJson(json).emailVerified, isFalse);
    });

    test('confirm sets the password then auto-logs in', () async {
      final store = _MemoryTokens(null);
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      final repo = _repo(store, (request) async {
        paths.add(request.url.path);
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        if (request.url.path.endsWith('/email-verification/confirm')) {
          return _json(<String, dynamic>{}, 200);
        }
        return _json({
          'tokens': _tokensJson('access', 'refresh'),
          'user': _userJson(emailVerified: true),
        }, 200);
      });
      final user = await repo.confirmEmailVerification(
        email: 'pending@example.test',
        token: ' token-123 ',
        newPassword: 'chosen-password',
      );
      expect(user.emailVerified, isTrue);
      expect(paths, [
        '/api/v1/auth/email-verification/confirm',
        '/api/v1/auth/login',
      ]);
      expect(bodies.first,
          {'token': 'token-123', 'newPassword': 'chosen-password'});
      expect(bodies.last['email'], 'pending@example.test');
      expect(bodies.last['password'], 'chosen-password');
      expect(store.tokens?.accessToken, 'access');
    });

    test('resend posts only the email to the generic endpoint', () async {
      Map<String, dynamic>? body;
      final repo = _repo(_MemoryTokens(null), (request) async {
        expect(request.url.path, endsWith('/auth/email-verification/resend'));
        expect(request.headers['authorization'], isNull);
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return _json(<String, dynamic>{}, 202);
      });
      await repo.resendEmailVerification(' pending@example.test ');
      expect(body, {'email': 'pending@example.test'});
    });
  });

  group('session restore and rotation (G3)', () {
    test('restore skips rotation while the access token is unexpired',
        () async {
      final store = _MemoryTokens(_pair('access', 'refresh'));
      var sends = 0;
      final client = _client(store, (request) async {
        sends++;
        return http.Response('', 500);
      });
      final restored = await client.restoreSession();
      expect(restored?.accessToken, 'access');
      expect(sends, 0);
      expect(store.tokens?.refreshToken, 'refresh');
    });

    test('restore rotates an expired access token', () async {
      final store = _MemoryTokens(_pair('access', 'refresh', expired: true));
      var sends = 0;
      final client = _client(store, (request) async {
        sends++;
        expect(request.url.path, endsWith('/auth/refresh'));
        return _json(_tokensJson('access-2', 'refresh-2'), 200);
      });
      final restored = await client.restoreSession();
      expect(restored?.accessToken, 'access-2');
      expect(sends, 1);
      expect(store.tokens?.refreshToken, 'refresh-2');
    });

    for (final status in [429, 500, 503]) {
      test('rotation HTTP $status keeps the pair retryable', () async {
        final store = _MemoryTokens(_pair('access', 'refresh', expired: true));
        final client = _client(store, (request) async {
          return _json({
            'error': {'code': 'TEMPORARY', 'message': 'Later'}
          }, status);
        });
        await expectLater(
            client.restoreSession(), throwsA(isA<ApiException>()));
        expect(store.tokens?.refreshToken, 'refresh');
      });
    }

    test('rotation network failure keeps the pair', () async {
      final store = _MemoryTokens(_pair('access', 'refresh', expired: true));
      final client = _client(store, (request) async {
        throw http.ClientException('offline');
      });
      await expectLater(client.restoreSession(), throwsA(isA<ApiException>()));
      expect(store.tokens?.refreshToken, 'refresh');
    });

    test('definitive INVALID_REFRESH_TOKEN clears the pair', () async {
      final store = _MemoryTokens(_pair('access', 'refresh', expired: true));
      final client = _client(store, (request) async {
        return _json({
          'error': {'code': 'INVALID_REFRESH_TOKEN', 'message': 'Invalid'}
        }, 401);
      });
      await expectLater(client.restoreSession(), throwsA(isA<ApiException>()));
      expect(store.tokens, isNull);
    });
  });

  group('logout and change-password (G6/G7)', () {
    test('logout body carries the refresh token, no bearer', () async {
      final store = _MemoryTokens(_pair('access', 'refresh'));
      Map<String, dynamic>? body;
      String? authorization;
      final repo = _repo(store, (request) async {
        expect(request.url.path, endsWith('/auth/logout'));
        body = jsonDecode(request.body) as Map<String, dynamic>;
        authorization = request.headers['authorization'];
        return http.Response('', 204);
      });
      await repo.logout();
      expect(body, {'refreshToken': 'refresh'});
      expect(authorization, isNull);
      expect(store.tokens, isNull);
    });

    test('change-password persists a rotated pair when returned', () async {
      final store = _MemoryTokens(_pair('access', 'refresh'));
      final repo = _repo(store, (request) async {
        expect(request.url.path, endsWith('/auth/change-password'));
        expect(request.headers['authorization'], 'Bearer access');
        // The API returns the rotated TokensDto at the top level.
        return _json(_tokensJson('access-2', 'refresh-2'), 200);
      });
      final user = await repo.changePassword(
          currentPassword: 'old-password', newPassword: 'new-password');
      expect(user, isNull);
      expect(store.tokens?.accessToken, 'access-2');
      expect(store.tokens?.refreshToken, 'refresh-2');
    });

    test('change-password bare success keeps the existing pair', () async {
      final store = _MemoryTokens(_pair('access', 'refresh'));
      final repo = _repo(store, (request) async {
        return http.Response('', 204);
      });
      final user = await repo.changePassword(
          currentPassword: 'old-password', newPassword: 'new-password');
      expect(user, isNull);
      expect(store.tokens?.refreshToken, 'refresh');
    });
  });

  group('AiService gateway binding (G4)', () {
    tearDown(() => AiService.bindGateway(null));

    test('unbound service is unavailable, never a fallback client', () async {
      AiService.bindGateway(null);
      AiService.instance.resetFailureCount();
      final reply = await AiService.instance.sendMessage(
        conversationHistory: const [],
        newMessage: 'hello',
        languageName: 'English',
      );
      expect(reply, contains('could not process'));
      await expectLater(
        AiService.instance.streamMessage(
          conversationHistory: const [],
          newMessage: 'hello',
          languageName: 'English',
        ),
        emitsError(isA<AiStreamingException>()
            .having((e) => e.code, 'code', 'unavailable')),
      );
    });

    test('bound gateway serves requests', () async {
      AiService.bindGateway(_FakeGateway());
      AiService.instance.resetFailureCount();
      final reply = await AiService.instance.sendMessage(
        conversationHistory: const [],
        newMessage: 'hello',
        languageName: 'English',
      );
      expect(reply, 'bound reply');
    });
  });

  group('auth controller verification routing', () {
    test('EMAIL_NOT_VERIFIED login sets pending email, stays signed out',
        () async {
      final repo = _FakeRepository()
        ..loginError = const ApiException(
          statusCode: 403,
          code: 'EMAIL_NOT_VERIFIED',
          message: 'Verify first',
        );
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await container
          .read(authProvider.notifier)
          .signIn(email: 'pending@example.test', password: 'password-1234');
      expect(container.read(pendingVerificationEmailProvider),
          'pending@example.test');
      expect(container.read(authProvider).asData?.value, isNull);
      expect(container.read(authProvider).hasError, isFalse);
    });

    test('verification-required register sets pending email', () async {
      final repo = _FakeRepository()
        ..registerOutcome =
            const VerificationRequiredRegisterOutcome('new@example.test');
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await container.read(authProvider.notifier).register(
            email: 'new@example.test',
            password: 'password-1234',
            displayName: 'New',
          );
      expect(
          container.read(pendingVerificationEmailProvider), 'new@example.test');
      expect(container.read(authProvider).asData?.value, isNull);
    });

    test('confirm signs in and clears pending email', () async {
      final repo = _FakeRepository();
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      container.read(pendingVerificationEmailProvider.notifier).state =
          'pending@example.test';
      await container.read(authProvider.notifier).confirmEmailVerification(
            email: 'pending@example.test',
            token: 'token-123',
            newPassword: 'chosen-password',
          );
      expect(repo.calls, ['confirm']);
      expect(container.read(pendingVerificationEmailProvider), isNull);
      expect(container.read(authProvider).asData?.value?.id, 'user-b');
    });

    test('failed confirm keeps pending email and rethrows for the form',
        () async {
      final repo = _FakeRepository()
        ..confirmError = const ApiException(
          statusCode: 400,
          code: 'INVALID_VERIFICATION_TOKEN',
          message: 'Token invalid or expired',
        );
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      container.read(pendingVerificationEmailProvider.notifier).state =
          'pending@example.test';
      await expectLater(
        container.read(authProvider.notifier).confirmEmailVerification(
              email: 'pending@example.test',
              token: 'bad',
              newPassword: 'chosen-password',
            ),
        throwsA(isA<ApiException>()),
      );
      expect(container.read(pendingVerificationEmailProvider),
          'pending@example.test');
      expect(container.read(authProvider).asData?.value, isNull);
    });
  });

  group('direct A-to-B and reset cleanup (G6)', () {
    setUp(() {
      FakeSecureStorage().install();
      SharedPreferences.setMockInitialValues({});
    });

    test('sign-in as B logs A out and cleans up before login', () async {
      final repo = _FakeRepository()..restored = _user('user-a');
      var retiredCleanups = 0;
      final container = _container(repo, onRetiredCleanup: () async {
        retiredCleanups++;
        repo.calls.add('retired-cleanup');
      });
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      expect(container.read(authProvider).asData?.value?.id, 'user-a');
      await container
          .read(authProvider.notifier)
          .signIn(email: 'b@example.test', password: 'password-1234');
      // Retired cleanup starts in parallel with the server logout; both
      // finish before login runs.
      expect(repo.calls, ['retired-cleanup', 'logout', 'login']);
      expect(retiredCleanups, 1);
      expect(container.read(authProvider).asData?.value?.id, 'user-b');
    });

    test('server logout failure does not block A-to-B sign-in', () async {
      final repo = _FakeRepository()
        ..restored = _user('user-a')
        ..logoutError = StateError('offline');
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await container
          .read(authProvider.notifier)
          .signIn(email: 'b@example.test', password: 'password-1234');
      expect(repo.calls, ['logout', 'login']);
      expect(container.read(authProvider).asData?.value?.id, 'user-b');
    });

    test('resetPassword success runs local sign-out cleanup', () async {
      final repo = _FakeRepository()..restored = _user('user-a');
      var retiredCleanups = 0;
      final container = _container(repo, onRetiredCleanup: () async {
        retiredCleanups++;
      });
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await container.read(authProvider.notifier).resetPassword(
            email: 'a@example.test',
            code: '123456',
            newPassword: 'new-password',
          );
      expect(repo.calls, ['reset', 'clear-credentials']);
      expect(retiredCleanups, 1);
      expect(container.read(authProvider).asData?.value, isNull);
      expect(container.read(authProvider.notifier).activeAccount, isNull);
    });

    test('resetPassword failure leaves the session untouched', () async {
      final repo = _FakeRepository()
        ..restored = _user('user-a')
        ..resetError = const ApiException(
          statusCode: 400,
          code: 'INVALID_OR_EXPIRED_CODE',
          message: 'Bad code',
        );
      final container = _container(repo);
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await expectLater(
        container.read(authProvider.notifier).resetPassword(
              email: 'a@example.test',
              code: '000000',
              newPassword: 'new-password',
            ),
        throwsA(isA<ApiException>()),
      );
      expect(repo.calls, ['reset']);
      expect(container.read(authProvider).asData?.value?.id, 'user-a');
    });
  });

  group('token store Android options (G8)', () {
    test('every write passes resetOnError', () async {
      final writes = <Map<Object?, Object?>>[];
      const channel =
          MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final memory = <String, String>{};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args =
            (call.arguments as Map<Object?, Object?>?) ?? <Object?, Object?>{};
        final key = args['key'] as String?;
        switch (call.method) {
          case 'read':
            return key == null ? null : memory[key];
          case 'write':
            writes.add(args);
            if (key != null) memory[key] = args['value'] as String;
            return null;
          case 'delete':
            if (key != null) memory.remove(key);
            return null;
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      SharedPreferences.setMockInitialValues({});
      final store = SecureTokenStore();
      // Drain the shared static queue so a leftover operation from an
      // earlier test cannot land in this handler and inflate the count.
      await store.read();
      writes.clear();
      memory.clear();
      final first = _pair('access', 'refresh');
      await store.write(first);
      await store.replaceIfMatches(
          first, _pair('access-2', 'refresh-2'), () => true);
      expect(writes, hasLength(2));
      for (final write in writes) {
        final options = write['options'] as Map<Object?, Object?>?;
        expect(options?['resetOnError'], 'true',
            reason: 'write options: $options');
      }
    });
  });

  group('verification localization', () {
    test('all catalogs carry the check-email strings', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = AppLocalizations(locale);
        for (final value in [
          l10n.checkEmailTitle,
          l10n.verificationToken,
          l10n.enterVerificationTokenPrompt,
          l10n.checkEmailChoosePassword,
          l10n.verifyAndSignIn,
          l10n.resendVerificationEmail,
          l10n.verificationEmailResent,
          l10n.backToSignIn,
        ]) {
          expect(value, isNotEmpty, reason: locale.languageCode);
          expect(value, isNot(contains('checkEmail')),
              reason: locale.languageCode);
        }
        expect(
            l10n.checkEmailBody('a@example.test'), contains('a@example.test'),
            reason: locale.languageCode);
      }
    });
  });

  testWidgets('check-email screen confirms and resends generically',
      (tester) async {
    final repo = _FakeRepository();
    final container = _container(repo);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: CheckEmailScreen(email: 'pending@example.test'),
        ),
      ),
    );
    await tester.pump();
    const l10n = AppLocalizations(Locale('en'));
    expect(find.text(l10n.checkEmailTitle), findsOneWidget);
    expect(find.textContaining('pending@example.test'), findsOneWidget);

    await tester.tap(find.text(l10n.resendVerificationEmail));
    await tester.pump();
    expect(repo.calls, ['resend']);
    expect(find.text(l10n.verificationEmailResent), findsOneWidget);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'token-123');
    await tester.enterText(fields.at(1), 'chosen-password');
    await tester.enterText(fields.at(2), 'chosen-password');
    await tester.tap(find.text(l10n.verifyAndSignIn));
    await tester.pump();
    expect(repo.calls, ['resend', 'confirm']);
    expect(repo.confirmToken, 'token-123');
    expect(repo.confirmPassword, 'chosen-password');
  });
}

ProviderContainer _container(
  _FakeRepository repo, {
  Future<void> Function()? onRetiredCleanup,
}) {
  return ProviderContainer(overrides: [
    authRepositoryProvider.overrideWithValue(repo),
    retiredDataCleanupProvider
        .overrideWithValue(onRetiredCleanup ?? () async {}),
    signOutAiServiceProvider.overrideWithValue(AiService.forTesting()),
  ]);
}

class _FakeRepository extends AuthRepository {
  _FakeRepository()
      : super(
          api: ApiClient(
            baseUri: Uri.parse('https://api.example.test/api/v1/'),
            tokenStore: _MemoryTokens(null),
          ),
          tokens: _MemoryTokens(null),
        );

  final calls = <String>[];
  AppUser? restored;
  Object? loginError;
  Object? logoutError;
  Object? confirmError;
  Object? resetError;
  RegisterOutcome registerOutcome =
      AuthenticatedRegisterOutcome(_user('user-b'));
  String? confirmToken;
  String? confirmPassword;

  @override
  Future<AppUser?> restoreSession() async => restored;

  @override
  Future<AppUser> login(
      {required String email, required String password}) async {
    calls.add('login');
    final error = loginError;
    if (error != null) throw error;
    return _user('user-b');
  }

  @override
  Future<RegisterOutcome> register({
    required String email,
    required String password,
    required String displayName,
  }) async {
    calls.add('register');
    return registerOutcome;
  }

  @override
  Future<AppUser> confirmEmailVerification({
    required String email,
    required String token,
    required String newPassword,
  }) async {
    calls.add('confirm');
    confirmToken = token;
    confirmPassword = newPassword;
    final error = confirmError;
    if (error != null) throw error;
    return _user('user-b');
  }

  @override
  Future<void> resendEmailVerification(String email) async {
    calls.add('resend');
  }

  @override
  Future<void> logout() async {
    calls.add('logout');
    final error = logoutError;
    if (error != null) throw error;
  }

  @override
  Future<void> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    calls.add('reset');
    final error = resetError;
    if (error != null) throw error;
  }

  @override
  Future<void> clearStoredCredentials() async {
    calls.add('clear-credentials');
  }
}

class _FakeGateway implements AiBackendGateway {
  @override
  Future<Object?> post(String path, {Object? body}) async => {
        'reply': 'bound reply',
      };

  @override
  Stream<String> postEventStream(
    String path, {
    Object? body,
    required Duration timeout,
  }) async* {
    yield 'bound reply';
  }
}

ApiClient _client(
  _MemoryTokens store,
  Future<http.Response> Function(http.Request request) handler,
) {
  final mock = MockClient(handler);
  addTearDown(mock.close);
  final client = ApiClient(
    baseUri: Uri.parse('https://api.example.test/api/v1/'),
    tokenStore: store,
    httpClient: mock,
  );
  addTearDown(client.close);
  return client;
}

AuthRepository _repo(
  _MemoryTokens store,
  Future<http.Response> Function(http.Request request) handler,
) {
  return AuthRepository(api: _client(store, handler), tokens: store);
}

http.Response _json(Map<String, dynamic> body, int status) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

AppUser _user(String id) => AppUser(
      id: id,
      email: '$id@example.test',
      displayName: id,
      timezone: 'UTC',
      locale: 'en',
      defaultCurrency: 'USD',
      status: 'active',
      emailVerified: true,
    );

Map<String, dynamic> _userJson({bool? emailVerified}) => {
      'id': 'user-1',
      'email': 'user@example.test',
      'displayName': 'User',
      'timezone': 'UTC',
      'locale': 'en',
      'defaultCurrency': 'USD',
      'status': 'active',
      if (emailVerified != null) 'emailVerified': emailVerified,
    };

Map<String, dynamic> _tokensJson(String access, String refresh) =>
    _pair(access, refresh).toJson();

SessionTokens _pair(String access, String refresh, {bool expired = false}) {
  final expiry = expired
      ? DateTime.now().toUtc().subtract(const Duration(hours: 1))
      : DateTime.utc(2035);
  return SessionTokens(
    accessToken: access,
    refreshToken: refresh,
    accessTokenExpiresAt: expiry,
    refreshTokenExpiresAt: DateTime.utc(2035),
  );
}

class _MemoryTokens implements SessionBoundTokenStore {
  _MemoryTokens(this.tokens);

  SessionTokens? tokens;

  void _check(bool Function()? valid) {
    if (valid != null && !valid()) {
      throw const StaleCredentialOperation();
    }
  }

  @override
  Future<SessionTokens?> read() async => tokens;

  @override
  Future<SessionTokens?> readForSession(bool Function() isCurrent) async {
    _check(isCurrent);
    return tokens;
  }

  @override
  Future<void> write(SessionTokens value) async {
    tokens = value;
  }

  @override
  Future<void> writeForSession(
      SessionTokens value, bool Function() isCurrent) async {
    _check(isCurrent);
    tokens = value;
  }

  @override
  Future<void> clear() async {
    tokens = null;
  }

  @override
  Future<void> clearForSession(bool Function() isCurrent) async {
    _check(isCurrent);
    tokens = null;
  }

  @override
  Future<bool> clearIfMatches(
      SessionTokens expected, bool Function() isCurrent) async {
    _check(isCurrent);
    if (tokens?.accessToken != expected.accessToken ||
        tokens?.refreshToken != expected.refreshToken) {
      return false;
    }
    tokens = null;
    return true;
  }

  @override
  Future<bool> replaceIfMatches(SessionTokens expected,
      SessionTokens replacement, bool Function() isCurrent) async {
    _check(isCurrent);
    if (tokens?.accessToken != expected.accessToken ||
        tokens?.refreshToken != expected.refreshToken) {
      return false;
    }
    tokens = replacement;
    return true;
  }
}
