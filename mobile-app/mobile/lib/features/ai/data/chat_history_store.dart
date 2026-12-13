import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_transport.dart';

/// On-device persistence for the AI conversation. History lives in
/// platform secure storage (Keystore-backed on Android), capped so it
/// cannot grow forever; nothing about the conversation is stored anywhere
/// else by the app. Legacy plaintext SharedPreferences copies are migrated
/// once and scrubbed (audit C-05), and sign-out clears the account's copy.
class ChatHistoryStore {
  ChatHistoryStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              // Explicit choice (audit C-07): resetOnError=true means a
              // corrupted/restored keystore wipes entries and forces
              // re-login instead of bricking the app. Keys are deliberately
              // NOT user-auth-bound: token refresh/restore must work without
              // a biometric prompt; see docs/security/mobile-network.md.
              aOptions: AndroidOptions(resetOnError: true),
            );

  static const storageKey = 'ai.chat.history.v1';
  static const maxMessages = 100;

  final FlutterSecureStorage _storage;

  static String keyForAccount(String account) =>
      '$storageKey.account.${Uri.encodeComponent(account)}';

  Future<List<ChatMessage>> load(String account) async {
    try {
      final key = keyForAccount(account);
      var raw = await _storage.read(key: key);
      if (raw == null) {
        // One-time migration from plaintext preferences, then scrub.
        final prefs = await SharedPreferences.getInstance();
        raw = prefs.getString(key);
        if (raw != null) {
          await _storage.write(key: key, value: raw);
          await prefs.remove(key);
        }
      }
      if (raw == null) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(
              (entry) => ChatMessage.fromJson(Map<String, dynamic>.from(entry)))
          .where((message) => message.text.isNotEmpty)
          .toList();
    } catch (_) {
      // Corrupt history is treated as no history rather than an error.
      return const [];
    }
  }

  Future<void> save(String account, List<ChatMessage> messages) async {
    try {
      final trimmed = messages.length <= maxMessages
          ? messages
          : messages.sublist(messages.length - maxMessages);
      final key = keyForAccount(account);
      await _storage.write(
        key: key,
        value: jsonEncode(trimmed.map((message) => message.toJson()).toList()),
      );
      // Never leave a plaintext copy behind.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {
      // Persistence is best-effort; the live conversation continues.
    }
  }

  Future<void> clear(String account) async {
    final key = keyForAccount(account);
    try {
      await _storage.delete(key: key);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {}
  }
}
