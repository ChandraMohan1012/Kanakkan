import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/email/gmail_auth_service.dart';
import 'package:kanakkan/email/gmail_sync_service.dart';
import 'package:kanakkan/sms/dedupe_engine.dart';

class _FakeAuth implements GmailAuthClient {
  @override
  bool get isConfigured => true;

  @override
  Future<GmailAccountInfo> connect() async =>
      const GmailAccountInfo(email: 'test@gmail.com');

  @override
  Future<GmailAccountInfo?> currentAccount() async =>
      const GmailAccountInfo(email: 'test@gmail.com');

  @override
  Future<void> disconnect() async {}

  @override
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  }) async =>
      const {'Authorization': 'Bearer tok'};
}

void main() {
  late AppDatabase db;
  late LedgerDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Test User',
      cashBalancePaise: 10000,
      banks: const [
        BankSetupInput(
          name: 'HDFC Bank',
          last4: '1234',
          balancePaise: 100000,
        ),
      ],
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('recordEmailTransaction deduplicates against SMS & protects cutoff and unmatched accounts',
      () async {
    final ts = DateTime(2026, 12, 21, 10, 0);
    final smsHash = DedupeEngine.computeHash(
      type: 'debit',
      amountPaise: 25000,
      last4: '1234',
      timestamp: ts,
      payee: 'Kailash',
    );

    final smsInserted = await dao.recordSmsTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 25000,
      payee: 'Kailash',
      timestamp: ts,
      rawSms: 'Rs. 250 debited from A/c **1234 to Kailash',
      dedupeHash: smsHash,
      last4: '1234',
      upiVpa: 'kailash@okaxis',
    );
    expect(smsInserted, isTrue);

    // Email arrives 2 minutes later without UPI ref -> must dedupe
    final emailDup = await dao.recordEmailTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 25000,
      payee: 'Kailash',
      timestamp: ts.add(const Duration(minutes: 2)),
      dedupeHash: 'email:scope:msg-dup-1',
      last4: '1234',
      upiVpa: 'kailash@okaxis',
    );
    expect(emailDup, EmailRecordOutcome.deduplicated);

    // Before tracking cutoff -> rejected without mutating balance
    final beforeCutoff = await dao.recordEmailTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 50000,
      payee: 'Old Spend',
      timestamp: ts.subtract(const Duration(days: 5)),
      dedupeHash: 'email:scope:msg-old-1',
      last4: '1234',
      minTrackingAt: ts.subtract(const Duration(days: 1)),
    );
    expect(beforeCutoff, EmailRecordOutcome.beforeCutoff);

    // Unmatched last4 -> sent to review, no new account created
    final unmatched = await dao.recordEmailTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 15000,
      payee: 'Swiggy',
      timestamp: ts.add(const Duration(minutes: 10)),
      dedupeHash: 'email:scope:msg-unmatched',
      last4: '9999',
    );
    expect(unmatched, EmailRecordOutcome.review);

    // Distinct payee on matched account -> inserted
    final distinctInserted = await dao.recordEmailTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 25000,
      payee: 'Swiggy',
      timestamp: ts.add(const Duration(minutes: 2)),
      dedupeHash: 'email:scope:msg-distinct-1',
      last4: '1234',
      upiVpa: 'swiggy@okicici',
    );
    expect(distinctInserted, EmailRecordOutcome.inserted);

    final accounts = await dao.watchAccounts().first;
    expect(accounts.where((a) => !a.isCash), hasLength(1));
    final hdfc = accounts.firstWhere((a) => a.name == 'HDFC Bank');
    expect(hdfc.balancePaise, 50000); // 100000 - 25000 - 25000
  });

  test('GmailSyncService.syncToLedger imports new email, dedupes repeat, and updates config',
      () async {
    // 15:00 IST expressed in UTC so the test is identical on UTC CI runners and IST machines.
    final ts = DateTime.utc(2026, 12, 21, 9, 30).toLocal();
    final encoded = base64Url.encode(
      utf8.encode(
        'Rs. 150.00 debited from A/c **1234 to VPA tea@okaxis on 21-12-2026 at 15:00. UPI Ref 111222333444.',
      ),
    );
    final mockHttp = MockClient((req) async {
      if (req.url.path.endsWith('/messages')) {
        return http.Response(
          jsonEncode({
            'messages': [
              {'id': 'gm-1'}
            ]
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/messages/gm-1')) {
        return http.Response(
          jsonEncode({
            'id': 'gm-1',
            'internalDate': ts.millisecondsSinceEpoch.toString(),
            'payload': {
              'mimeType': 'text/plain',
              'headers': [
                {'name': 'From', 'value': 'alerts@hdfcbank.net'},
                {'name': 'Subject', 'value': 'UPI Debit Alert'},
                {
                  'name': 'Authentication-Results',
                  'value': 'mx.google.com; dmarc=pass header.from=hdfcbank.net',
                },
              ],
              'body': {'data': encoded},
            },
          }),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final service = GmailSyncService(
      authClient: _FakeAuth(),
      httpClient: mockHttp,
      clock: () => DateTime.utc(2026, 12, 21, 16, 0),
    );

    final firstRun = await service.syncToLedger(
      dao: dao,
      kanakkanUserId: 'uid-1',
      minTrackingAt: ts.subtract(const Duration(hours: 1)),
      requireOptIn: false,
    );
    expect(firstRun.fetchedCount, 1);
    expect(firstRun.importedCount, 1);
    expect(firstRun.deduplicatedCount, 0);
    expect(firstRun.isComplete, isTrue);

    // Second run with same email -> deduplicated by normalized UPI Ref hash
    final secondRun = await service.syncToLedger(
      dao: dao,
      kanakkanUserId: 'uid-1',
      minTrackingAt: ts.subtract(const Duration(hours: 1)),
      requireOptIn: false,
    );
    expect(secondRun.importedCount, 0);
    expect(secondRun.deduplicatedCount, 1);

    final accounts = await dao.watchAccounts().first;
    final hdfc = accounts.firstWhere((a) => a.name == 'HDFC Bank');
    await dao.updateAccountDetails(
      accountId: hdfc.id,
      name: 'HDFC Salary',
      last4: '5678',
      balancePaise: 90000,
    );
    final updated = (await dao.watchAccounts().first)
        .firstWhere((a) => a.id == hdfc.id);
    expect(updated.name, 'HDFC Salary');
    expect(updated.last4, '5678');
    expect(updated.balancePaise, 90000);
  });

  test('enforces canonical bank + unique 3/4 digit matching and persistent review queue',
      () async {
    final ts = DateTime.utc(2026, 12, 21, 9, 30).toLocal();
    // Add an SBI account with the exact same last4 (1234)
    await dao.addAccount(
      const BankSetupInput(name: 'SBI', last4: '1234', balancePaise: 200000),
    );

    // Wrong bank (Canara Bank) with unique last4 1234 -> must route to review
    final wrongBank = await dao.recordEmailTransaction(
      bankName: 'Canara Bank',
      type: 'debit',
      amountPaise: 10000,
      payee: 'Coffee',
      timestamp: ts,
      dedupeHash: 'email:scope:wrong-bank',
      last4: '1234',
    );
    expect(wrongBank, EmailRecordOutcome.review);

    // Fewer than three digits must still route to review
    final partialSuffix = await dao.recordEmailTransaction(
      bankName: 'HDFC Bank',
      type: 'debit',
      amountPaise: 10000,
      payee: 'Coffee',
      timestamp: ts,
      dedupeHash: 'email:scope:partial',
      last4: '34',
    );
    expect(partialSuffix, EmailRecordOutcome.review);

    // Alias match (HDFCBK) + exact 1234 -> matches HDFC Bank (not SBI)
    final aliasMatch = await dao.recordEmailTransaction(
      bankName: 'HDFCBK',
      type: 'debit',
      amountPaise: 10000,
      payee: 'Coffee',
      timestamp: ts,
      dedupeHash: 'email:scope:alias-hdfc',
      last4: '1234',
    );
    expect(aliasMatch, EmailRecordOutcome.inserted);

    final accounts = await dao.watchAccounts().first;
    expect(accounts.firstWhere((a) => a.name == 'HDFC Bank').balancePaise, 90000);
    expect(accounts.firstWhere((a) => a.name == 'SBI').balancePaise, 200000);

    // Persistent review queue: upsert, user isolation, and idempotent approval
    await dao.upsertEmailReviewItem(
      ownerScope: 'scope-user-1',
      messageId: 'rev-1',
      bankName: 'SBI',
      senderDomain: 'sbi.co.in',
      type: 'debit',
      amountPaise: 5000,
      last4: null,
      payee: 'Metro',
      reason: 'Missing account suffix',
      transactionTimestamp: ts.add(const Duration(minutes: 5)),
      receivedAt: ts.add(const Duration(minutes: 6)),
    );

    final user1Items = await dao.watchPendingEmailReviewItems('scope-user-1').first;
    final user2Items = await dao.watchPendingEmailReviewItems('scope-user-2').first;
    expect(user1Items, hasLength(1));
    expect(user2Items, isEmpty);

    final approved = await dao.approveEmailReviewItem(
      id: user1Items.first.id,
      ownerScope: 'scope-user-1',
      overrideLast4: '1234',
    );
    expect(approved, EmailRecordOutcome.inserted);
    expect(await dao.watchPendingEmailReviewItems('scope-user-1').first, isEmpty);

    // Re-upserting same already-approved messageId must not resurrect it
    await dao.upsertEmailReviewItem(
      ownerScope: 'scope-user-1',
      messageId: 'rev-1',
      bankName: 'SBI',
      senderDomain: 'sbi.co.in',
      type: 'debit',
      amountPaise: 5000,
      last4: null,
      payee: 'Metro',
      reason: 'Missing account suffix',
      transactionTimestamp: ts.add(const Duration(minutes: 5)),
      receivedAt: ts.add(const Duration(minutes: 6)),
    );
    expect(await dao.watchPendingEmailReviewItems('scope-user-1').first, isEmpty);
  });
}
