import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../core/utils/transaction_semantics.dart';
import '../../core/widgets/skeleton_widgets.dart';
import '../../data/local/app_database.dart';
import '../../logic/cycle_analytics.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';
import '../cycles/salary_goal_sheet.dart';
import '../insights/spending_insights_screen.dart';
import '../transactions/tag_transaction_sheet.dart';

class HomeScreen extends ConsumerWidget {
  final VoidCallback? onOpenSpends;

  const HomeScreen({super.key, this.onOpenSpends});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final accountsAsync = ref.watch(accountsProvider);
    if (accountsAsync.isLoading && !accountsAsync.hasValue) {
      return const HomeSkeletonScreen();
    }
    final settings = ref.watch(userSettingsProvider).asData?.value;
    final accounts = accountsAsync.asData?.value ?? const [];
    final totalPaise =
        accounts.fold<int>(0, (sum, account) => sum + account.balancePaise);
    final drafts = ref.watch(draftsProvider);
    final rawRecentTxns =
        ref.watch(recentTransactionsProvider).asData?.value ?? const [];
    final recentTxns = rawRecentTxns
        .where((t) => !drafts.containsKey('entry:${t.id}') && !isTransactionBalanceAdjustment(t) &&
            (!isOwnMove(t) || t.type == 'debit'))
        .toList();
    final summary = ref.watch(cycleSummaryProvider);
    final pendingLoans =
        ref.watch(pendingFriendLoansProvider).asData?.value ?? const [];
    final allTxns =
        ref.watch(allTransactionsProvider).asData?.value ?? const [];

    // Detect recent salary credit candidate for 1-tap cycle prompt
    final cutoff = DateTime.now().subtract(const Duration(days: 7));
    Transaction? salaryCredit;
    for (final t in allTxns) {
      if (isOwnMove(t) || t.isDeleted || t.type != 'credit' || t.amountPaise < 500000) {
        continue;
      }
      if (t.timestamp.isBefore(cutoff)) continue;
      final isNewCycleWindow = summary == null ||
          t.timestamp.isAfter(
            summary.cycle.startDate.add(const Duration(days: 20)),
          );
      if (!isNewCycleWindow) continue;
      final text = '${t.payee} ${t.rawSms ?? ''}'.toLowerCase();
      if (text.contains('salary') ||
          text.contains('payroll') ||
          text.contains('sal cr') ||
          summary == null) {
        salaryCredit = t;
        break;
      }
    }

