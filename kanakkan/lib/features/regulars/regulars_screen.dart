import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../providers/ledger_providers.dart';
import '../transactions/tag_transaction_sheet.dart';

class RegularsScreen extends ConsumerWidget {
  const RegularsScreen({super.key});

  Future<void> _showAddBillDialog(BuildContext context, WidgetRef ref) async {
    final titleCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    String cadence = 'monthly';
    DateTime dueDate = DateTime.now().add(const Duration(days: 7));

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Regular Bill'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Bill Title',
                  hintText: 'e.g., Rent, Wi-Fi, Netflix',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: amountCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Expected Amount',
                  prefixText: '₹ ',
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: cadence,
                decoration: const InputDecoration(labelText: 'Frequency'),
                items: const [
                  DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
                  DropdownMenuItem(value: 'monthly', child: Text('Monthly')),
                  DropdownMenuItem(value: 'yearly', child: Text('Yearly')),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => cadence = v);
                },
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Due: ${DateFormat('dd MMM').format(dueDate)}'),
                  TextButton(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: dueDate,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) {
                        setDialogState(() => dueDate = picked);
                      }
                    },
                    child: const Text('Pick Date'),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      final title = titleCtrl.text.trim();
      final amountPaise = CurrencyUtils.parseRupeesToPaise(amountCtrl.text);
      if (title.isNotEmpty && amountPaise > 0) {
        await ref.read(ledgerDaoProvider).addRecurringBill(
              title: title,
              expectedAmountPaise: amountPaise,
              cadence: cadence,
              nextDueDate: dueDate,
            );
      }
    }

    titleCtrl.dispose();
    amountCtrl.dispose();
  }

  Future<void> _showPayeeHistorySheet(
    BuildContext context,
    String payeeName,
  ) async {
    final targetKey = payeeName.trim().toLowerCase();
    final dateFmt = DateFormat('dd MMM, hh:mm a');

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Consumer(
        builder: (ctx, sheetRef, _) {
          final theme = Theme.of(ctx);
          final scheme = theme.colorScheme;
          final allTxns =
              sheetRef.watch(allTransactionsProvider).asData?.value ?? const [];
          final accounts =
              sheetRef.watch(accountsProvider).asData?.value ?? const [];
          final accountNames = {for (final a in accounts) a.id: a.name};

          final matching = allTxns
              .where(
                (t) =>
                    !t.isDeleted &&
                    t.type == 'debit' &&
                    t.bucket != 'friend' &&
                    t.payee.trim().toLowerCase() == targetKey,
              )
              .toList()
            ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

          final totalPaise =
              matching.fold<int>(0, (sum, t) => sum + t.amountPaise);
          final avgPaise =
              matching.isEmpty ? 0 : totalPaise ~/ matching.length;

          // Group by account (how the user paid)
          final Map<String, ({int count, int totalPaise})> byAccount = {};
          for (final t in matching) {
            final accName = accountNames[t.accountId] ?? 'Account';
            final prev = byAccount[accName];
            byAccount[accName] = (
              count: (prev?.count ?? 0) + 1,
              totalPaise: (prev?.totalPaise ?? 0) + t.amountPaise,
            );
          }

          return DraggableScrollableSheet(
            initialChildSize: 0.65,
            minChildSize: 0.4,
            maxChildSize: 0.9,
            expand: false,
            builder: (_, scrollController) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          payeeName,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        CurrencyUtils.formatPaise(
                          totalPaise,
                          showDecimals: true,
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${matching.length} payment${matching.length == 1 ? '' : 's'} • Avg ${CurrencyUtils.formatPaise(avgPaise)} / visit',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (byAccount.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final entry in byAccount.entries)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '${entry.key}: ${entry.value.count}x (${CurrencyUtils.formatPaise(entry.value.totalPaise)})',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  const SizedBox(height: 8),
                  Expanded(
                    child: matching.isEmpty
                        ? Center(
                            child: Text(
                              'No payments found.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : ListView.separated(
                            controller: scrollController,
                            itemCount: matching.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (_, index) {
                              final txn = matching[index];
                              final accName =
                                  accountNames[txn.accountId] ?? 'Account';
                              final sourceLabel = switch (txn.source) {
                                'gpay' => 'GPay',
                                'sms' => 'SMS',
                                _ => 'Manual',
                              };
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                onTap: () => TagTransactionSheet.show(ctx, txn),
                                title: Text(
                                  dateFmt.format(txn.timestamp),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text('$accName • $sourceLabel'),
                                trailing: Text(
                                  CurrencyUtils.formatPaise(
                                    -txn.amountPaise,
                                    showDecimals: true,
                                  ),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final bills = ref.watch(recurringBillsProvider).asData?.value ?? const [];
    final habits = ref.watch(frequentHabitsProvider);
    final fmt = DateFormat('dd MMM yyyy');

    final monthlyTotalPaise = bills.fold<int>(0, (s, b) => s + b.expectedAmountPaise);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Regular Spends'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Planned Regular Bills',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        CurrencyUtils.formatPaise(monthlyTotalPaise),
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _showAddBillDialog(context, ref),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add Bill'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Fixed Bills & Subscriptions',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (bills.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('No regular bills added yet. Tap Add Bill above.'),
              ),
            )
          else
            ...bills.map(
              (bill) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(
                    bill.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '${bill.cadence.toUpperCase()} • Next due ${fmt.format(bill.nextDueDate)}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        CurrencyUtils.formatPaise(bill.expectedAmountPaise),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 20),
                        onPressed: () => ref
                            .read(ledgerDaoProvider)
                            .deleteRecurringBill(bill.id),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 20),
          Text(
            'Frequent Daily Habits (Auto-Detected)',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (habits.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Log 2 or more spends at the same payee (like Chai or Fuel) to see habit totals here.',
                ),
              ),
            )
          else
            ...habits.map(
              (h) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  onTap: () => _showPayeeHistorySheet(context, h.payee),
                  leading: CircleAvatar(
                    backgroundColor: theme.colorScheme.secondaryContainer,
                    child: Text('${h.count}x'),
                  ),
                  title: Text(
                    h.payee,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Avg ${CurrencyUtils.formatPaise(h.averagePaise)} per visit',
                  ),
                  trailing: Text(
                    CurrencyUtils.formatPaise(h.totalPaise),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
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
