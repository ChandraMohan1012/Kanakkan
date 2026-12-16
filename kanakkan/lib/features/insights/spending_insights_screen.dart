import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../logic/cycle_analytics.dart';
import '../../providers/ledger_providers.dart';

class SpendingInsightsScreen extends ConsumerWidget {
  const SpendingInsightsScreen({super.key});

  Future<void> _showWhatIfDialog(
    BuildContext context,
    CycleSummary summary,
  ) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final extraPaise = CurrencyUtils.parseRupeesToPaise(ctrl.text);
          final newProjected = summary.projectedSavingsPaise - extraPaise;
          final spendableAfterGoal =
              newProjected - summary.cycle.savingsGoalPaise;
          final newSafeDaily = spendableAfterGoal > 0
              ? spendableAfterGoal ~/ summary.daysLeft
              : 0;

          return AlertDialog(
            title: const Text('What-If Simulator'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ctrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'If I spend this amount today',
                    hintText: 'e.g., 2000',
                    prefixText: '₹ ',
                  ),
                  onChanged: (_) => setDialogState(() {}),
                ),
                const SizedBox(height: 16),
                Text(
                  'Current Safe / Day: ${CurrencyUtils.formatPaise(summary.dailySafePaise)}',
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'New Safe / Day: ${CurrencyUtils.formatPaise(newSafeDaily)}',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: newSafeDaily < summary.dailySafePaise
                            ? Colors.amber.shade800
                            : Theme.of(ctx).colorScheme.primary,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  'New Projected Saving: ${CurrencyUtils.formatPaise(newProjected)}',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final transactions =
        ref.watch(allTransactionsProvider).asData?.value ?? const [];
    final categories = ref.watch(categoriesProvider).asData?.value ?? const [];
    final summary = ref.watch(cycleSummaryProvider);

    final cycleStart = summary != null
        ? DateTime(
            summary.cycle.startDate.year,
            summary.cycle.startDate.month,
            summary.cycle.startDate.day,
          )
        : null;
    final cycleEnd = summary != null
        ? DateTime(
            summary.cycle.expectedEndDate.year,
            summary.cycle.expectedEndDate.month,
            summary.cycle.expectedEndDate.day,
          ).add(const Duration(days: 1))
        : null;

    final debits = transactions.where((t) {
      if (t.isDeleted || t.type != 'debit') return false;
      if (summary == null || cycleStart == null || cycleEnd == null) return true;
      return t.cycleId == summary.cycle.id ||
          (!t.timestamp.isBefore(cycleStart) && !t.timestamp.isAfter(cycleEnd));
    }).toList();

    final catMap = {for (final c in categories) c.id: c.name};

    int needPaise = 0;
    int wantPaise = 0;
    int savingPaise = 0;
    int untaggedPaise = 0;
    final Map<String, int> byCategory = {};

    for (final t in debits) {
      switch (t.bucket) {
        case 'need':
          needPaise += t.amountPaise;
        case 'want':
          wantPaise += t.amountPaise;
        case 'saving':
          savingPaise += t.amountPaise;
        default:
          untaggedPaise += t.amountPaise;
      }

      final catLabel = t.categoryId != null
          ? (catMap[t.categoryId] ?? 'Other')
          : (t.bucket != null ? t.bucket!.toUpperCase() : 'Untagged');
      byCategory[catLabel] = (byCategory[catLabel] ?? 0) + t.amountPaise;
    }

    final totalDebitPaise =
        needPaise + wantPaise + savingPaise + untaggedPaise;

    final sortedCategories = byCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dailyTotals = <DateTime, int>{};
    for (int i = 9; i >= 0; i--) {
      final d = today.subtract(Duration(days: i));
      dailyTotals[d] = 0;
    }
    for (final t in debits) {
      final d = DateTime(t.timestamp.year, t.timestamp.month, t.timestamp.day);
      if (dailyTotals.containsKey(d)) {
        dailyTotals[d] = dailyTotals[d]! + t.amountPaise;
      }
    }

    // Weekly summary (last 7 days vs prior 7 days) + top payee this week
    final weekStart = today.subtract(const Duration(days: 6));
    final prevWeekStart = today.subtract(const Duration(days: 13));
    int thisWeekPaise = 0;
    int prevWeekPaise = 0;
    final Map<String, int> weekByPayee = {};
    for (final t in transactions) {
      if (t.isDeleted || t.type != 'debit' || t.bucket == 'friend') continue;
      final d = DateTime(t.timestamp.year, t.timestamp.month, t.timestamp.day);
      if (!d.isBefore(weekStart) && !d.isAfter(today)) {
        thisWeekPaise += t.amountPaise;
        weekByPayee[t.payee] = (weekByPayee[t.payee] ?? 0) + t.amountPaise;
      } else if (!d.isBefore(prevWeekStart) && d.isBefore(weekStart)) {
        prevWeekPaise += t.amountPaise;
      }
    }
    String? topWeekPayee;
    int topWeekAmt = 0;
    for (final entry in weekByPayee.entries) {
      if (entry.value > topWeekAmt) {
        topWeekAmt = entry.value;
        topWeekPayee = entry.key;
      }
    }

    // Simple linear pace forecast + Today's Fuel & under-budget streak
    int? forecastPaise;
    int todaySpentPaise = dailyTotals[today] ?? 0;
    int streakDays = 0;
    if (summary != null && cycleStart != null && cycleEnd != null) {
      final elapsed = today.difference(cycleStart).inDays + 1;
      final totalDays = cycleEnd.difference(cycleStart).inDays;
      if (elapsed > 0 && totalDays > 0) {
        forecastPaise =
            ((totalDebitPaise / elapsed) * totalDays).round();
      }
      if (summary.dailySafePaise > 0) {
        final Map<DateTime, int> daySpends = {};
        for (final t in debits) {
          final d = DateTime(t.timestamp.year, t.timestamp.month, t.timestamp.day);
          daySpends[d] = (daySpends[d] ?? 0) + t.amountPaise;
        }
        DateTime cursor = today;
        while (!cursor.isBefore(cycleStart)) {
          final spent = daySpends[cursor] ?? 0;
          if (spent <= summary.dailySafePaise) {
            streakDays++;
            cursor = cursor.subtract(const Duration(days: 1));
          } else {
            break;
          }
        }
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Spending Insights'),
        actions: [
          if (summary != null)
            TextButton.icon(
              onPressed: () => _showWhatIfDialog(context, summary),
              icon: const Icon(Icons.calculate_outlined, size: 18),
              label: const Text('What-If?'),
            ),
        ],
      ),
      body: debits.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'No spends recorded in this cycle yet.\nAdd or auto-capture transactions to see charts.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (summary != null) _CycleProjectionBanner(summary: summary),
                const SizedBox(height: 10),
                _WeeklyAndForecastCard(
                  thisWeekPaise: thisWeekPaise,
                  prevWeekPaise: prevWeekPaise,
                  topPayee: topWeekPayee,
                  forecastPaise: forecastPaise,
                  todaySpentPaise: todaySpentPaise,
                  dailySafePaise: summary?.dailySafePaise ?? 0,
                  streakDays: streakDays,
                ),
                const SizedBox(height: 12),
                _BucketDonutCard(
                  totalPaise: totalDebitPaise,
                  needPaise: needPaise,
                  wantPaise: wantPaise,
                  savingPaise: savingPaise,
                  untaggedPaise: untaggedPaise,
                ),
                const SizedBox(height: 12),
                _DailySpendBarCard(
                  dailyTotals: dailyTotals,
                  safeDailyPaise: summary?.dailySafePaise ?? 0,
                ),
                const SizedBox(height: 12),
                _CategoryBreakdownCard(
                  entries: sortedCategories,
                  totalPaise: totalDebitPaise,
                ),
              ],
            ),
    );
  }
}

