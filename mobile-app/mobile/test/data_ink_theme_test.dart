import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/core/theme/app_theme.dart';
import 'package:lifestyle_mobile/core/theme/livora_mark.dart';

void main() {
  test('Data Ink light palette matches proposal 06', () {
    final ThemeData theme = AppTheme.light();
    expect(theme.colorScheme.primary, AppTheme.primary);
    expect(theme.colorScheme.secondary, AppTheme.accent);
    expect(theme.colorScheme.onSurface, AppTheme.ink);
    expect(theme.colorScheme.surface, AppTheme.background);
    expect(theme.scaffoldBackgroundColor, AppTheme.surface);
    expect(theme.progressIndicatorTheme.color, AppTheme.accent);
    expect(theme.floatingActionButtonTheme.backgroundColor, AppTheme.accent);
  });

  test('Data Ink dark theme stays on ink with lifted hues', () {
    final ThemeData theme = AppTheme.dark();
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, AppTheme.ink);
    expect(theme.colorScheme.onSurface, isNot(AppTheme.ink));
  });

  testWidgets('LivoraMark renders at any size', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: Center(child: LivoraMark(size: 96))),
      ),
    );
    expect(find.byType(LivoraMark), findsOneWidget);
    expect(tester.getSize(find.byType(LivoraMark)), const Size(96, 96));
  });
}
