import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
  late AppDatabase db;
  late LedgerDao dao;
  late String id;
  Future<int> balance() async => (await dao.watchAccounts().first)
      .singleWhere((a) => a.id == id)
      .balancePaise;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    await dao.addAccount(
      const BankSetupInput(
        name: 'Test Bank',
        balancePaise: 100000,
        last4: '4321',
      ),
    );
    id = (await dao.watchAccounts().first)
        .singleWhere((a) => a.name == 'Test Bank')
        .id;
  });

  tearDown(() async {
    await db.close();
  });

  test('two real debits, one deletion repeated, one posted refund', () async {
    for (var i = 0; i < 2; i++) {
      await dao.addTransaction(
        accountId: id,
        type: 'debit',
        amountPaise: 15000,
        payee: 'Cafe',
      );
    }
    expect(await balance(), 70000);
    final rows = await dao.watchAllTransactions().first;
    expect(rows.length, 2);
    await dao.softDeleteTransaction(rows.first.id);
    await dao.softDeleteTransaction(rows.first.id);
    expect(await balance(), 85000);
    expect(await dao.watchAllTransactions().first, hasLength(1));
    await dao.addTransaction(
      accountId: id,
      type: 'credit',
      amountPaise: 15000,
      payee: 'Cafe refund',
    );
    expect(await balance(), 100000);
  });

  for (final direction in ['lent', 'borrowed']) {
    test('$direction and settle once only', () async {
      await dao.addFriendLoan(
        personName: 'Demo',
        direction: direction,
        amountPaise: 10000,
        accountId: id,
      );
      expect(await balance(), direction == 'lent' ? 90000 : 110000);
      final loan = (await dao.watchPendingFriendLoans().first).single;
      for (var i = 0; i < 2; i++) {
        await dao.settleFriendLoan(loanId: loan.id, accountId: id);
      }
      expect(await balance(), 100000);
      expect(await dao.watchPendingFriendLoans().first, isEmpty);
    });
  }

  test('own transfer preserves total and reverses both legs', () async {
    await dao.addAccount(
      const BankSetupInput(name: 'Second', balancePaise: 0),
    );
    final other = (await dao.watchAccounts().first)
        .singleWhere((a) => a.name == 'Second')
        .id;
    await dao.moveOwnMoney(id, other, 25000);
    expect(await balance(), 75000);
    final accounts = await dao.watchAccounts().first;
    expect(accounts.singleWhere((a) => a.id == other).balancePaise, 25000);
    final link = (await dao.watchAllTransactions().first).first.note!;
    await dao.undoOwnMove(link);
    expect(await balance(), 100000);
    expect(await dao.watchAllTransactions().first, isEmpty);
  });
}
