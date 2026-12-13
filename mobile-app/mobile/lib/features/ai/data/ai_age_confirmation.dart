import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lifestyle_mobile/features/ai/data/ai_settings_client.dart';
import 'package:lifestyle_mobile/features/auth/state/auth_provider.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

/// Per-account "I am 18 or older" confirmation for the AI features (Hybrid
/// AI audit AI0-F11, decision D9). The Gemini API terms require users of the
/// API to be 18 or older, so every AI feature asks once per account on this
/// device before it sends anything. Nothing is stored for signed-out
/// sessions or when the user declines.
class AiAgeConfirmationStore {
  const AiAgeConfirmationStore._();

  static const String _prefix = 'ai_age_confirmed.v1.';

  static Future<bool> isConfirmed(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('$_prefix$userId') ?? false;
  }

  static Future<void> confirm(String userId,
      {bool Function()? sessionIsCurrent}) async {
    final prefs = await SharedPreferences.getInstance();
    if (sessionIsCurrent != null && !sessionIsCurrent()) return;
    await prefs.setBool('$_prefix$userId', true);
  }
}

/// Accounts whose 18+ confirmation this process already recorded on the
/// server, so the PATCH is not repeated on every AI entry point.
final Set<String> _ageRecordedOnServer = <String>{};

/// Best-effort server record of the 18+ confirmation (D-05): AI egress is
/// denied server-side until it is stored. Failure (offline, older server)
/// leaves the local confirmation in place and retries next time.
Future<void> _recordAgeOnServer(
    WidgetRef ref, String? userId, bool Function() valid) async {
  if (userId == null || _ageRecordedOnServer.contains(userId) || !valid()) {
    return;
  }
  try {
    await ref.read(aiSettingsClientProvider).confirmAge();
    if (valid()) _ageRecordedOnServer.add(userId);
  } on Object {
    // Retried on the next AI entry point.
  }
}

Future<String?> _currentUserId(WidgetRef ref) async {
  try {
    return (await ref.read(authProvider.future))?.id;
  } on Object {
    return null;
  }
}

/// Returns true when the AI may be used: the account already confirmed, or
/// the user confirms now. Declining shows a short message and returns false;
/// the question comes back next time.
Future<bool> ensureAiAgeConfirmed(BuildContext context, WidgetRef ref,
    {bool Function()? sessionIsCurrent}) async {
  bool valid() => sessionIsCurrent?.call() ?? true;
  if (!valid()) return false;
  final userId = await _currentUserId(ref);
  if (!valid()) return false;
  if (userId != null && await AiAgeConfirmationStore.isConfirmed(userId)) {
    // Accounts that confirmed before the server record existed still need
    // it stored, or the server gate would deny their AI requests.
    await _recordAgeOnServer(ref, userId, valid);
    return valid();
  }
  if (!valid() || !context.mounted) return false;
  final l10n = AppLocalizations.of(context);
  final answer = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.aiAgeTitle),
      content: SingleChildScrollView(child: Text(l10n.aiAgeBody)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.aiAgeDecline),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.aiAgeConfirm),
        ),
      ],
    ),
  );
  if (!valid()) return false;
  if (answer == true) {
    // The per-account write cannot be atomically cancelled once submitted.
    if (userId != null && valid()) {
      await AiAgeConfirmationStore.confirm(userId, sessionIsCurrent: valid);
    }
    await _recordAgeOnServer(ref, userId, valid);
    return valid();
  }
  if (answer == false) {
    if (!context.mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.aiAgeDeclined)),
    );
  }
  return false;
}
