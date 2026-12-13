import 'dart:async';
import 'package:lifestyle_mobile/features/digital_detox/detox_platform.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_platform.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lifestyle_mobile/data/api_client.dart';
import 'package:lifestyle_mobile/data/core_providers.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_service.dart';
import 'package:lifestyle_mobile/features/auth/data/auth_repository.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/onboarding/onboarding_store.dart';
import 'package:lifestyle_mobile/data/retired_wallet_cleanup.dart';
import 'package:lifestyle_mobile/features/money/data/subscription_reminders.dart';
import 'package:lifestyle_mobile/data/notification_scheduler.dart';
import 'package:lifestyle_mobile/data/notification_service.dart';
import 'package:lifestyle_mobile/features/calendar/data/calendar_reminder_notifications.dart';
import 'package:lifestyle_mobile/features/ai/data/chat_history_store.dart';
import 'package:file_picker/file_picker.dart';

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(
    api: ref.watch(apiClientProvider),
    tokens: ref.watch(tokenStoreProvider),
  ),
);

// Injectable so cleanup ordering and failures can be tested independently.
final retiredDataCleanupProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    if (!await RetiredWalletCleanup.run()) {
      throw StateError('Retired data cleanup incomplete');
    }
  };
});

// Production uses the shared service; tests can isolate async storage state.
final signOutAiServiceProvider = Provider<AiService>(
  (ref) => AiService.instance,
);

final authProvider = AsyncNotifierProvider<AuthController, AppUser?>(
  AuthController.new,
);

// A content-free UI invalidation signal; this is not an ownership credential.
final authTransitionSignalProvider = StateProvider<int>((ref) => 0);

/// Email awaiting verification (verification-first registration, or a
/// login rejected with EMAIL_NOT_VERIFIED). While set and signed out, the
/// root page shows the check-email screen instead of sign-in. Cleared on
/// successful authentication, sign-out, or explicit dismissal.
final pendingVerificationEmailProvider = StateProvider<String?>((ref) => null);

/// An identity and generation captured from the authenticated controller.
/// This is an in-process fence, not a cross-engine credential lock.
class AuthSessionContext {
  AuthSessionContext._(this.account, this.generation, this._isCurrent);

  final String account;
  final int generation;
  final bool Function() _isCurrent;

  bool get isCurrent {
    try {
      return _isCurrent();
    } on Object {
      return false;
    }
  }

  void requireCurrent() {
    if (!isCurrent) throw StateError('Authentication session changed');
  }
}

class AuthController extends AsyncNotifier<AppUser?> {
  bool _signingOut = false;
  int _pendingSignOuts = 0;
  int _authGeneration = 0;
  int _sessionGeneration = 0;
  int _pendingAuthTransitions = 0;
  Future<void> _authTail = Future<void>.value();

