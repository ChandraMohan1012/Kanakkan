import '../../core/widgets/ledger_panel.dart';

import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';

import '../../providers/ledger_providers.dart';

import '../../data/local/app_database.dart';
import '../../logic/insight_totals.dart';
import '../transactions/tag_transaction_sheet.dart';

final _cycles = StreamProvider.autoDispose<List<SalaryCycle>>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(
    db.salaryCycles,
  )..where((c) => c.isDeleted.equals(false))).watch().map(
    (rows) => rows.toList()..sort((a, b) => b.startDate.compareTo(a.startDate)),
  );
});

DateTime shift(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
int days(Window w) {
  DateTime utc(DateTime d) => DateTime.utc(d.year, d.month, d.day);
  return utc(w.end).difference(utc(w.start)).inDays;
}

String money(int n) => CurrencyUtils.formatPaise(n, showDecimals: true);
String label(Window w) =>
    '${DateFormat('d MMM').format(w.start)} – ${DateFormat('d MMM y').format(shift(w.end, -1))}';

class SpendingInsightsScreen extends ConsumerStatefulWidget {
  const SpendingInsightsScreen({super.key});
  @override
  ConsumerState<SpendingInsightsScreen> createState() => _InsightsState();
}

class _InsightsState extends ConsumerState<SpendingInsightsScreen> {
  int mode = 1, offset = 0;
  Window? custom;
  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(DateTime.now());
    final tomorrow = shift(today, 1);
    final theme = Theme.of(context), c = theme.colorScheme;
    final data = ref.watch(allTransactionsProvider);
    final cats = ref.watch(categoriesProvider).asData?.value ?? const [];
    final categories = {for (final cat in cats) cat.id: cat};
    final history = mode == 2 ? ref.watch(_cycles) : null;
    final cycles =
        history?.asData?.value
            .where((r) => r.startDate.isBefore(tomorrow))
            .toList() ??
        <SalaryCycle>[];
    Window? range(int i) {
      if (mode == 0) return weekAt(shift(today, -7 * i));
      if (mode == 1) return monthAt(today, -i);
      if (mode == 2) {
        if (i < 0 || i >= cycles.length) return null;
        final cycle = cycles[i];
        return inclusiveDates(cycle.startDate, cycle.expectedEndDate);
      }
      final selected = custom!;
      final n = days(selected) * i;
      return (start: shift(selected.start, -n), end: shift(selected.end, -n));
    }

    Future<void> pick() async {
      final result = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1900),
        lastDate: today,
        initialDateRange: mode != 3
            ? null
            : DateTimeRange(
                start: range(offset)!.start,
                end: shift(range(offset)!.end, -1),
              ),
      );
      if (result != null && mounted) {
        setState(() {
          custom = inclusiveDates(result.start, result.end);
          mode = 3;
          offset = 0;
        });
      }
    }

    final index = mode == 2
        ? offset.clamp(0, math.max(0, cycles.length - 1)).toInt()
        : offset;
    final w = range(index), prior = range(index + 1), next = range(index - 1);
    final filters = Wrap(
      spacing: 4,
      children: [
        for (final (i, name) in [
          'Week',
          'Month',
          'Salary Cycle',
          'Custom',
        ].indexed)
          ChoiceChip(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            labelPadding: const EdgeInsets.symmetric(horizontal: 3),
            label: Text(name, style: const TextStyle(fontSize: 12)),
            selected: mode == i,
            showCheckmark: false,
            onSelected: (_) {
              if (i == 3) {
                pick();
                return;
              }
              setState(() {
                mode = i;
                offset = 0;
              });
            },
          ),
      ],
    );
    final overlayStyle = theme.brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    if (w == null || data.isLoading || data.hasError) {
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              filters,
              if (data.isLoading || history?.isLoading == true)
                const LinearProgressIndicator()
              else if (data.hasError || history?.hasError == true)
                TextButton(
                  onPressed: () {
                    ref.invalidate(_cycles);
                    ref.invalidate(allTransactionsProvider);
                  },
                  child: const Text('Retry'),
                )
              else
                const Text('No salary cycles yet'),
            ],
          ),
        ),
      );
    }
    final partial = w.end.isAfter(tomorrow);
    final selected = (start: w.start, end: partial ? tomorrow : w.end);
    final all = data.requireValue;
    final rows = inWindow(all, selected);
    final totals = InsightTotals(rows);
    final before = prior == null
        ? <Transaction>[]
        : inWindow(
            all,
            partial && mode != 2 && days(prior) > days(selected)
                ? (start: prior.start, end: shift(prior.start, days(selected)))
                : prior,
          );
    final diff = totals.saved - InsightTotals(before).saved;
    final breakdown = totals.byCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    Widget card(List<Widget> children) => Card(
      margin: const EdgeInsets.only(top: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
    final chart = _Graph(window: selected);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: SafeArea(
        child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
        children: [
          filters,
          Row(
            children: [
              IconButton(
                tooltip: 'Previous period',
                onPressed: prior == null
                    ? null
                    : () => setState(() => offset = index + 1),
                icon: const AppIcon(HugeIcons.strokeRoundedArrowLeft01),
              ),
              Expanded(
                child: InkWell(
                  onTap: mode == 3 ? pick : null,
                  child: Text(label(selected), textAlign: TextAlign.center),
                ),
              ),
              IconButton(
                tooltip: 'Next period',
                onPressed: next == null || !next.start.isBefore(tomorrow)
                    ? null
                    : () => setState(() => offset = index - 1),
                icon: const AppIcon(HugeIcons.strokeRoundedArrowRight01),
              ),
            ],
          ),
          LedgerPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  totals.saved < 0 ? 'Deficit' : 'Savings',
                  style: const TextStyle(fontSize: 15),
                ),
                Text(
                  money(totals.saved.abs()),
                  style: const TextStyle(
                    fontSize: 34,
                    letterSpacing: -1,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'Savings rate  ${totals.rate == null ? "—" : "${totals.rate!.toStringAsFixed(1)}%"}',
                ),
                Text(
                  prior == null
                      ? 'No previous cycle'
                      : before.isEmpty
                      ? 'No previous data'
                      : '${diff > 0 ? "+" : ""}${money(diff)} vs previous period',
                ),
                Divider(height: 24, color: c.surface.withValues(alpha: .4)),
                Wrap(
                  spacing: 20,
                  runSpacing: 8,
                  children: [
                    Text('Income  ${money(totals.income)}'),
                    Text('Expenses  ${money(totals.expenses)}'),
                  ],
                ),
              ],
            ),
          ),
          if (totals.income > 0 && totals.saved >= 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
              child: distribution(totals, c),
            ),
          card([
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Income vs Expenses',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Full screen',
                  onPressed: () => expandChart(
                    context,
                    SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(children: [Text(label(selected)), chart]),
                    ),
                  ),
                  icon: const AppIcon(HugeIcons.strokeRoundedMaximize01),
                ),
              ],
            ),
            chart,
          ]),
          card([
            Text('Spending Breakdown', style: theme.textTheme.titleMedium),
            if (breakdown.isEmpty) const Text('No expenses in this period'),
            for (final entry in breakdown)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: c.primaryContainer,
                  child: AppIcon(
                    categoryIcon(categories[entry.key]?.iconName),
                    color: c.onPrimaryContainer,
                  ),
                ),
                title: Text(categories[entry.key]?.name ?? 'Uncategorized'),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: LinearProgressIndicator(
                    value: entry.value / totals.expenses,
                    color: c.onPrimaryContainer,
                    backgroundColor: c.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                    semanticsLabel:
                        '${(100 * entry.value / totals.expenses).toStringAsFixed(1)}%',
                  ),
                ),

                trailing: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(money(entry.value), style: theme.textTheme.titleSmall),
                    Text(
                      '${(100 * entry.value / totals.expenses).toStringAsFixed(1)}%',
                    ),
                  ],
                ),
                onTap: () => _details(
                  context,
                  selected,
                  categories[entry.key]?.name ?? 'Uncategorized',
                  (t) => isExpense(t) && t.categoryId == entry.key,
                ),
              ),
          ]),
        ],
      ),
      ),
    );
  }
}

