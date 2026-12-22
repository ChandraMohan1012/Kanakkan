import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../data/local/app_database.dart';
import '../../data/remote/feature_usage_tracker.dart';
import '../../providers/ledger_providers.dart';

class TagTransactionSheet extends ConsumerStatefulWidget {
  final Transaction transaction;

  const TagTransactionSheet({super.key, required this.transaction});

  static Future<void> show(BuildContext context, Transaction transaction) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => TagTransactionSheet(transaction: transaction),
    );
  }

  @override
  ConsumerState<TagTransactionSheet> createState() =>
      _TagTransactionSheetState();
}

class _TagTransactionSheetState extends ConsumerState<TagTransactionSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _amountController;
  late String _type;
  bool get _canSwitch =>
      (_type == 'debit' || _type == 'credit') &&
      !(widget.transaction.note ?? '').startsWith('own-transfer:');
  late String _bucket;
  late String _accountId;
  String? _categoryId;
  String? _amountError;
  bool _rememberRule = false;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    FeatureUsageTracker.instance.record('tag_sheet');
    _nameController = TextEditingController(text: widget.transaction.payee);
    final paise = widget.transaction.amountPaise;
    _amountController = TextEditingController(
      text: paise % 100 == 0
          ? (paise ~/ 100).toString()
          : '${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}',
    );
    _type = widget.transaction.type;
    _bucket = _type == 'credit' ? 'income' : widget.transaction.bucket ?? 'need';
    _accountId = widget.transaction.accountId;
    _categoryId = widget.transaction.categoryId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _saveTag() async {
    if (_isBusy) return;
    final raw = _amountController.text.trim();
    final parts = raw.split('.');
    final parsedPaise = RegExp(r'^\d+(?:\.\d{1,2})?
      setState(() {
        _amountError = 'Enter a positive amount with up to 2 decimal places';
      });
      return;
    }

    setState(() {
      _amountError = null;
      _isBusy = true;
    });
    try {
      final displayName = _nameController.text.trim().isEmpty
          ? widget.transaction.payee
          : _nameController.text.trim();
      final ruleKey = (widget.transaction.upiVpa?.isNotEmpty ?? false)
          ? widget.transaction.upiVpa!
          : widget.transaction.payee;

      await ref
          .read(ledgerDaoProvider)
          .updateTransactionTag(
            transactionId: widget.transaction.id,
            type: _type,
            bucket: _bucket,
            categoryId: _categoryId,
            payeeName: displayName,
            rulePattern: widget.transaction.upiVpa?.trim().isNotEmpty == true
                ? ruleKey
                : displayName,
            savePayeeRule: _type == 'debit' && _rememberRule,
            accountId: _accountId,
            amountPaise: parsedPaise,
          );
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() => _amountError = 'Could not save changes. Please retry.');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _deleteTxn() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Transaction?'),
        content: Text(
          widget.transaction.source == 'sms' ||
                  widget.transaction.source == 'upi_notif'
              ? 'This was auto-captured. Removing the entry without changing your bank balance is usually safest.'
              : 'Choose whether to also reverse this amount back into your account balance.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('only'),
            child: const Text('Remove entry only'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('refund'),
            child: const Text('Delete & adjust balance'),
          ),
        ],
      ),
    );
    if (choice == null) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .softDeleteTransaction(
            widget.transaction.id,
            reverseBalance: choice == 'refund',
          );
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _mergeWithExisting() async {
    FeatureUsageTracker.instance.record('merge_txn');
    final allTxns = ref.read(allTransactionsProvider).asData?.value ?? const [];
    final candidates =
        allTxns
            .where(
              (t) =>
                  t.id != widget.transaction.id &&
                  t.type == widget.transaction.type,
            )
            .toList()
          ..sort((a, b) {
            final aMatch = a.amountPaise == widget.transaction.amountPaise
                ? 0
                : 1;
            final bMatch = b.amountPaise == widget.transaction.amountPaise
                ? 0
                : 1;
            if (aMatch != bMatch) return aMatch.compareTo(bMatch);
            return b.timestamp.compareTo(a.timestamp);
          });

    if (candidates.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No other matching transactions to merge with.'),
          ),
        );
      }
      return;
    }

    final fmt = DateFormat('dd MMM, hh:mm a');
    final chosen = await showDialog<Transaction>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Merge with Existing'),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: ListView.builder(
            itemCount: candidates.length,
            itemBuilder: (_, index) {
              final c = candidates[index];
              final sameAmount =
                  c.amountPaise == widget.transaction.amountPaise;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  c.payee,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${fmt.format(c.timestamp)}${sameAmount ? ' • Exact match' : ''}',
                ),
                trailing: Text(
                  CurrencyUtils.formatPaise(c.amountPaise, showDecimals: true),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => Navigator.of(ctx).pop(c),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (chosen == null) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .mergeDuplicateTransaction(
            duplicateTxnId: widget.transaction.id,
            targetTxnId: chosen.id,
          );
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          SnackBar(content: Text('Merged into "${chosen.payee}"')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _openGroupSplitDialog() async {
    FeatureUsageTracker.instance.record('group_split');
    final allTxns = ref.read(allTransactionsProvider).asData?.value ?? const [];
    final accounts = ref.read(accountsProvider).asData?.value ?? const [];
    final creditCandidates =
        allTxns
            .where((t) => t.id != widget.transaction.id && t.type == 'credit')
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    final selectedIds = <String>{};
    final cashCtrl = TextEditingController();
    String? cashAccountId;
    for (final a in accounts) {
      if (a.isCash) {
        cashAccountId = a.id;
        break;
      }
    }
    cashAccountId ??= accounts.isNotEmpty ? accounts.first.id : null;

    final fmt = DateFormat('dd MMM, hh:mm a');
    final applied = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          int creditSum = 0;
          for (final c in creditCandidates) {
            if (selectedIds.contains(c.id)) creditSum += c.amountPaise;
          }
          final cashPaise = CurrencyUtils.parseRupeesToPaise(cashCtrl.text);
          final netPaise =
              (widget.transaction.amountPaise - creditSum - cashPaise).clamp(
                0,
                widget.transaction.amountPaise,
              );

          return AlertDialog(
            title: const Text('Friend Paid Back / Split'),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Original: ${CurrencyUtils.formatPaise(widget.transaction.amountPaise, showDecimals: true)}  →  Your Share: ${CurrencyUtils.formatPaise(netPaise, showDecimals: true)}',
                      style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: cashCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Cash received from friends (optional)',
                        hintText: '0',
                        prefixText: '₹ ',
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    if (_canSwitch) ...[
              const SizedBox(height: 12),
              Text('Transaction type', style: theme.textTheme.labelLarge),
              Wrap(
                spacing: 8,
                children: [
                  for (final kind in ['debit', 'credit'])
                    ChoiceChip(
                      label: Text(
                        kind == 'debit' ? 'Debit (Spend)' : 'Credit (Income)',
                      ),
                      selected: _type == kind,
                      onSelected: _isBusy ? null : (selected) {
                        if (!selected || kind == _type) return;
                        setState(() {
                          _type = kind;
                          _bucket = kind == 'credit' ? 'income' : 'need';
                          _categoryId = null;
                          _rememberRule = false;
                        });
                      },
                    ),
                ],
              ),
            ],
            if (accounts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: cashAccountId,
                        decoration: const InputDecoration(
                          labelText: 'Add cash to account',
                        ),
                        items: [
                          for (final a in accounts)
                            DropdownMenuItem(value: a.id, child: Text(a.name)),
                        ],
                        onChanged: (v) =>
                            setDialogState(() => cashAccountId = v),
                      ),
                    ],
                    if (creditCandidates.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        'Or select GPay / Bank returns:',
                        style: Theme.of(ctx).textTheme.labelMedium,
                      ),
                      const SizedBox(height: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 200),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: creditCandidates.length,
                          itemBuilder: (_, index) {
                            final c = creditCandidates[index];
                            final checked = selectedIds.contains(c.id);
                            return CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: checked,
                              title: Text(c.payee),
                              subtitle: Text(fmt.format(c.timestamp)),
                              secondary: Text(
                                CurrencyUtils.formatPaise(
                                  c.amountPaise,
                                  showDecimals: true,
                                ),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onChanged: (v) {
                                setDialogState(() {
                                  if (v == true) {
                                    selectedIds.add(c.id);
                                  } else {
                                    selectedIds.remove(c.id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: (selectedIds.isEmpty && cashPaise <= 0)
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                child: const Text('Apply Split'),
              ),
            ],
          );
        },
      ),
    );

    final cashPaise = CurrencyUtils.parseRupeesToPaise(cashCtrl.text);
    cashCtrl.dispose();

    if (applied != true) return;
    if (selectedIds.isEmpty && cashPaise <= 0) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .applyGroupSplit(
            spendTxnId: widget.transaction.id,
            creditTxnIds: selectedIds.toList(),
            cashAmountPaise: cashPaise,
            cashAccountId: cashAccountId,
          );
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          const SnackBar(content: Text('Updated your net share!')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final categories = ref.watch(categoriesProvider).asData?.value ?? const [];
    final filteredCategories = _type == 'credit'
        ? categories.where((c) => c.bucket == 'income').toList()
        : categories.where((c) => c.bucket == _bucket).toList();
    final vpa = widget.transaction.upiVpa;

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.transaction.payee,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        CurrencyUtils.formatPaise(
                          widget.transaction.amountPaise,
                          showDecimals: true,
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (vpa != null && vpa.isNotEmpty)
                        Text(
                          'UPI ID: $vpa',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isBusy ? null : _deleteTxn,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: theme.colorScheme.error,
                  ),
                  tooltip: 'Delete transaction',
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Label / Display Name',
                hintText: 'e.g., Bus, Chai, Rent',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amountController,
              enabled: !_isBusy,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: 'Amount',
                prefixText: '₹ ',
                errorText: _amountError,
              ),
              onChanged: (_) {
                if (_amountError != null) {
                  setState(() => _amountError = null);
                }
              },
            ),
            if (accounts.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: accounts.any((a) => a.id == _accountId)
                    ? _accountId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Account / Payment Type',
                ),
                items: [
                  for (final a in accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: _isBusy
                    ? null
                    : (val) {
                        if (val != null) setState(() => _accountId = val);
                      },
              ),
            ],
            if (_type == 'debit') ...[
              const SizedBox(height: 14),
              Text('Classify as', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final (key, label) in const [
                    ('need', 'Need'),
                    ('want', 'Want'),
                    ('saving', 'Saving'),
                    ('friend', 'Friend'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _bucket == key,
                      onSelected: (_) {
                        setState(() {
                          _bucket = key;
                          _categoryId = null;
                        });
                      },
                    ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 14),
              Text('Income Category', style: theme.textTheme.labelLarge),
            ],
            if (filteredCategories.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: filteredCategories
                    .map(
                      (cat) => FilterChip(
                        label: Text(cat.name),
                        selected: _categoryId == cat.id,
                        onSelected: (selected) {
                          setState(() {
                            _categoryId = selected ? cat.id : null;
                          });
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
            if (_type == 'debit')
              CheckboxListTile(
                value: _rememberRule,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  vpa != null && vpa.isNotEmpty
                      ? 'Remember category for UPI ID "$vpa"'
                      : 'Remember category for the saved name',
                ),
                onChanged: (val) => setState(() => _rememberRule = val ?? false),
              ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: _isBusy ? null : _saveTag,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Save Changes'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _isBusy ? null : _mergeWithExisting,
              icon: const Icon(Icons.merge_type_rounded, size: 18),
              label: const Text('Merge with Existing Transaction'),
            ),
            if (widget.transaction.type == 'debit') ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _openGroupSplitDialog,
                icon: const Icon(Icons.call_split_rounded, size: 18),
                label: const Text('Friend Paid Back / Split'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
).hasMatch(raw)
        ? int.tryParse(parts.first + (parts.length == 1
            ? '00'
            : parts.last.padRight(2, '0')))
        : null;
    if (parsedPaise == null || parsedPaise <= 0) {
      setState(() {
        _amountError = 'Enter an amount greater than ₹0';
      });
      return;
    }

    setState(() {
      _amountError = null;
      _isBusy = true;
    });
    try {
      final displayName = _nameController.text.trim().isEmpty
          ? widget.transaction.payee
          : _nameController.text.trim();
      final ruleKey = (widget.transaction.upiVpa?.isNotEmpty ?? false)
          ? widget.transaction.upiVpa!
          : widget.transaction.payee;

      await ref
          .read(ledgerDaoProvider)
          .updateTransactionTag(
            transactionId: widget.transaction.id,
            bucket: _bucket,
            categoryId: _categoryId,
            payeeName: displayName,
            rulePattern: widget.transaction.upiVpa?.trim().isNotEmpty == true
                ? ruleKey
                : displayName,
            savePayeeRule: _rememberRule,
            accountId: _accountId,
            amountPaise: parsedPaise,
          );
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _deleteTxn() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Transaction?'),
        content: Text(
          widget.transaction.source == 'sms' ||
                  widget.transaction.source == 'upi_notif'
              ? 'This was auto-captured. Removing the entry without changing your bank balance is usually safest.'
              : 'Choose whether to also reverse this amount back into your account balance.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('only'),
            child: const Text('Remove entry only'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('refund'),
            child: const Text('Delete & adjust balance'),
          ),
        ],
      ),
    );
    if (choice == null) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .softDeleteTransaction(
            widget.transaction.id,
            reverseBalance: choice == 'refund',
          );
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _mergeWithExisting() async {
    FeatureUsageTracker.instance.record('merge_txn');
    final allTxns = ref.read(allTransactionsProvider).asData?.value ?? const [];
    final candidates =
        allTxns
            .where(
              (t) =>
                  t.id != widget.transaction.id &&
                  t.type == widget.transaction.type,
            )
            .toList()
          ..sort((a, b) {
            final aMatch = a.amountPaise == widget.transaction.amountPaise
                ? 0
                : 1;
            final bMatch = b.amountPaise == widget.transaction.amountPaise
                ? 0
                : 1;
            if (aMatch != bMatch) return aMatch.compareTo(bMatch);
            return b.timestamp.compareTo(a.timestamp);
          });

    if (candidates.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No other matching transactions to merge with.'),
          ),
        );
      }
      return;
    }

    final fmt = DateFormat('dd MMM, hh:mm a');
    final chosen = await showDialog<Transaction>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Merge with Existing'),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: ListView.builder(
            itemCount: candidates.length,
            itemBuilder: (_, index) {
              final c = candidates[index];
              final sameAmount =
                  c.amountPaise == widget.transaction.amountPaise;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  c.payee,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${fmt.format(c.timestamp)}${sameAmount ? ' • Exact match' : ''}',
                ),
                trailing: Text(
                  CurrencyUtils.formatPaise(c.amountPaise, showDecimals: true),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => Navigator.of(ctx).pop(c),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (chosen == null) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .mergeDuplicateTransaction(
            duplicateTxnId: widget.transaction.id,
            targetTxnId: chosen.id,
          );
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          SnackBar(content: Text('Merged into "${chosen.payee}"')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _openGroupSplitDialog() async {
    FeatureUsageTracker.instance.record('group_split');
    final allTxns = ref.read(allTransactionsProvider).asData?.value ?? const [];
    final accounts = ref.read(accountsProvider).asData?.value ?? const [];
    final creditCandidates =
        allTxns
            .where((t) => t.id != widget.transaction.id && t.type == 'credit')
            .toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    final selectedIds = <String>{};
    final cashCtrl = TextEditingController();
    String? cashAccountId;
    for (final a in accounts) {
      if (a.isCash) {
        cashAccountId = a.id;
        break;
      }
    }
    cashAccountId ??= accounts.isNotEmpty ? accounts.first.id : null;

    final fmt = DateFormat('dd MMM, hh:mm a');
    final applied = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          int creditSum = 0;
          for (final c in creditCandidates) {
            if (selectedIds.contains(c.id)) creditSum += c.amountPaise;
          }
          final cashPaise = CurrencyUtils.parseRupeesToPaise(cashCtrl.text);
          final netPaise =
              (widget.transaction.amountPaise - creditSum - cashPaise).clamp(
                0,
                widget.transaction.amountPaise,
              );

          return AlertDialog(
            title: const Text('Friend Paid Back / Split'),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Original: ${CurrencyUtils.formatPaise(widget.transaction.amountPaise, showDecimals: true)}  →  Your Share: ${CurrencyUtils.formatPaise(netPaise, showDecimals: true)}',
                      style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: cashCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Cash received from friends (optional)',
                        hintText: '0',
                        prefixText: '₹ ',
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    if (accounts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: cashAccountId,
                        decoration: const InputDecoration(
                          labelText: 'Add cash to account',
                        ),
                        items: [
                          for (final a in accounts)
                            DropdownMenuItem(value: a.id, child: Text(a.name)),
                        ],
                        onChanged: (v) =>
                            setDialogState(() => cashAccountId = v),
                      ),
                    ],
                    if (creditCandidates.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        'Or select GPay / Bank returns:',
                        style: Theme.of(ctx).textTheme.labelMedium,
                      ),
                      const SizedBox(height: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 200),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: creditCandidates.length,
                          itemBuilder: (_, index) {
                            final c = creditCandidates[index];
                            final checked = selectedIds.contains(c.id);
                            return CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: checked,
                              title: Text(c.payee),
                              subtitle: Text(fmt.format(c.timestamp)),
                              secondary: Text(
                                CurrencyUtils.formatPaise(
                                  c.amountPaise,
                                  showDecimals: true,
                                ),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onChanged: (v) {
                                setDialogState(() {
                                  if (v == true) {
                                    selectedIds.add(c.id);
                                  } else {
                                    selectedIds.remove(c.id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: (selectedIds.isEmpty && cashPaise <= 0)
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                child: const Text('Apply Split'),
              ),
            ],
          );
        },
      ),
    );

    final cashPaise = CurrencyUtils.parseRupeesToPaise(cashCtrl.text);
    cashCtrl.dispose();

    if (applied != true) return;
    if (selectedIds.isEmpty && cashPaise <= 0) return;

    setState(() => _isBusy = true);
    try {
      await ref
          .read(ledgerDaoProvider)
          .applyGroupSplit(
            spendTxnId: widget.transaction.id,
            creditTxnIds: selectedIds.toList(),
            cashAmountPaise: cashPaise,
            cashAccountId: cashAccountId,
          );
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          const SnackBar(content: Text('Updated your net share!')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final categories = ref.watch(categoriesProvider).asData?.value ?? const [];
    final filteredCategories = widget.transaction.type == 'credit'
        ? categories.where((c) => c.bucket == 'income').toList()
        : categories.where((c) => c.bucket == _bucket).toList();
    final vpa = widget.transaction.upiVpa;

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.transaction.payee,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        CurrencyUtils.formatPaise(
                          widget.transaction.amountPaise,
                          showDecimals: true,
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (vpa != null && vpa.isNotEmpty)
                        Text(
                          'UPI ID: $vpa',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isBusy ? null : _deleteTxn,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: theme.colorScheme.error,
                  ),
                  tooltip: 'Delete transaction',
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Label / Display Name',
                hintText: 'e.g., Bus, Chai, Rent',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amountController,
              enabled: !_isBusy,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: 'Amount',
                prefixText: '₹ ',
                errorText: _amountError,
              ),
              onChanged: (_) {
                if (_amountError != null) {
                  setState(() => _amountError = null);
                }
              },
            ),
            if (accounts.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: accounts.any((a) => a.id == _accountId)
                    ? _accountId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Account / Payment Type',
                ),
                items: [
                  for (final a in accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: _isBusy
                    ? null
                    : (val) {
                        if (val != null) setState(() => _accountId = val);
                      },
              ),
            ],
            if (widget.transaction.type == 'debit') ...[
              const SizedBox(height: 14),
              Text('Classify as', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final (key, label) in const [
                    ('need', 'Need'),
                    ('want', 'Want'),
                    ('saving', 'Saving'),
                    ('friend', 'Friend'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _bucket == key,
                      onSelected: (_) {
                        setState(() {
                          _bucket = key;
                          _categoryId = null;
                        });
                      },
                    ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 14),
              Text('Income Category', style: theme.textTheme.labelLarge),
            ],
            if (filteredCategories.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: filteredCategories
                    .map(
                      (cat) => FilterChip(
                        label: Text(cat.name),
                        selected: _categoryId == cat.id,
                        onSelected: (selected) {
                          setState(() {
                            _categoryId = selected ? cat.id : null;
                          });
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
            CheckboxListTile(
              value: _rememberRule,
              contentPadding: EdgeInsets.zero,
              title: Text(
                vpa != null && vpa.isNotEmpty
                    ? 'Remember category for UPI ID "$vpa"'
                    : 'Remember category for the saved name',
              ),
              onChanged: (val) => setState(() => _rememberRule = val ?? false),
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: _isBusy ? null : _saveTag,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Save Changes'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _isBusy ? null : _mergeWithExisting,
              icon: const Icon(Icons.merge_type_rounded, size: 18),
              label: const Text('Merge with Existing Transaction'),
            ),
            if (widget.transaction.type == 'debit') ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _openGroupSplitDialog,
                icon: const Icon(Icons.call_split_rounded, size: 18),
                label: const Text('Friend Paid Back / Split'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
