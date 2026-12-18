import 'package:lifestyle_mobile/features/focus_shield/focus_shield_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lifestyle_mobile/core/security/sensitive_window.dart';
import 'package:lifestyle_mobile/data/notification_preferences.dart';
import 'package:lifestyle_mobile/data/product_events.dart';
import 'package:lifestyle_mobile/features/ai/presentation/ai_assistant_screen.dart';
import 'package:lifestyle_mobile/features/calendar/data/calendar_reminder_notifications.dart';
import 'package:lifestyle_mobile/features/auth/data/user_model.dart';
import 'package:lifestyle_mobile/features/habits/presentation/habits_screen.dart';
import 'package:lifestyle_mobile/features/money/state/money_providers.dart';
import 'package:lifestyle_mobile/features/focus/presentation/focus_home_screen.dart';
import 'package:lifestyle_mobile/features/more/presentation/more_screen.dart';
import 'package:lifestyle_mobile/features/notes/presentation/notes_screen.dart';
import 'package:lifestyle_mobile/features/tasks/presentation/tasks_screen.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.user, this.initialIndex = 0});

  final AppUser user;
  final int initialIndex;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  late int _currentIndex;
  late final Set<int> _visitedTabs;
  bool _syncingSubscriptionReminders = false;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _visitedTabs = {_currentIndex};
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.recordProductEvent(ProductEvent.appOpened);
      rescheduleCalendarReminders();
      syncNotificationPreferences(ref);
      _syncRenewalReminders();
      ref.read(focusShieldProvider.notifier).refreshNative();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.recordProductEvent(ProductEvent.appOpened);
      syncNotificationPreferences(ref);
      _syncRenewalReminders();
      ref.read(focusShieldProvider.notifier).refreshNative();
    }
  }

  Future<void> _syncRenewalReminders() async {
    if (_syncingSubscriptionReminders) return;
    _syncingSubscriptionReminders = true;
    try {
      await syncSubscriptionReminders(ref);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(AppLocalizations.of(context)
                  .subscriptionReminderUnavailable)),
        );
      }
    } finally {
      _syncingSubscriptionReminders = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Do not watch the whole Focus Shield state here: every intercept,
    // inbox message or XP save used to rebuild the shell and all six tabs.
    // The app root already keeps the shield provider alive for navigation
    // events, and each screen watches only the slice it renders.
    //
    // Tabs are also built lazily on first visit. IndexedStack preserves
    // visited tab state, but building Tasks/Habits/AI/Notes/Focus/More all
    // at launch made first scrolls pay for screens the user had not opened.
    const screens = [
      TasksScreen(),
      HabitsScreen(),
      AiAssistantScreen(),
      NotesScreen(),
      FocusHomeScreen(),
      MoreScreen(),
    ];
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: [
          for (var i = 0; i < screens.length; i++)
            if (_visitedTabs.contains(i))
              // Sensitive tabs (AI, Notes) stay alive in the stack after
              // the user leaves them; the scope makes their FLAG_SECURE
              // hold follow the selected tab instead of leaking onto
              // Tasks/Habits/Focus/More.
              SensitiveVisibilityScope(
                visible: i == _currentIndex,
                child: RepaintBoundary(child: screens[i]),
              )
            else
              const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: HomeNavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() {
            _currentIndex = index;
            _visitedTabs.add(index);
          });
        },
      ),
    );
  }
}

/// The six-tab bar of [HomeShell], separate so the G7 test can pump it alone.
/// Every destination keeps its spoken label and tooltip, also when only the
/// selected tab shows its text.
class HomeNavigationBar extends StatelessWidget {
  const HomeNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return NavigationBar(
      selectedIndex: selectedIndex,
      onDestinationSelected: onDestinationSelected,
      labelBehavior: labelBehaviorForTextScale(
        MediaQuery.textScalerOf(context).scale(14) / 14,
      ),
      destinations: [
        NavigationDestination(
          icon: const Icon(Icons.check_box_outlined),
          selectedIcon: const Icon(Icons.check_box),
          label: l10n.tasks,
        ),
        NavigationDestination(
          icon: const Icon(Icons.repeat),
          selectedIcon: const Icon(Icons.repeat),
          label: l10n.habits,
        ),
        NavigationDestination(
          icon: const Icon(Icons.auto_awesome_outlined),
          selectedIcon: const Icon(Icons.auto_awesome),
          label: l10n.aiAssistant,
        ),
        NavigationDestination(
          icon: const Icon(Icons.notes_outlined),
          selectedIcon: const Icon(Icons.notes),
          label: l10n.notes,
        ),
        NavigationDestination(
          icon: const Icon(Icons.center_focus_strong_outlined),
          selectedIcon: const Icon(Icons.center_focus_strong),
          label: l10n.tr('focus'),
        ),
        NavigationDestination(
          icon: const Icon(Icons.grid_view_outlined),
          selectedIcon: const Icon(Icons.grid_view),
          label: l10n.moreTitle,
        ),
      ],
    );
  }
}

/// With six destinations, tab labels are the first thing to clip when
/// the system font grows. Past this scale only the selected tab keeps
/// its label, so nothing wraps or truncates on narrow screens.
NavigationDestinationLabelBehavior labelBehaviorForTextScale(double scale) =>
    scale > 1.4
        ? NavigationDestinationLabelBehavior.onlyShowSelected
        : NavigationDestinationLabelBehavior.alwaysShow;
