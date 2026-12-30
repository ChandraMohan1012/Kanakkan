import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../core/utils/transaction_semantics.dart';
import '../../core/widgets/skeleton_widgets.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';
import '../transactions/tag_transaction_sheet.dart';

// Normalise once per ledger emission rather than on every search keystroke.
final _searchText = Provider<Map<String, String>>((ref) {
  final rows = ref.watch(allTransactionsProvider).asData?.value ?? const [];
  return {
    for (final t in rows)
      t.id: (isOwnMove(t) ? transferLabel(t) : t.payee).toLowerCase(),
  };
});

class SpendsScreen extends ConsumerStatefulWidget {
  const SpendsScreen({super.key});

  @override
  ConsumerState<SpendsScreen> createState() => _SpendsScreenState();
}

class _SpendsScreenState extends ConsumerState<SpendsScreen> {
  final _searchController = TextEditingController();
  String _filter = 'all';
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final txnsAsync = ref.watch(allTransactionsProvider);
    final rawTransactions = txnsAsync.asData?.value ?? const [];
    final transactions = rawTransactions
        .where((t) => !isTransactionBalanceAdjustment(t))
        .toList();
    final dateFmt = DateFormat('dd MMM, hh:mm a');

    final search = ref.watch(_searchText);
    final needle = _query.toLowerCase();
    final drafts = ref.watch(draftsProvider);
    final filtered = transactions.where((t) {
      if (drafts.containsKey('entry:${t.id}')) return false;
      if (_query.isNotEmpty && !(search[t.id] ?? '').contains(needle)) {
        return false;
      }
      if (isOwnMove(t)) {
        return (_filter == 'all' || _filter == 'transfers') &&
            t.type == 'debit';
      }
      if (_filter == 'transfers') return false;
      switch (_filter) {
        case 'need':
          return t.type == 'debit' && t.bucket == 'need';
        case 'want':
          return t.type == 'debit' && t.bucket == 'want';
        case 'saving':
          return t.type == 'debit' && t.bucket == 'saving';
        case 'untagged':
          return t.type == 'debit' && t.bucket == null;
        case 'income':
          return t.type == 'credit';
        default:
          return true;
      }
    }).toList();

    final filteredTotalPaise = filtered.fold<int>(0, (sum, t) {
      if (isOwnMove(t)) {
        return _filter == 'transfers' ? sum + t.amountPaise : sum;
      }
      if (_filter == 'income') return sum + t.amountPaise;
      return t.type == 'debit' ? sum + t.amountPaise : sum;
    });

    return Scaffold(
      appBar: AppBar(title: const Text('Spends Ledger')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search payee...',
                prefixIcon: const SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: AppIcon(HugeIcons.strokeRoundedSearch01, size: 20),
                  ),
                ),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const AppIcon(
                          HugeIcons.strokeRoundedCancel01,
                          size: 20,
                        ),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final (i, item) in const [
                  ('all', 'All'),
                  ('need', 'Need'),
                  ('want', 'Want'),
                  ('saving', 'Saving'),
                  ('untagged', 'Untagged'),
                  ('income', 'Income'),
                  ('transfers', 'Transfers'),
                ].indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text(item.$2, maxLines: 1, softWrap: false),
                    selected: _filter == item.$1,
                    onSelected: (_) => setState(() => _filter = item.$1),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${_filter == 'all' ? '' : '${_filter[0].toUpperCase()}${_filter.substring(1)} • '}${filtered.length} entr${filtered.length == 1 ? 'y' : 'ies'}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  'Total: ${CurrencyUtils.formatPaise(filteredTotalPaise, showDecimals: true)}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const PendingRows('entry:'),
          Expanded(
            child: (txnsAsync.isLoading && !txnsAsync.hasValue)
                ? const ListSkeletonScreen()
                : filtered.isEmpty
                ? Center(
                    child: Text(
                      'No matching transactions.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final txn = filtered[index];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          // Keep the final payee beside the floating Add button.
                          contentPadding: index == filtered.length - 1
                              ? const EdgeInsetsDirectional.only(start: 64, end: 16)
                              : null,
                          onTap: () => TagTransactionSheet.show(context, txn),
                          title: Text(
                            isOwnMove(txn) ? transferLabel(txn) : txn.payee,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${isOwnMove(txn)
                                ? 'TRANSFER'
                                : txn.type == 'credit'
                                ? 'INCOME'
                                : (txn.bucket ?? 'UNTAGGED').toUpperCase()} • ${dateFmt.format(txn.timestamp)}',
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
                                  ? Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer
                                  : theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
