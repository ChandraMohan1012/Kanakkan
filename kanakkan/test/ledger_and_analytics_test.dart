import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/logic/cycle_analytics.dart';

void main() {
  group('CycleAnalytics', () {
    test('computeCycleSummary ignores credits and deducts upcoming bills', () {
      final now = DateTime(2026, 12, 10);
      final cycle = SalaryCycle(
        id: 'c1',
        salaryAmountPaise: 5000000, // ₹50,000
        savingsGoalPaise: 1500000, // ₹15,000
        startDate: DateTime(2026, 12, 1),
        expectedEndDate: DateTime(2026, 12, 31),
        isActive: true,
        updatedAt: now,
        isSynced: false,
        isDeleted: false,
      );

      final txns = [
        Transaction(
          id: 't1',
          accountId: 'a1',
          cycleId: 'c1',
          type: 'debit',
          amountPaise: 1000000, // ₹10,000
          payee: 'Groceries',
          categoryId: 'cat_groceries',
          bucket: 'need',
          source: 'manual',
          note: null,
          rawSms: null,
          dedupeHash: null,
          timestamp: DateTime(2026, 12, 5),
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        ),
        Transaction(
          id: 't2',
          accountId: 'a1',
          cycleId: 'c1',
          type: 'credit',
          amountPaise: 500000, // ₹5,000 refund/freelance (must NOT count as spent)
          payee: 'Refund',
          categoryId: null,
          bucket: null,
          source: 'manual',
          note: null,
          rawSms: null,
          dedupeHash: null,
          timestamp: DateTime(2026, 12, 6),
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        ),
      ];

      final bills = [
        RecurringBill(
          id: 'b1',
          title: 'Rent',
          expectedAmountPaise: 1200000, // ₹12,000
          cadence: 'monthly',
          nextDueDate: DateTime(2026, 12, 15),
          isConfirmed: true,
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        ),
      ];

      final summary = CycleAnalytics.computeCycleSummary(
        cycle: cycle,
        transactions: txns,
        recurringBills: bills,
        nowOverride: now,
      );

      expect(summary.totalSpentPaise, 1000000);
      expect(summary.totalIncomePaise, 500000);
      expect(summary.upcomingBillsPaise, 1200000);
      // Projected savings = 50,000 - 10,000 - 12,000 = 28,000 (>= 15,000 goal)
      expect(summary.projectedSavingsPaise, 2800000);
      expect(summary.health, SavingsHealth.onTrack);
      expect(summary.daysLeft, 22);
    });

    test('computeFrequentHabits groups repeated debits and ignores singles', () {
      final now = DateTime(2026, 12, 10);
      final txns = [
        for (int i = 0; i < 3; i++)
          Transaction(
            id: 'chai_$i',
            accountId: 'a1',
            cycleId: null,
            type: 'debit',
            amountPaise: 2000,
            payee: 'Chai Point',
            categoryId: null,
            bucket: 'want',
            source: 'manual',
            note: null,
            rawSms: null,
            dedupeHash: null,
            timestamp: now,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
        Transaction(
          id: 'single',
          accountId: 'a1',
          cycleId: null,
          type: 'debit',
          amountPaise: 50000,
          payee: 'One Time Store',
          categoryId: null,
          bucket: 'want',
          source: 'manual',
          note: null,
          rawSms: null,
          dedupeHash: null,
          timestamp: now,
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        ),
      ];

      final habits = CycleAnalytics.computeFrequentHabits(txns);
      expect(habits.length, 1);
      expect(habits.first.payee, 'Chai Point');
      expect(habits.first.count, 3);
      expect(habits.first.totalPaise, 6000);
      expect(habits.first.averagePaise, 2000);
    });
  });

  test('LedgerDao manages transactions, balance updates, payee rules, and soft delete',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 100000, // ₹1,000
      banks: const [],
    );

    final accounts = await dao.watchAccounts().first;
    final cashId = accounts.first.id;

    await dao.startSalaryCycle(
      salaryAmountPaise: 4000000,
      savingsGoalPaise: 1000000,
      startDate: DateTime(2026, 12, 1),
      expectedEndDate: DateTime(2026, 12, 31),
    );
    final cycle = await dao.watchActiveCycle().first;
    expect(cycle, isNotNull);

    await dao.addTransaction(
      accountId: cashId,
      cycleId: cycle!.id,
      type: 'debit',
      amountPaise: 25000, // ₹250
      payee: 'Swiggy',
      bucket: 'want',
      savePayeeRule: true,
    );

    final afterDebitAccounts = await dao.watchAccounts().first;
    expect(afterDebitAccounts.first.balancePaise, 75000);

    final rules = await dao.watchPayeeRules().first;
    expect(rules.length, 1);
    expect(rules.first.payeePattern, 'swiggy');

    final txns = await dao.watchAllTransactions().first;
    expect(txns.length, 1);

    await dao.softDeleteTransaction(txns.first.id);
    final afterDeleteAccounts = await dao.watchAccounts().first;
    expect(afterDeleteAccounts.first.balancePaise, 100000);
    expect((await dao.watchAllTransactions().first).isEmpty, true);

    await db.close();
  });

  test('LedgerDao tracks pre-app and new friend loans without affecting spend',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 100000, // ₹1,000
      banks: const [],
    );
    final cashId = (await dao.watchAccounts().first).first.id;

    // 1. Pre-app loan: does NOT deduct current balance
    await dao.addFriendLoan(
      personName: 'Ravi',
      direction: 'lent',
      amountPaise: 50000, // ₹500
      adjustAccountBalance: false,
    );
    expect((await dao.watchAccounts().first).first.balancePaise, 100000);

    var pending = await dao.watchPendingFriendLoans().first;
    expect(pending.length, 1);
    expect(pending.first.personName, 'Ravi');

    // Settle pre-app loan: credits ₹500 to Cash Wallet
    await dao.settleFriendLoan(loanId: pending.first.id, accountId: cashId);
    expect((await dao.watchAccounts().first).first.balancePaise, 150000);
    expect((await dao.watchPendingFriendLoans().first).isEmpty, true);

    // 2. New lend: deducts ₹200 now, does not count as debit spend
    await dao.addFriendLoan(
      personName: 'Karthik',
      direction: 'lent',
      amountPaise: 20000,
      accountId: cashId,
      adjustAccountBalance: true,
    );
    expect((await dao.watchAccounts().first).first.balancePaise, 130000);

    final txns = await dao.watchAllTransactions().first;
    expect(txns.every((t) => t.type == 'transfer'), true);

    await db.close();
  });

  test('CycleAnalytics caps Safe/day and projected savings by actual balance',
      () {
    final now = DateTime(2026, 12, 1);
    final cycle = SalaryCycle(
      id: 'c1',
      salaryAmountPaise: 1500000, // ₹15,000
      savingsGoalPaise: 0,
      startDate: now,
      expectedEndDate: DateTime(2026, 12, 31),
      isActive: true,
      updatedAt: now,
      isSynced: false,
      isDeleted: false,
    );

    final summary = CycleAnalytics.computeCycleSummary(
      cycle: cycle,
      transactions: const [],
      recurringBills: const [],
      totalAvailableBalancePaise: 500000, // Only ₹5,000 actual balance
      nowOverride: now,
    );

    expect(summary.projectedSavingsPaise, 500000);
    expect(summary.dailySafePaise, 500000 ~/ 31);
  });

  test('LedgerDao.deleteAccount soft-deletes extra account and its balance',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 40000,
      banks: const [
        BankSetupInput(name: 'Extra Bank', last4: '9999', balancePaise: 100000),
      ],
    );

    var accounts = await dao.watchAccounts().first;
    expect(accounts.length, 2);
    final extraId = accounts.firstWhere((a) => !a.isCash).id;

    await dao.deleteAccount(extraId);
    accounts = await dao.watchAccounts().first;
    expect(accounts.length, 1);
    expect(accounts.first.isCash, true);

    await db.close();
  });

  test('LedgerDao.updateTransactionTag moves account and adjusts balances',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 50000, // ₹500
      banks: const [
        BankSetupInput(name: 'Canara Bank', last4: '1234', balancePaise: 100000), // ₹1,000
      ],
    );

    var accounts = await dao.watchAccounts().first;
    final cashId = accounts.firstWhere((a) => a.isCash).id;
    final bankId = accounts.firstWhere((a) => !a.isCash).id;

    // Record ₹79 debit accidentally on Cash
    await dao.addTransaction(
      accountId: cashId,
      type: 'debit',
      amountPaise: 7900,
      payee: 'Kailash',
      bucket: 'want',
    );
    accounts = await dao.watchAccounts().first;
    expect(accounts.firstWhere((a) => a.id == cashId).balancePaise, 42100);
    expect(accounts.firstWhere((a) => a.id == bankId).balancePaise, 100000);

    final txn = (await dao.watchAllTransactions().first).first;

    // Switch account from Cash -> Bank
    await dao.updateTransactionTag(
      transactionId: txn.id,
      bucket: 'want',
      payeeName: 'Kailash',
      accountId: bankId,
    );

    accounts = await dao.watchAccounts().first;
    expect(accounts.firstWhere((a) => a.id == cashId).balancePaise, 50000);
    expect(accounts.firstWhere((a) => a.id == bankId).balancePaise, 92100);
    final updatedTxn = (await dao.watchAllTransactions().first).first;
    expect(updatedTxn.accountId, bankId);

    await db.close();
  });
}
