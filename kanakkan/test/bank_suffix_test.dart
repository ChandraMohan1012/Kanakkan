import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

import 'package:kanakkan/sms/sms_parser.dart';

void main() {
  late AppDatabase db;
  late LedgerDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Test User',
      cashBalancePaise: 0,
      banks: const [
        BankSetupInput(
          name: 'Canara Bank',
          last4: '1234',
          balancePaise: 100000, // ₹1,000.00
        ),
      ],
    );
    await dao.startSalaryCycle(
      salaryAmountPaise: 500000,
      savingsGoalPaise: 100000,
      startDate: DateTime(2026, 12, 1),
      expectedEndDate: DateTime(2026, 12, 31),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<bool> sms(String bank, String? suffix) => dao.recordSmsTransaction(
    bankName: bank,
    last4: suffix,
    amountPaise: 1200,
    type: 'debit',
    payee: 'Shop',
    timestamp: DateTime(2026, 12, 10),
    rawSms: 'test',
    dedupeHash: 'sms:$bank:$suffix',
  );

  Future<EmailRecordOutcome> email(String bank, String suffix) =>
      dao.recordEmailTransaction(
        bankName: bank,
        last4: suffix,
        amountPaise: 1500,
        type: 'debit',
        payee: 'Bus',
        timestamp: DateTime(2026, 12, 11),
        dedupeHash: 'email:$bank:$suffix',
      );

  test('masked three digit alert matches the saved four digit account', () async {
    final parsed = SmsParser().parse(
      sender: 'VM-CANBNK-S',
      body: 'Rs.12 debited from A/c ending in XX 234 to Shop',
      receivedAt: DateTime(2026, 12, 10),
    ).transaction!;
    expect(parsed.last4, '234');
    expect(await sms(parsed.bankName, parsed.last4), isTrue);
    expect(await email('Canara Bank', '234'), EmailRecordOutcome.inserted);
    final bank = (await dao.watchAccounts().first).firstWhere((a) => !a.isCash);
    expect(bank.balancePaise, 97300);
  });

  test('wrong bank, missing digits or conflicting fourth digit cannot post', () async {
    for (final suffix in [null, '', '34', '9234', '12345', 'X34']) {
      expect(await sms('CANBNK', suffix), isFalse);
    }
    expect(await sms('AXISBK', '1234'), isFalse);
    expect(await sms('JSBPLS', '234'), isFalse);
    expect(await email('Axis Bank', '234'), EmailRecordOutcome.review);
    expect(await email('Canara Bank', '9234'), EmailRecordOutcome.review);
    expect(await dao.watchAllTransactions().first, isEmpty);
    final banks = (await dao.watchAccounts().first).where((a) => !a.isCash);
    expect(banks.single.balancePaise, 100000);
  });

  test('ambiguous three digits require review but four disambiguate', () async {
    await dao.addAccount(const BankSetupInput(
      name: 'Canara Bank', last4: '9234', balancePaise: 0,
    ));
    expect(await sms('CANBNK', '234'), isFalse);
    expect(await email('Canara Bank', '234'), EmailRecordOutcome.review);
    expect(await sms('CANBNK', '1234'), isTrue);
  });

  test('three digits on file can match a longer alert at the same bank', () async {
    await dao.addAccount(const BankSetupInput(
      name: 'Axis Bank', last4: '034', balancePaise: 5000,
    ));
    expect(await sms('AXISBK', '1034'), isTrue);
    expect(await email('Axis Bank', '034'), EmailRecordOutcome.inserted);
  });
}
