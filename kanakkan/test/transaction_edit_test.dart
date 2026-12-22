import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
  test('editing amount and direction replaces the original balance impact', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.addAccount(const BankSetupInput(name: 'Test', balancePaise: 10000));
    final account = await (db.select(db.accounts)
          ..where((a) => a.name.equals('Test')))
        .getSingle();
    Future<int> balance() async => (await (db.select(db.accounts)
              ..where((a) => a.id.equals(account.id)))
            .getSingle())
        .balancePaise;
    await dao.addTransaction(
      accountId: account.id,
      type: 'debit',
      amountPaise: 1000,
      payee: 'Shop',
      bucket: 'need',
    );
    final row = await db.select(db.transactions).getSingle();
    Future<void> edit(String type, int amount) => dao.updateTransactionTag(
      transactionId: row.id,
      bucket: 'want',
      type: type,
      amountPaise: amount,
    );
    expect(await balance(), 9000);
    await edit('debit', 1250);
    expect(await balance(), 8750);
    await edit('credit', 575);
    expect(await balance(), 10575);
    final income = await db.select(db.transactions).getSingle();
    expect(income.type, 'credit');
    expect(income.bucket, 'income');
    expect(income.amountPaise, 575);
    await edit('credit', 575);
    expect(await balance(), 10575);
    await edit('debit', 575);
    expect(await balance(), 9425);
    await expectLater(edit('transfer', 575), throwsArgumentError);
    await expectLater(edit('credit', 0), throwsArgumentError);
    expect(await balance(), 9425);
    expect((await db.select(db.transactions).getSingle()).bucket, 'want');
  });
}
