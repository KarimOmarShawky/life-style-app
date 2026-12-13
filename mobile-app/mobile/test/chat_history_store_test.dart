import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/features/ai/data/ai_transport.dart';
import 'package:lifestyle_mobile/features/ai/data/chat_history_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final secureMemory = <String, String>{};

  setUp(() {
    secureMemory.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
      final args =
          (call.arguments as Map<Object?, Object?>?) ?? <Object?, Object?>{};
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return key == null ? null : secureMemory[key];
        case 'write':
          final value = args['value'] as String?;
          if (key != null && value != null) secureMemory[key] = value;
          return null;
        case 'delete':
          if (key != null) secureMemory.remove(key);
          return null;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  group('ChatHistoryStore', () {
    test('round-trips messages through local storage', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ChatHistoryStore();
      expect(await store.load('account-a'), isEmpty);

      final messages = [
        ChatMessage(role: 'model', text: 'Hello!', timestamp: DateTime(2026)),
        const ChatMessage(role: 'user', text: 'Help me plan'),
      ];
      await store.save('account-a', messages);

      final restored = await store.load('account-a');
      expect(restored, hasLength(2));
      expect(restored[0].role, 'model');
      expect(restored[0].text, 'Hello!');
      expect(restored[1].role, 'user');
    });

    test('trims history past the cap, keeping the newest', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ChatHistoryStore();
      await store.save('account-a', [
        for (var i = 0; i < ChatHistoryStore.maxMessages + 25; i++)
          ChatMessage(role: 'user', text: 'm$i'),
      ]);

      final restored = await store.load('account-a');
      expect(restored, hasLength(ChatHistoryStore.maxMessages));
      expect(restored.first.text, 'm25');
      expect(restored.last.text, 'm${ChatHistoryStore.maxMessages + 24}');
    });

    test('save goes to secure storage, never plaintext preferences', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ChatHistoryStore();
      await store
          .save('account-a', [const ChatMessage(role: 'user', text: 'hi')]);
      final prefs = await SharedPreferences.getInstance();
      expect(
          prefs.getString(ChatHistoryStore.keyForAccount('account-a')), isNull);
      expect(secureMemory.keys,
          contains(ChatHistoryStore.keyForAccount('account-a')));
    });

    test('legacy plaintext history is migrated once and scrubbed', () async {
      SharedPreferences.setMockInitialValues({
        ChatHistoryStore.keyForAccount('account-a'):
            '[{"role":"user","text":"old"}]',
      });
      final store = ChatHistoryStore();
      final restored = await store.load('account-a');
      expect(restored, hasLength(1));
      expect(restored.single.text, 'old');
      final prefs = await SharedPreferences.getInstance();
      expect(
          prefs.getString(ChatHistoryStore.keyForAccount('account-a')), isNull);
      expect(secureMemory.keys,
          contains(ChatHistoryStore.keyForAccount('account-a')));
    });

    test('scrubLegacyPlaintext sweeps all accounts and the unscoped key',
        () async {
      SharedPreferences.setMockInitialValues({
        ChatHistoryStore.storageKey: '[{"role":"user","text":"x"}]',
        ChatHistoryStore.keyForAccount('account-a'):
            '[{"role":"user","text":"a-old"}]',
        ChatHistoryStore.keyForAccount('account-b'):
            '[{"role":"user","text":"b-old"}]',
        'unrelated.key': 'keep-me',
      });
      final store = ChatHistoryStore();
      await store.scrubLegacyPlaintext();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ChatHistoryStore.storageKey), isNull);
      expect(
          prefs.getString(ChatHistoryStore.keyForAccount('account-a')), isNull);
      expect(
          prefs.getString(ChatHistoryStore.keyForAccount('account-b')), isNull);
      expect(prefs.getString('unrelated.key'), 'keep-me');
      // Both accounts' histories were migrated, not deleted.
      expect((await store.load('account-a')).single.text, 'a-old');
      expect((await store.load('account-b')).single.text, 'b-old');
    });

    test('load re-scrubs plaintext residual beside a secure copy', () async {
      // Crash between secure-write and prefs-remove (R3-L7).
      SharedPreferences.setMockInitialValues({
        ChatHistoryStore.keyForAccount('account-a'):
            '[{"role":"user","text":"plaintext"}]',
      });
      final store = ChatHistoryStore();
      await store
          .save('account-a', [const ChatMessage(role: 'user', text: 'secure')]);
      // Simulate the residual reappearing (crash window).
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(ChatHistoryStore.keyForAccount('account-a'),
          '[{"role":"user","text":"plaintext"}]');
      final restored = await store.load('account-a');
      expect(restored.single.text, 'secure');
      expect(
          prefs.getString(ChatHistoryStore.keyForAccount('account-a')), isNull);
    });

    test('corrupt data restores as empty and clear removes everything',
        () async {
      SharedPreferences.setMockInitialValues({
        ChatHistoryStore.keyForAccount('account-a'): 'not-json-at-all',
      });
      final store = ChatHistoryStore();
      expect(await store.load('account-a'), isEmpty);

      await store
          .save('account-a', [const ChatMessage(role: 'user', text: 'hi')]);
      expect(await store.load('account-a'), hasLength(1));
      await store.clear('account-a');
      expect(await store.load('account-a'), isEmpty);
    });
  });
}
