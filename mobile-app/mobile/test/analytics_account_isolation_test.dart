import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifestyle_mobile/app.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/core_providers.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/analytics/data/analytics_models.dart';
import 'package:lifestyle_mobile/features/analytics/presentation/analytics_screen.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/presentation/auth_screen.dart';
import 'package:lifestyle_mobile/features/auth/presentation/profile_screen.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/features/digital_detox/detox_provider.dart';
import 'package:lifestyle_mobile/features/focus_shield/home_widget_sync.dart';
import 'package:lifestyle_mobile/features/more/presentation/more_screen.dart';
import 'package:lifestyle_mobile/features/onboarding/onboarding_screen.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Account isolation for Analytics on a shared phone. These replace the
// eight analytics characterization probes, which documented the old bug:
// account A's Analytics screen stayed alive after logout/login as B and
// kept showing A's numbers. Now A's numbers must never appear for B, and
// opening Analytics under B must request and show B's own numbers.

/// Session-bound token store fake: refuses stale-session operations,
/// like the production secure store.
class _Tokens implements SessionBoundTokenStore {
  SessionTokens? value = _token('A');

  void _check(bool Function() isCurrent) {
    if (!isCurrent()) throw const StaleCredentialOperation();
  }

  @override
  Future<SessionTokens?> read() async => value;
  @override
  Future<void> write(SessionTokens tokens) async => value = tokens;
  @override
  Future<void> clear() async => value = null;
  @override
  Future<SessionTokens?> readForSession(bool Function() isCurrent) async {
    _check(isCurrent);
    return value;
  }

  @override
  Future<void> writeForSession(
      SessionTokens tokens, bool Function() isCurrent) async {
    _check(isCurrent);
    value = tokens;
  }

  @override
  Future<void> clearForSession(bool Function() isCurrent) async {
    _check(isCurrent);
    value = null;
  }

  @override
  Future<bool> clearIfMatches(
      SessionTokens expected, bool Function() isCurrent) async {
    _check(isCurrent);
    if (!identical(value, expected)) return false;
    value = null;
    return true;
  }

  @override
  Future<bool> replaceIfMatches(SessionTokens expected,
      SessionTokens replacement, bool Function() isCurrent) async {
    _check(isCurrent);
    if (!identical(value, expected)) return false;
    value = replacement;
    return true;
  }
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
  Future<void> logout() async => store.clear();
  @override
  Future<AppUser> login(
      {required String email, required String password}) async {
    await store.write(_token('B'));
    return _user('B');
  }
}

void _mockPlatformChannels(WidgetTester tester) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in const [
    'plugins.it_nomads.com/flutter_secure_storage',
    'com.example.lifestyle_mobile/native_voice',
    'com.example.lifestyle_mobile/focus_shield',
  ]) {
    final channel = MethodChannel(name);
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  // Event stream used by the focus shield; an empty stream, not a
  // MissingPluginException.
  const events =
      EventChannel('com.example.lifestyle_mobile/focus_shield/events');
  messenger.setMockStreamHandler(
    events,
    MockStreamHandler.inline(onListen: (args, sink) {}),
  );
  addTearDown(() => messenger.setMockStreamHandler(events, null));
}

/// Bounded waiting that also lets real async work (stream cleanup,
/// platform channels) progress; pumpAndSettle alone can spin forever on
/// the loading indicator.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 50));
    if (i >= 20 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  await tester.pump();
}