  // One controller serializes session-changing operations. This is not a
  // cross-engine or native-receiver lock, and a stalled operation can delay
  // the next transition.
  Future<T> _serializeAuth<T>(Future<T> Function() action) {
    final result = _authTail.then((_) => action());
    _authTail =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  // Profile work is invalidated as soon as an identity transition starts.
  // This is not a cross-engine or durable ownership boundary.
  String? get activeAccount {
    if (_signingOut || _pendingAuthTransitions > 0) return null;
    return state.asData?.value?.id;
  }

  int get sessionGeneration => _sessionGeneration;

  bool sessionIsCurrent(String account, int generation) =>
      generation == _sessionGeneration && activeAccount == account;

  AuthSessionContext? captureSession() {
    final account = activeAccount;
    final generation = sessionGeneration;
    if (account == null) return null;
    return AuthSessionContext._(
      account,
      generation,
      () => sessionIsCurrent(account, generation),
    );
  }

  void _beginSessionTransition() {
    // A queued login/restore must not invalidate the logout currently
    // responsible for clearing credentials. Sign-out already fenced old work;
    // the queued authentication starts only after its cleanup finishes.
    if (_pendingSignOuts == 0) {
      ref.read(authRepositoryProvider).invalidateSessionRetries();
    }
    _sessionGeneration++;
    _pendingAuthTransitions++;
    ref.read(authTransitionSignalProvider.notifier).state++;
  }

  @override
  Future<AppUser?> build() => _serializeAuth(() async {
        final user = await ref.read(authRepositoryProvider).restoreSession();
        // Notification ownership follows the restored account.
        unawaited(NotificationService.setCurrentOwner(user?.id));
        return user;
      });

  Future<void> signIn({required String email, required String password}) =>
      _authenticate(() async {
        try {
          return await ref
              .read(authRepositoryProvider)
              .login(email: email, password: password);
        } on ApiException catch (error) {
          // Correct credentials, unverified address: route to the
          // check-email screen instead of surfacing a dead-end error.
          if (error.code == 'EMAIL_NOT_VERIFIED') {
            ref.read(pendingVerificationEmailProvider.notifier).state =
                email.trim();
            return null;
          }
          rethrow;
        }
      });

  Future<void> register({
    required String email,
    required String password,
    required String displayName,
  }) =>
      _authenticate(() async {
        final outcome = await ref.read(authRepositoryProvider).register(
            email: email, password: password, displayName: displayName);
        return switch (outcome) {
          AuthenticatedRegisterOutcome(:final user) => user,
          VerificationRequiredRegisterOutcome(:final email) => () {
              ref.read(pendingVerificationEmailProvider.notifier).state =
                  email;
              return null;
            }(),
        };
      });

  /// Confirms the emailed token and signs in with the newly chosen
  /// password (auto-login after verification).
  Future<void> confirmEmailVerification({
    required String email,
    required String token,
    required String newPassword,
  }) =>
      _authenticate(
        () => ref.read(authRepositoryProvider).confirmEmailVerification(
            email: email, token: token, newPassword: newPassword),
      );

  /// Generic resend: the server response never reveals whether a pending
  /// account exists for [email].
  Future<void> resendEmailVerification(String email) =>
      ref.read(authRepositoryProvider).resendEmailVerification(email);

  void clearPendingVerification() {
    ref.read(pendingVerificationEmailProvider.notifier).state = null;
  }

  Future<void> _authenticate(Future<AppUser?> Function() operation) {
    final generation = _authGeneration;
    _beginSessionTransition();
    return _serializeAuth(() async {
      if (generation != _authGeneration) return;
      // Direct A->B sign-in (G6): whoever is still authenticated when
      // this transition actually runs must be signed out locally (and
      // best-effort on the server) before the new authentication, so
      // none of A's notifications, chat history, shield or other account
      // data can leak into B's session. Reading the account here, inside
      // the serialized section, also covers a sign-in queued behind a
      // restore or another login; queued behind a sign-out it is null
      // and that sign-out's cleanup already ran.
      final previousAccount = state.asData?.value?.id;
      state = const AsyncLoading();
      final result = await AsyncValue.guard(() async {
        if (previousAccount != null) {
          await _signOutPreviousSession(previousAccount);
          if (generation != _authGeneration) {
            throw StateError('Authentication session changed');
          }
        }
        return operation();
      });
      // A sign-out that started during the request owns the next transition.
      if (generation != _authGeneration) return;
      _signingOut = false;
      if (result.hasError &&
          ref.read(pendingVerificationEmailProvider) != null) {
        // A failed confirmation stays on the check-email screen (signed
        // out, pending email intact) with the error rethrown for the form,
        // instead of replacing the root with the sign-in error page.
        state = const AsyncData(null);
        Error.throwWithStackTrace(
            result.error!, result.stackTrace ?? StackTrace.current);
      }
      state = result;
      if (result.asData?.value != null) clearPendingVerification();
      unawaited(NotificationService.setCurrentOwner(result.asData?.value?.id));
    }).whenComplete(() {
      _pendingAuthTransitions--;
    });
  }

  /// Best-effort server logout plus the full local sign-out cleanup for
  /// [account]. Server failure never blocks the local cleanup or the
  /// following sign-in; local cleanup failure does (fail closed rather
  /// than carry A's data into B).
  Future<void> _signOutPreviousSession(String account) async {
    final retired = _startRetiredCleanup();
    try {
      await ref.read(authRepositoryProvider).logout();
    } catch (_) {
      // Best effort only; credentials are cleared locally regardless.
    }
    await _localSignOutCleanup(account, retired);
  }

  Future<void> requestPasswordReset(String email) =>
      ref.read(authRepositoryProvider).requestPasswordReset(email);

  /// A successful password reset revokes the account's sessions
  /// server-side, so any local session is dead: run the full local
  /// sign-out cleanup (G6) instead of leaving A's data and credentials
  /// in place. A failed reset changes nothing locally.
  Future<void> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    await ref
        .read(authRepositoryProvider)
        .resetPassword(email: email, code: code, newPassword: newPassword);
    _pendingSignOuts++;
    _signingOut = true;
    _authGeneration++;
    _sessionGeneration++;
    ref.read(authTransitionSignalProvider.notifier).state++;
    ref.read(authRepositoryProvider).invalidateSessionRetries();
    final account = state.asData?.value?.id;
    final retired = _startRetiredCleanup();
    try {
      await _serializeAuth(() async {
        try {
          await ref.read(authRepositoryProvider).clearStoredCredentials();
        } finally {
          await _localSignOutCleanup(account, retired);
        }
      });
    } finally {
      _pendingSignOuts--;
    }
  }