void _details(
  BuildContext context,
  Window w,
  String title,
  bool Function(Transaction) matches,
) {
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: .72,
      child: Consumer(
        builder: (context, ref, _) {
          final rows = inWindow(
            ref.watch(allTransactionsProvider).asData?.value ?? [],
            w,
          ).where(matches).toList();
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Text(label(w)),
              if (rows.isEmpty) const Text('No matching transactions'),
              Expanded(
                child: ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, i) {
                    final t = rows[i];
                    return ListTile(
                      title: Text(t.payee),
                      subtitle: Text(
                        DateFormat.yMMMd().format(t.timestamp.toLocal()),
                      ),
                      trailing: Text(money(t.amountPaise)),
                      onTap: () => TagTransactionSheet.show(context, t),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _Graph extends ConsumerWidget {
  final Window window;
  const _Graph({required this.window});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final rows = inWindow(
      ref.watch(allTransactionsProvider).asData?.value ?? [],
      window,
    );
    final count = days(window);
    if (count <= 0) return const SizedBox.shrink();
    final width = count <= 7 ? 1 : (count / 7).ceil();
    final bins = [
      for (int i = 0; i < count; i += width)
        (
          start: shift(window.start, i),
          end: shift(window.start, math.min(count, i + width)),
        ),
    ];
    final values = [for (final bin in bins) InsightTotals(inWindow(rows, bin))];
    final peak = values.fold<int>(
      0,
      (m, t) => math.max(m, math.max(t.income, t.expenses)),
    );
    final total = InsightTotals(rows);
    return Column(
      children: [
        Wrap(
          spacing: 12,
          children: [
            for (final item in [
              ('Income', total.income, c.onPrimaryContainer),
              ('Expenses', total.expenses, c.secondary),
            ])
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 10, height: 10, color: item.$3),
                  const SizedBox(width: 4),
                  Flexible(child: Text('${item.$1} ${money(item.$2)}')),
                ],
              ),
          ],
        ),
        if (peak == 0)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('No income or expenses'),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final slot = math.max(20.0, box.maxWidth / bins.length / 2);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (i, w) in bins.indexed)
                      Column(
                        children: [
                          Row(
                            children: [
                              seriesBar(
                                slot,
                                values[i].income,
                                peak,
                                c.onPrimaryContainer,
                                'Income ${money(values[i].income)} ${label(w)}',
                                () => _details(
                                  context,
                                  w,
                                  'Income',
                                  (t) => t.type == 'credit',
                                ),
                              ),
                              seriesBar(
                                slot,
                                values[i].expenses,
                                peak,
                                c.secondary,
                                'Expenses ${money(values[i].expenses)} ${label(w)}',
                                () => _details(
                                  context,
                                  w,
                                  'Expenses',
                                  isExpense,
                                ),
                              ),
                            ],
                          ),
                          Text(DateFormat('d').format(w.start)),
                        ],
                      ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

Widget distribution(InsightTotals t, ColorScheme c) {
  if (t.income <= 0 || t.saved < 0) return const SizedBox.shrink();
  final parts = [
    ('Needs', t.needs, c.onPrimaryContainer),
    ('Wants', t.wants, c.tertiary),
    ('Savings', t.saved, c.secondary),
    ('Untagged', t.untagged, c.outline),
  ];
  return Column(
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Row(
          children: [
            for (final p in parts)
              if (p.$2 > 0)
                Expanded(
                  flex: p.$2,
                  child: Container(height: 9, color: p.$3),
                ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 12,
        runSpacing: 6,
        children: [
          for (final p in parts)
            Text('${p.$1} ${(100 * p.$2 / t.income).toStringAsFixed(1)}%'),
        ],
      ),
    ],
  );
}

Widget seriesBar(
  double slot,
  int value,
  int peak,
  Color color,
  String label,
  VoidCallback openRows,
) {
  final ratio = peak <= 0 ? 0.0 : (value / peak).clamp(0.0, 1.0).toDouble();
  return Semantics(
    label: label,
    button: true,
    child: InkWell(
      onTap: value == 0 ? null : openRows,
      child: SizedBox(
        width: slot,
        height: 160,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            width: 15,
            height: 160 * ratio,
            decoration: BoxDecoration(
              color: color,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(5),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> expandChart(BuildContext context, Widget chart) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ),
              Expanded(child: chart),
            ],
          ),
        ),
      ),
    );
