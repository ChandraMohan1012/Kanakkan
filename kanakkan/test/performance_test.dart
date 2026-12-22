import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';

void main() {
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
