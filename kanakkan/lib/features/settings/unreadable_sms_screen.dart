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
                              sms.sender,
                              style: const TextStyle(fontWeight: FontWeight.w700),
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
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => ref
                                  .read(ledgerDaoProvider)
                                  .updateUnreadableSmsStatus(sms.id, 'ignored'),
                              child: const Text('Dismiss'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: () async {
                                await AddTransactionSheet.show(context);
                                await ref
                                    .read(ledgerDaoProvider)
                                    .updateUnreadableSmsStatus(
                                        sms.id, 'resolved');
                              },
                              child: const Text('Log Manually'),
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
