import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/utils/transaction_semantics.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/logic/cycle_analytics.dart';

void main() {
  late AppDatabase db;
  late LedgerDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Test User',
      cashBalancePaise: 0,
      banks: const [
        BankSetupInput(
          name: 'Canara Bank',
          last4: '1234',
          balancePaise: 100000, // ₹1,000.00
        ),
      ],
    );
    await dao.startSalaryCycle(
      salaryAmountPaise: 500000,
      savingsGoalPaise: 100000,
      startDate: DateTime(2026, 12, 1),
      expectedEndDate: DateTime(2026, 12, 31),
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('₹80 real debit + ₹75.90 reconciliation adjustment counts only ₹80 in spending and preserves signed audit history',
      () async {
    final ts = DateTime(2026, 12, 22, 11, 54);
    // Real ₹80 Kailash Cafe debit, bank reports ₹920 + ₹75.90 drift = ₹995.90
    final inserted = await dao.recordSmsTransaction(
      bankName: 'Canara Bank',
      type: 'debit',
      amountPaise: 8000,
      payee: 'Kailash Cafe',
      timestamp: ts,
      rawSms: 'Rs.80 debited at Kailash Cafe. Avl Bal Rs.995.90',
      dedupeHash: 'sms:kailash:8000',
      last4: '1234',
      reportedBalancePaise: 99590,
    );
    expect(inserted, isTrue);

    // Repeating same SMS must be idempotent (no duplicate adjustment)
    final repeated = await dao.recordSmsTransaction(
      bankName: 'Canara Bank',
      type: 'debit',
      amountPaise: 8000,
      payee: 'Kailash Cafe',
      timestamp: ts,
      rawSms: 'Rs.80 debited at Kailash Cafe. Avl Bal Rs.995.90',
      dedupeHash: 'sms:kailash:8000',
      last4: '1234',
      reportedBalancePaise: 99590,
    );
    expect(repeated, isFalse);

    final allTxns = await dao.watchAllTransactions().first;
    final adjustments = await dao.watchBalanceAdjustments().first;
    expect(adjustments, hasLength(1));
    expect(adjustments.first.amountPaise, 7590);
    expect(parseAdjustmentSignedPaise(adjustments.first.note), 7590);
    expect(isTransactionBalanceAdjustment(adjustments.first), isTrue);

    final cycle = (await dao.watchActiveCycle().first)!;
    final summary = CycleAnalytics.computeCycleSummary(
      cycle: cycle,
      transactions: allTxns,
      recurringBills: const [],
    );
    expect(summary.totalSpentPaise, 8000);
    expect(summary.totalIncomePaise, 0);
    expect(summary.untaggedCount, 1);

    // Visible transactions exclude the adjustment
    final visible = allTxns.where((t) => !isTransactionBalanceAdjustment(t)).toList();
    expect(visible, hasLength(1));
    expect(visible.first.payee, 'Kailash Cafe');
  });

  test('older balance alert cannot overwrite newer balance or create adjustment',
      () async {
    final newerTs = DateTime(2026, 12, 22, 12, 0);
    await dao.recordSmsTransaction(
      bankName: 'Canara Bank',
      type: 'debit',
      amountPaise: 10000,
      payee: 'Swiggy',
      timestamp: newerTs,
      rawSms: 'Rs.100 debited',
      dedupeHash: 'sms:newer:100',
      last4: '1234',
      reportedBalancePaise: 90000,
    );

    // Older delayed SMS arrives with stale balance ₹99,000
    await dao.recordSmsTransaction(
      bankName: 'Canara Bank',
      type: 'debit',
      amountPaise: 5000,
      payee: 'Tea',
      timestamp: newerTs.subtract(const Duration(hours: 2)),
      rawSms: 'Rs.50 debited',
      dedupeHash: 'sms:older:50',
      last4: '1234',
      reportedBalancePaise: 99000,
    );

    final canara = (await dao.watchAccounts().first)
        .firstWhere((a) => a.name == 'Canara Bank');
    expect(canara.balancePaise, 90000); // The verified newer balance already includes the old debit.
    expect(await dao.watchBalanceAdjustments().first, isEmpty);
  });

  test('genuine user transfers and legacy Auto-reconciled notes are classified accurately',
      () {
    expect(
      isBankBalanceAdjustment(
        type: 'transfer',
        source: 'sms',
        payee: 'Bank Balance Sync',
        note: 'Auto-reconciled -₹75.90 drift',
      ),
      isTrue,
    );
    expect(
      parseAdjustmentSignedPaise('Auto-reconciled -₹75.90 drift'),
      -7590,
    );
    expect(
      isBankBalanceAdjustment(
        type: 'transfer',
        source: 'manual',
        payee: 'Bank Balance Sync',
        note: 'Auto-reconciled +₹75.90 drift',
      ),
      isFalse,
    );
    expect(
      isBankBalanceAdjustment(
        type: 'transfer',
        source: 'sms',
        payee: 'Ravi',
        note: 'Lent to Ravi',
      ),
      isFalse,
    );
  });
}
