import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/sms/dedupe_engine.dart';

void main() {
  String key(int seconds, [String? ref]) => DedupeEngine.computeHash(
        type: 'debit',
        amountPaise: 10000,
        last4: '1234',
        timestamp: DateTime(2026, 12, 17, 12, 0, seconds),
        payee: 'Cafe',
        upiRef: ref,
      );

  test('replay vs two distinct payments', () {
    expect(key(3), key(3));
    expect(key(3), isNot(key(18)));
    expect(key(3, 'A'), key(18, 'A'));
    expect(key(3, 'A'), isNot(key(3, 'B')));
  });
}
