import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/core/security/sensitive_window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SensitiveWindow.channel, (call) async {
      calls.add(call);
      return call.method == 'copySensitive' ? true : null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SensitiveWindow.channel, null);
  });

  testWidgets('FLAG_SECURE refcount: stacked surfaces, released once',
      (tester) async {
    Widget surface(Key key) => _Surface(key: key);
    await tester.pumpWidget(MaterialApp(
      home:
          Column(children: [surface(const Key('a')), surface(const Key('b'))]),
    ));
    expect(SensitiveWindow.holders, 2);
    expect(
        calls.where((c) => c.method == 'setSecure').map((c) => c.arguments), [
      {'secure': true}
    ]);

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(SensitiveWindow.holders, 0);
    expect(
        calls.where((c) => c.method == 'setSecure').map((c) => c.arguments), [
      {'secure': true},
      {'secure': false}
    ]);
  });

  testWidgets('SensitiveWindowGuard acquires and releases FLAG_SECURE',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: SensitiveWindowGuard(child: SizedBox(width: 10, height: 10)),
    ));
    expect(SensitiveWindow.holders, 1);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(SensitiveWindow.holders, 0);
  });

  testWidgets(
      'hidden sensitive tab releases FLAG_SECURE, shown tab re-acquires',
      (tester) async {
    // Mirrors HomeShell: sensitive tabs stay alive in an IndexedStack
    // after the user leaves them, wrapped in a visibility scope that is
    // true only for the selected tab.
    Widget shell(int index) => MaterialApp(
          home: IndexedStack(
            index: index,
            children: [
              SensitiveVisibilityScope(
                visible: index == 0,
                child: const _Surface(key: Key('ai')),
              ),
              const SizedBox(width: 10, height: 10),
              SensitiveVisibilityScope(
                visible: index == 2,
                child: const _Surface(key: Key('notes')),
              ),
            ],
          ),
        );

    await tester.pumpWidget(shell(0));
    expect(SensitiveWindow.holders, 1);

    // Leave AI for a plain tab: the AI surface is still alive in the
    // stack, but FLAG_SECURE must be released.
    await tester.pumpWidget(shell(1));
    expect(SensitiveWindow.holders, 0);

    // Open Notes, then go back to AI: exactly one holder each time.
    await tester.pumpWidget(shell(2));
    expect(SensitiveWindow.holders, 1);
    await tester.pumpWidget(shell(0));
    expect(SensitiveWindow.holders, 1);

    expect(
        calls.where((c) => c.method == 'setSecure').map((c) => c.arguments), [
      {'secure': true},
      {'secure': false},
      {'secure': true},
    ]);
  });

  testWidgets(
      'sensitive dialog over a hidden tab keeps the refcount balanced',
      (tester) async {
    Widget shell({required bool tabVisible, required bool dialogOpen}) =>
        MaterialApp(
          home: Column(
            children: [
              SensitiveVisibilityScope(
                visible: tabVisible,
                child: const _Surface(key: Key('tab')),
              ),
              if (dialogOpen) const _Surface(key: Key('dialog')),
            ],
          ),
        );

    await tester.pumpWidget(shell(tabVisible: true, dialogOpen: true));
    expect(SensitiveWindow.holders, 2);

    // Tab hidden under the dialog: only the dialog's hold remains, so
    // FLAG_SECURE stays on and no setSecure(false) is sent.
    await tester.pumpWidget(shell(tabVisible: false, dialogOpen: true));
    expect(SensitiveWindow.holders, 1);
    expect(
        calls.where((c) => c.method == 'setSecure').map((c) => c.arguments), [
      {'secure': true}
    ]);

    await tester.pumpWidget(shell(tabVisible: false, dialogOpen: false));
    expect(SensitiveWindow.holders, 0);
    expect(
        calls.where((c) => c.method == 'setSecure').map((c) => c.arguments), [
      {'secure': true},
      {'secure': false},
    ]);
  });

  test('clipboard fallback never reads the clipboard (R3-L8)', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SensitiveWindow.channel, (call) async {
      throw PlatformException(code: 'unavailable');
    });
    final platformCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call.method);
      return null;
    });
    try {
      expect(
          await SensitiveWindow.copySensitive('secret',
              clearAfter: const Duration(milliseconds: 10)),
          isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(platformCalls, contains('Clipboard.setData'));
      expect(platformCalls, isNot(contains('Clipboard.getData')));
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    }
  });

  test('copySensitive sends text + clear delay; empty never copies', () async {
    expect(await SensitiveWindow.copySensitive(''), isFalse);
    expect(calls, isEmpty);

    expect(
        await SensitiveWindow.copySensitive('secret',
            clearAfter: const Duration(seconds: 60)),
        isTrue);
    expect(calls.single.method, 'copySensitive');
    expect(calls.single.arguments, {'text': 'secret', 'clearAfterMs': 60000});
  });
}

class _Surface extends StatefulWidget {
  const _Surface({super.key});

  @override
  State<_Surface> createState() => _SurfaceState();
}

class _SurfaceState extends State<_Surface> with SensitiveWindowMixin {
  @override
  Widget build(BuildContext context) => const SizedBox(width: 10, height: 10);
}