    final userName = (settings?.userName.isNotEmpty ?? false)
        ? settings!.userName
        : 'there';

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Hi, $userName',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              'Kanakkan Ledger',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          // Total Balance Hero Card
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total Available Balance',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onPrimary.withValues(alpha: 0.85),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  CurrencyUtils.formatPaise(totalPaise, showDecimals: true),
                  style: theme.textTheme.headlineLarge?.copyWith(
                    color: theme.colorScheme.onPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Across ${accounts.length} account${accounts.length == 1 ? '' : 's'}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onPrimary.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Salary & Savings Status Card
          if (summary == null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: theme.colorScheme.secondaryContainer,
                      child: Icon(
                        Icons.savings_outlined,
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Track Salary & Savings',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            'Set your monthly salary & savings target to see daily safe spend.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => SalaryGoalSheet.show(context),
                      child: const Text('Set'),
                    ),
                  ],
                ),
              ),
            )
          else
            _SalarySavingsCard(summary: summary),

          if (salaryCredit != null) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Icon(
                    Icons.payments_outlined,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                title: Text(
                  'Salary credit detected (${CurrencyUtils.formatPaise(salaryCredit.amountPaise)})',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text('Tap Start to begin a new salary cycle'),
                trailing: FilledButton(
                  onPressed: () => SalaryGoalSheet.show(context),
                  child: const Text('Start'),
                ),
              ),
            ),
          ],

          if (summary != null && summary.untaggedCount > 0) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.amber.shade50,
              child: ListTile(
                leading: Icon(Icons.label_important_outline,
                    color: Colors.amber.shade900),
                title: Text(
                  '${summary.untaggedCount} untagged spend${summary.untaggedCount == 1 ? '' : 's'}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Colors.amber.shade900,
                  ),
                ),
                subtitle: const Text('Tap to classify as Need, Want, or Saving'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: onOpenSpends,
              ),
            ),
          ],

          if (pendingLoans.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Pending with Friends',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            ...pendingLoans.map(
              (loan) => _FriendLoanCard(
                loan: loan,
                accounts: accounts,
                onSettle: (accountId) => ref
                    .read(ledgerDaoProvider)
                    .settleFriendLoan(loanId: loan.id, accountId: accountId),
              ),
            ),
          ],

          const SizedBox(height: 20),
          Text(
            'Your Accounts',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (accounts.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('No accounts added yet.'),
              ),
            )
          else
            ...accounts.map(
              (acc) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Icon(
                      acc.isCash
                          ? Icons.account_balance_wallet_outlined
                          : Icons.account_balance_outlined,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  title: Text(
                    acc.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    acc.isCash
                        ? 'Cash in hand'
                        : (acc.last4 != null
                            ? 'A/c ••${acc.last4}'
                            : 'Bank account'),
                  ),
                  trailing: Text(
                    CurrencyUtils.formatPaise(
                      acc.balancePaise,
                      showDecimals: true,
                    ),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),

          const SizedBox(height: 20),
          Text(
            'Recent Activity',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const PendingRows('entry:'),
          const PendingRows('cycle:'),
          if (recentTxns.isEmpty && !drafts.keys.any((k) => k.startsWith('entry:')))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Icon(
                      Icons.receipt_long_outlined,
                      size: 36,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'No transactions recorded yet.',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tap + to add your first manual spend or income.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            ...recentTxns.take(5).map(
                  (txn) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      onTap: () => TagTransactionSheet.show(context, txn),
                      title: Text(
                        isOwnMove(txn) ? transferLabel(txn) : txn.payee,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        isOwnMove(txn) ? 'Transfer' : switch (txn.type) {
                          'credit' => 'Income',
                          'transfer' => 'Friend / Transfer',
                          _ => txn.bucket?.toUpperCase() ?? 'UNTAGGED',
                        },
                      ),
                      trailing: Text(
                        CurrencyUtils.formatPaise(
                          txn.type == 'debit'
                              ? -txn.amountPaise
                              : txn.amountPaise,
                          showDecimals: true,
                        ),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: txn.type == 'credit'
                              ? Colors.green.shade700
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
        ],
      ),
    );
  }
}

class _SalarySavingsCard extends StatelessWidget {
  final CycleSummary summary;

  const _SalarySavingsCard({required this.summary});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final salary = summary.cycle.salaryAmountPaise;
    final spentRatio =
        salary > 0 ? (summary.totalSpentPaise / salary).clamp(0.0, 1.0) : 0.0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Salary & Savings',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SpendingInsightsScreen(),
                    ),
                  ),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'View Insights',
                          style: TextStyle(
                            color: theme.colorScheme.onPrimaryContainer,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.arrow_forward_rounded,
                          size: 14,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: spentRatio,
              minHeight: 8,
              borderRadius: BorderRadius.circular(6),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _MiniStat(
                  label: 'Spent',
                  value: CurrencyUtils.formatPaise(summary.totalSpentPaise),
                ),
                _MiniStat(
                  label: 'Salary',
                  value: CurrencyUtils.formatPaise(salary),
                ),
                _MiniStat(
                  label: 'Safe / day (${summary.daysLeft}d)',
                  value: CurrencyUtils.formatPaise(summary.dailySafePaise),
                ),
              ],
            ),
            if (summary.upcomingBillsPaise > 0) ...[
              const SizedBox(height: 8),
              Text(
                'Includes ${CurrencyUtils.formatPaise(summary.upcomingBillsPaise)} reserved for upcoming regular bills.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _FriendLoanCard extends StatelessWidget {
  final FriendLoan loan;
  final List<Account> accounts;
  final Future<void> Function(String accountId) onSettle;

  const _FriendLoanCard({
    required this.loan,
    required this.accounts,
    required this.onSettle,
  });

  Future<void> _handleSettle(BuildContext context) async {
    if (accounts.isEmpty) return;
    if (accounts.length == 1) {
      await onSettle(accounts.first.id);
      return;
    }

    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(
          loan.direction == 'lent'
              ? 'Returned to which account?'
              : 'Repaid from which account?',
        ),
        children: [
          for (final acc in accounts)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(acc.id),
              child: Text(
                acc.last4 != null ? '${acc.name} (••${acc.last4})' : acc.name,
              ),
            ),
        ],
      ),
    );
    if (chosen != null) {
      await onSettle(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isLent = loan.direction == 'lent';
    final amountStr = CurrencyUtils.formatPaise(loan.amountPaise);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor:
              isLent ? Colors.teal.shade50 : Colors.orange.shade50,
          child: Icon(
            isLent ? Icons.call_received_rounded : Icons.call_made_rounded,
            color: isLent ? Colors.teal.shade700 : Colors.orange.shade800,
          ),
        ),
        title: Text(
          isLent
              ? '${loan.personName} owes $amountStr'
              : 'You owe ${loan.personName} $amountStr',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: loan.note != null
            ? Text(
                loan.note!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            : null,
        trailing: FilledButton.tonal(
          onPressed: () => _handleSettle(context),
          child: Text(isLent ? 'Returned' : 'Repaid'),
        ),
      ),
    );
  }
}
