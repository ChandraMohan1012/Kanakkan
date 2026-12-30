int daysIncludingEnd(DateTime now, DateTime end) {
  DateTime day(DateTime x) => DateTime.utc(x.year, x.month, x.day);
  final count = day(end).difference(day(now)).inDays + 1;
  return count < 0 ? 0 : count;
}

int safeDayPaise({
  required int pool,
  required int bills,
  required int goal,
  required int days,
  int funded = 0,
}) {
  if (bills < 0 || goal < 0 || funded < 0) {
    throw ArgumentError('Invalid reserve');
  }
  final remainingGoal = goal > funded ? goal - funded : 0;
  final free = pool - bills - remainingGoal;
  return days <= 0 || free <= 0 ? 0 : free ~/ days;
}
