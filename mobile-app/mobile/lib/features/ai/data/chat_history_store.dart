import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_transport.dart';

/// On-device persistence for the AI conversation. History lives in
/// platform secure storage (Keystore-backed on Android), capped so it
/// cannot grow forever; nothing about the conversation is stored anywhere
/// else by the app. Legacy plaintext SharedPreferences copies are migrated
/// once and scrubbed (audit C-05), and sign-out clears the account's copy.
/// [scrubLegacyPlaintext] sweeps every account's legacy copy at startup
/// (audit R3-L7): accounts that never sign in again must not keep
/// plaintext history on the device indefinitely, and a crash between the
/// secure write and the preferences remove is re-scrubbed on next load.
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

  /// Migrates/scrubs legacy plaintext history for ALL accounts, not
  /// just the one signing in (R3-L7). The unscoped pre-account key
  /// cannot be attributed to an owner, so it is deleted rather than
  /// migrated into whichever account happens to load first. Safe to
  /// run on every launch; a no-op once nothing legacy remains.
  Future<void> scrubLegacyPlaintext() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().toList()) {
        if (key == storageKey) {
          await prefs.remove(key);
        } else if (key.startsWith('$storageKey.account.')) {
          final legacy = prefs.getString(key);
          if (legacy == null) continue;
          // Secure copy wins; only migrate when none exists yet, then
          // always remove the plaintext (crash-safe re-scrub).
          if (await _storage.read(key: key) == null) {
            await _storage.write(key: key, value: legacy);
          }
          await prefs.remove(key);
        }
      }
    } catch (_) {
      // Best-effort: retried on next launch and on load/save.
    }
  }

  Future<List<ChatMessage>> load(String account) async {
    try {
      final key = keyForAccount(account);
      var raw = await _storage.read(key: key);
      // Always check for a plaintext residual, even when the secure
      // copy exists: a crash between secure-write and prefs-remove
      // must not leave plaintext behind forever (R3-L7).
      final prefs = await SharedPreferences.getInstance();
      final legacy = prefs.getString(key);
      if (legacy != null) {
        if (raw == null) {
          await _storage.write(key: key, value: legacy);
          raw = legacy;
        }
        await prefs.remove(key);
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
