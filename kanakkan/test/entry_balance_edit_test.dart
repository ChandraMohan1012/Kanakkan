import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
  late AppDatabase db;
  late LedgerDao dao;
  final at = DateTime.utc(2026, 12, 28, 10);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    for (final cash in [true, false]) {
      await db.into(db.accounts).insert(AccountsCompanion.insert(
        id: cash ? 'cash' : 'bank',
        name: cash ? 'Wallet' : 'Bank',
        balancePaise: Value(cash ? 4400 : 79644),
        isCash: Value(cash),
        isActive: const Value(true),
        updatedAt: Value(at),
      ));
    }
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
      id: 'bus', accountId: 'cash', type: 'debit', amountPaise: 1900,
      payee: 'Bus', source: 'manual', timestamp: at, updatedAt: Value(at),
    ));
  });
  tearDown(() => db.close());

  Future<int> balance(String id) async =>
      (await dao.watchAccounts().first).singleWhere((a) => a.id == id).balancePaise;

  Future<void> move() => dao.updateTransactionTag(
    transactionId: 'bus', accountId: 'bank', bucket: 'need',
  );

  test('cash to bank moves once and later edits apply only the delta', () async {
    await move();
    await move();
    expect(await balance('bank'), 77744);
    expect(await balance('cash'), 6300);
    await dao.updateTransactionTag(transactionId: 'bus', bucket: 'need', amountPaise: 2000);
    expect(await balance('bank'), 77644);
    expect((await dao.watchAllTransactions().first).single.amountPaise, 2000);
  });

  test('invalid account cannot silently save the other edits', () async {
    await expectLater(dao.updateTransactionTag(
      transactionId: 'bus', accountId: 'missing', bucket: 'need', amountPaise: 5000,
    ), throwsStateError);
    expect((await dao.watchAllTransactions().first).single.amountPaise, 1900);
    expect(await balance('cash'), 4400);
  });

  for (final deleted in [true, false]) {
    test('later bank checkpoint deleted=$deleted', () async {
      await move();
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
        id: 'sms', accountId: 'bank', type: 'credit', amountPaise: 100,
        payee: 'Test', source: 'sms', timestamp: at.add(const Duration(hours: 1)),
        note: const Value('[bank-balance:77744]'),
        isDeleted: Value(deleted), updatedAt: Value(at),
      ));
      var warned = false;
      await dao.updateTransactionTag(
        transactionId: 'bus', bucket: 'need', amountPaise: 2000,
        onProtectedBalance: () => warned = true,
      );
      expect(warned, !deleted);
      expect(await balance('bank'), deleted ? 77644 : 77744);
    });
  }
}
