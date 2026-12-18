import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/logic/safe_day.dart';

void main() {
  test('calendar includes today and the last spending day', () {
    final end = DateTime(2027, 1, 5);
    expect(daysIncludingEnd(DateTime(2026, 12, 17), end), 20);
    expect(daysIncludingEnd(end, end), 1);
    expect(daysIncludingEnd(DateTime(2027, 1, 6), end), 0);
    expect(daysIncludingEnd(DateTime(2028, 2, 28), DateTime(2028, 3)), 3);
  });

  test('paise, bills, goals and limits', () {
    int calc(int pool, int days, {int funded = 0}) => safeDayPaise(
      pool: pool,
      bills: 10000,
      goal: 20000,
      days: days,
      funded: funded,
    );
    expect(calc(100000, 10), 7000);
    expect(calc(100000, 10, funded: 5000), 7500);
    expect(calc(100000, 10, funded: 30000), 9000);
    expect(calc(30001, 3), 0);
    expect(calc(0, 5), 0);
    expect(calc(-100, 5), 0);
    expect(calc(100000, 0), 0);
    expect(safeDayPaise(pool: 1, bills: 0, goal: 0, days: 3), 0);
    expect(safeDayPaise(pool: 5000, bills: 6000, goal: 2000, days: 5), 0);
    expect(() => calc(100000, 3, funded: -1), throwsArgumentError);
  });
}
