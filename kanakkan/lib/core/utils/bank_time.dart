abstract final class BankTime {
  static final RegExp _isoTimestampRegex = RegExp(
    r'\b(\d{4})-(\d{2})-(\d{2})[T\s](\d{2}):(\d{2})(?::(\d{2}))?(Z|[+-]\d{2}:?\d{2})?\b',
  );

  static final RegExp _numericDateTimeRegex = RegExp(
    r'\b(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})(?:,?\s+(?:at\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?\b',
    caseSensitive: false,
  );

  static const _months = <String, int>{
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  static final RegExp _namedDateTimeRegex = RegExp(
    r'\b(\d{1,2})[-\s](Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*[-\s,]*(20\d{2}|\d{2})(?:,?\s+(?:at\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?\b',
    caseSensitive: false,
  );

  static DateTime? extractExplicitTransactionTimestamp(String text) {
    final matches = [
      ..._isoTimestampRegex.allMatches(text),
      ..._numericDateTimeRegex.allMatches(text),
      ..._namedDateTimeRegex.allMatches(text),
    ];
    if (matches.length != 1) return null;
    final isoMatch = _isoTimestampRegex.firstMatch(text);
    if (isoMatch != null) {
      final raw = isoMatch.group(0)!;
      final parsed = DateTime.tryParse(isoMatch.group(7) == null ? '$raw+05:30' : raw);
      final calendar = DateTime.tryParse(raw.substring(0, 10));
      if (calendar == null || calendar.day != int.parse(isoMatch.group(3)!) ||
          int.parse(isoMatch.group(4)!) > 23 || int.parse(isoMatch.group(5)!) > 59 ||
          int.parse(isoMatch.group(6) ?? '0') > 59) {
        return null;
      }
      return parsed?.toLocal();
    }

    DateTime? buildIst(
      int year,
      int month,
      int day,
      int hour,
      int minute,
      int second,
    ) {
      if (year < 2000 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
        return null;
      }
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59) {
        return null;
      }
      if (DateTime.utc(year, month, day).day != day) return null;
      // Construct IST (UTC+05:30) and convert to local DateTime.
      final utc = DateTime.utc(year, month, day, hour, minute, second)
          .subtract(const Duration(hours: 5, minutes: 30));
      return utc.toLocal();
    }

    int resolveHour(int rawHour, String? amPm) {
      if (amPm == null) return rawHour;
      if (rawHour < 1 || rawHour > 12) return -1;
      final upper = amPm.toUpperCase();
      if (upper == 'PM' && rawHour < 12) return rawHour + 12;
      if (upper == 'AM' && rawHour == 12) return 0;
      return rawHour;
    }

    final namedMatch = _namedDateTimeRegex.firstMatch(text);
    if (namedMatch != null) {
      final day = int.parse(namedMatch.group(1)!);
      final month = _months[namedMatch.group(2)!.toLowerCase()]!;
      final rawYear = int.parse(namedMatch.group(3)!);
      final year = rawYear < 100 ? 2000 + rawYear : rawYear;
      if (namedMatch.group(4) == null) return null;
      final rawHour = int.parse(namedMatch.group(4)!);
      final minute = int.tryParse(namedMatch.group(5) ?? '') ?? 0;
      final second = int.tryParse(namedMatch.group(6) ?? '') ?? 0;
      final hour = resolveHour(rawHour, namedMatch.group(7));
      return buildIst(year, month, day, hour, minute, second);
    }

    final numMatch = _numericDateTimeRegex.firstMatch(text);
    if (numMatch != null) {
      final day = int.parse(numMatch.group(1)!);
      final month = int.parse(numMatch.group(2)!);
      final rawYear = int.parse(numMatch.group(3)!);
      final year = rawYear < 100 ? 2000 + rawYear : rawYear;
      if (numMatch.group(4) == null) return null;
      final rawHour = int.parse(numMatch.group(4)!);
      final minute = int.tryParse(numMatch.group(5) ?? '') ?? 0;
      final second = int.tryParse(numMatch.group(6) ?? '') ?? 0;
      final hour = resolveHour(rawHour, numMatch.group(7));
      return buildIst(year, month, day, hour, minute, second);
    }

    return null;
  }
}
