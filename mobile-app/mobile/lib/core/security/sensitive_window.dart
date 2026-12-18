import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// FLAG_SECURE + sensitive clipboard (audit C-03/C-04).
///
/// Scope decision: the flag is NOT set app-wide. Screens that show
/// credentials, one-time codes, account export/archive data, third-party
/// focus-inbox messages, AI chat/memories, notes, money/subscriptions,
/// profile or signed-in devices acquire it (expanded audit R3-L8);
/// everything else stays screenshot-able (users legitimately share
/// progress). A refcount handles stacked surfaces (e.g. a password
/// dialog over the auth screen).
class SensitiveWindow {
  SensitiveWindow._();

  static const channel =
      MethodChannel('com.example.lifestyle_mobile/window_security');

  static int _holders = 0;

  @visibleForTesting
  static int get holders => _holders;

  static void acquire() {
    _holders++;
    if (_holders == 1) _setSecure(true);
  }

  static void release() {
    if (_holders == 0) return;
    _holders--;
    if (_holders == 0) _setSecure(false);
  }

  static void _setSecure(bool secure) {
    // Fire-and-forget: on platforms without the bridge (iOS/tests) this is
    // a no-op rather than an error in the user's flow.
    unawaited(channel.invokeMethod<void>(
        'setSecure', {'secure': secure}).catchError((_) {}));
  }

  /// Copies [text] marked sensitive (Android 13+ hides it from clipboard
  /// preview/history) and auto-clears it after [clearAfter] if it is still
  /// the current clip. Empty text never clobbers the user's clipboard.
  /// Returns false when nothing was copied.
  static Future<bool> copySensitive(
    String text, {
    Duration clearAfter = const Duration(minutes: 2),
  }) async {
    if (text.isEmpty) return false;
    try {
      final copied = await channel.invokeMethod<bool>('copySensitive', {
        'text': text,
        'clearAfterMs': clearAfter.inMilliseconds,
      });
      if (copied == true) return true;
    } on MissingPluginException {
      // Fall through to the portable path below.
    } on PlatformException {
      // Fall through: a plain copy with timed clear beats no copy for the
      // flows that need it (export/reply), and the clear still bounds it.
    }
    // Fallback (no native bridge): never READ the clipboard to decide
    // whether to clear — reading other apps' clip content is exactly
    // what Android's clipboard-access toast/privacy model flags
    // (R3-L8). The trade-off is an unconditional clear after
    // [clearAfter], which can wipe something the user copied in the
    // meantime; the native Android path above compares in-process and
    // does not have this downside.
    await Clipboard.setData(ClipboardData(text: text));
    Timer(clearAfter, () async {
      await Clipboard.setData(const ClipboardData(text: ''));
    });
    return true;
  }
}

/// Tells sensitive surfaces below whether they are actually on screen.
///
/// Tab shells keep visited tabs alive in an [IndexedStack], so a hidden
/// tab's [State] is never disposed. Without this scope, visiting a
/// sensitive tab (AI, Notes) held FLAG_SECURE for every other tab until
/// the shell itself closed. The shell wraps each tab in this scope with
/// [visible] set only for the selected tab; surfaces outside any scope
/// (pushed routes, dialogs) default to visible, as before.
class SensitiveVisibilityScope extends InheritedWidget {
  const SensitiveVisibilityScope({
    super.key,
    required this.visible,
    required super.child,
  });

  final bool visible;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SensitiveVisibilityScope>()
          ?.visible ??
      true;

  @override
  bool updateShouldNotify(SensitiveVisibilityScope oldWidget) =>
      visible != oldWidget.visible;
}

/// Mix into a [State] whose surface must not be screenshotted/recorded or
/// left in recents thumbnails.
///
/// The hold follows actual visibility, not just initState/dispose: a
/// surface kept alive but hidden by its tab shell releases FLAG_SECURE
/// and re-acquires it when shown again. Each surface holds at most one
/// count, so stacked surfaces (a sensitive dialog over a sensitive
/// screen, or a dialog over a hidden tab) keep the refcount balanced.
mixin SensitiveWindowMixin<T extends StatefulWidget> on State<T> {
  bool _held = false;

  void _syncHold(bool visible) {
    if (visible && !_held) {
      _held = true;
      SensitiveWindow.acquire();
    } else if (!visible && _held) {
      _held = false;
      SensitiveWindow.release();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncHold(SensitiveVisibilityScope.of(context));
  }

  @override
  void dispose() {
    _syncHold(false);
    super.dispose();
  }
}

/// FLAG_SECURE for stateless/consumer-widget surfaces that cannot use
/// [SensitiveWindowMixin]: wrap the screen body in this guard.
class SensitiveWindowGuard extends StatefulWidget {
  const SensitiveWindowGuard({super.key, required this.child});

  final Widget child;

  @override
  State<SensitiveWindowGuard> createState() => _SensitiveWindowGuardState();
}

class _SensitiveWindowGuardState extends State<SensitiveWindowGuard>
    with SensitiveWindowMixin {
  @override
  Widget build(BuildContext context) => widget.child;
}
