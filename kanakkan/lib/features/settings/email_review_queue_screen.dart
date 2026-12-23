import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../data/local/app_database.dart';
import '../../data/local/daos/ledger_dao.dart';
import '../../email/bank_email_parser.dart';
import '../../providers/ledger_providers.dart';

class EmailReviewQueueScreen extends ConsumerWidget {
  const EmailReviewQueueScreen({super.key, required this.ownerScope});

  final String ownerScope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final itemsAsync = ref.watch(pendingEmailReviewItemsProvider(ownerScope));
    final settings = ref.watch(userSettingsProvider).asData?.value;
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final bankAccounts = accounts
        .where((a) => !a.isCash && a.isActive && !a.isDeleted)
        .toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Email Review Queue')),
      body: itemsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error loading review queue: $e')),
        data: (items) {
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No emails pending review.\nUnverified senders or unmatched accounts appear here.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = items[index];
              final isVerifiedDomain =
                  BankEmailParser.matchVerifiedBankByFrom(item.senderDomain) !=
                  null;

              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${item.bankName} • ${CurrencyUtils.formatPaise(item.amountPaise, showDecimals: true)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          Text(
                            item.type.toUpperCase(),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: item.type == 'credit'
                                  ? Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer
                                  : Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'From: ${item.senderDomain} • A/c: ${item.last4 ?? 'Unknown'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        'Payee: ${item.payee ?? 'Unknown'} • ${DateFormat('dd MMM, hh:mm a').format(item.transactionTimestamp)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Reason: ${item.reason}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            onPressed: () => ref
                                .read(ledgerDaoProvider)
                                .dismissEmailReviewItem(
                                  id: item.id,
                                  ownerScope: ownerScope,
                                ),
                            child: const Text('Dismiss'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: !isVerifiedDomain || bankAccounts.isEmpty
                                ? null
                                : () => _approveWithAccountPicker(
                                    context,
                                    ref,
                                    item,
                                    bankAccounts,
                                    settings?.trackingStartAt,
                                  ),
                            child: const Text('Approve'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _approveWithAccountPicker(
    BuildContext context,
    WidgetRef ref,
    EmailReviewItem item,
    List<Account> bankAccounts,
    DateTime? trackingStartAt,
  ) async {
    Account? selected = bankAccounts.first;
    final confirmed = await showDialog<Account>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Confirm Bank Account'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Select the matching linked bank account to validate and import:',
              ),
              const SizedBox(height: 12),
              for (final a in bankAccounts)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: AppIcon(
                    selected?.id == a.id
                        ? HugeIcons.strokeRoundedRadioButton
                        : HugeIcons.strokeRoundedCircle,
                  ),
                  title: Text(a.name),
                  subtitle: Text('A/c ••${a.last4 ?? 'Missing'}'),
                  onTap: () => setState(() => selected = a),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(selected),
              child: const Text('Validate & Import'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == null || !context.mounted) return;
    final outcome = await ref
        .read(ledgerDaoProvider)
        .approveEmailReviewItem(
          id: item.id,
          ownerScope: ownerScope,
          overrideBankName: confirmed.name,
          overrideLast4: confirmed.last4,
          minTrackingAt: trackingStartAt,
        );
    if (!context.mounted) return;
    final msg = switch (outcome) {
      EmailRecordOutcome.inserted => 'Transaction validated and imported.',
      EmailRecordOutcome.deduplicated =>
        'Matched existing transaction (deduplicated).',
      EmailRecordOutcome.beforeCutoff =>
        'Rejected: transaction is older than tracking start.',
      EmailRecordOutcome.review =>
        'Still rejected: bank name or 4-digit suffix does not match.',
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}
