import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/session_tokens.dart';
import 'package:lifestyle_mobile/data/token_store.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lifestyle_mobile/core/theme/app_theme.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_settings_client.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:lifestyle_mobile/features/ai/presentation/ai_assistant_screen.dart';
import 'package:lifestyle_mobile/features/ai/presentation/ai_markdown.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

// Hybrid AI AI-2c: the assistant keeps the AI consent on the server, offers
// "Use my app data" (off by default) and explains the server's denials.

const _en = AppLocalizations(Locale('en'));
const _ar = AppLocalizations(Locale('ar'));
const _contextKey = 'ai_context_enabled.v1.user-1';
Finder get _chip => find.byKey(const ValueKey('ai-context-chip'));

class _SignedInAuth extends AuthController {
  _SignedInAuth(this._user);

  final AppUser _user;

  @override
  Future<AppUser?> build() async => _user;
}

// Single synthetic account only: this is not evidence of durable persistence.
class _SettingsHttp extends http.BaseClient {
  int? version;
  int grants = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest raw) async {
    if (raw is! http.Request || raw.url.path != '/api/v1/ai/settings' ||
        raw.headers['authorization'] != 'Bearer synthetic-access') {
      throw StateError('Unexpected synthetic settings request');
    }
    if (raw.method == 'PATCH') {
      final body = jsonDecode(raw.body);
      if (body is! Map || body['egressConsentVersion'] != aiEgressConsentVersion) {
        throw StateError('Unexpected synthetic settings patch');
      }
      grants++;
      version = aiEgressConsentVersion;
      print('PROBE settings PATCH accepted count=$grants');
    } else if (raw.method == 'GET') {
      print('PROBE settings GET');
    } else {
      throw StateError('Unexpected synthetic settings method');
    }
    final response = jsonEncode({
      'settings': {'egressConsentVersion': version},
      'currentConsentVersion': aiEgressConsentVersion,
      'available': true,
    });
    return http.StreamedResponse(Stream.value(utf8.encode(response)), 200,
        headers: {'content-type': 'application/json'});
  }
}

/// Answers each assistant request with the next scripted list of events.
class _Gateway implements AiBackendGateway {
  _Gateway(this.script);

  final List<List<String>> script;
  final paths = <String>[];
  final bodies = <Map<String, Object?>>[];

  @override
  Future<Object?> post(String path, {Object? body}) async {
    throw UnimplementedError();
  }

  @override
  Stream<String> postEventStream(
    String path, {
    Object? body,
    Duration timeout = const Duration(seconds: 60),
  }) async* {
    paths.add(path);
    bodies.add(body! as Map<String, Object?>);
    for (final event in script.removeAt(0)) {
      yield event;
    }
  }
}

// Test-only transport: exercises the real session-bound API gateway while
// keeping all HTTP and credentials synthetic.
class _ConsentTokens implements SessionBoundTokenStore {
  final SessionTokens value = SessionTokens(
    accessToken: 'synthetic-access', refreshToken: 'synthetic-refresh',
    accessTokenExpiresAt: DateTime.utc(2030),
    refreshTokenExpiresAt: DateTime.utc(2030),
  );
  @override
  Future<SessionTokens?> readForSession(bool Function() current) async {
    if (!current()) throw const StaleCredentialOperation();
    return value;
  }
  @override
  Future<SessionTokens?> read() async => value;
  @override
  Future<void> write(SessionTokens tokens) async => throw UnsupportedError('not used');
  @override
  Future<void> clear() async => throw UnsupportedError('not used');
  @override
  Future<void> writeForSession(SessionTokens tokens, bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<void> clearForSession(bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<bool> clearIfMatches(SessionTokens expected, bool Function() current) async => throw UnsupportedError('not used');
  @override
  Future<bool> replaceIfMatches(SessionTokens expected, SessionTokens replacement, bool Function() current) async => throw UnsupportedError('not used');
}

class _ConsentSseClient extends http.BaseClient {
  _ConsentSseClient(this.gateway);
  final _Gateway gateway;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest raw) async {
    if (raw is! http.Request || raw.method != 'POST' ||
        raw.url.path != '/api/v1/ai/assistant/turn/stream' ||
        raw.headers['authorization'] != 'Bearer synthetic-access') {
      throw StateError('Unexpected request');
    }
    print('PROBE SSE synthetic POST');
    gateway.paths.add('ai/assistant/turn/stream');
    gateway.bodies.add(jsonDecode(raw.body) as Map<String, Object?>);
    final events = gateway.script.removeAt(0);
    final payload = events.map((event) => 'data: $event\n\n').join();
    return http.StreamedResponse(Stream.value(utf8.encode(payload)), 200,
        headers: {'content-type': 'text/event-stream'});
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required _SettingsHttp settings,
  required _Gateway gateway,
  bool guardedGateway = false,
  bool useAppData = false,
  String locale = 'en',
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({
    'app_locale': locale,
    'ai_age_confirmed.v1.user-1': true,
    if (useAppData) _contextKey: true,
  });
  // A small phone: 360 x 720 logical pixels.
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(720, 1440);
  addTearDown(tester.view.reset);
  final api = ApiClient(
    baseUri: Uri.parse('https://api.example.test/api/v1/'),
    tokenStore: _ConsentTokens(),
    httpClient: settings,
    eventStreamClientFactory: () => _ConsentSseClient(gateway),
  );
  addTearDown(api.close);
  AiService.bindGateway(ApiClientAiGateway(api));
  AiService.instance.resetFailureCount();
  final user = AppUser.fromJson({
    'id': 'user-1',
    'email': 'user@example.test',
    'displayName': 'Mona',
    'timezone': 'Africa/Cairo',
    'locale': locale,
    'defaultCurrency': 'EGP',
    'status': 'active',
    'productEventsEnabled': true,
  });
  await tester.pumpWidget(ProviderScope(
    key: UniqueKey(),
    overrides: [
      authProvider.overrideWith(() => _SignedInAuth(user)),
      aiSettingsClientProvider.overrideWithValue(ApiAiSettingsClient(api)),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      locale: Locale(locale),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      // The app shell keeps the signed-in user watched, as here.
      home: Consumer(
        builder: (context, ref, _) {
          ref.watch(authProvider);
          return const AiAssistantScreen();
        },
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _send(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.tap(find.byIcon(Icons.send_rounded));
  await tester.pumpAndSettle();
}

/// Lets a snack bar time out so it no longer covers the input row.
Future<void> _dismissSnackBar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

String _denial(String reason) =>
    '{"type":"unsupported_or_denied","reason":"$reason"}';

void main() {
  testWidgets('the consent is asked once and stored on the server',
      (tester) async {
    final gateway = _Gateway([
      ['{"text":"Hello!"}', '[DONE]'],
      ['{"text":"Again."}', '[DONE]'],
    ]);
    final settings = _SettingsHttp();
    await _pump(tester, settings: settings, gateway: gateway);

    await _send(tester, 'Hi');
    expect(find.text(_en.aiEgressTitle), findsOneWidget);
    expect(gateway.paths, isEmpty);
    await tester.tap(find.text(_en.aiEgressAgree));
    await tester.pumpAndSettle();
    expect(settings.grants, 1);
    expect(find.text('Hello!'), findsOneWidget);

    await _send(tester, 'Hi again');
    expect(find.text(_en.aiEgressTitle), findsNothing);
    expect(find.text('Again.'), findsOneWidget);
    expect(settings.grants, 1);
  });

}
