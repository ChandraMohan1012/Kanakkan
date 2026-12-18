import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../data/local/app_database.dart' show Transaction;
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
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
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
        await ref
            .read(ledgerDaoProvider)
            .addRecurringBill(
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

  String _key(Transaction t) {
    final vpa = t.upiVpa?.trim().toLowerCase() ?? '';
    if (vpa.isNotEmpty) return 'upi:$vpa';
    final name = t.payee.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (const {
      '',
      'unknown',
      'unknown sender',
      'unknown recipient',
      'gpay',
      'google pay',
      'phonepe',
      'paytm',
      'upi',
      'bank',
    }.contains(name)) {
      return '';
    }
    return 'name:$name';
  }

  Map<String, List<Transaction>> _profiles(List<Transaction> txns) {
    final groups = <String, List<Transaction>>{};
    for (final t in txns) {
      if (t.isDeleted || (t.note ?? '').startsWith('own-transfer:')) continue;
      if (!{'credit', 'debit', 'transfer'}.contains(t.type)) continue;
      final key = _key(t);
      if (key.isEmpty) continue;
      (groups[key] ??= []).add(t);
    }
    for (final group in groups.values) {
      group.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    }
    return groups;
  }

  String _money(int n) => CurrencyUtils.formatPaise(n, showDecimals: true);
  int _sum(List<Transaction> rows, String type) => rows
      .where((t) => t.type == type)
      .fold<int>(0, (n, t) => n + t.amountPaise);

  Future<void> _showPayeeHistorySheet(BuildContext context, String key) async {
    var filter = 'All';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => StatefulBuilder(
        builder: (_, update) => Consumer(
          builder: (ctx, ref, _) {
            final state = ref.watch(allTransactionsProvider);
            if (state.hasError) {
              return const Center(child: Text('Could not load history'));
            }
            if (state.asData == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = _profiles(state.asData!.value)[key] ?? <Transaction>[];
            if (rows.isEmpty) {
              return const Center(child: Text('No matching entries'));
            }
            final sent = _sum(rows, 'debit'), received = _sum(rows, 'credit');
            final visible = rows
                .where(
                  (t) =>
                      filter == 'All' ||
                      (filter == 'Sent' && t.type == 'debit') ||
                      (filter == 'Received' && t.type == 'credit'),
                )
                .toList();
            return FractionallySizedBox(
              heightFactor: .8,
              child: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      rows.first.payee,
                      style: Theme.of(ctx).textTheme.titleLarge,
                    ),
                    Text(
                      key.startsWith('upi:')
                          ? key.substring(4)
                          : 'Grouped by name',
                    ),
                    Text(
                      'Sent ${_money(sent)}  ·  Received ${_money(received)}',
                    ),
                    Text(
                      'Net ${_money(received - sent)} (excluding transfers)',
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final label in ['All', 'Sent', 'Received'])
                          ChoiceChip(
                            label: Text(label),
                            selected: filter == label,
                            onSelected: (_) => update(() => filter = label),
                          ),
                      ],
                    ),
                    if (visible.isEmpty)
                      const Text('No entries for this filter'),
                    for (final t in visible)
                      ListTile(
                        title: Text(t.payee),
                        subtitle: Text(
                          DateFormat(
                            'dd MMM yyyy, hh:mm a',
                            'en_IN',
                          ).format(t.timestamp.toLocal()),
                        ),
                        trailing: Text(
                          '${t.type == "debit"
                              ? "−"
                              : t.type == "credit"
                              ? "+"
                              : "↔"}${_money(t.amountPaise)}',
                        ),
                        onTap: () => TagTransactionSheet.show(ctx, t),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final bills = ref.watch(recurringBillsProvider).asData?.value ?? const [];
    final history = ref.watch(allTransactionsProvider);
    final profiles =
        _profiles(history.asData?.value ?? const <Transaction>[]).entries
            .where((e) => e.value.length >= 2)
            .toList()
          ..sort(
            (a, b) =>
                b.value.first.timestamp.compareTo(a.value.first.timestamp),
          );
    final fmt = DateFormat('dd MMM yyyy');

    final monthlyTotalPaise = bills.fold<int>(
      0,
      (s, b) => s + b.expectedAmountPaise,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Regulars')),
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
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                        ),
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
            'Regular payments',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (history.hasError)
            const Text('Could not load regular payments')
          else if (history.asData == null)
            const LinearProgressIndicator()
          else if (profiles.isEmpty)
            const Text('Two or more entries create a profile.')
          else
            for (final group in profiles)
              Card(
                child: ListTile(
                  title: Text(group.value.first.payee),
                  subtitle: Text(
                    group.key.startsWith('upi:')
                        ? group.key.substring(4)
                        : 'Grouped by name',
                  ),
                  trailing: Text('${group.value.length} entries'),
                  onTap: () => _showPayeeHistorySheet(context, group.key),
                ),
              ),
        ],
      ),
    );
  }
}