class _CycleProjectionBanner extends StatelessWidget {
  final CycleSummary summary;

  const _CycleProjectionBanner({required this.summary});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final (Color bg, Color fg, String label) = switch (summary.health) {
      SavingsHealth.onTrack => (
          isDark
              ? Colors.green.shade900.withValues(alpha: 0.35)
              : Colors.green.shade50,
          isDark ? Colors.green.shade200 : Colors.green.shade800,
          'Projected Saving: ${CurrencyUtils.formatPaise(summary.projectedSavingsPaise)}',
        ),
      SavingsHealth.tight => (
          isDark
              ? Colors.amber.shade900.withValues(alpha: 0.35)
              : Colors.amber.shade50,
          isDark ? Colors.amber.shade200 : Colors.amber.shade900,
          'Tight: ${CurrencyUtils.formatPaise(summary.projectedSavingsPaise)} left',
        ),
      SavingsHealth.deficit => (
          isDark
              ? Colors.red.shade900.withValues(alpha: 0.35)
              : Colors.red.shade50,
          isDark ? Colors.red.shade200 : Colors.red.shade800,
          'Overspent by ${CurrencyUtils.formatPaise(summary.projectedSavingsPaise.abs())}',
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.insights_rounded, size: 20, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: fg, fontWeight: FontWeight.w700),
            ),
          ),
          Text(
            '${summary.daysLeft}d left',
            style: TextStyle(
              color: fg.withValues(alpha: 0.85),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _BucketDonutCard extends StatelessWidget {
  final int totalPaise;
  final int needPaise;
  final int wantPaise;
  final int savingPaise;
  final int untaggedPaise;

  const _BucketDonutCard({
    required this.totalPaise,
    required this.needPaise,
    required this.wantPaise,
    required this.savingPaise,
    required this.untaggedPaise,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final slices = <_DonutSlice>[
      if (needPaise > 0)
        _DonutSlice('Need', needPaise, const Color(0xFF0F766E)),
      if (wantPaise > 0)
        _DonutSlice('Want', wantPaise, const Color(0xFFD97706)),
      if (savingPaise > 0)
        _DonutSlice('Saving', savingPaise, const Color(0xFF16A34A)),
      if (untaggedPaise > 0)
        _DonutSlice('Untagged', untaggedPaise, scheme.outline),
    ];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Need vs Want vs Saving',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Target: 50/30/20',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                SizedBox(
                  width: 132,
                  height: 132,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CustomPaint(
                        size: const Size(132, 132),
                        painter: _DonutPainter(
                          slices: slices,
                          total: totalPaise,
                          trackColor: scheme.surfaceContainerHighest,
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Total',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            CurrencyUtils.formatPaise(totalPaise),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final s in slices)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: s.color,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  s.label,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                '${((s.amountPaise / (totalPaise == 0 ? 1 : totalPaise)) * 100).round()}%',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                CurrencyUtils.formatPaise(s.amountPaise),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DonutSlice {
  final String label;
  final int amountPaise;
  final Color color;

  const _DonutSlice(this.label, this.amountPaise, this.color);
}

class _DonutPainter extends CustomPainter {
  final List<_DonutSlice> slices;
  final int total;
  final Color trackColor;

  const _DonutPainter({
    required this.slices,
    required this.total,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const strokeWidth = 18.0;
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final bgPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, bgPaint);

    if (total <= 0) return;

    double startAngle = -math.pi / 2;
    final gap = slices.length > 1 ? 0.04 : 0.0;

    for (final slice in slices) {
      final sweep = (slice.amountPaise / total) * (2 * math.pi);
      final drawSweep = math.max(0.0, sweep - gap);
      final paint = Paint()
        ..color = slice.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt;
      canvas.drawArc(rect, startAngle, drawSweep, false, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) {
    return oldDelegate.total != total || oldDelegate.slices != slices;
  }
}

class _DailySpendBarCard extends StatelessWidget {
  final Map<DateTime, int> dailyTotals;
  final int safeDailyPaise;

  const _DailySpendBarCard({
    required this.dailyTotals,
    required this.safeDailyPaise,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = dailyTotals.entries.toList();
    int maxPaise = safeDailyPaise;
    for (final e in entries) {
      if (e.value > maxPaise) maxPaise = e.value;
    }
    if (maxPaise <= 0) maxPaise = 10000;
    final dayFmt = DateFormat('d');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Last 10 Days Spend',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (safeDailyPaise > 0)
                  Text(
                    'Safe: ${CurrencyUtils.formatPaise(safeDailyPaise)}/d',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 150,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const chartHeight = 120.0;
                  final safeLineBottom = safeDailyPaise > 0
                      ? (safeDailyPaise / maxPaise) * chartHeight
                      : null;

                  return Stack(
                    children: [
                      if (safeLineBottom != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 22 + safeLineBottom,
                          child: Container(
                            height: 1.5,
                            color: scheme.primary.withValues(alpha: 0.45),
                          ),
                        ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (final entry in entries)
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  Tooltip(
                                    message: CurrencyUtils.formatPaise(
                                      entry.value,
                                      showDecimals: true,
                                    ),
                                    child: Container(
                                      width: 14,
                                      height: entry.value == 0
                                          ? 4
                                          : math.max(
                                              6,
                                              (entry.value / maxPaise) *
                                                  chartHeight,
                                            ),
                                      decoration: BoxDecoration(
                                        color: entry.value == 0
                                            ? scheme.surfaceContainerHighest
                                            : (safeDailyPaise > 0 &&
                                                    entry.value >
                                                        safeDailyPaise)
                                                ? Colors.amber.shade700
                                                : scheme.primary,
                                        borderRadius:
                                            BorderRadius.circular(5),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    dayFmt.format(entry.key),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryBreakdownCard extends StatelessWidget {
  final List<MapEntry<String, int>> entries;
  final int totalPaise;

  const _CategoryBreakdownCard({
    required this.entries,
    required this.totalPaise,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final topEntries = entries.take(8).toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Top Categories',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            for (final entry in topEntries) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      entry.key,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    CurrencyUtils.formatPaise(entry.value, showDecimals: true),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: totalPaise > 0 ? entry.value / totalPaise : 0,
                  minHeight: 7,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
              ),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }
}

class _WeeklyAndForecastCard extends StatelessWidget {
  final int thisWeekPaise;
  final int prevWeekPaise;
  final String? topPayee;
  final int? forecastPaise;
  final int todaySpentPaise;
  final int dailySafePaise;
  final int streakDays;

  const _WeeklyAndForecastCard({
    required this.thisWeekPaise,
    required this.prevWeekPaise,
    this.topPayee,
    this.forecastPaise,
    this.todaySpentPaise = 0,
    this.dailySafePaise = 0,
    this.streakDays = 0,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    String comparison = '';
    if (prevWeekPaise > 0) {
      final diffPct =
          (((thisWeekPaise - prevWeekPaise) / prevWeekPaise) * 100).round();
      if (diffPct > 0) {
        comparison = ' ($diffPct% more than last week)';
      } else if (diffPct < 0) {
        comparison = ' (${diffPct.abs()}% less than last week)';
      } else {
        comparison = ' (same as last week)';
      }
    }

    final summaryLine =
        'This week: ${CurrencyUtils.formatPaise(thisWeekPaise)}$comparison'
        '${topPayee != null ? ' • Top: $topPayee' : ''}';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              summaryLine,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (forecastPaise != null) ...[
              const SizedBox(height: 6),
              Text(
                'At current pace: ~${CurrencyUtils.formatPaise(forecastPaise!)} total spend by cycle end',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (dailySafePaise > 0) ...[
              const SizedBox(height: 6),
              Text(
                'Today: ${CurrencyUtils.formatPaise(todaySpentPaise)} / ${CurrencyUtils.formatPaise(dailySafePaise)} safe${streakDays > 0 ? ' • 🔥 ${streakDays}d under limit' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: todaySpentPaise > dailySafePaise
                      ? Colors.amber.shade800
                      : scheme.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
