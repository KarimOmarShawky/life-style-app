// Controller-level synthetic diagnostic, not a real logout/login UI path.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_secure_storage.dart';

const limit = Duration(seconds: 10);
const userA = AppUser(id: 'synthetic-A', email: 'a@example.test',
    displayName: 'A', timezone: 'UTC', locale: 'en',
    defaultCurrency: 'USD', status: 'active');
const userB = AppUser(id: 'synthetic-B', email: 'b@example.test',
    displayName: 'B', timezone: 'UTC', locale: 'en',
    defaultCurrency: 'USD', status: 'active');

class Tokens implements TokenStore {
  SessionTokens? value;
  @override
  Future<SessionTokens?> read() async => value;
  @override
  Future<void> write(SessionTokens tokens) async { value = tokens; }
  @override
  Future<void> clear() async { value = null; }
}

class Repository extends AuthRepository {
  Repository({required super.api, required super.tokens});
  final logoutStarted = Completer<void>();
  final loginStarted = Completer<void>();
  @override
  Future<AppUser?> restoreSession() async => userA;
  @override
  Future<void> logout() async { logoutStarted.complete(); }
  @override
  Future<AppUser> login({required String email, required String password}) async {
    loginStarted.complete();
    return userB;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('controller queues synthetic login behind held logout cleanup', () async {
    SharedPreferences.setMockInitialValues({});
    FakeSecureStorage().install();
    final events = <String>[];
    final cleanupStarted = Completer<void>();
    final cleanupRelease = Completer<void>();
    final tokens = Tokens();
    final client = MockClient((_) async => throw StateError('unexpected HTTP'));
    final api = ApiClient(baseUri: Uri.parse('https://api.example.test/api/v1/'),
        tokenStore: tokens, httpClient: client);
    final repo = Repository(api: api, tokens: tokens);
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      retiredDataCleanupProvider.overrideWithValue(() async {
        events.add('retired cleanup started');
        cleanupStarted.complete();
        await cleanupRelease.future;
        events.add('retired cleanup released');
      }),
      signOutAiServiceProvider.overrideWithValue(AiService.forTesting()),
    ]);
    addTearDown(() {
      if (!cleanupRelease.isCompleted) cleanupRelease.complete();
      container.dispose();
      api.close();
      client.close();
    });
    await container.read(authProvider.future).timeout(limit);
    final auth = container.read(authProvider.notifier);
    final signOut = auth.signOut();
    await cleanupStarted.future.timeout(limit);
    await repo.logoutStarted.future.timeout(limit);
    events.add('repository logout started');
    final login = auth.signIn(email: 'b@example.test', password: 'synthetic');
    events.add('controller login requested');
    await Future<void>.delayed(Duration.zero);
    expect(repo.loginStarted.isCompleted, isFalse,
        reason: 'login must wait while cleanup gate is closed');
    expect(auth.activeAccount, isNull);
    print('CHECKPOINT login not started while cleanup gate held');
    cleanupRelease.complete();
    await signOut.timeout(limit,
        onTimeout: () => throw TimeoutException('full sign-out future'));
    events.add('full sign-out completed');
    await repo.loginStarted.future.timeout(limit,
        onTimeout: () => throw TimeoutException('repository login start'));
    events.add('repository login observed');
    await login.timeout(limit,
        onTimeout: () => throw TimeoutException('controller login future'));
    expect(auth.activeAccount, userB.id);
    expect(container.read(authProvider).asData?.value?.id, userB.id);
    print('CHECKPOINT full sign-out and login futures completed, B active');
    print('CHECKPOINT observed events: ${events.join(' -> ')}');
  });
}
