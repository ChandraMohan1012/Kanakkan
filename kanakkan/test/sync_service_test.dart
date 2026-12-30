import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/data/remote/supabase_sync_service.dart';

void main() {
  test(
    'acknowledgement preserves an edit during upload, even in the same second',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = LedgerDao(db);
      await dao.completeOnboarding(
        userName: 'Test',
        cashBalancePaise: 100,
        banks: const [],
      );
      final snapshot = await dao.getUnsyncedBundle();
      final account = snapshot.accounts.single;
      await db
          .update(db.accounts)
          .write(const AccountsCompanion(balancePaise: Value(200)));
      await dao.markBundleSynced(snapshot);
      final pending = await dao.getUnsyncedBundle();
      expect(pending.accounts.single.balancePaise, 200);
      final remote = account
          .copyWith(balancePaise: 300, isSynced: true)
          .toCompanion(false);
      Future<int> pull() => dao.mergeRemoteData(
        remoteAccounts: [remote],
        remoteCycles: const [],
        remoteRules: const [],
        remoteTxns: const [],
        remoteBills: const [],
      );
      expect(await pull(), 0);
      await dao.markBundleSynced(pending);
      expect(await pull(), 1);
      expect(await pull(), 0);
      expect((await dao.watchAccounts().first).single.balancePaise, 300);
    },
  );
  test(
    'LedgerDao sync bundle tracks unsynced rows and respects last-write-wins',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final dao = LedgerDao(db);

      await dao.completeOnboarding(
        userName: 'Chandru',
        cashBalancePaise: 50000,
        banks: const [],
      );

      final bundle = await dao.getUnsyncedBundle();
      expect(bundle.userSettings, isNotNull);
      expect(bundle.userSettings!.userName, 'Chandru');
      expect(bundle.accounts.length, 1);
      expect(bundle.totalCount, 2);

      await dao.markBundleSynced(bundle);
      final afterMark = await dao.getUnsyncedBundle();
      expect(afterMark.totalCount, 0);

      final existingAcc = bundle.accounts.first;
      final existingSettings = bundle.userSettings!;
      // Older remote update should be ignored
      final staleApplied = await dao.mergeRemoteData(
        remoteUserSetting: UserSettingsCompanion(
          id: const Value('default'),
          userName: const Value('Stale User'),
          onboardingCompleted: const Value(true),
          updatedAt: Value(
            existingSettings.updatedAt.subtract(const Duration(minutes: 5)),
          ),
          isSynced: const Value(true),
        ),
        remoteAccounts: [
          AccountsCompanion(
            id: Value(existingAcc.id),
            name: const Value('Stale Name'),
            balancePaise: const Value(999),
            isCash: const Value(true),
            isActive: const Value(true),
            updatedAt: Value(
              existingAcc.updatedAt.subtract(const Duration(minutes: 5)),
            ),
            isSynced: const Value(true),
            isDeleted: const Value(false),
          ),
        ],
        remoteCycles: const [],
        remoteRules: const [],
        remoteTxns: const [],
        remoteBills: const [],
      );
      expect(staleApplied, 0);

      // Newer remote update should apply
      final freshApplied = await dao.mergeRemoteData(
        remoteUserSetting: UserSettingsCompanion(
          id: const Value('default'),
          userName: const Value('Chandru Cloud'),
          onboardingCompleted: const Value(true),
          updatedAt: Value(
            existingSettings.updatedAt.add(const Duration(minutes: 5)),
          ),
          isSynced: const Value(true),
        ),
        remoteAccounts: [
          AccountsCompanion(
            id: Value(existingAcc.id),
            name: const Value('Updated Cash'),
            balancePaise: const Value(75000),
            isCash: const Value(true),
            isActive: const Value(true),
            updatedAt: Value(
              existingAcc.updatedAt.add(const Duration(minutes: 5)),
            ),
            isSynced: const Value(true),
            isDeleted: const Value(false),
          ),
        ],
        remoteCycles: const [],
        remoteRules: const [],
        remoteTxns: const [],
        remoteBills: const [],
      );
      expect(freshApplied, 2);

      final settings = await dao.watchSettings().first;
      expect(settings?.userName, 'Chandru Cloud');

      final accounts = await dao.watchAccounts().first;
      expect(accounts.first.name, 'Updated Cash');
      expect(accounts.first.balancePaise, 75000);

      await db.close();
    },
  );

  test('SupabaseSyncService safely reports unconfigured state', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);
    final sync = SupabaseSyncService(dao: dao, isConfiguredOverride: false);

    expect(sync.isConfigured, false);
    expect(sync.currentUser, isNull);
    expect(() => sync.syncNow(), throwsStateError);

    await db.close();
  });

  test('getUnsyncedBundle includes referenced system categories and preserves orphaned refs', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 50000,
      banks: const [],
    );

    final initial = await dao.getUnsyncedBundle();
    expect(initial.totalCount, 2); // No unused system categories inflated
    final cashAcc = initial.accounts.single;

    // Mark system categories as synced locally (simulating prior sync before FK migration)
    await db
        .update(db.categories)
        .write(const CategoriesCompanion(isSynced: Value(true)));

    // Add manual debit referencing system category 'cat_groceries'
    await dao.addTransaction(
      accountId: cashAcc.id,
      type: 'debit',
      amountPaise: 15000,
      payee: 'Supermarket',
      categoryId: 'cat_groceries',
      bucket: 'need',
      savePayeeRule: true,
    );

    final bundle = await dao.getUnsyncedBundle();
    expect(bundle.missingCategoryIds, isEmpty);
    expect(
      bundle.categories.any((c) => c.id == 'cat_groceries' && c.isSystem),
      isTrue,
    );
    expect(bundle.transactions.single.categoryId, 'cat_groceries');
    expect(bundle.rules.single.categoryId, 'cat_groceries');

    // Simulate an orphaned category reference without altering classification
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            id: 'txn_orphan_cat',
            accountId: cashAcc.id,
            type: 'debit',
            amountPaise: 5000,
            payee: 'Orphan Merchant',
            categoryId: const Value('cat_deleted_or_missing'),
            bucket: const Value('want'),
            source: 'manual',
            timestamp: DateTime(2026, 12, 19, 10, 0),
          ),
        );
    await db.customStatement('PRAGMA foreign_keys = ON');

    final orphanBundle = await dao.getUnsyncedBundle();
    expect(orphanBundle.missingCategoryIds, ['cat_deleted_or_missing']);
    final orphanTxn = orphanBundle.transactions.firstWhere(
      (t) => t.id == 'txn_orphan_cat',
    );
    expect(orphanTxn.categoryId, 'cat_deleted_or_missing');
    expect(orphanTxn.bucket, 'want');
    expect(orphanTxn.isSynced, isFalse);

    // Logout resets the catalog without scheduling writes for the next user.
    await dao.clearLocalUserData();
    final catsAfterLogout = await db.select(db.categories).get();
    expect(catsAfterLogout, isNotEmpty);
    expect(
      catsAfterLogout.every((c) => c.isSystem && c.isSynced && !c.isDeleted),
      isTrue,
    );
    expect((await dao.getUnsyncedBundle()).categories, isEmpty);
  });

  test('changing a referenced default clears rule links and logout restores the seed', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 50000,
      banks: const [],
    );

    final initial = await dao.getUnsyncedBundle();
    expect(initial.totalCount, 2); // No unused system categories inflated
    final cashAcc = initial.accounts.single;

    // Mark system categories as synced locally (simulating prior sync before FK migration)
    await db
        .update(db.categories)
        .write(const CategoriesCompanion(isSynced: Value(true)));

    // Add manual debit referencing system category 'cat_groceries'
    await dao.addTransaction(
      accountId: cashAcc.id,
      type: 'debit',
      amountPaise: 15000,
      payee: 'Supermarket',
      categoryId: 'cat_groceries',
      bucket: 'need',
      savePayeeRule: true,
    );

    final bundle = await dao.getUnsyncedBundle();
    expect(bundle.missingCategoryIds, isEmpty);
    expect(
      bundle.categories.any((c) => c.id == 'cat_groceries' && c.isSystem),
      isTrue,
    );
    expect(bundle.transactions.single.categoryId, 'cat_groceries');
    expect(bundle.rules.single.categoryId, 'cat_groceries');

    // Simulate an orphaned category reference without altering classification
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            id: 'txn_orphan_cat',
            accountId: cashAcc.id,
            type: 'debit',
            amountPaise: 5000,
            payee: 'Orphan Merchant',
            categoryId: const Value('cat_deleted_or_missing'),
            bucket: const Value('want'),
            source: 'manual',
            timestamp: DateTime(2026, 12, 19, 10, 0),
          ),
        );
    await db.customStatement('PRAGMA foreign_keys = ON');

    final orphanBundle = await dao.getUnsyncedBundle();
    expect(orphanBundle.missingCategoryIds, ['cat_deleted_or_missing']);
    final orphanTxn = orphanBundle.transactions.firstWhere(
      (t) => t.id == 'txn_orphan_cat',
    );
    expect(orphanTxn.categoryId, 'cat_deleted_or_missing');
    expect(orphanTxn.bucket, 'want');
    expect(orphanTxn.isSynced, isFalse);

    final groceries = bundle.categories.singleWhere(
      (c) => c.id == 'cat_groceries',
    );
    await dao.changeCategory(groceries, name: 'Private label', bucket: 'want');
    final edited = await dao.getUnsyncedBundle();
    expect(edited.rules.single.categoryId, isNull);
    expect(edited.categories.single.name, 'Private label');
    expect(edited.categories.single.isSynced, isFalse);
    // Logout resets the catalog without scheduling writes for the next user.
    await dao.clearLocalUserData();
    final catsAfterLogout = await db.select(db.categories).get();
    final restored = catsAfterLogout.singleWhere(
      (c) => c.id == 'cat_groceries',
    );
    expect(restored.name, groceries.name);
    expect(restored.bucket, groceries.bucket);
    expect(catsAfterLogout, isNotEmpty);
    expect(
      catsAfterLogout.every((c) => c.isSystem && c.isSynced && !c.isDeleted),
      isTrue,
    );
    expect((await dao.getUnsyncedBundle()).categories, isEmpty);
  });
}
