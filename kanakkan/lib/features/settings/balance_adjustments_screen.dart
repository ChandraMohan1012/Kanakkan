import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../core/utils/transaction_semantics.dart';
import '../../providers/ledger_providers.dart';

class BalanceAdjustmentsScreen extends ConsumerWidget {
  const BalanceAdjustmentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final adjustmentsAsync = ref.watch(balanceAdjustmentsProvider);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final accountNames = {for (final a in accounts) a.id: a.name};
    final dateFmt = DateFormat('dd MMM yyyy, hh:mm a');

    return Scaffold(
      appBar: AppBar(title: const Text('Balance Adjustment History')),
      body: adjustmentsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error loading history: $e')),
        data: (items) {
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No automatic bank balance adjustments recorded.\nAdjustments are audit entries only and never count as spending.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final adj = items[index];
              final signedPaise = parseAdjustmentSignedPaise(adj.note);
              final isPositive = (signedPaise ?? 0) >= 0;
              final amountText = signedPaise != null
                  ? '${isPositive ? '+' : '-'}${CurrencyUtils.formatPaise(signedPaise.abs(), showDecimals: true)}'
                  : CurrencyUtils.formatPaise(
                      adj.amountPaise,
                      showDecimals: true,
                    );
              final accountName = accountNames[adj.accountId] ?? 'Bank Account';

              return Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(context)
                        .colorScheme
                        .secondaryContainer,
                    child: const AppIcon(
                      HugeIcons.strokeRoundedExchange01,
                      size: 20,
                    ),
                  ),
                  title: Text(
                    accountName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    '${dateFmt.format(adj.timestamp.toLocal())}\n${adj.note ?? 'Balance audit adjustment'}',
                  ),
                  isThreeLine: true,
                  trailing: Text(
                    amountText,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: isPositive
                          ? Theme.of(context).colorScheme.onPrimaryContainer
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
