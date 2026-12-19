import 'package:lifestyle_mobile/features/digital_detox/detox_provider.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_provider.dart';
import 'package:lifestyle_mobile/features/focus_shield/home_widget_sync.dart';
import 'package:lifestyle_mobile/features/more/presentation/daily_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:lifestyle_mobile/core/theme/app_theme.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/settings_provider.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/auth/presentation/auth_screen.dart';
import 'package:lifestyle_mobile/features/auth/presentation/check_email_screen.dart';
import 'package:lifestyle_mobile/features/auth/presentation/profile_screen.dart';
import 'package:lifestyle_mobile/features/home/presentation/home_shell.dart';
import 'package:lifestyle_mobile/features/onboarding/onboarding_screen.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:lifestyle_mobile/navigation/deep_link_parser.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';

class LifeStyleApp extends ConsumerStatefulWidget {
  const LifeStyleApp({super.key, this.initialLocation});

  final String? initialLocation;

  @override
  ConsumerState<LifeStyleApp> createState() => _LifeStyleAppState();
}

class _LifeStyleAppState extends ConsumerState<LifeStyleApp> {
  int _lastTransition = 0;
  bool _hadAuthenticatedUser = false;
  bool _initialLinkAllowed = true;
  GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  int? _navigatorKeyTransition;
  String? _handledFocusNavigation;

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);
    // Routes and overlays can contain account-owned state independently of
    // authProvider. Discard the entire navigation stack as soon as a session
    // transition begins, rather than allowing Back to reveal an old screen.
    final transition = ref.watch(authTransitionSignalProvider);
    // The navigator key must rotate with the auth transition: a persistent
    // GlobalKey would preserve the old NavigatorState (and every
    // account-owned route on it) across the MaterialApp recreation below,
    // defeating the ValueKey(transition) stack discard on sign-out.
    if (_navigatorKeyTransition != transition) {
      _navigatorKeyTransition = transition;
      _navigatorKey = GlobalKey<NavigatorState>();
    }
    final settings = ref.watch(settingsProvider);
    if (authState.asData?.value != null) {
      ref.watch(homeWidgetSyncProvider);
      ref.watch(detoxProvider);
      // MainActivity emits navigateFocus for widget/notification links and
      // for returning from the native block overlay. Consume each request
      // once per authenticated transition so an already-open app actually
      // moves to Focus instead of dropping the event.
      final requests = ref.watch(focusShieldProvider
          .select((value) => value.asData?.value.focusNavigationRequests ?? 0));
      if (requests > 0) {
        final key = '$transition:$requests';
        if (_handledFocusNavigation != key) {
          _handledFocusNavigation = key;
          final navigatorKey = _navigatorKey;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            navigatorKey.currentState?.pushNamed('/focus');
          });
        }
      }
    }
    // Preserve a cold launch link across the first sign-in if the app started
    // signed out, but never replay it after an authenticated session changes.
    if (transition != _lastTransition) {
      if (_hadAuthenticatedUser) _initialLinkAllowed = false;
      _lastTransition = transition;
    }
    if (authState.asData?.value != null &&
        ref.read(authProvider.notifier).activeAccount != null) {
      _hadAuthenticatedUser = true;
    }
    final rootPath = _initialLinkAllowed
        ? DeepLinkParser.routeFor(widget.initialLocation)
        : Navigator.defaultRouteName;

    return MaterialApp(
      key: ValueKey<int>(transition),
      navigatorKey: _navigatorKey,
      title: 'Dayshield',
      debugShowCheckedModeBanner: false,
      locale: settings.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      themeMode: settings.themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      onGenerateRoute: _routeFor,
      // A cold start from a widget or notification link (also after process
      // death) always begins at the root page, which waits for the session
      // restore and then opens the linked screen (feature guide G3). Flutter
      // does not allow `home` together with this callback; '/' is served by
      // [_routeFor].
      onGenerateInitialRoutes: (_) => [
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: Navigator.defaultRouteName),
          builder: (_) => _SessionPage(path: rootPath, root: true),
        ),
      ],
    );
  }

  Route<dynamic> _routeFor(RouteSettings settings) {
    final location = settings.name;
    final root = location == null || location == Navigator.defaultRouteName;
    final path = DeepLinkParser.routeFor(location);
    return MaterialPageRoute<void>(
      settings: RouteSettings(name: root ? Navigator.defaultRouteName : path),
      builder: (_) => _SessionPage(path: path, root: root),
    );
  }
}

/// Resolves the session for one page: waits while it is restored, shows
/// sign-in when signed out, first-run onboarding for a new account (root
/// page only) and otherwise the screen for [path]. The session is watched
/// here rather than captured when the route is created, so a page opened
/// from a link during start-up never keeps waiting after the restore.
class _SessionPage extends ConsumerWidget {
  const _SessionPage({required this.path, this.root = false});

  final String path;
  final bool root;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(authTransitionSignalProvider);
    final pendingVerificationEmail =
        ref.watch(pendingVerificationEmailProvider);
    return ref.watch(authProvider).when(
          loading: () => const _LoadingPage(),
          data: (user) {
            // A transition can begin before the previous AsyncData changes.
            // Never build account content during that interval.
            if (user != null &&
                ref.read(authProvider.notifier).activeAccount == null) {
              return const _LoadingPage();
            }
            if (user == null) {
              // Verification-first registration / unverified login: the
              // check-email screen owns the signed-out root until the
              // token is confirmed or the user goes back to sign-in.
              if (pendingVerificationEmail != null) {
                return CheckEmailScreen(email: pendingVerificationEmail);
              }
              return const AuthScreen();
            }
            if (root && user.onboardingPending) {
              return OnboardingScreen(user: user);
            }
            return _authenticatedPage(user, path);
          },
          error: (error, _) {
            if (error is StateError) {
              return _ConfigurationError(message: error.message.toString());
            }
            return AuthScreen(errorMessage: _safeMessage(error));
          },
        );
  }
}

Widget _authenticatedPage(AppUser user, String path) {
  if (path == '/daily-plan') return const DailyPlanScreen();
  if (path == '/profile') {
    return ProfileScreen(user: user);
  }
  int initialIndex = 0;
  if (path == '/habits') initialIndex = 1;
  if (path == '/ai') initialIndex = 2;
  if (path == '/notes') initialIndex = 3;
  if (path == '/focus') initialIndex = 4;
  return HomeShell(user: user, initialIndex: initialIndex);
}

class _LoadingPage extends StatelessWidget {
  const _LoadingPage();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class _ConfigurationError extends StatelessWidget {
  const _ConfigurationError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(message, textAlign: TextAlign.center),
          ),
        ),
      );
}

String _safeMessage(Object error) {
  if (error is ApiException) return error.message;
  return 'Could not connect. Check your API configuration and try again.';
}
