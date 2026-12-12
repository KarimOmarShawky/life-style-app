import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/notification_owner_guard.dart';

/// Unit tests for the fail-closed notification owner guard.
void main() {
  const a1 = NotificationOwner(account: 'a', generation: 1);
  const a2 = NotificationOwner(account: 'a', generation: 2);
  const b1 = NotificationOwner(account: 'b', generation: 3);

  group('owner payload', () {
    test('round-trips account and generation', () {
      expect(decodeOwnerPayload(encodeOwnerPayload(a1)), a1);
    });

    test('same account and generation is allowed', () {
      expect(ownerPayloadAllows(encodeOwnerPayload(a1), a1), isTrue);
    });

    test('A notification is dropped while B is signed in', () {
      expect(ownerPayloadAllows(encodeOwnerPayload(a1), b1), isFalse);
    });

    test('A first session is rejected after A -> B -> A', () {
      expect(ownerPayloadAllows(encodeOwnerPayload(a1), a2), isFalse);
    });

    test('signed out (no current owner) drops everything', () {
      expect(ownerPayloadAllows(encodeOwnerPayload(a1), null), isFalse);
    });

    test('legacy untagged payload is never trusted', () {
      expect(ownerPayloadAllows(null, a1), isFalse);
      expect(ownerPayloadAllows('', a1), isFalse);
      expect(ownerPayloadAllows('task-123', a1), isFalse);
    });

    test('malformed payloads fail closed', () {
      expect(ownerPayloadAllows('{"owner":"a"}', a1), isFalse);
      expect(ownerPayloadAllows('{"owner":"a","gen":"1"}', a1), isFalse);
      expect(ownerPayloadAllows('{"owner":"","gen":1}', a1), isFalse);
      expect(ownerPayloadAllows('[1,2]', a1), isFalse);
    });
  });

  group('namespaced notification ids', () {
    test('same base id differs between accounts', () {
      expect(
        namespacedNotificationId('a', 42),
        isNot(namespacedNotificationId('b', 42)),
      );
    });

    test('stable for the same account and base id', () {
      expect(
          namespacedNotificationId('a', 42), namespacedNotificationId('a', 42));
    });

    test('stays in positive int31 range', () {
      for (var i = 0; i < 200; i++) {
        final id = namespacedNotificationId('account-$i', i * 7919);
        expect(id, greaterThanOrEqualTo(0));
        expect(id, lessThanOrEqualTo(0x7fffffff));
      }
    });

    test('no collisions across accounts for shared base ids', () {
      final ids = <int>{
        for (final account in ['a', 'b', 'c'])
          for (var base = 0; base < 100; base++)
            namespacedNotificationId(account, base),
      };
      expect(ids, hasLength(300));
    });
  });

  group('account pref keys', () {
    test('differ between accounts and escape the account id', () {
      expect(accountPrefKey('focus.ambient', 'a'),
          isNot(accountPrefKey('focus.ambient', 'b')));
      expect(accountPrefKey('focus.ambient', 'a/b'),
          'focus.ambient.account.a%2Fb');
    });
  });
}
