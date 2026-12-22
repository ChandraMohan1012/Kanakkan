import '../core/utils/string_utils.dart';
import '../core/utils/transaction_semantics.dart';
import '../../data/local/app_database.dart';
import 'safe_day.dart';

enum SavingsHealth { onTrack, tight, deficit }

class CycleSummary {
  final SalaryCycle cycle;
  final int totalSpentPaise;
  final int totalIncomePaise;
  final int needsPaise;
  final int wantsPaise;
  final int savingsBucketPaise;
  final int untaggedCount;
  final int upcomingBillsPaise;
  final int projectedSavingsPaise;
  final int daysLeft;
  final int dailySafePaise;
  final SavingsHealth health;

  const CycleSummary({
    required this.cycle,
    required this.totalSpentPaise,
    required this.totalIncomePaise,
    required this.needsPaise,
    required this.wantsPaise,
    required this.savingsBucketPaise,
    required this.untaggedCount,
    required this.upcomingBillsPaise,
    required this.projectedSavingsPaise,
    required this.daysLeft,
    required this.dailySafePaise,
    required this.health,
  });

  int get remainingFromSalaryPaise => cycle.salaryAmountPaise - totalSpentPaise;
}

class HabitSpendSummary {
  final String payee;
  final int count;
  final int totalPaise;
  final int averagePaise;

  const HabitSpendSummary({
    required this.payee,
    required this.count,
    required this.totalPaise,
    required this.averagePaise,
  });
}

class CycleAnalytics {
  CycleAnalytics._();

  static DateTime _midnight(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

  /// Computes active salary cycle spend, savings projection, and safe daily pace.
  static CycleSummary computeCycleSummary({
    required SalaryCycle cycle,
    required List<Transaction> transactions,
    required List<RecurringBill> recurringBills,
    int? totalAvailableBalancePaise,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = _midnight(now);
    final cycleStart = _midnight(cycle.startDate);
    final cycleEnd = _midnight(cycle.expectedEndDate);
    final cycleEndExclusive = DateTime(
      cycleEnd.year,
      cycleEnd.month,
      cycleEnd.day + 1,
    );

    int totalSpent = 0;
    int totalIncome = 0;
    int needs = 0;
    int wants = 0;
    int savingsBucket = 0;
    int untaggedCount = 0;

    for (final txn in transactions) {
      if (txn.isDeleted || txn.bucket == 'friend') continue;
      if (isTransactionBalanceAdjustment(txn)) continue;
      if (txn.payee == 'Own transfer' &&
          (txn.note ?? '').startsWith('own-transfer:')) {
        continue;
      }
      final transactionDate = txn.timestamp.toLocal();
      final inCycle =
          !transactionDate.isBefore(cycleStart) &&
          transactionDate.isBefore(cycleEndExclusive);
      if (!inCycle) continue;

      if (txn.type == 'debit') {
        totalSpent += txn.amountPaise;
        switch (txn.bucket) {
          case 'need':
            needs += txn.amountPaise;
            break;
          case 'want':
            wants += txn.amountPaise;
            break;
          case 'saving':
            savingsBucket += txn.amountPaise;
            break;
          default:
            untaggedCount++;
            break;
        }
      } else if (txn.type == 'credit') {
        totalIncome += txn.amountPaise;
      }
    }

    int upcomingBills = 0;
    for (final bill in recurringBills) {
      if (bill.isDeleted || !bill.isConfirmed) continue;
      final due = _midnight(bill.nextDueDate);
      if (!due.isBefore(today) && !due.isAfter(cycleEnd)) {
        upcomingBills += bill.expectedAmountPaise;
      }
    }

    // 'saving' bucket debits (e.g. SIP/RD) are allocated savings, not consumed spend.
    final salaryRemaining =
        cycle.salaryAmountPaise - (totalSpent - savingsBucket);
    final effectivePool =
        totalAvailableBalancePaise != null &&
            totalAvailableBalancePaise < salaryRemaining
        ? totalAvailableBalancePaise
        : salaryRemaining;

    final projectedSavings = effectivePool - upcomingBills;

    final SavingsHealth health;
    if (projectedSavings < 0) {
      health = SavingsHealth.deficit;
    } else if (projectedSavings < cycle.savingsGoalPaise) {
      health = SavingsHealth.tight;
    } else {
      health = SavingsHealth.onTrack;
    }

    final daysLeft = daysIncludingEnd(today, cycleEnd);
    final dailySafe = today.isBefore(cycleStart)
        ? 0
        : safeDayPaise(
            pool: effectivePool,
            bills: upcomingBills,
            goal: cycle.savingsGoalPaise,
            days: daysLeft,
          );

    return CycleSummary(
      cycle: cycle,
      totalSpentPaise: totalSpent,
      totalIncomePaise: totalIncome,
      needsPaise: needs,
      wantsPaise: wants,
      savingsBucketPaise: savingsBucket,
      untaggedCount: untaggedCount,
      upcomingBillsPaise: upcomingBills,
      projectedSavingsPaise: projectedSavings,
      daysLeft: daysLeft,
      dailySafePaise: dailySafe,
      health: health,
    );
  }

  /// Groups frequent debit payees (>= 2 times), merging minor typos via edit distance.
  static List<HabitSpendSummary> computeFrequentHabits(
    List<Transaction> transactions,
  ) {
    final groups = <List<Transaction>>[];
    for (final txn in transactions) {
      if (txn.isDeleted || txn.type != 'debit' || txn.bucket == 'friend') {
        continue;
      }
      if (isTransactionBalanceAdjustment(txn)) {
        continue;
      }
      if (txn.payee == 'Own transfer' &&
          (txn.note ?? '').startsWith('own-transfer:')) {
        continue;
      }
      final trimmed = txn.payee.trim();
      if (trimmed.isEmpty) continue;

      List<Transaction>? matchedGroup;
      for (final group in groups) {
        if (StringUtils.isFuzzyPayeeMatch(group.first.payee, trimmed)) {
          matchedGroup = group;
          break;
        }
      }
      if (matchedGroup != null) {
        matchedGroup.add(txn);
      } else {
        groups.add([txn]);
      }
    }

    final habits = <HabitSpendSummary>[];
    for (final group in groups) {
      if (group.length < 2) continue;
      final total = group.fold<int>(0, (s, t) => s + t.amountPaise);
      final count = group.length;
      habits.add(
        HabitSpendSummary(
          payee: group.first.payee.trim(),
          count: count,
          totalPaise: total,
          averagePaise: total ~/ count,
        ),
      );
    }

    habits.sort((a, b) => b.totalPaise.compareTo(a.totalPaise));
    return habits;
  }
}
