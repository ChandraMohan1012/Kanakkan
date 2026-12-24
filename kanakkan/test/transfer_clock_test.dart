import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/utils/bank_time.dart';
import 'package:kanakkan/core/utils/transaction_semantics.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
  test('bank clock uses IST and requires a valid date and time', () {
    final parse = BankTime.extractExplicitTransactionTimestamp;
    expect(parse('on 22-Dec-2026 at 11:54 AM')?.toUtc(), DateTime.utc(2026, 12, 22, 6, 24));
    expect(parse('22/12/26 11:54:28')?.toUtc(), DateTime.utc(2026, 12, 22, 6, 24, 28));
    expect(parse('31/02/26 11:54'), isNull);
    expect(parse('22/12/26'), isNull);
    expect(parse('22/12/26 11:54 and 22/12/26 15:15'), isNull);
  });

  test('late credit is history only and transfers conserve money', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.completeOnboarding(userName: 'Test', cashBalancePaise: 500,
      banks: const [
        BankSetupInput(name: 'Canara Bank', last4: '1234', balancePaise: 615534),
        BankSetupInput(name: 'Axis Bank', last4: '4321', balancePaise: 0),
      ]);
    final accounts = await dao.watchAccounts().first;
    final bank = accounts.firstWhere((a) => a.name == 'Canara Bank').id;
    final other = accounts.firstWhere((a) => a.name == 'Axis Bank').id;
    final cash = accounts.firstWhere((a) => a.isCash).id;
    final at = DateTime(2026, 12, 22, 11, 54);
    await dao.recordSmsTransaction(bankName: 'CANBNK', type: 'debit',
      amountPaise: 8000, last4: '1234', payee: 'Cafe', timestamp: at,
      dedupeHash: 'first', rawSms: 'test', reportedBalancePaise: 607534);
    await dao.addTransaction(accountId: bank, type: 'credit', amountPaise: 3000,
      payee: 'Friend', timestamp: at.subtract(const Duration(hours: 1)));
    Future<int> balance(String id) async =>
        (await dao.watchAccounts().first).firstWhere((a) => a.id == id).balancePaise;
    expect(await balance(bank), 607534);
    expect(await dao.watchAllTransactions().first, hasLength(2));
    final later = at.add(const Duration(hours: 1));
    await dao.moveOwnMoney(bank, cash, 1000, timestamp: later, person: 'Raj');
    expect(await balance(bank), 606534);
    expect(await balance(cash), 1500);
    expect(await dao.recordSmsTransaction(bankName: 'CANBNK', type: 'debit',
      amountPaise: 1000, last4: '1234', payee: 'Raj', timestamp: later,
      dedupeHash: 'second', rawSms: 'test'), isFalse);
    expect(await balance(bank), 606534);
    await dao.moveOwnMoney(cash, other, 1000, timestamp: later);
    await dao.moveOwnMoney(other, bank, 1000, timestamp: later);
    expect(await balance(bank), 607534);
    expect(await balance(cash), 500);
    expect(await balance(other), 0);
    expect((await dao.watchAllTransactions().first).where(isOwnMove), hasLength(6));
    await expectLater(dao.moveOwnMoney(bank, bank, 100), throwsArgumentError);
    final alertTime = later.add(const Duration(hours: 2));
    await dao.recordSmsTransaction(bankName: 'CANBNK', type: 'credit',
      amountPaise: 200, last4: '1234', payee: 'Shop', timestamp: alertTime,
      dedupeHash: 'third', rawSms: 'test');
    final alert = (await dao.watchAllTransactions().first).first;
    await expectLater(dao.moveOwnMoney(cash, bank, 200, timestamp: alertTime),
        throwsA(isA<TransferAlert>()));
    expect(await balance(cash), 500);
    await dao.moveOwnMoney(cash, bank, 200, timestamp: alertTime,
        confirmedAlerts: {alert.id});
    expect(await balance(cash), 300);
    expect(await balance(bank), 607734);
  });
}