void main() {
  testWidgets(
      'logout and login as B never shows A analytics, '
      'and B analytics loads B numbers', (tester) async {
    SharedPreferences.setMockInitialValues({'app_locale': 'en'});
    _mockPlatformChannels(tester);
    final store = _Tokens();
    final authorizations = <String?>[];
    final transport = MockClient((request) async {
      authorizations.add(request.headers['authorization']);
      if (request.method != 'GET' || request.url.path != '/api/v1/analytics') {
        throw StateError('Unexpected synthetic request');
      }
      // A completed 987 tasks, B completed 123.
      final completed =
          request.headers['authorization'] == 'Bearer synthetic-access-B'
              ? 123
              : 987;
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'analytics': {
              'rangeDays': 7,
              'from': '2026-11-01',
              'to': '2026-11-07',
              'tasks': {
                'completedInRange': completed,
                'createdInRange': completed + 1,
              },
              'habits': <String, Object>{},
              'focus': <String, Object>{},
              'goals': <String, Object>{},
              'subscriptions': <String, Object>{},
              'series': <Object>[],
            },
          },
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final api = ApiClient(
      baseUri: Uri.parse('https://api.example.test/api/v1/'),
      tokenStore: store,
      httpClient: transport,
    );
    final repo = _Repository(api, store);
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      apiClientProvider.overrideWithValue(api),
      homeWidgetSyncProvider.overrideWith((ref) {}),
      detoxProvider.overrideWith((ref) => DetoxController(null)),
      retiredDataCleanupProvider.overrideWithValue(() async {}),
    ]);
    addTearDown(() {
      container.dispose();
      api.close();
      transport.close();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const LifeStyleApp(),
    ));
    await _settle(tester);
    expect(container.read(authProvider).asData?.value?.id, 'A');
    expect(find.byType(OnboardingScreen), findsOneWidget);

    // Push the real MoreScreen, then its real tile to AnalyticsScreen.
    final navigator =
        tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MoreScreen()));
    await _settle(tester);
    const labels = AppLocalizations(Locale('en'));
    final tile = find.text(labels.analyticsTitle);
    await tester.ensureVisible(tile);
    await _settle(tester);
    await tester.tap(tile);
    await _settle(tester);
    expect(find.byType(AnalyticsScreen), findsOneWidget);
    expect(find.text('987'), findsOneWidget, reason: 'A metric loaded');
    expect(authorizations, ['Bearer synthetic-access-A']);

    // Profile above Analytics, then sign out.
    navigator.pushNamed('/profile');
    await _settle(tester);
    expect(find.byType(ProfileScreen), findsOneWidget);
    final logout = find.widgetWithText(OutlinedButton, labels.signOut);
    await tester.scrollUntilVisible(
      logout,
      400,
      scrollable: find.descendant(
          of: find.byType(ProfileScreen), matching: find.byType(Scrollable)),
    );
    await _settle(tester);
    await tester.tap(logout);
    await _settle(tester);
    expect(container.read(authProvider).asData?.value, isNull);
    expect(find.byType(AuthScreen), findsOneWidget);
    // A's screen and numbers are gone with the session.
    expect(find.byType(AnalyticsScreen), findsNothing);
    expect(find.text('987'), findsNothing);

    // Sign in as B.
    final fields = find.descendant(
        of: find.byType(AuthScreen), matching: find.byType(TextFormField));
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), 'B@example.test');
    await tester.enterText(fields.at(1), 'synthetic-password');
    final login = find.widgetWithText(FilledButton, labels.signIn);
    await tester.ensureVisible(login);
    await _settle(tester);
    await tester.tap(login);
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 50));
      if (container.read(authProvider).asData?.value?.id == 'B') break;
    }
    expect(container.read(authProvider).asData?.value?.id, 'B');
    await _settle(tester);
    expect(find.text('987'), findsNothing,
        reason: 'A metric must not appear for B');
    expect(find.byType(AnalyticsScreen), findsNothing);

    // Opening Analytics under B requests and shows B's own numbers.
    final navigatorB =
        tester.state<NavigatorState>(find.byType(Navigator).first);
    navigatorB
        .push(MaterialPageRoute<void>(builder: (_) => const MoreScreen()));
    await _settle(tester);
    final tileB = find.text(labels.analyticsTitle);
    await tester.ensureVisible(tileB);
    await _settle(tester);
    await tester.tap(tileB);
    await _settle(tester);
    expect(find.byType(AnalyticsScreen), findsOneWidget);
    expect(find.text('123'), findsOneWidget, reason: 'B metric loaded');
    expect(find.text('987'), findsNothing);
    expect(authorizations,
        ['Bearer synthetic-access-A', 'Bearer synthetic-access-B']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a surviving Analytics route drops A numbers and reloads under B',
      (tester) async {
    SharedPreferences.setMockInitialValues({'app_locale': 'en'});
    _mockPlatformChannels(tester);
    final auth = _SwitchingAuth();
    final repository = _FakeAnalyticsRepository(() => auth.currentId);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authProvider.overrideWith(() => auth),
        analyticsRepositoryProvider.overrideWithValue(repository),
      ],
      child: const MaterialApp(
        locale: Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: AnalyticsScreen(),
      ),
    ));
    await _settle(tester);
    expect(find.text('987'), findsOneWidget, reason: 'A metric loaded');

    // The route survives (nested navigator, deep link): switching the
    // account underneath it must still hide A's numbers and reload B's.
    auth.switchTo('B');
    await _settle(tester);
    expect(find.text('987'), findsNothing,
        reason: 'A metric must not stay visible for B');
    expect(find.text('123'), findsOneWidget, reason: 'B metric reloaded');
    expect(repository.requests, ['A', 'B']);
    expect(tester.takeException(), isNull);
  });
}

class _SwitchingAuth extends AuthController {
  String currentId = 'A';

  @override
  Future<AppUser?> build() async => _user(currentId);

  void switchTo(String id) {
    currentId = id;
    state = AsyncData(_user(id));
  }
}

class _FakeAnalyticsRepository extends AnalyticsRepository {
  _FakeAnalyticsRepository(this._account)
      : super(ApiClient(
          baseUri: Uri.parse('https://api.example.test/api/v1/'),
          tokenStore: _Tokens(),
        ));

  final String Function() _account;
  final requests = <String>[];

  @override
  Future<AnalyticsSummary> getAnalytics({required int days}) async {
    final account = _account();
    requests.add(account);
    final completed = account == 'B' ? 123 : 987;
    return AnalyticsSummary(
      rangeDays: days,
      from: '2026-11-01',
      to: '2026-11-07',
      tasksCompleted: completed,
      tasksCreated: completed + 1,
      tasksPending: 0,
      tasksOverdue: 0,
      taskCompletionRatePercent: null,
      activeHabits: 0,
      habitCheckinsDone: 0,
      habitConsistencyPercent: null,
      focusSessions: 0,
      focusMinutes: 0,
      goalsActive: 0,
      goalsAchievedTotal: 0,
      goalsAchievedInRange: 0,
      goalProgressPercent: null,
      subscriptionsActive: 0,
      subscriptionsDueNext7Days: 0,
      series: const [],
    );
  }
}
