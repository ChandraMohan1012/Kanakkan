import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';

import '../../data/local/app_database.dart' show Category;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';
import '../../data/local/daos/ledger_dao.dart' show TransferAlert;

class AddTransactionSheet extends ConsumerStatefulWidget {
  const AddTransactionSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const AddTransactionSheet(),
    );
  }

  @override
  ConsumerState<AddTransactionSheet> createState() =>
      _AddTransactionSheetState();
}

enum _EntryKind { spend, income, transfer, salary, friend }

class _AddTransactionSheetState extends ConsumerState<AddTransactionSheet> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _payeeController = TextEditingController();
  final _noteController = TextEditingController();
  late final TextEditingController _dateController;
  late final TextEditingController _timeController;

  _EntryKind _kind = _EntryKind.spend;
  String? _selectedAccountId;
  String _selectedBucket = 'need';
  String? _selectedCategoryId;
  String? _destination;
  bool _savePayeeRule = true;
  String _friendDirection = 'lent';
  bool _isPreAppLoan = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _dateController = TextEditingController(text: _formatDate(now));
    _timeController = TextEditingController(text: _formatTime(now));
  }

  @override
  void dispose() {
    _amountController.dispose();
    _payeeController.dispose();
    _noteController.dispose();
    _dateController.dispose();
    _timeController.dispose();
    super.dispose();
  }

  String _formatDate(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$d/$m/${dt.year}';
  }

  String _clock(int hour, int minute) {
    final h = hour % 12 == 0 ? 12 : hour % 12;
    return "$h:${minute.toString().padLeft(2, '0')} ${hour < 12 ? 'AM' : 'PM'}";
  }

  String _formatTime(DateTime dt) => _clock(dt.hour, dt.minute);

  DateTime? _parseDate(String raw) {
    final match = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$')
        .firstMatch(raw.trim());
    if (match == null) return null;
    final day = int.tryParse(match.group(1)!);
    final month = int.tryParse(match.group(2)!);
    final year = int.tryParse(match.group(3)!);
    if (day == null || month == null || year == null) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }

  ({int hour, int minute})? _parseTime(String raw) {
    final clean = raw.trim().toUpperCase();
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?:\s*(AM|PM))?$')
        .firstMatch(clean);
    if (match == null) return null;
    var hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    final period = match.group(3);
    if (hour == null || minute == null || minute < 0 || minute > 59) {
      return null;
    }
    if (period != null) {
      if (hour < 1 || hour > 12) return null;
      if (period == 'AM' && hour == 12) hour = 0;
      if (period == 'PM' && hour != 12) hour += 12;
    } else if (hour < 0 || hour > 23) {
      return null;
    }
    return (hour: hour, minute: minute);
  }

  DateTime? _parseDateTime() {
    final d = _parseDate(_dateController.text);
    final t = _parseTime(_timeController.text);
    if (d == null || t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<void> _pickDate() async {
    final initial = _parseDate(_dateController.text) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null) {
      _dateController.text = _formatDate(picked);
    }
  }

  Future<void> _pickTime() async {
    final parsed = _parseTime(_timeController.text);
    final now = TimeOfDay.now();
    final picked = await showTimePicker(
      builder: (ctx, child) => Localizations.override(
        context: ctx,
        locale: const Locale('en', 'US'),
        child: MediaQuery(
          data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: false),
          child: child!,
        ),
      ),
      context: context,
      initialTime: parsed != null
          ? TimeOfDay(hour: parsed.hour, minute: parsed.minute)
          : now,
    );
    if (picked != null) {
      if (!mounted) return;
      _timeController.text = _clock(picked.hour, picked.minute);
    }
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final accounts = ref.read(accountsProvider).asData?.value ?? const [];
    if (accounts.isEmpty) return;

    final accountId = _selectedAccountId ?? accounts.first.id;
    final amountPaise = CurrencyUtils.parseRupeesToPaise(
      _amountController.text,
    );
    if (amountPaise <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter an amount greater than 0')),
      );
      return;
    }

    final txnTimestamp = _parseDateTime() ?? DateTime.now();

    setState(() => _isSaving = true);
    try {
      final dao = ref.read(ledgerDaoProvider);
      final activeCycle = ref.read(activeCycleProvider).asData?.value;

      if (_kind == _EntryKind.transfer) {
        final to = _destination;
        if (to == null || to == accountId) {
          throw StateError('Choose a different account');
        }
        final confirmed = <String>{};
        while (mounted) {
          try {
            await dao.moveOwnMoney(
              accountId,
              to,
              amountPaise,
              timestamp: txnTimestamp,
              person: _payeeController.text,
              memo: _noteController.text,
              confirmedAlerts: confirmed,
            );
            break;
          } on TransferAlert catch (match) {
            if (!mounted) return;
            final row = match.transaction;
            final reuse = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Use existing bank entry?'),
                content: Text(
                  '${row.payee} • ${row.type} • ${CurrencyUtils.formatPaise(row.amountPaise, showDecimals: true)}\n${row.timestamp.toLocal()}\nLink this entry without counting it twice?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Link entry'),
                  ),
                ],
              ),
            );
            if (reuse != true || !mounted) return;
            confirmed.add(row.id);
          }
        }
      } else {
        final name = _payeeController.text.trim();
        final note = _noteController.text;
        final label =
            '${name.isEmpty ? _kind.name : name} • ${CurrencyUtils.formatPaise(amountPaise, showDecimals: true)}';
        final pending = previewSave(
          context,
          ref,
          'entry:new:${DateTime.now().microsecondsSinceEpoch}',
          label,
          () async {
            if (_kind == _EntryKind.salary) {
              await dao.db.transaction(() async {
                final nextMonth = DateTime(
                  txnTimestamp.year,
                  txnTimestamp.month + 1,
                  txnTimestamp.day,
                );
                await dao.startSalaryCycle(
                  salaryAmountPaise: amountPaise,
                  savingsGoalPaise: activeCycle?.savingsGoalPaise ?? 0,
                  startDate: txnTimestamp,
                  expectedEndDate: nextMonth,
                );
                await dao.addTransaction(
                  accountId: accountId,
                  type: 'credit',
                  amountPaise: amountPaise,
                  payee: name.isEmpty ? 'Salary' : name,
                  note: note,
                  source: 'manual',
                  timestamp: txnTimestamp,
                );
              });
            } else if (_kind == _EntryKind.friend) {
              await dao.addFriendLoan(
                personName: name,
                direction: _friendDirection,
                amountPaise: amountPaise,
                accountId: _isPreAppLoan ? null : accountId,
                adjustAccountBalance: !_isPreAppLoan,
                note: note,
                timestamp: txnTimestamp,
              );
            } else {
              final isDebit = _kind == _EntryKind.spend;
              await dao.addTransaction(
                accountId: accountId,
                type: isDebit ? 'debit' : 'credit',
                amountPaise: amountPaise,
                payee: name,
                cycleId: activeCycle?.id,
                categoryId: _selectedCategoryId,
                bucket: isDebit ? _selectedBucket : 'income',
                note: note,
                source: 'manual',
                timestamp: txnTimestamp,
                savePayeeRule: isDebit && _savePayeeRule,
              );
            }
          },
        );
        Navigator.of(context).pop();
        await pending;
        return;
      }

      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save entry: $e')));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // Member of _AddTransactionSheetState. Category comes from app_database.dart.
  Widget needChoices(List<Category> cats) {
    final n = (cats.length + 1) ~/ 2;
    return LayoutBuilder(
      builder: (context, box) {
        final base = (box.maxWidth - 16) / 3;
        final width = base < 98 ? 98.0 : base;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final row in [cats.take(n), cats.skip(n)])
                if (row.isNotEmpty)
                  Row(
                    children: [
                      for (final cat in row)
                        Padding(
                          padding: EdgeInsets.only(
                            right: cat.id == row.last.id ? 0 : 8,
                          ),
                          child: SizedBox(
                            width: width,
                            child: Tooltip(
                              message: cat.name,
                              child: FilterChip(
                                showCheckmark: false,
                                labelPadding: EdgeInsets.zero,
                                label: Text(
                                  cat.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                selected: _selectedCategoryId == cat.id,
                                onSelected: (on) => setState(() {
                                  _selectedCategoryId = on ? cat.id : null;
                                }),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final categories = ref.watch(categoriesProvider).asData?.value ?? const [];

    final effectiveAccountId =
        _selectedAccountId ?? (accounts.isNotEmpty ? accounts.first.id : null);
    final filteredCategories = _kind == _EntryKind.income
        ? categories.where((c) => c.bucket == 'income').toList()
        : categories.where((c) => c.bucket == _selectedBucket).toList();

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'Add Entry',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const AppIcon(HugeIcons.strokeRoundedCancel01),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (kind, label, icon) in const [
                      (
                        _EntryKind.spend,
                        'Spend',
                        HugeIcons.strokeRoundedArrowUp02,
                      ),
                      (
                        _EntryKind.income,
                        'Income',
                        HugeIcons.strokeRoundedArrowDown02,
                      ),
                      (
                        _EntryKind.transfer,
                        'Transfer',
                        HugeIcons.strokeRoundedArrowLeftRight,
                      ),
                      (
                        _EntryKind.salary,
                        'Salary',
                        HugeIcons.strokeRoundedMoney01,
                      ),
                      (
                        _EntryKind.friend,
                        'Friend',
                        HugeIcons.strokeRoundedHandshake,
                      ),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          avatar: AppIcon(icon, size: 16),
                          label: Text(label, maxLines: 1, softWrap: false),
                          showCheckmark: false,
                          selected: _kind == kind,
                          onSelected: (_) {
                            setState(() {
                              _kind = kind;
                              _selectedCategoryId = null;
                              if (_kind == _EntryKind.salary &&
                                  _payeeController.text.trim().isEmpty) {
                                _payeeController.text = 'Monthly Salary';
                              }
                            });
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amountController,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Amount',
                  prefixText: '₹ ',
                  hintText: '0.00',
                ),
                validator: (value) {
                  if (CurrencyUtils.parseRupeesToPaise(value ?? '') <= 0) {
                    return 'Enter a valid amount';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _payeeController,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: switch (_kind) {
                    _EntryKind.transfer => 'Person (optional)',
                    _EntryKind.spend => 'Paid to / For',
                    _EntryKind.friend => 'Friend Name',
                    _ => 'Source',
                  },
                  hintText: switch (_kind) {
                    _EntryKind.transfer => 'e.g., Raj',
                    _EntryKind.spend => 'e.g., Chai, Swiggy, Rent',
                    _EntryKind.friend => 'e.g., Ravi, Karthik',
                    _ => 'e.g., Company, Freelance',
                  },
                ),
                validator: (value) {
                  if (_kind != _EntryKind.salary &&
                      _kind != _EntryKind.transfer &&
                      (value == null || value.trim().isEmpty)) {
                    return _kind == _EntryKind.friend
                        ? 'Please enter friend name'
                        : 'Please enter a title';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              if (accounts.isNotEmpty &&
                  !(_kind == _EntryKind.friend && _isPreAppLoan))
                DropdownButtonFormField<String>(
                  initialValue: effectiveAccountId,
                  decoration: InputDecoration(
                    labelText: _kind == _EntryKind.transfer
                        ? 'From account'
                        : 'Account',
                  ),
                  items: accounts
                      .map(
                        (a) => DropdownMenuItem(
                          value: a.id,
                          child: Text(
                            a.last4 != null
                                ? '${a.name} (••${a.last4})'
                                : a.name,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() {
                    _selectedAccountId = val;
                    if (_destination == val) _destination = null;
                  }),
                ),
              if (_kind == _EntryKind.transfer) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey(effectiveAccountId),
                  initialValue: _destination,
                  decoration: const InputDecoration(labelText: 'To account'),
                  items: [
                    for (final a in accounts)
                      if (a.id != effectiveAccountId)
                        DropdownMenuItem(
                          value: a.id,
                          child: Text(
                            a.last4 == null
                                ? a.name
                                : '${a.name} (••${a.last4})',
                          ),
                        ),
                  ],
                  validator: (v) => v == null ? 'Select another account' : null,
                  onChanged: (v) => setState(() => _destination = v),
                ),
                const Text(
                  'Transfers between your accounts do not count as income or spending.',
                ),
              ],
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _dateController,
                      keyboardType: TextInputType.datetime,
                      decoration: InputDecoration(
                        labelText: 'Date',
                        hintText: 'DD/MM/YYYY',
                        suffixIcon: IconButton(
                          icon: const AppIcon(
                            HugeIcons.strokeRoundedCalendar01,
                            size: 18,
                          ),
                          onPressed: _pickDate,
                          tooltip: 'Pick date',
                        ),
                      ),
                      validator: (v) {
                        if (v == null || _parseDate(v) == null) {
                          return 'Use DD/MM/YYYY';
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _timeController,
                      readOnly: true,
                      onTap: _pickTime,
                      decoration: InputDecoration(
                        labelText: 'Time',
                        hintText: '5:30 PM',
                        suffixIcon: IconButton(
                          icon: const AppIcon(
                            HugeIcons.strokeRoundedClock01,
                            size: 18,
                          ),
                          onPressed: _pickTime,
                          tooltip: 'Pick time',
                        ),
                      ),
                      validator: (v) {
                        if (v == null || _parseTime(v) == null) {
                          return 'Use 5:30 PM';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              ),
              if (_kind == _EntryKind.friend) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('Lent to Friend'),
                      selected: _friendDirection == 'lent',
                      onSelected: (_) =>
                          setState(() => _friendDirection = 'lent'),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Borrowed'),
                      selected: _friendDirection == 'borrowed',
                      onSelected: (_) =>
                          setState(() => _friendDirection = 'borrowed'),
                    ),
                  ],
                ),
                CheckboxListTile(
                  value: _isPreAppLoan,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Given/taken earlier (don’t change current balance)',
                  ),
                  onChanged: (val) =>
                      setState(() => _isPreAppLoan = val ?? false),
                ),
              ],
              if (_kind == _EntryKind.spend) ...[
                const SizedBox(height: 14),
                Text('Bucket', style: theme.textTheme.labelLarge),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final (key, label) in const [
                      ('need', 'Need'),
                      ('want', 'Want'),
                      ('saving', 'Saving'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: _selectedBucket == key,
                          onSelected: (_) {
                            setState(() {
                              _selectedBucket = key;
                              _selectedCategoryId = null;
                            });
                          },
                        ),
                      ),
                  ],
                ),
                if (filteredCategories.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  if (_selectedBucket == 'need')
                    needChoices(filteredCategories)
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: filteredCategories
                          .map(
                            (cat) => FilterChip(
                              label: Text(cat.name),
                              selected: _selectedCategoryId == cat.id,
                              onSelected: (selected) {
                                setState(() {
                                  _selectedCategoryId = selected
                                      ? cat.id
                                      : null;
                                });
                              },
                            ),
                          )
                          .toList(),
                    ),
                ],
                CheckboxListTile(
                  value: _savePayeeRule,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Remember this payee for future entries'),
                  onChanged: (val) =>
                      setState(() => _savePayeeRule = val ?? true),
                ),
              ],
              if (_kind == _EntryKind.income &&
                  filteredCategories.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text('Income Category', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: filteredCategories
                      .map(
                        (cat) => FilterChip(
                          label: Text(cat.name),
                          selected: _selectedCategoryId == cat.id,
                          onSelected: (selected) {
                            setState(() {
                              _selectedCategoryId = selected ? cat.id : null;
                            });
                          },
                        ),
                      )
                      .toList(),
                ),
              ],
              const SizedBox(height: 8),
              TextFormField(
                controller: _noteController,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _isSaving ? null : _save,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        _kind == _EntryKind.salary
                            ? 'Log Salary & Start Cycle'
                            : _kind == _EntryKind.transfer
                            ? 'Save Transfer'
                            : 'Save Entry',
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
