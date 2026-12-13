import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lifestyle_mobile/config/app_config.dart';
import 'package:lifestyle_mobile/data/notification_service.dart';
import 'package:lifestyle_mobile/data/retired_wallet_cleanup.dart';
import 'package:lifestyle_mobile/data/settings_provider.dart';
import 'package:lifestyle_mobile/data/token_store.dart';
import 'package:lifestyle_mobile/features/ai/data/chat_history_store.dart';

import 'app.dart';

const String _geminiKeyPref = 'gemini_api_key';

/// Mirrors runtime configuration into Android SharedPreferences so native
/// components (such as the lock-screen voice service) can reach the same
/// API endpoint without a running Flutter engine. Android stores Flutter
/// keys under a `flutter.` prefix, i.e. `flutter.lifestyle.api_base_url`.
Future<void> _publishNativeConfig() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(SettingsNotifier.apiBaseKey, AppConfig.apiBaseUrl);
    // Scrub any legacy plaintext secrets from SharedPreferences (B-01, B-02).
    await prefs.remove(_geminiKeyPref);
    await prefs.remove(SecureTokenStore.storageKey);
  } catch (_) {
    // Non-fatal: native components may lack API configuration.
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Retry on every launch, including after a previous partial failure.
  await RetiredWalletCleanup.run();
  // Scrub legacy plaintext chat history for every account (R3-L7),
  // including accounts that may never sign in on this device again.
  await ChatHistoryStore().scrubLegacyPlaintext();
  await NotificationService.instance.init();
  await _publishNativeConfig();
  final initialLocation =
      WidgetsBinding.instance.platformDispatcher.defaultRouteName;
  runApp(ProviderScope(child: LifeStyleApp(initialLocation: initialLocation)));
}
