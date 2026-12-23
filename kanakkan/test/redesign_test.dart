import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/logic/insight_totals.dart';

void main() {
  test('own transfers and savings do not inflate expenses', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    for (final name in ['Test A', 'Test B']) {
      await dao.addAccount(BankSetupInput(name: name, balancePaise: 0));
    }
    final a = await dao.watchAccounts().first;
    for (final (type, bucket, amount) in [
      ('credit', 'income', 100000),
      ('debit', 'need', 30000),
      ('debit', 'saving', 10000),
    ]) {
      await dao.addTransaction(
        accountId: a.first.id,
        type: type,
        bucket: bucket,
        amountPaise: amount,
        payee: bucket,
      );
    }
    await dao.moveOwnMoney(a.first.id, a.last.id, 500);
    final t = InsightTotals(await dao.watchAllTransactions().first);
    expect(t.income, 100000);
    expect(t.expenses, 30000);
    expect(t.saved, 70000);
    expect(t.rate, 70);
  });

  test('default edits sync, deletion retains history and account reset restores catalog', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    Future<Category> food() async => (await dao.watchCategories().first)
        .firstWhere((c) => c.id == 'cat_food');
    final original = await food();
    await dao.addAccount(BankSetupInput(name: 'Bank', balancePaise: 2000));
    final account = (await dao.watchAccounts().first).first;
    await dao.addTransaction(
      accountId: account.id,
      type: 'debit',
      bucket: 'want',
      categoryId: original.id,
      amountPaise: 500,
      payee: 'Cafe',
    );
    await dao.changeCategory(original, name: 'Lunch', bucket: 'need');
    expect(
      (await dao.getUnsyncedBundle()).categories
          .singleWhere((c) => c.id == original.id)
          .name,
      'Lunch',
    );
    await expectLater(
      dao.changeCategory(original, name: 'Dinner', bucket: 'need'),
      throwsStateError,
    );
    await expectLater(
      dao.addCategory(name: ' lunch ', bucket: 'need'),
      throwsStateError,
    );
    await dao.deleteCategory(original.id);
    expect(
      (await dao.watchCategories().first).any((c) => c.id == original.id),
      false,
    );
    expect(
      (await dao.getUnsyncedBundle()).categories
          .singleWhere((c) => c.id == original.id)
          .isDeleted,
      true,
    );
    final tx = (await dao.watchAllTransactions().first).single;
    expect(tx.bucket, 'want');
    expect(tx.amountPaise, 500);
    expect(tx.categoryId, original.id);
    await dao.clearLocalUserData();
    expect((await food()).name, original.name);
    expect((await dao.getUnsyncedBundle()).categories, isEmpty);
  });
  test('local periods include the last date across calendar boundaries', () {
    expect(weekAt(DateTime(2027, 1, 1)).start, DateTime(2026, 12, 28));
    expect(monthAt(DateTime(2024, 3), -1).end, DateTime(2024, 3));
    expect(
      inclusiveDates(DateTime(2026, 12, 29), DateTime(2026, 12, 31)).end,
      DateTime(2027),
    );
  });
}
