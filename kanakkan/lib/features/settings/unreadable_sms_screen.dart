import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/ledger_providers.dart';
import '../transactions/add_transaction_sheet.dart';

class UnreadableSmsScreen extends ConsumerWidget {
  const UnreadableSmsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final items =
        ref.watch(pendingUnreadableSmsProvider).asData?.value ?? const [];
    final allTxns =
        ref.watch(allTransactionsProvider).asData?.value ?? const [];
    final fmt = DateFormat('dd MMM, hh:mm a');

    return Scaffold(
      appBar: AppBar(title: const Text('Unrecognized SMS')),
      body: items.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'All bank SMS messages were recognized or reviewed.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final sms = items[index];
                final isReview =
                    sms.id.startsWith('review-') &&
                    sms.sender.startsWith('REVIEW-');
                final accounts =
                    ref.watch(accountsProvider).asData?.value ?? const [];
                final parts = sms.body.split(' | ');
                final revType = parts.isNotEmpty ? parts[0].trim() : 'debit';
                final revPaise = parts.length > 1
                    ? int.tryParse(
                            parts[1].replaceAll(RegExp(r'[^0-9]'), ''),
                          ) ??
                          0
                    : 0;
                final revPayee = parts.length > 2
                    ? parts.sublist(2).join(' | ').trim()
                    : 'Unknown';
                final alreadyRecorded =
                    isReview &&
                    revPaise > 0 &&
                    allTxns.any(
                      (t) =>
                          !t.isDeleted &&
                          t.type == revType &&
                          t.amountPaise == revPaise &&
                          t.timestamp
                                  .difference(sms.receivedAt)
                                  .abs() <=
                              const Duration(minutes: 5),
                    );
                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              isReview ? 'Possible duplicate' : sms.sender,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              fmt.format(sms.receivedAt),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(sms.body),
                        const SizedBox(height: 12),
                        if (alreadyRecorded)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Already recorded in ledger',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.green.shade700,
                                ),
                              ),
                              FilledButton.tonal(
                                onPressed: () => ref
                                    .read(ledgerDaoProvider)
                                    .resolveCapture(
                                      id: sms.id,
                                      keep: false,
                                      accountId: '',
                                      type: revType,
                                      amountPaise: revPaise,
                                      payee: revPayee,
                                    ),
                                child: const Text('Resolve'),
                              ),
                            ],
                          )
                        else
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                            TextButton(
                              onPressed: () {
                                final dao = ref.read(ledgerDaoProvider);
                                if (isReview) {
                                  dao.resolveCapture(
                                    id: sms.id,
                                    keep: false,
                                    accountId: '',
                                    type: revType,
                                    amountPaise: revPaise,
                                    payee: revPayee,
                                  );
                                } else {
                                  dao.updateUnreadableSmsStatus(
                                    sms.id,
                                    'ignored',
                                  );
                                }
                              },
                              child: const Text('Dismiss'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: () async {
                                final dao = ref.read(ledgerDaoProvider);
                                if (isReview) {
                                  if (accounts.isEmpty) return;
                                  var selectedId = accounts.first.id;
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => StatefulBuilder(
                                      builder: (ctx, setDlg) => AlertDialog(
                                        title: const Text('Record Payment?'),
                                        content:
                                            DropdownButtonFormField<String>(
                                              initialValue: selectedId,
                                              decoration: const InputDecoration(
                                                labelText: 'Account',
                                              ),
                                              items: [
                                                for (final a in accounts)
                                                  DropdownMenuItem(
                                                    value: a.id,
                                                    child: Text(a.name),
                                                  ),
                                              ],
                                              onChanged: (v) {
                                                if (v != null) {
                                                  setDlg(() => selectedId = v);
                                                }
                                              },
                                            ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.of(ctx).pop(false),
                                            child: const Text('Cancel'),
                                          ),
                                          FilledButton(
                                            onPressed: () =>
                                                Navigator.of(ctx).pop(true),
                                            child: const Text('Keep'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                  if (confirmed == true) {
                                    await dao.resolveCapture(
                                      id: sms.id,
                                      keep: true,
                                      accountId: selectedId,
                                      type: revType,
                                      amountPaise: revPaise,
                                      payee: revPayee,
                                    );
                                  }
                                } else {
                                  await AddTransactionSheet.show(context);
                                  await dao.updateUnreadableSmsStatus(
                                    sms.id,
                                    'resolved',
                                  );
                                }
                              },
                              child: Text(isReview ? 'Keep' : 'Log Manually'),
                            ),
                            ],
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
