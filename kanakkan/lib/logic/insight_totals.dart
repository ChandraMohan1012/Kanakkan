import '../data/local/app_database.dart';
import '../core/utils/transaction_semantics.dart';

bool reportable(Transaction t) =>
    !t.isDeleted &&
    !isOwnMove(t) &&
    !isTransactionBalanceAdjustment(t) &&
    t.bucket != 'friend' &&
    (t.type == 'credit' || t.type == 'debit');

bool isExpense(Transaction t) =>
    reportable(t) && t.type == 'debit' && t.bucket != 'saving';

typedef Window = ({DateTime start, DateTime end}); // end exclusive

Window monthAt(DateTime d, [int shift = 0]) => (
  start: DateTime(d.year, d.month + shift),
  end: DateTime(d.year, d.month + shift + 1),
);

Window weekAt(DateTime d) {
  final start = DateTime(d.year, d.month, d.day - d.weekday + 1);
  return (start: start, end: DateTime(start.year, start.month, start.day + 7));
}

Window inclusiveDates(DateTime a, DateTime b) => (
  start: DateTime(a.year, a.month, a.day),
  end: DateTime(b.year, b.month, b.day + 1),
);

List<Transaction> inWindow(Iterable<Transaction> rows, Window w) =>
    rows.where((t) {
      final d = t.timestamp.toLocal();
      return reportable(t) && !d.isBefore(w.start) && d.isBefore(w.end);
    }).toList();

class InsightTotals {
  int income = 0, expenses = 0, needs = 0, wants = 0, untagged = 0;
  final byCategory = <String?, int>{};
  int get saved => income - expenses;
  double? get rate => income > 0 ? 100 * saved / income : null;

  InsightTotals(Iterable<Transaction> rows) {
    for (final t in rows) {
      if (!reportable(t)) continue;
      final n = t.amountPaise;
      if (t.type == 'credit') {
        income += n;
      } else if (isExpense(t)) {
        expenses += n;
        if (t.bucket == 'need') {
          needs += n;
        } else if (t.bucket == 'want') {
          wants += n;
        } else {
          untagged += n;
        }
        byCategory.update(t.categoryId, (v) => v + n, ifAbsent: () => n);
      }
    }
  }
}
