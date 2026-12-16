import 'package:intl/intl.dart';

class CurrencyUtils {
  CurrencyUtils._();

  static final NumberFormat _inFormatWithDecimals = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '',
    decimalDigits: 2,
  );

  static final NumberFormat _inFormatWhole = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '',
    decimalDigits: 0,
  );

  static final RegExp _sanitizeRegex = RegExp(r'[^0-9.-]');

  /// Parses a rupee string (e.g. "1,250.50", "-100.50") to integer paise.
  static int parseRupeesToPaise(String input) {
    final cleaned = input.replaceAll(_sanitizeRegex, '').trim();
    if (cleaned.isEmpty || cleaned == '-' || cleaned == '.') return 0;

    final isNegative = cleaned.startsWith('-');
    final unsigned = isNegative ? cleaned.substring(1) : cleaned;
    final parts = unsigned.split('.');

    final rupees = int.tryParse(parts[0].isEmpty ? '0' : parts[0]) ?? 0;
    int paise = 0;
    if (parts.length > 1 && parts[1].isNotEmpty) {
      final frac = parts[1].padRight(2, '0').substring(0, 2);
      paise = int.tryParse(frac) ?? 0;
    }

    final total = (rupees * 100) + paise;
    return isNegative ? -total : total;
  }

  /// Formats integer paise to INR string with Indian digit grouping.
  static String formatPaise(
    int paise, {
    bool includeSymbol = true,
    bool showDecimals = false,
  }) {
    final isNegative = paise < 0;
    final absPaise = paise.abs();
    final value = absPaise / 100.0;

    final formatted = showDecimals
        ? _inFormatWithDecimals.format(value).trim()
        : _inFormatWhole.format(value.round()).trim();

    final symbol = includeSymbol ? '₹' : '';
    final sign = isNegative ? '-' : '';
    return '$sign$symbol$formatted';
  }
}
