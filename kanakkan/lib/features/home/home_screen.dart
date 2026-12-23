import '../../core/widgets/ledger_panel.dart';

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

  const HomeScreen({super.key, this.onOpenSpends, this.addAction});
  final Widget? addAction;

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
    final categories = {
      for (final item
          in ref.watch(categoriesProvider).asData?.value ?? const <Category>[])
        item.id: item.iconName,
    };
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              children: [
                LedgerPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Flexible(child: Text('Total balance')),
                          IconButton(
                            tooltip: hidden ? 'Show balances' : 'Hide balances',
                            onPressed: () => setState(() => hidden = !hidden),
                            icon: AppIcon(
                              hidden
                                  ? HugeIcons.strokeRoundedViewOff
                                  : HugeIcons.strokeRoundedView,
                              color: c.primary.r > c.primary.g
                                  ? c.onSurface
                                  : Colors.white,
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
                            fontWeight: FontWeight.w800,
                            fontSize: 36,
                            height: 1.08,
                            letterSpacing: -1,
                          ),
                        ),
                      ),
                      InkWell(
                        onTap: hidden ? null : details,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              for (final pair in [
                                ('Cash', cashPaise),
                                ('Bank', bankPaise),
                              ])
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(pair.$1),
                                    const SizedBox(width: 7),
                                    Flexible(child: Text(money(pair.$2))),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                      Material(
                        color: c.secondaryContainer,
                        borderRadius: BorderRadius.circular(13),
                        child: InkWell(
                          onTap: () => SalaryGoalSheet.show(context),
                          borderRadius: BorderRadius.circular(13),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            child: DefaultTextStyle(
                              style: theme.textTheme.titleSmall!.copyWith(
                                color: c.onSecondaryContainer,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          summary == null
                                              ? 'Set salary & goal'
                                              : 'Safe to spend today',
                                        ),
                                        if (summary != null)
                                          Text(
                                            money(summary.dailySafePaise),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 24,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (summary == null)
                                    const AppIcon(
                                      HugeIcons.strokeRoundedArrowRight01,
                                    )
                                  else ...[
                                    Container(
                                      width: 1,
                                      height: 28,
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      color: c.onPrimaryContainer,
                                    ),
                                    Flexible(
                                      flex: 2,
                                      fit: FlexFit.loose,
                                      child: Text(
                                        '${summary.daysLeft} days left',
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (salaryCredit != null) ...[
                  const SizedBox(height: 12),
                  Card(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.45,
                    ),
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
                      subtitle: const Text(
                        'Tap Start to begin a new salary cycle',
                      ),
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
                          fontWeight: FontWeight.w800,
                          color: c.onSecondaryContainer,
                        ),
                      ),
                      subtitle: const Text(
                        'Tap to classify as Need, Want, or Saving',
                      ),
                      trailing: const AppIcon(
                        HugeIcons.strokeRoundedArrowRight01,
                      ),
                      onTap: widget.onOpenSpends,
                    ),
                  ),
                ],

                if (pendingLoans.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Pending with Friends',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...pendingLoans.map(
                    (loan) => _FriendLoanCard(
                      loan: loan,
                      accounts: accounts,
                      onSettle: (accountId) => ref
                          .read(ledgerDaoProvider)
                          .settleFriendLoan(
                            loanId: loan.id,
                            accountId: accountId,
                          ),
                    ),
                  ),
                ],

                const SizedBox(height: 8),
                Card(
                  child: InkWell(
                    onTap: insights,
                    borderRadius: BorderRadius.circular(18),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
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
                                fit: FlexFit.tight,
                                child: Text(
                                  money(todayPaise),
                                  textAlign: TextAlign.end,
                                  style: theme.textTheme.titleLarge,
                                ),
                              ),
                              const AppIcon(
                                HugeIcons.strokeRoundedArrowRight01,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              for (final d in days)
                                Expanded(
                                  child: Column(
                                    children: [
                                      SizedBox(
                                        height: 52,
                                        child: Align(
                                          alignment: Alignment.bottomCenter,
                                          child: Container(
                                            margin: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            height: peak == 0
                                                ? 2
                                                : 2 + 50 * byDay[d]! / peak,
                                            decoration: BoxDecoration(
                                              color: d == today
                                                  ? c.onPrimaryContainer
                                                  : c.secondary,
                                              borderRadius:
                                                  BorderRadius.circular(7),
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
                            style: TextStyle(fontWeight: FontWeight.w800),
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
                  Card(
                    child: Column(
                      children: [
                        for (final (i, txn) in recentTxns.indexed) ...[
                          if (i > 0)
                            const Divider(height: 1, indent: 14, endIndent: 14),
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            visualDensity: const VisualDensity(vertical: -4),
                            leading: CircleAvatar(
                              backgroundColor: c.primaryContainer,
                              child: AppIcon(
                                isOwnMove(txn)
                                    ? HugeIcons.strokeRoundedRefresh
                                    : txn.type == 'credit'
                                    ? HugeIcons.strokeRoundedUser
                                    : categoryIcon(categories[txn.categoryId]),
                                color: c.onPrimaryContainer,
                              ),
                            ),
                            onTap: () => TagTransactionSheet.show(context, txn),
                            title: Text(
                              isOwnMove(txn) ? transferLabel(txn) : txn.payee,
                              style: theme.textTheme.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${isOwnMove(txn) ? "Transfer" : accounts.where((a) => a.id == txn.accountId).firstOrNull?.name ?? txn.source}  •  ${DateUtils.isSameDay(today, txn.timestamp.toLocal()) ? "Today" : DateFormat("d MMM").format(txn.timestamp.toLocal())}',
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.sizeOf(context).width * .31,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${txn.type == "credit" ? "+" : ""}${CurrencyUtils.formatPaise(txn.type == "debit" ? -txn.amountPaise : txn.amountPaise, showDecimals: txn.amountPaise % 100 != 0)}',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: txn.type == 'credit'
                                        ? c.onPrimaryContainer
                                        : c.onSurface,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (widget.addAction != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: widget.addAction,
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
