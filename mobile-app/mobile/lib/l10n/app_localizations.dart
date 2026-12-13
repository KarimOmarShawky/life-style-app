import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'catalog_ar.dart';
import 'catalog_de.dart';
import 'catalog_en.dart';
import 'catalog_es.dart';
import 'catalog_fr.dart';
import 'catalog_tr.dart';

/// Data-driven localizations for the LifeStyle mobile client.
///
/// Every UI string lives in a per-locale catalog (`catalog_<lang>.dart`).
/// Adding a new language is therefore a two-step, zero-risk operation:
///   1. drop in a new `catalog_xx.dart` map,
///   2. register it in [_catalogs] and [supportedLocales].
///
/// Missing keys always fall back to English, so a partially translated
/// catalog can never crash or render a raw key.
class AppLocalizations {
  const AppLocalizations(this.locale);

  final Locale locale;

  static const Map<String, Map<String, String>> _catalogs =
      <String, Map<String, String>>{
    'ar': arCatalog,
    'en': enCatalog,
    'fr': frCatalog,
    'es': esCatalog,
    'de': deCatalog,
    'tr': trCatalog,
  };

  /// Locales shipped with the app, in picker order.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ar'),
    Locale('en'),
    Locale('fr'),
    Locale('es'),
    Locale('de'),
    Locale('tr'),
  ];

  /// Native name of each supported language, used by the language picker.
  static const Map<String, String> endonyms = <String, String>{
    'ar': 'العربية',
    'en': 'English',
    'fr': 'Français',
    'es': 'Español',
    'de': 'Deutsch',
    'tr': 'Türkçe',
  };

  /// English name of each supported language, used inside AI prompts.
  static const Map<String, String> promptNames = <String, String>{
    'ar': 'Arabic',
    'en': 'English',
    'fr': 'French',
    'es': 'Spanish',
    'de': 'German',
    'tr': 'Turkish',
  };

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ??
      const AppLocalizations(Locale('en'));

  static bool isLocaleSupported(Locale locale) =>
      _catalogs.containsKey(locale.languageCode);

  bool get isArabic => locale.languageCode == 'ar';

  /// Right-to-left script (drives chat-bubble alignment and similar layout).
  bool get isRTL => TextDirection.rtl == direction;

  TextDirection get direction =>
      (locale.languageCode == 'ar') ? TextDirection.rtl : TextDirection.ltr;

  /// Name of the current language for AI system prompts.
  String get promptLanguageName =>
      promptNames[locale.languageCode] ?? 'English';

  String _s(String key) {
    final Map<String, String> table =
        _catalogs[locale.languageCode] ?? enCatalog;
    return table[key] ?? enCatalog[key] ?? key;
  }

  String _f(String key, Map<String, Object> params) {
    var out = _s(key);
    params.forEach((String name, Object value) {
      out = out.replaceAll('{$name}', '$value');
    });
    return out;
  }

  /// Device-language copy for code without a BuildContext (data layer
  /// errors); falls back to English for unsupported device locales.
  static AppLocalizations get device {
    try {
      final locale = WidgetsBinding.instance.platformDispatcher.locale;
      return AppLocalizations(Locale(locale.languageCode));
    } catch (_) {
      return const AppLocalizations(Locale('en'));
    }
  }

  String get sessionChanged => _s('sessionChanged');
  String get sessionChangedRetry => _s('sessionChangedRetry');
  String get invalidProfileResponse => _s('invalidProfileResponse');
  String get invalidExportResponse => _s('invalidExportResponse');
  String get invalidAuthResponse => _s('invalidAuthResponse');
  String get couldNotConnect => _s('couldNotConnect');
  String get appTitle => _s('appTitle');
  String get signIn => _s('signIn');
  String get createAccount => _s('createAccount');
  String get email => _s('email');
  String get password => _s('password');
  String get archiveTitle => _s('archiveTitle');
  String get archiveSubtitle => _s('archiveSubtitle');
  String get archivePrivacy => _s('archivePrivacy');
  String get archiveUnsupported => _s('archiveUnsupported');
  String get archiveAcknowledge => _s('archiveAcknowledge');
  String get archiveBytes => _s('archiveBytes');
  String get archiveVerified => _s('archiveVerified');
  String get archiveCancelled => _s('archiveCancelled');
  String get archiveFailed => _s('archiveFailed');
  String get archiveSaved => _s('archiveSaved');
  String get archiveClose => _s('archiveClose');
  String get archiveDownload => _s('archiveDownload');
  String get archiveSave => _s('archiveSave');
  String get accountExportTitle => _s('accountExportTitle');
  String get privacyPolicyTitle => _s('privacyPolicyTitle');
  String get privacyPolicySubtitle => _s('privacyPolicySubtitle');
  String get privacyPolicyOpenFailed => _s('privacyPolicyOpenFailed');
  String get accountExportReady => _s('accountExportReady');
  String get accountExportPrivacy => _s('accountExportPrivacy');
  String get accountExportAcknowledge => _s('accountExportAcknowledge');
  String get accountExportCopied => _s('accountExportCopied');
  String get accountExportCopyFailed => _s('accountExportCopyFailed');
  String get accountExportCopy => _s('accountExportCopy');
  String get accountExportPreviewSubtitle => _s('accountExportPreviewSubtitle');
  String get verifyCurrentPassword => _s('verifyCurrentPassword');
  String get currentPassword => _s('currentPassword');
  String get verifyAndContinue => _s('verifyAndContinue');
  String get displayName => _s('displayName');
  String get tasks => _s('tasks');
  String get habits => _s('habits');
  String get money => _s('money');
  String get notes => _s('notes');
  String get profile => _s('profile');
  String get addTask => _s('addTask');
  String get taskTitle => _s('taskTitle');
  String get noTasks => _s('noTasks');
  String get retry => _s('retry');
  String get fieldRequired => _s('fieldRequired');
  String get signOut => _s('signOut');
  String get forgotPassword => _s('forgotPassword');
  String get back => _s('back');
  String get dueDate => _s('dueDate');
  String get resetPassword => _s('resetPassword');
  String get sendResetCode => _s('sendResetCode');
  String get resetCodeSent => _s('resetCodeSent');
  String get enterResetCode => _s('enterResetCode');
  String get newPassword => _s('newPassword');
  String get confirmNewPassword => _s('confirmNewPassword');
  String get passwordResetSuccess => _s('passwordResetSuccess');
  String get passwordsDoNotMatch => _s('passwordsDoNotMatch');
  String get checkEmailTitle => _s('checkEmailTitle');
  String checkEmailBody(String email) =>
      _f('checkEmailBody', {'email': email});
  String get verificationToken => _s('verificationToken');
  String get enterVerificationTokenPrompt =>
      _s('enterVerificationTokenPrompt');
  String get checkEmailChoosePassword => _s('checkEmailChoosePassword');
  String get verifyAndSignIn => _s('verifyAndSignIn');
  String get resendVerificationEmail => _s('resendVerificationEmail');
  String get verificationEmailResent => _s('verificationEmailResent');
  String get backToSignIn => _s('backToSignIn');
  String get selectAll => _s('selectAll');
  String get deleteSelected => _s('deleteSelected');
  String get deleteSelectedConfirm => _s('deleteSelectedConfirm');
  String get selectedCount => _s('selectedCount');
  String get aiAssistant => _s('aiAssistant');
  String get aiDailyBriefing => _s('aiDailyBriefing');
  String get aiSpeaking => _s('aiSpeaking');
  String get aiSpeakTooltip => _s('aiSpeakTooltip');
  String get searchPlaceholder => _s('searchPlaceholder');
  String get userLevel => _s('userLevel');
  String get xpPoints => _s('xpPoints');
  String get resetCode => _s('resetCode');
  String get cancel => _s('cancel');
  String get save => _s('save');
  String get delete => _s('delete');
  String get errorTitle => _s('errorTitle');
  String get apiConfigError => _s('apiConfigError');
  String get networkError => _s('networkError');
  String get passwordLengthError => _s('passwordLengthError');
  String get dailyHabits => _s('dailyHabits');
  String get noHabits => _s('noHabits');
  String get addHabit => _s('addHabit');
  String get habitName => _s('habitName');
  String get description => _s('description');
  String get currentStreakText => _s('currentStreakText');
  String get bestStreakText => _s('bestStreakText');
  String get days => _s('days');
  String get completedToday => _s('completedToday');
  String get markComplete => _s('markComplete');
  String get moneyBudgets => _s('moneyBudgets');
  String get monthlyBudgets => _s('monthlyBudgets');
  String get activeSubscriptions => _s('activeSubscriptions');
  String get noBudgets => _s('noBudgets');
  String get noSubscriptions => _s('noSubscriptions');
  String get addTransaction => _s('addTransaction');
  String get addBudget => _s('addBudget');
  String get budgetLimit => _s('budgetLimit');
  String get transactions => _s('transactions');
  String get expense => _s('expense');
  String get income => _s('income');
  String get amount => _s('amount');
  String get currency => _s('currency');
  String get merchant => _s('merchant');
  String get transactionSaved => _s('transactionSaved');
  String get subscriptionSaved => _s('subscriptionSaved');
  String get enterAmount => _s('enterAmount');
  String get amountMustBePositive => _s('amountMustBePositive');
  String get descHint => _s('descHint');
  String get merchantHint => _s('merchantHint');
  String get financialOverview => _s('financialOverview');
  String get totalBudget => _s('totalBudget');
  String get totalSpent => _s('totalSpent');
  String get remaining => _s('remaining');
  String get budgetWarning => _s('budgetWarning');
  String get budgetExceeded => _s('budgetExceeded');
  String get remindSubscription => _s('remindSubscription');
  String get subscriptionReminderSet => _s('subscriptionReminderSet');
  String get subscriptionReminderUnavailable =>
      _s('subscriptionReminderUnavailable');
  String get renewalSoon => _s('renewalSoon');
  String get subscriptionsTitle => _s('subscriptionsTitle');
  String get addSubscription => _s('addSubscription');
  String get subscriptionName => _s('subscriptionName');
  String get subscriptionNameHint => _s('subscriptionNameHint');
  String get billingCycle => _s('billingCycle');
  String get monthly => _s('monthly');
  String get yearly => _s('yearly');
  String get weekly => _s('weekly');
  String get firstBillingDate => _s('firstBillingDate');
  String get deleteSubscription => _s('deleteSubscription');
  String get deleteConfirm => _s('deleteConfirm');
  String get totalMonthlySubscriptions => _s('totalMonthlySubscriptions');
  String get notesTitle => _s('notesTitle');
  String get noNotes => _s('noNotes');
  String get addNote => _s('addNote');
  String get noteTitle => _s('noteTitle');
  String get noteContent => _s('noteContent');
  String get tags => _s('tags');
  String get setAlarm => _s('setAlarm');
  String get alarmDate => _s('alarmDate');
  String get alarmTime => _s('alarmTime');
  String get testAlarm => _s('testAlarm');
  String get testAlarmSent => _s('testAlarmSent');
  String get alarmScheduled => _s('alarmScheduled');
  String get pickDate => _s('pickDate');
  String get pickTime => _s('pickTime');
  String get noAlarm => _s('noAlarm');
  String get smartAdd => _s('smartAdd');
  String encourageAt(int dayOfYear) {
    const keys = <String>[
      'encourage1',
      'encourage2',
      'encourage3',
      'encourage4'
    ];
    return _s(keys[dayOfYear % keys.length]);
  }

  String taskAddedEnc(String title) =>
      _s('taskAddedEncouragement').replaceAll('{title}', title);
  String get focusCompleteEncouragement => _s('focusCompleteEncouragement');
  String get weeklyWinsTitle => _s('weeklyWinsTitle');
  String weeklyWinsLine(int n, int m) =>
      _s('weeklyWinsLine').replaceAll('{n}', '$n').replaceAll('{m}', '$m');
  String get weeklyWinsEmpty => _s('weeklyWinsEmpty');
  String get smartAddHint => _s('smartAddHint');
  String get detectedTitle => _s('detectedTitle');
  String get detectedDate => _s('detectedDate');
  String get detectedAlarm => _s('detectedAlarm');
  String get saveAndSetAlarm => _s('saveAndSetAlarm');
  String get smartAlarmSuccess => _s('smartAlarmSuccess');
  String get allTasks => _s('allTasks');
  String get today => _s('today');
  String get tomorrow => _s('tomorrow');
  String get yesterday => _s('yesterday');
  String get calendarView => _s('calendarView');
  String get noTasksForDay => _s('noTasksForDay');
  String get jumpToDate => _s('jumpToDate');
  String get focusTimer => _s('focusTimer');
  String get focusSession => _s('focusSession');
  String get breakSession => _s('breakSession');
  String get start => _s('start');
  String get pause => _s('pause');
  String get reset => _s('reset');
  String get timerFinished => _s('timerFinished');
  String get breakFinished => _s('breakFinished');
  String get selectTask => _s('selectTask');
  String get noTaskSelected => _s('noTaskSelected');
  String get minutes => _s('minutes');
  String get projects => _s('projects');
  String get addProject => _s('addProject');
  String get projectProgress => _s('projectProgress');
  String get language => _s('language');
  String get themeMode => _s('themeMode');
  String get themeDark => _s('themeDark');
  String get themeLight => _s('themeLight');
  String get themeSystem => _s('themeSystem');
  String get defaultCurrency => _s('defaultCurrency');
  String get timeZone => _s('timeZone');
  String get accountStatus => _s('accountStatus');
  String get activeStatus => _s('activeStatus');
  String get enterNamePrompt => _s('enterNamePrompt');
  String get enterValidEmailPrompt => _s('enterValidEmailPrompt');
  String get enterPasswordPrompt => _s('enterPasswordPrompt');
  String get alreadyHaveAccount => _s('alreadyHaveAccount');
  String get newToApp => _s('newToApp');
  String get passwordMinLengthError => _s('passwordMinLengthError');
  String get currencyUpdated => _s('currencyUpdated');
  String get currencyUpdateFailed => _s('currencyUpdateFailed');
  String get accountRank => _s('accountRank');
  String levelXpBadge(int level, int xp) =>
      _f('levelXpBadge', <String, Object>{'level': level, 'xp': xp});
  String xpRemainingText(int xp, int level) =>
      _f('xpRemainingText', <String, Object>{'xp': xp, 'level': level});
  String get achievementBadges => _s('achievementBadges');
  String get badgeStrongStart => _s('badgeStrongStart');
  String get badgeFirstTask => _s('badgeFirstTask');
  String get badgeFocusHero => _s('badgeFocusHero');
  String get badgePomodoro => _s('badgePomodoro');
  String get badgeDiscipline => _s('badgeDiscipline');
  String get badgeStreak7 => _s('badgeStreak7');
  String get globalSearchTooltip => _s('globalSearchTooltip');
  String get testAlarmTitleText => _s('testAlarmTitleText');
  String get testAlarmBodyText => _s('testAlarmBodyText');
  String get briefingMorning => _s('briefingMorning');
  String get briefingEvening => _s('briefingEvening');
  String get briefingEmptyText => _s('briefingEmptyText');
  String get briefingEmptyHint => _s('briefingEmptyHint');
  String get taskDueNowText => _s('taskDueNowText');
  String get quickClip30MinLabel => _s('quickClip30MinLabel');
  String get quickClip30MinText => _s('quickClip30MinText');
  String get quickClipTomorrow7PMLabel => _s('quickClipTomorrow7PMLabel');
  String get quickClipTomorrow7PMText => _s('quickClipTomorrow7PMText');
  String get quickClip2HoursLabel => _s('quickClip2HoursLabel');
  String get quickClip2HoursText => _s('quickClip2HoursText');
  String get statusTodo => _s('statusTodo');
  String get statusDone => _s('statusDone');
  String get priorityHigh => _s('priorityHigh');
  String get priorityMedium => _s('priorityMedium');
  String get priorityLow => _s('priorityLow');
  String get duePrefix => _s('duePrefix');
  String get exportReportTooltip => _s('exportReportTooltip');
  String get budgetBreakdownTitle => _s('budgetBreakdownTitle');
  String get generalBudget => _s('generalBudget');
  String get reportCopied => _s('reportCopied');
  String get reportHeader => _s('reportHeader');
  String get reportDateLabel => _s('reportDateLabel');
  String get reportTotalBudgetLabel => _s('reportTotalBudgetLabel');
  String get reportTotalSpentLabel => _s('reportTotalSpentLabel');
  String get reportRemainingLabel => _s('reportRemainingLabel');
  String get reportUtilizationLabel => _s('reportUtilizationLabel');
  String get reportActiveSubsLabel => _s('reportActiveSubsLabel');
  String get reportTotalSubsLabel => _s('reportTotalSubsLabel');
  String get reportMonthlySuffix => _s('reportMonthlySuffix');
  String get reportFooter => _s('reportFooter');
  String get aiWelcomeMessage => _s('aiWelcomeMessage');
  String get aiSuggestion1 => _s('aiSuggestion1');
  String get aiSuggestion2 => _s('aiSuggestion2');
  String get aiSuggestion3 => _s('aiSuggestion3');
  String get aiSuggestion4 => _s('aiSuggestion4');
  String get aiSuggestionAnalyzeTasks => _s('aiSuggestionAnalyzeTasks');
  String get aiSuggestionHabitInsights => _s('aiSuggestionHabitInsights');
  String get aiSuggestionPlanGoal => _s('aiSuggestionPlanGoal');
  String get aiSuggestionSummarizeNote => _s('aiSuggestionSummarizeNote');
  String get aiClearChatTooltip => _s('aiClearChatTooltip');
  String get aiClearedResetMessage => _s('aiClearedResetMessage');
  String get aiThinkingMessage => _s('aiThinkingMessage');
  String get aiInputHint => _s('aiInputHint');
  String get searchFieldPlaceholder => _s('searchFieldPlaceholder');
  String get searchPromptEmpty => _s('searchPromptEmpty');

  String get aiErrorMessage => _s('aiErrorMessage');
  String get aiKeyStorageError => _s('aiKeyStorageError');
  String get aiEgressTitle => _s('aiEgressTitle');
  String get aiEgressDescription => _s('aiEgressDescription');
  String get aiEgressAgree => _s('aiEgressAgree');
  String get aiContextChip => _s('aiContextChip');
  String get aiContextDialogTitle => _s('aiContextDialogTitle');
  String get aiContextDialogBody => _s('aiContextDialogBody');
  String get aiContextDialogConfirm => _s('aiContextDialogConfirm');
  String get aiConsentRequiredMessage => _s('aiConsentRequiredMessage');
  String get aiContextUnavailableMessage => _s('aiContextUnavailableMessage');
  String get aiUnsupportedMessage => _s('aiUnsupportedMessage');
  String get aiSendTooltip => _s('aiSendTooltip');
  String get aiConsentTileTitle => _s('aiConsentTileTitle');
  String get aiConsentTileSubtitle => _s('aiConsentTileSubtitle');
  String get aiConsentWithdrawTitle => _s('aiConsentWithdrawTitle');
  String get aiConsentWithdrawBody => _s('aiConsentWithdrawBody');
  String get aiConsentWithdrawAction => _s('aiConsentWithdrawAction');
  String get aiConsentWithdrawn => _s('aiConsentWithdrawn');
  String get aiMemoryTitle => _s('aiMemoryTitle');
  String get aiMemoryTileSubtitle => _s('aiMemoryTileSubtitle');
  String get aiMemorySwitchTitle => _s('aiMemorySwitchTitle');
  String get aiMemorySwitchSubtitle => _s('aiMemorySwitchSubtitle');
  String get aiMemoryAdd => _s('aiMemoryAdd');
  String get aiMemoryEmpty => _s('aiMemoryEmpty');
  String get aiMemoryKindPreference => _s('aiMemoryKindPreference');
  String get aiMemoryKindFact => _s('aiMemoryKindFact');
  String get aiMemoryEditTitle => _s('aiMemoryEditTitle');
  String get aiMemoryFieldLabel => _s('aiMemoryFieldLabel');
  String get aiMemoryEditorHint => _s('aiMemoryEditorHint');
  String get aiMemoryEditorHelper => _s('aiMemoryEditorHelper');
  String get aiMemoryDeleteTooltip => _s('aiMemoryDeleteTooltip');
  String get aiMemoryDeleteTitle => _s('aiMemoryDeleteTitle');
  String get aiMemoryDeleteBody => _s('aiMemoryDeleteBody');
  String get aiMemoryDeleteAll => _s('aiMemoryDeleteAll');
  String get aiMemoryDeleteAllTitle => _s('aiMemoryDeleteAllTitle');
  String get aiMemoryDeleteAllBody => _s('aiMemoryDeleteAllBody');
  String get aiMemorySaved => _s('aiMemorySaved');
  String get aiMemoryDeleted => _s('aiMemoryDeleted');
  String get aiMemoryAllDeleted => _s('aiMemoryAllDeleted');
  String get aiMemoryDisabledError => _s('aiMemoryDisabledError');
  String get aiMemoryLimitError => _s('aiMemoryLimitError');
  String get aiMemoryUnavailable => _s('aiMemoryUnavailable');
  String get aiMemorySaveFailed => _s('aiMemorySaveFailed');
  String get aiMemoryLoadFailed => _s('aiMemoryLoadFailed');
  String get aiMemoryDeleteFailed => _s('aiMemoryDeleteFailed');
  String get aiSaveToMemoryTooltip => _s('aiSaveToMemoryTooltip');
  String get aiReportReplyTooltip => _s('aiReportReplyTooltip');
  String get aiReportTitle => _s('aiReportTitle');
  String get aiReportBody => _s('aiReportBody');
  String get aiReportCategoryOffensive => _s('aiReportCategoryOffensive');
  String get aiReportCategoryHarmful => _s('aiReportCategoryHarmful');
  String get aiReportCategoryInaccurate => _s('aiReportCategoryInaccurate');
  String get aiReportCategorySpam => _s('aiReportCategorySpam');
  String get aiReportCategoryOther => _s('aiReportCategoryOther');
  String get aiReportIncludeReply => _s('aiReportIncludeReply');
  String get aiReportNoteLabel => _s('aiReportNoteLabel');
  String get aiReportSend => _s('aiReportSend');
  String get aiReportSent => _s('aiReportSent');
  String get aiReportFailed => _s('aiReportFailed');
  String get aiAgeTitle => _s('aiAgeTitle');
  String get aiAgeBody => _s('aiAgeBody');
  String get aiAgeConfirm => _s('aiAgeConfirm');
  String get aiAgeDecline => _s('aiAgeDecline');
  String get aiAgeDeclined => _s('aiAgeDeclined');
  String get smsSyncTitle => _s('smsSyncTitle');
  String get smsTrustedSendersTitle => _s('smsTrustedSendersTitle');
  String get smsTrustedSendersDesc => _s('smsTrustedSendersDesc');
  String get smsTrustedSenderHint => _s('smsTrustedSenderHint');
  String get smsNoTrustedSenders => _s('smsNoTrustedSenders');
  String get smsAddTrustedSender => _s('smsAddTrustedSender');
  String get analyticsDemoNotice => _s('analyticsDemoNotice');
  String get smsSyncDesc => _s('smsSyncDesc');
  String get smsPermissionDenied => _s('smsPermissionDenied');
  String get smsReviewTitle => _s('smsReviewTitle');
  String get smsReviewDesc => _s('smsReviewDesc');
  String get smsReviewConfirm => _s('smsReviewConfirm');
  String get smsReviewDiscard => _s('smsReviewDiscard');
  String get smsReviewSaved => _s('smsReviewSaved');
  String get smsReviewDiscarded => _s('smsReviewDiscarded');
  String get smsReviewExpense => _s('smsReviewExpense');
  String get smsReviewIncome => _s('smsReviewIncome');
  String get smsReviewAmountLabel => _s('smsReviewAmountLabel');
  String get smsReviewOriginalLabel => _s('smsReviewOriginalLabel');
  String get smsReviewInvalidAmount => _s('smsReviewInvalidAmount');
  String get smsFallbackUnavailableTitle => _s('smsFallbackUnavailableTitle');
  String get smsFallbackUnavailableDesc => _s('smsFallbackUnavailableDesc');
  String get smsQuarantineTitle => _s('smsQuarantineTitle');
  String get smsQuarantineDesc => _s('smsQuarantineDesc');
  String get smsStorageFaultTitle => _s('smsStorageFaultTitle');
  String get smsStorageFaultDesc => _s('smsStorageFaultDesc');
  String get smsNotificationDetailsTitle => _s('smsNotificationDetailsTitle');
  String get smsNotificationDetailsDesc => _s('smsNotificationDetailsDesc');

  // ---- Parameterized strings -------------------------------------------

  String briefingSummaryText(int total, int completed) => _f(
      'briefingSummaryText',
      <String, Object>{'total': total, 'completed': completed});

  String billingUnitLabel(String unit) {
    switch (unit) {
      case 'month':
      case 'monthly':
        return _s('billingUnit.month');
      case 'year':
      case 'yearly':
        return _s('billingUnit.year');
      case 'week':
      case 'weekly':
        return _s('billingUnit.week');
      default:
        return '/$unit';
    }
  }

  String ambientLabel(String key) {
    final String translated = _s('ambient.$key');
    return translated == 'ambient.$key' ? key : translated;
  }

  String searchNoResultsFor(String q) =>
      _f('searchNoResultsFor', <String, Object>{'q': q});

  String get addEvent => _s('addEvent');
  String get addGoal => _s('addGoal');
  String get addMilestone => _s('addMilestone');
  String get addRecurringTask => _s('addRecurringTask');
  String get addReminder => _s('addReminder');
  String get allDayLabel => _s('allDayLabel');
  String get calendarSubtitle => _s('calendarSubtitle');
  String get calendarTitle => _s('calendarTitle');
  String get clearValue => _s('clearValue');
  String get colorLabel => _s('colorLabel');
  String get conflictTitle => _s('conflictTitle');
  String get dateOrderError => _s('dateOrderError');
  String get deleteEventConfirm => _s('deleteEventConfirm');
  String get deleteFocusSessionConfirm => _s('deleteFocusSessionConfirm');
  String get deleteGoalConfirm => _s('deleteGoalConfirm');
  String get deleteMilestoneConfirm => _s('deleteMilestoneConfirm');
  String get deleteProjectConfirm => _s('deleteProjectConfirm');
  String get deleteRecurringTaskConfirm => _s('deleteRecurringTaskConfirm');
  String get dueTimeLabel => _s('dueTimeLabel');
  String get editEvent => _s('editEvent');
  String get editGoal => _s('editGoal');
  String get editProject => _s('editProject');
  String get editRecurringTask => _s('editRecurringTask');
  String get endBeforeStartError => _s('endBeforeStartError');
  String get endDateLabel => _s('endDateLabel');
  String get endTimeLabel => _s('endTimeLabel');
  String get estimateInvalid => _s('estimateInvalid');
  String get estimateMinutesLabel => _s('estimateMinutesLabel');
  String get eventLocationLabel => _s('eventLocationLabel');
  String get eventTitleLabel => _s('eventTitleLabel');
  String get eventTitleRequired => _s('eventTitleRequired');
  String get everyLabel => _s('everyLabel');
  String get focusHistorySubtitle => _s('focusHistorySubtitle');
  String get focusHistoryTitle => _s('focusHistoryTitle');
  String get focusNeedsTaskHint => _s('focusNeedsTaskHint');
  String get focusRunningLabel => _s('focusRunningLabel');
  String get focusSyncFailed => _s('focusSyncFailed');
  String get freqDaily => _s('freqDaily');
  String get freqMonthly => _s('freqMonthly');
  String get freqWeekly => _s('freqWeekly');
  String get freqYearly => _s('freqYearly');
  String get goalCurrentInvalid => _s('goalCurrentInvalid');
  String get goalCurrentLabel => _s('goalCurrentLabel');
  String get goalTargetDateLabel => _s('goalTargetDateLabel');
  String get goalTargetInvalid => _s('goalTargetInvalid');
  String get goalTargetLabel => _s('goalTargetLabel');
  String get goalTitleLabel => _s('goalTitleLabel');
  String get goalTitleRequired => _s('goalTitleRequired');
  String get goalTypeLabel => _s('goalTypeLabel');
  String get goalTypeMilestones => _s('goalTypeMilestones');
  String get goalTypeNumeric => _s('goalTypeNumeric');
  String get goalUnitLabel => _s('goalUnitLabel');
  String get goalsSubtitle => _s('goalsSubtitle');
  String get goalsTitle => _s('goalsTitle');
  String get intervalInvalid => _s('intervalInvalid');
  String get linkedGoalLabel => _s('linkedGoalLabel');
  String get milestoneTitleLabel => _s('milestoneTitleLabel');
  String get milestonesTitle => _s('milestonesTitle');
  String get moreTitle => _s('moreTitle');
  String get moreSectionMoney => _s('moreSectionMoney');
  String get moreSectionFocus => _s('moreSectionFocus');
  String get moreSectionInsights => _s('moreSectionInsights');
  String get moreSectionPlanning => _s('moreSectionPlanning');
  String get analyticsTitle => _s('analyticsTitle');
  String get analyticsTimeRange => _s('analyticsTimeRange');
  String get analyticsCumulative => _s('analyticsCumulative');
  String get analyticsDashboard => _s('analyticsDashboard');
  String get analyticsBalance => _s('analyticsBalance');
  String get analyticsEmpty => _s('analyticsEmpty');
  String get nextDay => _s('nextDay');
  String get noEndDate => _s('noEndDate');
  String get noEventsForDay => _s('noEventsForDay');
  String get noFocusSessions => _s('noFocusSessions');
  String get noGoals => _s('noGoals');
  String get noMilestones => _s('noMilestones');
  String get noProjects => _s('noProjects');
  String get noRecurringTasks => _s('noRecurringTasks');
  String get noReminder => _s('noReminder');
  String get notSet => _s('notSet');
  String get pauseRecurring => _s('pauseRecurring');
  String get previousDay => _s('previousDay');
  String get priorityFieldLabel => _s('priorityFieldLabel');
  String get priorityNone => _s('priorityNone');
  String get projectLabel => _s('projectLabel');
  String get projectNameLabel => _s('projectNameLabel');
  String get projectNameRequired => _s('projectNameRequired');
  String get projectsSubtitle => _s('projectsSubtitle');
  String get recurringSubtitle => _s('recurringSubtitle');
  String get recurringTasksTitle => _s('recurringTasksTitle');
  String get reminderAtDueTime => _s('reminderAtDueTime');
  String get reminderAtStart => _s('reminderAtStart');
  String get reminderLabel => _s('reminderLabel');
  String get remindersTitle => _s('remindersTitle');
  String get repeatLabel => _s('repeatLabel');
  String get resumeRecurring => _s('resumeRecurring');
  String get saveAnyway => _s('saveAnyway');
  String get startDateLabel => _s('startDateLabel');
  String get startTimeLabel => _s('startTimeLabel');
  String get statusAbandoned => _s('statusAbandoned');
  String get statusAchieved => _s('statusAchieved');
  String get statusActive => _s('statusActive');
  String get statusArchived => _s('statusArchived');
  String get statusCompleted => _s('statusCompleted');
  String get statusEnded => _s('statusEnded');
  String get statusFieldLabel => _s('statusFieldLabel');
  String get statusOnHold => _s('statusOnHold');
  String get statusPaused => _s('statusPaused');
  String get taskTitleLabel => _s('taskTitleLabel');
  String get taskTitleRequired => _s('taskTitleRequired');
  String get unitDays => _s('unitDays');
  String get unitMonths => _s('unitMonths');
  String get unitWeeks => _s('unitWeeks');
  String get unitYears => _s('unitYears');
  String get updateProgress => _s('updateProgress');
  String conflictMessage(String names) =>
      _f('conflictMessage', <String, Object>{'names': names});
  String daysBefore(int n) => _f('daysBefore', <String, Object>{'n': n});
  String durationMinutes(int n) =>
      _f('durationMinutes', <String, Object>{'n': n});
  String focusSessionsCount(int n) =>
      _f('focusSessionsCount', <String, Object>{'n': n});
  String focusTotalLabel(int n) =>
      _f('focusTotalLabel', <String, Object>{'n': n});
  String goalProgressLabel(int p) =>
      _f('goalProgressLabel', <String, Object>{'p': p});
  String goalValueLabel(String current, String target, String unit) => _f(
      'goalValueLabel',
      <String, Object>{'current': current, 'target': target, 'unit': unit});
  String hoursBefore(int n) => _f('hoursBefore', <String, Object>{'n': n});
  String milestonesProgress(int done, int total) =>
      _f('milestonesProgress', <String, Object>{'done': done, 'total': total});
  String minutesBefore(int n) => _f('minutesBefore', <String, Object>{'n': n});
  String projectTaskCounts(int open, int done) =>
      _f('projectTaskCounts', <String, Object>{'open': open, 'done': done});
  String recurrenceEvery(int count, String unit) =>
      _f('recurrenceEvery', <String, Object>{'count': count, 'unit': unit});

  String get weekdayMon => _s('weekdayMon');
  String get weekdayTue => _s('weekdayTue');
  String get weekdayWed => _s('weekdayWed');
  String get weekdayThu => _s('weekdayThu');
  String get weekdayFri => _s('weekdayFri');
  String get weekdaySat => _s('weekdaySat');
  String get weekdaySun => _s('weekdaySun');

  /// Generic catalog lookup for keys without a dedicated getter.
  // First-run onboarding (G1), usage statistics (G5), AI parsing consent
  // (P0-F2) and content-light notification copy (P0-F1).
  String get onboardingTitle => _s('onboardingTitle');
  String get onboardingSubtitle => _s('onboardingSubtitle');
  String get onboardingSkip => _s('onboardingSkip');
  String get onboardingAreaStudy => _s('onboardingAreaStudy');
  String get onboardingAreaWork => _s('onboardingAreaWork');
  String get onboardingAreaRoutine => _s('onboardingAreaRoutine');
  String get starterClearDesk => _s('starterClearDesk');
  String get starterPickLesson => _s('starterPickLesson');
  String get starterFocusSession => _s('starterFocusSession');
  String get starterTopPriority => _s('starterTopPriority');
  String get starterReplyMessage => _s('starterReplyMessage');
  String get starterWater => _s('starterWater');
  String get starterWalk => _s('starterWalk');
  String get starterStretch => _s('starterStretch');
  String get onboardingFirstWinTitle => _s('onboardingFirstWinTitle');
  String get onboardingFirstWinSubtitle => _s('onboardingFirstWinSubtitle');
  String get onboardingCelebrateTitle => _s('onboardingCelebrateTitle');
  String get onboardingCelebrateBody => _s('onboardingCelebrateBody');
  String get onboardingRemindersQuestion => _s('onboardingRemindersQuestion');
  String get onboardingEnableReminders => _s('onboardingEnableReminders');
  String get onboardingNotNow => _s('onboardingNotNow');
  String get onboardingAddFailed => _s('onboardingAddFailed');
  String get onboardingCompleteFailed => _s('onboardingCompleteFailed');
  String get usageStatsTitle => _s('usageStatsTitle');
  String get usageStatsSubtitle => _s('usageStatsSubtitle');
  String get settingSaveFailed => _s('settingSaveFailed');
  String get aiTaskParsingTitle => _s('aiTaskParsingTitle');
  String get aiTaskParsingSubtitle => _s('aiTaskParsingSubtitle');
  String get aiTaskParsingConsentTitle => _s('aiTaskParsingConsentTitle');
  String get aiTaskParsingConsentBody => _s('aiTaskParsingConsentBody');
  String get aiTaskParsingAgree => _s('aiTaskParsingAgree');
  String get taskReminderTitle => _s('taskReminderTitle');
  String get snoozeReminderTitle => _s('snoozeReminderTitle');
  String get snoozeReminderBody => _s('snoozeReminderBody');
  String get alarmDismissAction => _s('alarmDismissAction');
  String get alarmSnoozeAction => _s('alarmSnoozeAction');
  String get calendarReminderTitle => _s('calendarReminderTitle');
  String calendarStartsAt(String title, String time) =>
      _f('calendarStartsAt', {'title': title, 'time': time});
  String habitStreakDays(int n) =>
      _f('habitStreakDays', <String, Object>{'n': n});
  String habitBestStreak(int n) =>
      _f('habitBestStreak', <String, Object>{'n': n});
  String get habitStartToday => _s('habitStartToday');
  String get habitFreshStart => _s('habitFreshStart');
  String get habitCheckInTooltip => _s('habitCheckInTooltip');
  String get habitCheckInFailed => _s('habitCheckInFailed');
  String get notificationSettingsTitle => _s('notificationSettingsTitle');
  String get notificationSettingsSubtitle => _s('notificationSettingsSubtitle');
  String get notificationsMasterSwitch => _s('notificationsMasterSwitch');
  String get notificationsMasterSwitchHint =>
      _s('notificationsMasterSwitchHint');
  String get quietHoursTitle => _s('quietHoursTitle');
  String get quietHoursHint => _s('quietHoursHint');
  String get quietHoursStart => _s('quietHoursStart');
  String get quietHoursEnd => _s('quietHoursEnd');
  String get alarmsBreakQuietTitle => _s('alarmsBreakQuietTitle');
  String get alarmsBreakQuietHint => _s('alarmsBreakQuietHint');
  String get dailyLimitTitle => _s('dailyLimitTitle');
  String get dailyLimitHint => _s('dailyLimitHint');
  String get dailyLimitNone => _s('dailyLimitNone');
  String dailyLimitPerDay(int n) =>
      _f('dailyLimitPerDay', <String, Object>{'n': n});
  String notificationTimeZoneNote(String zone) =>
      _f('notificationTimeZoneNote', <String, Object>{'zone': zone});
  String get notificationSettingsSaveFailed =>
      _s('notificationSettingsSaveFailed');
  String get notificationSettingsUnavailable =>
      _s('notificationSettingsUnavailable');
  String get notificationSettingsLoadFailed =>
      _s('notificationSettingsLoadFailed');
  String get ringAsAlarm => _s('ringAsAlarm');
  String get ringAsAlarmHint => _s('ringAsAlarmHint');
  String get reminderScheduled => _s('reminderScheduled');
  String get detectedTime => _s('detectedTime');
  String get notificationSummaryTitle => _s('notificationSummaryTitle');
  String notificationSummaryBody(int n) =>
      _f('notificationSummaryBody', <String, Object>{'n': n});
  String get deletionScheduleTitle => _s('deletionScheduleTitle');
  String get deletionScheduleBody => _s('deletionScheduleBody');
  String get deletionScheduledSnack => _s('deletionScheduledSnack');
  String get deletionCancelledSnack => _s('deletionCancelledSnack');
  String get accountStatusPendingDeletion => _s('accountStatusPendingDeletion');
  String get deletionPendingBanner => _s('deletionPendingBanner');
  String get deletionRestoreAction => _s('deletionRestoreAction');
  String get aiAssistantSubtitle => _s('aiAssistantSubtitle');
  String get deleteAccountAction => _s('deleteAccountAction');
  String get xpDeviceNote => _s('xpDeviceNote');
  String get badgeEarned => _s('badgeEarned');
  String get badgeLocked => _s('badgeLocked');
  String get weekdayShort1 => _s('weekdayShort1');
  String get weekdayShort2 => _s('weekdayShort2');
  String get weekdayShort3 => _s('weekdayShort3');
  String get weekdayShort4 => _s('weekdayShort4');
  String get weekdayShort5 => _s('weekdayShort5');
  String get weekdayShort6 => _s('weekdayShort6');
  String get weekdayShort7 => _s('weekdayShort7');
  String get statusInProgress => _s('statusInProgress');
  String get statusCancelled => _s('statusCancelled');
  String get signedInDevicesTitle => _s('signedInDevicesTitle');
  String get signedInDevicesSubtitle => _s('signedInDevicesSubtitle');
  String get signedInDevicesLoading => _s('signedInDevicesLoading');
  String get signedInDevicesThisDevice => _s('signedInDevicesThisDevice');
  String signedInDevicesLastActive(String when) =>
      _f('signedInDevicesLastActive', <String, Object>{'when': when});
  String signedInDevicesSignedInAt(String when) =>
      _f('signedInDevicesSignedInAt', <String, Object>{'when': when});
  String signedInDevicesAppVersion(String version) =>
      _f('signedInDevicesAppVersion', <String, Object>{'version': version});
  String get signedInDevicesSignOut => _s('signedInDevicesSignOut');
  String signedInDevicesSignOutDevice(String device) =>
      _f('signedInDevicesSignOutDevice', <String, Object>{'device': device});
  String signedInDevicesConfirmOther(String device) =>
      _f('signedInDevicesConfirmOther', <String, Object>{'device': device});
  String get signedInDevicesConfirmCurrent =>
      _s('signedInDevicesConfirmCurrent');
  String signedInDevicesSignedOutOther(String device) =>
      _f('signedInDevicesSignedOutOther', <String, Object>{'device': device});
  String get signedInDevicesEmpty => _s('signedInDevicesEmpty');
  String get signedInDevicesMore => _s('signedInDevicesMore');
  String get signedInDevicesLoadFailed => _s('signedInDevicesLoadFailed');
  String get signedInDevicesWrongPassword => _s('signedInDevicesWrongPassword');
  String get signedInDevicesTooManyAttempts =>
      _s('signedInDevicesTooManyAttempts');
  String get signedInDevicesAlreadySignedOut =>
      _s('signedInDevicesAlreadySignedOut');
  String get signedInDevicesSignOutFailed => _s('signedInDevicesSignOutFailed');
  String get signedInDevicesPlatformAndroid =>
      _s('signedInDevicesPlatformAndroid');
  String get signedInDevicesPlatformIos => _s('signedInDevicesPlatformIos');
  String get signedInDevicesPlatformUnknown =>
      _s('signedInDevicesPlatformUnknown');
  String tr(String key) => _s(key);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => AppLocalizations.isLocaleSupported(locale);

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(AppLocalizations(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
