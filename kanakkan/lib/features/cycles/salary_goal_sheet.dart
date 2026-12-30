import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';

class SalaryGoalSheet extends ConsumerStatefulWidget {
  const SalaryGoalSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const SalaryGoalSheet(),
    );
  }

  @override
  ConsumerState<SalaryGoalSheet> createState() => _SalaryGoalSheetState();
}

class _SalaryGoalSheetState extends ConsumerState<SalaryGoalSheet> {
  final _formKey = GlobalKey<FormState>();
  final _salaryController = TextEditingController();
  final _savingsGoalController = TextEditingController();

  late DateTime _startDate;
  late DateTime _endDate;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final active = ref.read(activeCycleProvider).asData?.value;
    final now = DateTime.now();
    _startDate = active?.startDate ?? now;
    _endDate = active?.expectedEndDate ?? DateTime(now.year, now.month + 1, now.day);
    if (active != null) {
      _salaryController.text = (active.salaryAmountPaise / 100).toStringAsFixed(0);
      _savingsGoalController.text =
          (active.savingsGoalPaise / 100).toStringAsFixed(0);
    }
  }

  @override
  void dispose() {
    _salaryController.dispose();
    _savingsGoalController.dispose();
    super.dispose();
  }

  Future<void> _pickEndDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate,
      firstDate: _startDate.add(const Duration(days: 1)),
      lastDate: _startDate.add(const Duration(days: 60)),
    );
    if (picked != null && mounted) {
      setState(() => _endDate = picked);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final salaryPaise = CurrencyUtils.parseRupeesToPaise(_salaryController.text);
    final goalPaise =
        CurrencyUtils.parseRupeesToPaise(_savingsGoalController.text);

    setState(() => _isSaving = true);
    try {
      final pending = previewSave(context, ref, 'cycle:salary',
          'Salary • ${CurrencyUtils.formatPaise(salaryPaise)}',
          () => ref.read(ledgerDaoProvider).startSalaryCycle(
            salaryAmountPaise: salaryPaise,
            savingsGoalPaise: goalPaise < 0 ? 0 : goalPaise,
            startDate: _startDate,
            expectedEndDate: _endDate,
          ));
      Navigator.of(context).pop();
      await pending;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fmt = DateFormat('dd MMM yyyy');

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Monthly Salary & Savings Goal',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Track how much of your salary is spent and whether you are on track to save.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _salaryController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Monthly Salary',
                  prefixText: '₹ ',
                  hintText: '50000',
                ),
                validator: (v) {
                  if (CurrencyUtils.parseRupeesToPaise(v ?? '') <= 0) {
                    return 'Enter your monthly salary';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _savingsGoalController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Savings Target (optional)',
                  prefixText: '₹ ',
                  hintText: '10000',
                ),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Expected Next Salary Date'),
                subtitle: Text(fmt.format(_endDate)),
                trailing: TextButton(
                  onPressed: _pickEndDate,
                  child: const Text('Change'),
                ),
              ),
              const SizedBox(height: 12),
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
                    : const Text('Save Salary Cycle'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
