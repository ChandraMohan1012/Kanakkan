import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:intl/intl.dart';

import '../../logic/insight_totals.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../core/utils/transaction_semantics.dart';
import '../../core/widgets/skeleton_widgets.dart';
import '../../data/local/app_database.dart';

import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';
import '../cycles/salary_goal_sheet.dart';
import '../insights/spending_insights_screen.dart';
import '../transactions/tag_transaction_sheet.dart';

class HomeScreen extends ConsumerStatefulWidget {
  final VoidCallback? onOpenSpends;

  const HomeScreen({super.key, this.onOpenSpends});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool hidden = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accountsAsync = ref.watch(accountsProvider);
    if (accountsAsync.isLoading && !accountsAsync.hasValue) {
      return const HomeSkeletonScreen();
    }
    final accounts = accountsAsync.asData?.value ?? const [];
    final drafts = ref.watch(draftsProvider);
    final summary = ref.watch(cycleSummaryProvider);
    final pendingLoans =
        ref.watch(pendingFriendLoansProvider).asData?.value ?? const [];
    final allTxns =
        ref.watch(allTransactionsProvider).asData?.value ?? const [];

    // Detect recent salary credit candidate for 1-tap cycle prompt
    final cutoff = DateTime.now().subtract(const Duration(days: 7));
    Transaction? salaryCredit;
    for (final t in allTxns) {
      if (isOwnMove(t) ||
          t.isDeleted ||
          t.type != 'credit' ||
          t.amountPaise < 500000) {
        continue;
      }
      if (t.timestamp.isBefore(cutoff)) continue;
      final isNewCycleWindow =
          summary == null ||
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
    final active = accounts.where((a) => a.isActive && !a.isDeleted);
    int sum(bool cash) => active
        .where((a) => a.isCash == cash)
        .fold<int>(0, (sum, a) => sum + a.balancePaise);
    final cashPaise = sum(true);
    final bankPaise = sum(false);
    final totalPaise = bankPaise + cashPaise;
    final today = DateUtils.dateOnly(DateTime.now());
    final days = List.generate(
      7,
      (i) => DateTime(today.year, today.month, today.day - 6 + i),
    );
    final byDay = <DateTime, int>{for (final d in days) d: 0};
    for (final t in allTxns) {
      final d = DateUtils.dateOnly(t.timestamp.toLocal());
      if (byDay.containsKey(d) && isExpense(t)) {
        byDay[d] = byDay[d]! + t.amountPaise;
      }
    }
    final todayPaise = byDay[today]!;

    final recentTxns = allTxns
        .where(
          (t) =>
              !t.isDeleted &&
              !drafts.containsKey('entry:${t.id}') &&
              !isTransactionBalanceAdjustment(t) &&
              (!isOwnMove(t) || t.type == 'debit'),
        )
        .take(3);
    final c = theme.colorScheme;
    final peak = byDay.values.reduce((a, b) => a > b ? a : b);
    String money(int n) =>
        hidden ? '••••' : CurrencyUtils.formatPaise(n, showDecimals: true);
    void details() {
      if (hidden) return;
      showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final a in active)
                ListTile(
                  title: Text(a.name),
                  subtitle: a.last4 == null ? null : Text('A/c ••${a.last4}'),
                  trailing: Text(money(a.balancePaise)),
                ),
            ],
          ),
        ),
      );
    }

    void insights() => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const SpendingInsightsScreen()),
    );
    if (accountsAsync.hasError && !accountsAsync.hasValue) {
      return Center(
        child: TextButton(
          onPressed: () => ref.invalidate(accountsProvider),
          child: const Text('Retry loading balances'),
        ),
      );
    }
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: c.primary,
              borderRadius: BorderRadius.circular(24),
            ),
            child: DefaultTextStyle(
              style: theme.textTheme.titleMedium!.copyWith(
                color: c.onPrimary,
                fontWeight: FontWeight.w700,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(child: Text('Total balance')),
                      IconButton(
                        tooltip: hidden ? 'Show balances' : 'Hide balances',
                        onPressed: () => setState(() => hidden = !hidden),
                        icon: AppIcon(
                          hidden
                              ? HugeIcons.strokeRoundedViewOff
                              : HugeIcons.strokeRoundedView,
                          color: c.onPrimary,
                        ),
                      ),
                    ],
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      money(totalPaise),
                      style: const TextStyle(
                        fontSize: 36,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: hidden ? null : details,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Row(
                        children: [
                          for (final item in [
                            ('Cash', cashPaise),
                            ('Bank', bankPaise),
                          ])
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [Text(item.$1), Text(money(item.$2))],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Material(
                    color: c.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                    child: ListTile(
                      onTap: () => SalaryGoalSheet.show(context),
                      textColor: c.onSecondaryContainer,
                      title: Text(
                        summary == null
                            ? 'Set salary & goal'
                            : 'Safe to spend today',
                      ),
                      subtitle: summary == null
                          ? null
                          : Text(
                              money(summary.dailySafePaise),
                              style: TextStyle(
                                color: c.onSecondaryContainer,
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                      trailing: summary == null
                          ? const AppIcon(HugeIcons.strokeRoundedArrowRight01)
                          : Text('${summary.daysLeft} days left'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (salaryCredit != null) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: AppIcon(
                    HugeIcons.strokeRoundedMoney01,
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
              color: c.secondaryContainer,
              child: ListTile(
                leading: AppIcon(
                  HugeIcons.strokeRoundedLabel,
                  color: c.onSecondaryContainer,
                ),
                title: Text(
                  '${summary.untaggedCount} untagged spend${summary.untaggedCount == 1 ? '' : 's'}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: c.onSecondaryContainer,
                  ),
                ),
                subtitle: const Text(
                  'Tap to classify as Need, Want, or Saving',
                ),
                trailing: const AppIcon(HugeIcons.strokeRoundedArrowRight01),
                onTap: widget.onOpenSpends,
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

          const SizedBox(height: 16),
          Card(
            child: InkWell(
              onTap: insights,
              borderRadius: BorderRadius.circular(18),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            "Today’s spending",
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        Flexible(
                          child: Text(
                            money(todayPaise),
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                        const AppIcon(HugeIcons.strokeRoundedArrowRight01),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        for (final d in days)
                          Expanded(
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 74,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: Container(
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      height: peak == 0
                                          ? 2
                                          : 2 + 72 * byDay[d]! / peak,
                                      decoration: BoxDecoration(
                                        color: d == today
                                            ? c.onPrimaryContainer
                                            : c.secondary,
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                FittedBox(
                                  child: Text(
                                    DateFormat('EEE').format(d),
                                    style: TextStyle(
                                      color: d == today
                                          ? c.onPrimaryContainer
                                          : c.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Recent Activity',
                  style: theme.textTheme.titleLarge,
                ),
              ),
              TextButton(
                onPressed: widget.onOpenSpends,
                child: const Text('See all'),
              ),
            ],
          ),
          const PendingRows('entry:'),
          const PendingRows('cycle:'),
          if (recentTxns.isEmpty &&
              !drafts.keys.any((k) => k.startsWith('entry:')))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    AppIcon(
                      HugeIcons.strokeRoundedReceiptText,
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
            ...recentTxns
                .take(5)
                .map(
                  (txn) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      onTap: () => TagTransactionSheet.show(context, txn),
                      title: Text(
                        isOwnMove(txn) ? transferLabel(txn) : txn.payee,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        isOwnMove(txn)
                            ? 'Transfer'
                            : switch (txn.type) {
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
                              ? c.onPrimaryContainer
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
          backgroundColor: theme.colorScheme.primaryContainer,
          child: AppIcon(
            isLent
                ? HugeIcons.strokeRoundedArrowDownLeft01
                : HugeIcons.strokeRoundedArrowUpRight01,
            color: theme.colorScheme.onPrimaryContainer,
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
        trailing: TextButton(
          onPressed: () => _handleSettle(context),
          child: Text(isLent ? 'Returned' : 'Repaid'),
        ),
      ),
    );
  }
}
