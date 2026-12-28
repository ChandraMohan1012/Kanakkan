import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/sms/sms_bridge_service.dart';
import 'package:kanakkan/sms/sms_parser.dart';

void main() {
  final received = DateTime.utc(2026, 12, 22, 19);
  const debit = 'Dear Customer, Acct XXX123 Dr. INR 1,234.00 on 23/12/26 '
      'to Test Shop; UPI: 123456789012; Bal INR 2,500.00';
  const credit = 'Dear Customer, Acct XXX123 credited with INR 15.00 on '
      '23/12/26 from Test Person; UPI:123456789013; Bal INR 2,515.00';

  bool accepts(String body, {String sender = 'JD-CANBNK-S', int minutes = 1, int? start}) {
    final sms = RawSmsMessage.fromMap({
      'sender': sender,
      'body': body,
      'timestamp': received.millisecondsSinceEpoch,
      'captureStart': start,
    });
    final txn = SmsParser().parse(sender: sender, body: body,
        receivedAt: received).transaction!;
    expect(txn.hasBankTime, isFalse);
    return SmsBridgeService.allowReceiptTime(
        sms, txn, received.add(Duration(minutes: minutes)));
  }

  test('Canara date-only UPI alerts use receipt time on the same IST day', () {
    expect(accepts(debit), isTrue);
    expect(accepts(credit, sender: 'AD-CANBNK-S'), isTrue);
  });

  test('post-activation debit and credit survive delayed resume and midnight', () {
    final start = received.subtract(const Duration(hours: 1)).millisecondsSinceEpoch;
    expect(accepts(debit, minutes: 15, start: start), isTrue);
    expect(accepts(credit, minutes: 1500, start: start), isTrue);
    expect(accepts(debit, minutes: -1, start: start), isFalse);
    expect(accepts(debit, minutes: 15, start: received.millisecondsSinceEpoch + 1), isFalse);
    expect(accepts(credit.replaceFirst('23/12', '22/12'), minutes: 15, start: start), isFalse);
  });

  test('no fallback for old, future, mismatched or incomplete alerts', () {
    expect(accepts(debit, minutes: 6), isFalse);
    expect(accepts(credit, minutes: -1), isFalse);
    expect(accepts(debit.replaceFirst('23/12', '22/12')), isFalse);
    expect(accepts(credit, sender: 'AD-OTHER-S'), isFalse);
    expect(accepts(credit.replaceFirst('123456789013', '')), isFalse);
    expect(accepts('$debit pending'), isFalse);
  });
}
