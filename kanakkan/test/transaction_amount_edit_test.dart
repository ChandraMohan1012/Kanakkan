import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/features/transactions/tag_transaction_sheet.dart';
import 'package:kanakkan/providers/ledger_providers.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('edits debit, credit, and transfer amounts atomically, syncs, and reverses cleanly on delete', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 100000, // ₹1,000
      banks: const [
        BankSetupInput(name: 'Bank', last4: '1234', balancePaise: 200000),
      ],
    );
    final accounts = await dao.watchAccounts().first;
    final cash = accounts.firstWhere((a) => a.isCash);
    final bank = accounts.firstWhere((a) => !a.isCash);

    // 1. Expense (debit) increase and decrease
    await dao.addTransaction(
      accountId: cash.id,
      type: 'debit',
      amountPaise: 10000, // ₹100
      payee: 'Cafe',
      bucket: 'want',
    );
    var txns = await dao.watchAllTransactions().first;
    final debitTxn = txns.single;
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      90000,
    );

    // Increase ₹100 -> ₹250
    await dao.updateTransactionTag(
      transactionId: debitTxn.id,
      bucket: 'want',
      amountPaise: 25000,
    );
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      75000,
    );

    // Decrease ₹250 -> ₹50
    await dao.updateTransactionTag(
      transactionId: debitTxn.id,
      bucket: 'want',
      amountPaise: 5000,
    );
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      95000,
    );
    expect((await dao.watchAllTransactions().first).single.id, debitTxn.id);

    // Delete after amount edit reverses the edited ₹50 back to ₹1,000
    await dao.softDeleteTransaction(debitTxn.id, reverseBalance: true);
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      100000,
    );

    // 2. Income (credit) increase and decrease
    await dao.addTransaction(
      accountId: cash.id,
      type: 'credit',
      amountPaise: 20000, // ₹200
      payee: 'Refund',
    );
    final creditTxn = (await dao.watchAllTransactions().first).single;
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      120000,
    );

    await dao.updateTransactionTag(
      transactionId: creditTxn.id,
      bucket: 'income',
      amountPaise: 35000, // ₹350
    );
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      135000,
    );

    await dao.updateTransactionTag(
      transactionId: creditTxn.id,
      bucket: 'income',
      amountPaise: 15000, // ₹150
    );
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      115000,
    );
    await dao.softDeleteTransaction(creditTxn.id, reverseBalance: true);
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.id == cash.id)
          .balancePaise,
      100000,
    );

    // 3. Transfer (paired own-transfer) amount edit updates both legs and accounts
    await dao.moveOwnMoney(cash.id, bank.id, 25000); // ₹250
    txns = await dao.watchAllTransactions().first;
    final transferLeg = txns.firstWhere(
      (t) => (t.note ?? '').startsWith('own-transfer:'),
    );
    final link = transferLeg.note!;
    await dao.updateTransactionTag(
      transactionId: transferLeg.id,
      bucket: 'need',
      amountPaise: 40000, // ₹400
    );
    final afterTransfer = await dao.watchAccounts().first;
    expect(
      afterTransfer.firstWhere((a) => a.id == cash.id).balancePaise,
      60000,
    );
    expect(
      afterTransfer.firstWhere((a) => a.id == bank.id).balancePaise,
      240000,
    );

    // 4. Invalid amount validation
    await expectLater(
      dao.updateTransactionTag(
        transactionId: transferLeg.id,
        bucket: 'need',
        amountPaise: 0,
      ),
      throwsArgumentError,
    );
    await expectLater(
      dao.updateTransactionTag(
        transactionId: transferLeg.id,
        bucket: 'need',
        amountPaise: -500,
      ),
      throwsArgumentError,
    );

    // 5 & 6. Offline editing -> sync bundle -> mark synced -> no duplicates on repeat
    final bundle = await dao.getUnsyncedBundle();
    expect(bundle.transactions.where((t) => t.note == link).length, 2);
    expect(bundle.accounts.length, 2);
    await dao.markBundleSynced(bundle);
    expect((await dao.getUnsyncedBundle()).totalCount, 0);

    // Remote idempotent re-merge does not duplicate
    await dao.mergeRemoteData(
      remoteAccounts: [
        for (final a in afterTransfer)
          a.copyWith(isSynced: true).toCompanion(false),
      ],
      remoteCycles: const [],
      remoteRules: const [],
      remoteTxns: [
        for (final t in await dao.watchAllTransactions().first)
          t.copyWith(isSynced: true).toCompanion(false),
      ],
      remoteBills: const [],
    );
    expect((await dao.watchAllTransactions().first).length, 2);
  });

  testWidgets(
    'TagTransactionSheet pre-fills amount, validates > 0, and saves edited amount',
    (tester) async {
      late AppDatabase db;
      late LedgerDao dao;
      late Transaction txn;
      late List<Account> accs;
      late List<Category> cats;

      await tester.runAsync(() async {
        db = AppDatabase(NativeDatabase.memory());
        dao = LedgerDao(db);

        await dao.completeOnboarding(
          userName: 'Chandru',
          cashBalancePaise: 100000,
          banks: const [],
        );
        accs = await dao.watchAccounts().first;
        cats = await dao.watchCategories().first;
        final cash = accs.single;
        await dao.addTransaction(
          accountId: cash.id,
          type: 'debit',
          amountPaise: 12550, // ₹125.50
          payee: 'Bakery',
          bucket: 'want',
        );
        txn = (await dao.watchAllTransactions().first).single;
      });
      addTearDown(() => tester.runAsync(() => db.close()));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ledgerDaoProvider.overrideWithValue(dao),
            accountsProvider.overrideWith((_) => Stream.value(accs)),
            categoriesProvider.overrideWith((_) => Stream.value(cats)),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => TagTransactionSheet.show(context, txn),
                    child: const Text('Open Edit'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Open Edit'));
      await tester.pumpAndSettle();

      expect(find.text('125.50'), findsOneWidget);

      await tester.ensureVisible(find.text('Credit (Income)'));
      await tester.tap(find.text('Credit (Income)'));
      await tester.pumpAndSettle();
      expect(find.text('Income Category'), findsOneWidget);
      await tester.tap(find.text('Debit (Spend)'));
      await tester.pumpAndSettle();
      expect(find.text('Income Category'), findsNothing);

      // Invalid amount 0 shows error and keeps balance unchanged
      await tester.enterText(find.widgetWithText(TextField, 'Amount'), '0');
      await tester.ensureVisible(find.text('Save Changes'));
      await tester.tap(find.text('Save Changes'));
      await tester.pump();
      expect(find.text('Enter an amount greater than ₹0'), findsOneWidget);

      // Valid edit 125.50 -> 200 updates balance atomically
      await tester.enterText(find.widgetWithText(TextField, 'Amount'), '200');
      await tester.ensureVisible(find.text('Save Changes'));
      await tester.tap(find.text('Save Changes'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        final updatedTxn = (await dao.watchAllTransactions().first).single;
        expect(updatedTxn.id, txn.id);
        expect(updatedTxn.amountPaise, 20000);
        expect(updatedTxn.isSynced, isFalse);
        expect((await dao.watchAccounts().first).single.balancePaise, 80000);
      });
    },
  );
}