  /// Changes the signed-in account's password; a rotated token pair in
  /// the response is persisted by the repository (G6).
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final updated = await ref.read(authRepositoryProvider).changePassword(
          currentPassword: currentPassword,
          newPassword: newPassword,
        );
    _checkProfileWork(account, generation, updated);
    if (updated != null) state = AsyncData(updated);
  }

  String _activeAccountForProfileWork() {
    final account = activeAccount;
    if (account == null) throw StateError('Authentication session changed');
    return account;
  }

  void _checkProfileWork(String account, int generation, [AppUser? user]) {
    if (!sessionIsCurrent(account, generation) ||
        (user != null && user.id != account)) {
      throw StateError('Authentication session changed');
    }
  }

  Future<void> updateCurrency(String newCurrency) async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final updated = await ref.read(authRepositoryProvider).updateProfile(
          defaultCurrency: newCurrency,
        );
    _checkProfileWork(account, generation, updated);
    state = AsyncData(updated);
  }

  /// Saves the usage-statistics choice (feature guide G5). Turning it off
  /// also deletes this account's recorded events on the server.
  Future<void> setProductEventsEnabled(bool enabled) async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final updated = await ref.read(authRepositoryProvider).updateProfile(
          productEventsEnabled: enabled,
        );
    _checkProfileWork(account, generation, updated);
    state = AsyncData(updated);
  }

  /// Ends first-run onboarding, whether it was completed or skipped. The app
  /// moves on at once; a local flag keeps onboarding from coming back when
  /// the server cannot be reached, and the onboarding screen retries the
  /// server flag on the next launch.
  Future<void> completeOnboarding() async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final current = state.valueOrNull;
    if (current == null || !current.onboardingPending) return;
    await markOnboardingDoneLocally(current.id);
    _checkProfileWork(account, generation);
    state = AsyncData(current.withOnboardingDone());
    try {
      final updated = await ref
          .read(authRepositoryProvider)
          .updateProfile(onboardingCompleted: true);
      _checkProfileWork(account, generation, updated);
      state = AsyncData(updated.withOnboardingDone());
    } catch (_) {
      // Already finished locally; the server flag is retried next launch.
    }
  }

  Future<Map<String, dynamic>> exportUserData(String currentPassword) =>
      ref.read(authRepositoryProvider).exportUserData(currentPassword);

  Future<void> scheduleAccountDeletion(String currentPassword) async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final repo = ref.read(authRepositoryProvider);
    await repo.scheduleAccountDeletion(currentPassword);
    _checkProfileWork(account, generation);
    final refreshed = await repo.getProfile();
    _checkProfileWork(account, generation, refreshed);
    state = AsyncData(refreshed);
  }

  Future<void> cancelAccountDeletion() async {
    final account = _activeAccountForProfileWork();
    final generation = _sessionGeneration;
    final repo = ref.read(authRepositoryProvider);
    await repo.cancelAccountDeletion();
    _checkProfileWork(account, generation);
    final refreshed = await repo.getProfile();
    _checkProfileWork(account, generation, refreshed);
    state = AsyncData(refreshed);
  }

  Future<void> signOut() async {
    _pendingSignOuts++;
    _signingOut = true;
    _authGeneration++;
    _sessionGeneration++;
    ref.read(authTransitionSignalProvider.notifier).state++;
    ref.read(authRepositoryProvider).invalidateSessionRetries();
    clearPendingVerification();
    final account = state.asData?.value?.id;
    // Schedule cleanup without waiting for network logout.
    final retired = _startRetiredCleanup();
    try {
      await _serializeAuth(() async {
        try {
          await ref.read(authRepositoryProvider).logout();
        } finally {
          await _localSignOutCleanup(account, retired);
        }
      });
    } finally {
      _pendingSignOuts--;
    }
  }

  /// Starts retired-data cleanup immediately (it may run while a network
  /// logout is still pending) and captures its failure for
  /// [_RetiredCleanup.finish].
  _RetiredCleanup _startRetiredCleanup() {
    final retired = _RetiredCleanup();
    retired.done = ref.read(retiredDataCleanupProvider)().then<void>((_) {},
        onError: (Object error, StackTrace stack) {
      retired.error = error;
      retired.stack = stack;
    });
    return retired;
  }

  /// Everything that must not survive into the next account's session:
  /// shield/widget snapshot, reminders, notifications, per-account detox
  /// and AI chat data, retired data, and the AI failure breaker. Shared
  /// by sign-out, direct A->B sign-in, and password-reset sign-out (G6).
  Future<void> _localSignOutCleanup(
      String? account, _RetiredCleanup retired) async {
    // Revoke account-driven widget sync before clearing its native snapshot.
    state = const AsyncData(null);
    try {
      await MethodChannelFocusShieldPlatform().invoke('stopShield');
    } catch (_) {/* Native support is optional. */}
    try {
      await MethodChannelFocusShieldPlatform().invoke('updateHomeWidget', {
        'clarityScore': null,
        'level': 1,
        'xp': 0,
        'pendingTasksCount': 0,
        'topTaskTitles': <String>[],
      });
    } catch (_) {/* Native support is optional. */}
    try {
      await SubscriptionReminders.clear();
    } catch (_) {
      /* Sign-out must still clear credentials if native cleanup fails. */
    }
    // Reminders and the notification plan belong to this account (G2).
    try {
      await NotificationScheduler.instance.clear();
      await clearCalendarReminders();
      // Remove every pending and already-visible notification of
      // this account, including legacy untagged ones the plan
      // no longer knows about. Nothing of A may remain for B.
      await NotificationService.instance.cancelAll();
    } catch (_) {
      /* Sign-out must still clear credentials if this cleanup fails. */
    } finally {
      // From here on, notification actions fail closed.
      try {
        unawaited(NotificationService.setCurrentOwner(null));
      } catch (_) {/* Owner tag also expires by generation. */}
    }
    // Also clear account-specific focus data and the on-device AI
    // chat history (secure storage); only the AI failure circuit
    // breaker is reset for the next session.
    try {
      if (account != null) {
        await SecureDetoxStore(account).clear();
        await ChatHistoryStore().clear(account);
        // Picked-audio copies in the picker cache (audit C-16).
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (_) {}
      }
    } finally {
      try {
        await retired.finish();
      } finally {
        ref.read(signOutAiServiceProvider).resetFailureCount();
      }
    }
  }

  Future<void> retryRestore() {
    final generation = _authGeneration;
    _beginSessionTransition();
    return _serializeAuth(() async {
      if (generation != _authGeneration) return;
      state = const AsyncLoading();
      final result = await AsyncValue.guard(
        ref.read(authRepositoryProvider).restoreSession,
      );
      if (generation != _authGeneration) return;
      _signingOut = false;
      state = result;
      if (result.asData?.value != null) clearPendingVerification();
      unawaited(NotificationService.setCurrentOwner(result.asData?.value?.id));
    }).whenComplete(() {
      _pendingAuthTransitions--;
    });
  }
}

/// A retired-data cleanup started early; its failure is rethrown by
/// [finish] once the rest of sign-out has run.
class _RetiredCleanup {
  late final Future<void> done;
  Object? error;
  StackTrace? stack;

  Future<void> finish() async {
    await done;
    final failure = error;
    if (failure != null) {
      Error.throwWithStackTrace(failure, stack ?? StackTrace.current);
    }
  }
}
