class AppUser {
  const AppUser({
    required this.id,
    required this.email,
    required this.displayName,
    required this.timezone,
    required this.locale,
    required this.defaultCurrency,
    required this.status,
    this.deletionScheduledFor,
    this.productEventsEnabled,
    this.onboardingPending = false,
    this.emailVerified = false,
  });

  final String id;
  final String email;
  final String displayName;
  final String timezone;
  final String locale;
  final String defaultCurrency;
  final String status;
  final DateTime? deletionScheduledFor;

  /// Usage-statistics choice (feature guide G5). Null when the server does
  /// not support it yet; then no usage event is sent at all.
  final bool? productEventsEnabled;

  /// True only when the server explicitly reports `onboardingCompletedAt:
  /// null`. A missing field means the server has no onboarding support, so
  /// existing installs never see onboarding by accident.
  final bool onboardingPending;

  /// Server-reported `emailVerified`. Missing/non-bool means unverified
  /// (fail closed): older servers that do not send the field must not be
  /// treated as having verified the address.
  final bool emailVerified;

  bool get isPendingDeletion => status == 'pending_deletion';

  /// Same account with first-run onboarding treated as finished.
  AppUser withOnboardingDone() => AppUser(
        id: id,
        email: email,
        displayName: displayName,
        timezone: timezone,
        locale: locale,
        defaultCurrency: defaultCurrency,
        status: status,
        deletionScheduledFor: deletionScheduledFor,
        productEventsEnabled: productEventsEnabled,
        emailVerified: emailVerified,
      );

  factory AppUser.fromJson(Map<String, dynamic> json) => AppUser(
        id: _string(json, 'id'),
        email: _string(json, 'email'),
        displayName: _string(json, 'displayName'),
        timezone: _string(json, 'timezone'),
        locale: _string(json, 'locale'),
        defaultCurrency: _string(json, 'defaultCurrency'),
        status: _string(json, 'status'),
        deletionScheduledFor: _optionalDateTime(json, 'deletionScheduledFor'),
        productEventsEnabled: json['productEventsEnabled'] is bool
            ? json['productEventsEnabled'] as bool
            : null,
        onboardingPending: json.containsKey('onboardingCompletedAt') &&
            json['onboardingCompletedAt'] == null,
        emailVerified: json['emailVerified'] == true,
      );
}

String _string(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String) throw FormatException('Missing or invalid $key.');
  return value;
}

DateTime? _optionalDateTime(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value)?.toLocal();
}
