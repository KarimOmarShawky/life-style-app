import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/core_providers.dart';
import 'package:lifestyle_mobile/app.dart';
import 'package:lifestyle_mobile/features/more/presentation/more_screen.dart';
import 'package:lifestyle_mobile/features/analytics/presentation/analytics_screen.dart';
import 'package:lifestyle_mobile/features/onboarding/onboarding_screen.dart';
import 'package:lifestyle_mobile/features/focus_shield/home_widget_sync.dart';
import 'package:lifestyle_mobile/features/digital_detox/detox_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

// Characterization only: actual LifeStyleApp and MoreScreen route, with
// fake auth, mocked HTTP and a programmatically forced transition. The test
// injects MoreScreen; it does not prove real-user account-switch reachability.
class _Tokens implements TokenStore {
  SessionTokens? value = _token('A');
  @override
  Future<SessionTokens?> read() async => value;
  @override
  Future<void> write(SessionTokens tokens) async => value = tokens;
  @override
  Future<void> clear() async => value = null;
}

SessionTokens _token(String account) => SessionTokens(
      accessToken: 'synthetic-access-$account',
      refreshToken: 'synthetic-refresh-$account',
      accessTokenExpiresAt: DateTime.utc(2099),
      refreshTokenExpiresAt: DateTime.utc(2099),
    );

AppUser _user(String id) => AppUser(
      id: id,
      email: '$id@example.test',
      displayName: id,
      timezone: 'UTC',
      locale: 'en',
      defaultCurrency: 'USD',
      status: 'active',
      onboardingPending: true,
    );

class _Repository extends AuthRepository {
  _Repository(ApiClient api, this.store) : super(api: api, tokens: store);
  final _Tokens store;
  @override
  Future<AppUser?> restoreSession() async => _user('A');
  @override
  Future<AppUser> login({required String email, required String password}) async {
    final id = email == 'A@example.test' ? 'A' : 'B';
    await store.write(_token(id));
    return _user(id);
  }
}

void main() {
  testWidgets('synthetic A to B to A isolates and reloads analytics', (tester) async {
    SharedPreferences.setMockInitialValues({'app_locale': 'en'});
    final store = _Tokens();
    final requests = <http.Request>[];
    final transport = MockClient((request) async {
      requests.add(request);
      final auth = request.headers['authorization'];
      if (request.method != 'GET' || request.url.path != '/api/v1/analytics' ||
          (auth != 'Bearer synthetic-access-A' && auth != 'Bearer synthetic-access-B')) {
        throw StateError('Unexpected synthetic request');
      }
      final isA = auth == 'Bearer synthetic-access-A';
      return http.Response(jsonEncode({
        'success': true,
        'data': {'analytics': {
          'rangeDays': 7, 'from': '2026-11-01', 'to': '2026-11-07',
          'tasks': {'completedInRange': isA ? 987 : 654, 'createdInRange': isA ? 988 : 655},
          'habits': <String, Object>{}, 'focus': <String, Object>{},
          'goals': <String, Object>{}, 'subscriptions': <String, Object>{},
          'series': <Object>[],
        }},
      }), 200, headers: {'content-type': 'application/json'});
    });
    final api = ApiClient(
      baseUri: Uri.parse('https://api.example.test/api/v1/'),
      tokenStore: store,
      httpClient: transport,
    );
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(_Repository(api, store)),
      apiClientProvider.overrideWithValue(api),
      homeWidgetSyncProvider.overrideWith((ref) {}),
      detoxProvider.overrideWith((ref) => DetoxController(null)),
    ]);
    addTearDown(() { container.dispose(); api.close(); transport.close(); });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const LifeStyleApp(),
    ));
    await tester.pumpAndSettle();
    expect(container.read(authProvider).asData?.value?.id, 'A');
    expect(find.byType(OnboardingScreen), findsOneWidget);

    // Test seam: push the real MoreScreen programmatically instead of reaching
    // it through HomeShell. Then use its real tile to push AnalyticsScreen.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MoreScreen()));
    await tester.pumpAndSettle();
    const labels = AppLocalizations(Locale('en'));
    final tile = find.text(labels.analyticsTitle);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(AnalyticsScreen), findsOneWidget);
    expect(requests, hasLength(1));
    expect(find.text('987'), findsOneWidget, reason: 'synthetic A metric loaded');

    // This forces the controller transition while the pushed route is visible;
    // it is NOT a demonstrated real-user sign-out/sign-in path.
    await container.read(authProvider.notifier).signIn(email: 'B@example.test', password: 'synthetic');
    await tester.pumpAndSettle();
    expect(container.read(authProvider).asData?.value?.id, 'B');
    expect(find.byType(AnalyticsScreen), findsNothing,
        reason: 'old route must not remain visible after transition');
    expect(find.text('987'), findsNothing, reason: 'A metric must not be visible');
    final newNavigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    expect(newNavigator.canPop(), isFalse, reason: 'old routes must not remain on root stack');
    print('CHECKPOINT transition: old analytics not visible, root cannot pop');

    newNavigator.push(MaterialPageRoute<void>(builder: (_) => const MoreScreen()));
    await tester.pumpAndSettle();
    final tileForB = find.text(labels.analyticsTitle);
    await tester.ensureVisible(tileForB);
    await tester.pumpAndSettle();
    await tester.tap(tileForB);
    await tester.pumpAndSettle();
    expect(find.byType(AnalyticsScreen), findsOneWidget);
    expect(requests, hasLength(2));
    expect(requests[0].headers['authorization'], 'Bearer synthetic-access-A');
    expect(requests[1].headers['authorization'], 'Bearer synthetic-access-B');
    expect(find.text('987'), findsNothing, reason: 'A metric must stay hidden');
    expect(find.text('654'), findsOneWidget, reason: 'fresh synthetic B metric loaded');
    expect(tester.takeException(), isNull);
    print('CHECKPOINT reopened analytics: B request and B metric, no A metric');

    // Forced sign-in transition: no actual logout or persistent backend.
    await container.read(authProvider.notifier).signIn(email: 'A@example.test', password: 'synthetic');
    await tester.pumpAndSettle();
    expect(container.read(authProvider).asData?.value?.id, 'A');
    expect(find.byType(AnalyticsScreen), findsNothing, reason: 'B route discarded');
    expect(find.text('654'), findsNothing, reason: 'B metric not visible to A');
    final returnedNavigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    expect(returnedNavigator.canPop(), isFalse, reason: 'B routes absent from root stack');
    returnedNavigator.push(MaterialPageRoute<void>(builder: (_) => const MoreScreen()));
    await tester.pumpAndSettle();
    final tileForA = find.text(labels.analyticsTitle);
    await tester.ensureVisible(tileForA);
    await tester.pumpAndSettle();
    await tester.tap(tileForA);
    await tester.pumpAndSettle();
    expect(find.byType(AnalyticsScreen), findsOneWidget);
    expect(requests, hasLength(3));
    expect(requests[2].headers['authorization'], 'Bearer synthetic-access-A');
    expect(find.text('654'), findsNothing);
    expect(find.text('987'), findsOneWidget, reason: 'fake server returns A metric again');
    expect(tester.takeException(), isNull);
    print('CHECKPOINT returned to A: A request and metric, no B metric');
  });
}
