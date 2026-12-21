import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kanakkan/email/bank_email_parser.dart';
import 'package:kanakkan/email/gmail_auth_service.dart';
import 'package:kanakkan/email/gmail_sync_service.dart';

class _FakeGmailAuthClient implements GmailAuthClient {
  _FakeGmailAuthClient({this.headers});
  final Map<String, String>? headers;

  @override
  Future<GmailAccountInfo> connect() async =>
      const GmailAccountInfo(email: 'user@gmail.com');

  @override
  Future<GmailAccountInfo?> currentAccount() async =>
      headers == null ? null : const GmailAccountInfo(email: 'user@gmail.com');

  @override
  Future<void> disconnect() async {}

  @override
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  }) async =>
      headers;
}

void main() {
  final parser = BankEmailParser();
  final now = DateTime(2026, 12, 21, 14, 30);

  group('BankEmailParser', () {
    test('parses HDFC plain-text UPI debit email', () {
      final res = parser.parse(
        messageId: 'msg-1',
        from: 'HDFC Bank InstaAlerts <alerts@hdfcbank.net>',
        subject: 'UPI txn alert',
        body:
            'Dear Customer, Rs. 250.50 has been debited from account **1234 to VPA kailash@okaxis on 21-12-26. UPI Ref No 635512345678. Avl Bal INR 4,500.25',
        receivedAt: now,
      );

      expect(res.status, EmailParseStatus.parsed);
      final txn = res.transaction!;
      expect(txn.bankName, 'HDFC Bank');
      expect(txn.type, 'debit');
      expect(txn.amountPaise, 25050);
      expect(txn.last4, '1234');
      expect(txn.upiVpa, 'kailash@okaxis');
      expect(txn.upiRef, '635512345678');
      expect(txn.balancePaise, 450025);
    });

    test('strips HTML tags and parses Canara Bank credit email', () {
      const htmlBody = '''
        <html><head><style>body{font-family:Arial;}</style></head>
        <body><div>Dear Customer,<br/>&#8377; 1,500.00 has been <b>credited</b> to your A/c XX5678 from Appa. Avl Bal Rs. 3,200.00</div></body>
        </html>
      ''';
      final res = parser.parse(
        messageId: 'msg-2',
        from: 'alerts@canarabank.com',
        subject: 'Transaction Alert',
        body: htmlBody,
        receivedAt: now,
      );

      expect(res.status, EmailParseStatus.parsed);
      final txn = res.transaction!;
      expect(txn.bankName, 'Canara Bank');
      expect(txn.type, 'credit');
      expect(txn.amountPaise, 150000);
      expect(txn.last4, '5678');
      expect(txn.balancePaise, 320000);
    });

    test('ignores OTP, promotional statements, and failed alerts', () {
      final otp = parser.parse(
        messageId: 'msg-otp',
        from: 'alerts@sbi.co.in',
        subject: 'One Time Password',
        body: 'Your OTP for Rs. 500 transaction is 123456.',
        receivedAt: now,
      );
      expect(otp.status, EmailParseStatus.ignored);

      final stmt = parser.parse(
        messageId: 'msg-stmt',
        from: 'statements@icicibank.com',
        subject: 'Your Monthly Account Statement is ready',
        body: 'Account summary for Rs. 10,000.00.',
        receivedAt: now,
      );
      expect(stmt.status, EmailParseStatus.ignored);

      final failed = parser.parse(
        messageId: 'msg-fail',
        from: 'alerts@hdfcbank.net',
        subject: 'Transaction Declined',
        body: 'Your payment of Rs. 400.00 at Swiggy failed.',
        receivedAt: now,
      );
      expect(failed.status, EmailParseStatus.ignored);
    });
  });

  group('GmailSyncService', () {
    test('builds search query with epoch timestamp', () {
      final q = GmailSyncService.buildBankAlertQuery(
        since: DateTime.utc(2026, 12, 20, 0, 0, 0),
      );
      expect(q, contains('after:'));
      expect(q, contains('-category:promotions'));
    });

    test('fetches, base64-decodes, and parses Gmail bank alerts', () async {
      final encodedBody = base64Url.encode(
        utf8.encode(
          'Rs. 120.00 debited from A/c XX4321 at Chai Point. UPI Ref 987654321012.',
        ),
      );

      final mockHttp = MockClient((req) async {
        if (req.url.path.endsWith('/messages')) {
          return http.Response(
            jsonEncode({
              'messages': [
                {'id': 'gmail-1'}
              ]
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/messages/gmail-1')) {
          return http.Response(
            jsonEncode({
              'id': 'gmail-1',
              'internalDate': now.millisecondsSinceEpoch.toString(),
              'payload': {
                'mimeType': 'text/plain',
                'headers': [
                  {'name': 'From', 'value': 'alerts@axisbank.com'},
                  {'name': 'Subject', 'value': 'Debit Alert'},
                ],
                'body': {'data': encodedBody},
              },
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final service = GmailSyncService(
        authClient: _FakeGmailAuthClient(
          headers: {'Authorization': 'Bearer fake-token'},
        ),
        httpClient: mockHttp,
      );

      final txns = await service.fetchAndParseBankAlerts();
      expect(txns, hasLength(1));
      expect(txns.first.messageId, 'gmail-1');
      expect(txns.first.bankName, 'Axis Bank');
      expect(txns.first.amountPaise, 12000);
      expect(txns.first.last4, '4321');
      expect(txns.first.upiRef, '987654321012');
    });
  });
}
