import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/sms/upi_notification_parser.dart';

void main() {
  ParsedUpiNotification? parse(String message) {
    return UpiNotificationParser.parse(
      packageName: 'com.phonepe.app',
      title: 'PhonePe',
      text: message,
      timestamp: DateTime(2026, 12, 17, 10),
    );
  }

  group('UPI transaction accuracy', () {
    test('previous title cannot override current sender', () {
      ParsedUpiNotification? read(String body) => UpiNotificationParser.parse(
        packageName: 'com.google.android.apps.nbu.paisa.user',
        title: 'Arun Anna HR', text: body, timestamp: DateTime(2026,12,18));
      expect(read('Arun Anna HR paid you ₹10')?.payee, 'Arun Anna HR');
      expect(read('Retheesh paid you ₹20')?.payee, 'Retheesh');
      expect(read('Received ₹20 from Retheesh via UPI')?.payee, 'Retheesh');
      expect(read('Received ₹20')?.payee, 'Unknown Sender');
      expect(read('Received ₹20 and ₹40'), isNull);
    });
    test('Successful debit', () {
      final result = parse('Paid ₹500 to Ravi');
      expect(result, isNotNull);
      expect(result!.type, 'debit');
      expect(result.amountPaise, 50000);
    });

    test('Successful credit', () {
      final result = parse('Ravi paid you ₹500');
      expect(result, isNotNull);
      expect(result!.type, 'credit');
      expect(result.amountPaise, 50000);
    });

    test('Failed payment', () {
      expect(parse('Payment failed: ₹500 debited'), isNull);
    });

    test('Pending payment', () {
      expect(parse('Payment pending: ₹500 sent to Ravi'), isNull);
    });

    test('Refund pending', () {
      expect(parse('₹500 debited but will be refunded'), isNull);
    });

    test('Payment request', () {
      expect(parse('Ravi requested ₹500'), isNull);
    });

    test('OTP notification', () {
      expect(parse('OTP 123456 for ₹500 payment'), isNull);
    });

    test('Decimal amount', () {
      final result = parse('Paid ₹125.75 to Ravi');
      expect(result?.amountPaise, 12575);
    });

    test('Zero amount', () {
      expect(parse('Paid ₹0 to Ravi'), isNull);
    });
  });
}
