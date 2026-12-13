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
