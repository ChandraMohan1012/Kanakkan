import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
  test('transfer edits reverse old impacts, preserve pairing and reject stale edits', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    for (final name in ['Bank A', 'Bank B', 'Bank C']) {
      await dao.addAccount(BankSetupInput(
        name: name, last4: '1234', balancePaise: 10000,
      ));
    }
    final ids = (await dao.watchAccounts().first).map((a) => a.id).toList();
    final time = DateTime(2026, 12, 22, 12);
    await dao.moveOwnMoney(ids[0], ids[1], 100, timestamp: time);
    final rows = await dao.watchAllTransactions().first;
    final debit = rows.singleWhere((t) => t.type == 'debit');
    final credit = rows.singleWhere((t) => t.type == 'credit');
    Future<void> edit() => dao.editOwnMove(debit, credit,
      from: ids[1], to: ids[2], amount: 245,
      at: time.add(const Duration(hours: 1)), memo: 'Bus cash');
    await edit();
    await expectLater(edit(), throwsStateError);
    await expectLater(dao.undoOwnMove(debit.note!, expected: rows), throwsStateError);
    final balances = {for (final a in await dao.watchAccounts().first) a.id: a.balancePaise};
    expect(balances, {ids[0]: 10000, ids[1]: 9755, ids[2]: 10245});
    final pair = await dao.watchAllTransactions().first;
    expect(pair, hasLength(2));
    for (final row in pair) {
      expect(row.amountPaise, 245);
      expect(row.timestamp.hour, 13);
      expect(row.note, endsWith(' | Bus cash'));
    }
    await dao.undoOwnMove(pair.first.note!);
    expect((await dao.watchAccounts().first).every((a) => a.balancePaise == 10000), isTrue);
  });

  test('bulk capture sees earlier writes, alerts and rollbacks', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.addAccount(const BankSetupInput(
      name: 'Canara Bank', last4: '1234', balancePaise: 10000,
    ));
    final at = DateTime(2026, 12, 22, 12);
    Future<bool> record(LedgerDao page, String key, DateTime time) =>
        page.recordSmsTransaction(
          bankName: 'CANBNK', type: 'debit', amountPaise: 500,
          payee: 'Cafe', timestamp: time, receivedAt: time,
          dedupeHash: key, rawSms: 'test', last4: '1234',
        );
    Future<void> scan(bool fail) => dao.importPage<void>(
      hashes: const ['a', 'b'],
      eventTimes: [at, at.add(const Duration(minutes: 1))],
      run: (page) async {
        expect(await record(page, 'a', at), isTrue);
        expect(await record(page, 'a', at), isFalse);
        expect(await record(page, 'b', at.add(const Duration(minutes: 1))), isTrue);
        if (fail) throw StateError('rollback');
      },
    );
    await expectLater(scan(true), throwsStateError);
    expect(await dao.watchAllTransactions().first, isEmpty);
    expect((await dao.watchAccounts().first).single.balancePaise, 10000);
    await scan(false);
    expect((await dao.watchAccounts().first).single.balancePaise, 9000);
  });

  test('indexed ledger merges more than one ID batch without replay writes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    final indexes = await db.customSelect(
      "SELECT name FROM sqlite_master WHERE type='index' AND name GLOB 'ix_*'",
    ).get();
    expect(indexes.length, greaterThanOrEqualTo(AppDatabase.ledgerIndexes.length));
    final now = DateTime.utc(2026, 12, 22);
    final rows = List.generate(805, (i) => AccountsCompanion.insert(
      id: 'acct-$i', name: 'Account $i', balancePaise: Value(i),
      isSynced: const Value(true), updatedAt: Value(now),
    ));
    Future<int> merge() => dao.mergeRemoteData(
      remoteAccounts: rows, remoteCycles: const [], remoteRules: const [],
      remoteTxns: const [], remoteBills: const [],
    );
    expect(await merge(), 805);
    expect(await merge(), 0);
    expect(await dao.watchAccounts().first, hasLength(805));
  });
}
