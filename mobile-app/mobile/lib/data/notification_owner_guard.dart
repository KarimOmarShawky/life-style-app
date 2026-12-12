import 'dart:convert';

/// Owner tag carried by every notification this app schedules or shows.
///
/// Account isolation on a shared phone: a notification scheduled by
/// account A must not be acted on (snoozed, re-scheduled, opened) while
/// account B is signed in, and returning to A must not resurrect A's
/// first session. The [generation] is a per-login counter that only
/// ever increases on this device, so an old tag can never match again.
///
/// This is a fail-closed check: a missing, malformed or legacy
/// (untagged) payload is never trusted.
class NotificationOwner {
  const NotificationOwner({required this.account, required this.generation});

  final String account;
  final int generation;

  @override
  bool operator ==(Object other) =>
      other is NotificationOwner &&
      other.account == account &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(account, generation);

  @override
  String toString() => 'NotificationOwner($account, gen $generation)';
}

/// Encodes [owner] (and an optional caller [data] payload) as the
/// notification payload string.
String encodeOwnerPayload(NotificationOwner owner, [String? data]) {
  return jsonEncode(<String, Object?>{
    'v': 1,
    'owner': owner.account,
    'gen': owner.generation,
    if (data != null) 'data': data,
  });
}

/// The owner tag inside [payload], or null when the payload is absent,
/// malformed, or a legacy untagged payload.
NotificationOwner? decodeOwnerPayload(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  try {
    final decoded = jsonDecode(payload);
    if (decoded is! Map<String, dynamic>) return null;
    final account = decoded['owner'];
    final generation = decoded['gen'];
    if (account is! String || account.isEmpty || generation is! int) {
      return null;
    }
    return NotificationOwner(account: account, generation: generation);
  } on FormatException {
    return null;
  }
}

/// True only when [payload] was tagged by exactly [current].
/// Fail closed: no current owner, or an untagged/malformed payload,
/// means the notification must be dropped, never delivered or acted on.
bool ownerPayloadAllows(String? payload, NotificationOwner? current) {
  if (current == null) return false;
  final tagged = decodeOwnerPayload(payload);
  return tagged != null && tagged == current;
}

/// Deterministic notification id namespaced by account, so the same
/// base id used by two accounts on one phone cannot collide in the
/// operating system's notification list (one account cancelling or
/// replacing its reminder must not touch the other's).
///
/// FNV-1a over "account#baseId", kept in the positive int31 range.
/// A 31-bit hash cannot mathematically guarantee zero collisions;
/// it makes cross-account collision as unlikely as the existing
/// hash-based ids already are within one account.
int namespacedNotificationId(String account, int baseId) {
  var hash = 0x811c9dc5;
  for (final unit in '$account#$baseId'.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

/// SharedPreferences key namespaced by account, for small per-account
/// preferences that must not leak to the next account on the phone.
String accountPrefKey(String baseKey, String account) =>
    '$baseKey.account.${Uri.encodeComponent(account)}';
