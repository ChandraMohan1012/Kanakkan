import '../core/utils/currency_utils.dart';

class ParsedUpiNotification {
  final String appName;
  final String type; // 'debit' or 'credit'
  final int amountPaise;
  final String payee;
  final String? upiVpa;
  final DateTime timestamp;

  const ParsedUpiNotification({
    required this.appName,
    required this.type,
    required this.amountPaise,
    required this.payee,
    this.upiVpa,
    required this.timestamp,
  });
}

class UpiNotificationParser {
  UpiNotificationParser._();

  static final RegExp _amountRegex = RegExp(
    r'(?:₹|Rs\.?|INR)\s*([0-9,]+(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );

  static final RegExp _upiVpaRegex = RegExp(
    r'\b([a-zA-Z0-9._-]{2,}@[a-zA-Z0-9]{2,})\b',
  );

  static final RegExp _invalidStatusRegex = RegExp(
    r'\b(?:failed|unsuccessful|declined|pending|processing|'
    r'cancelled|canceled|rejected|timed out|not successful|'
    r'will be refunded|refund initiated)\b',
    caseSensitive: false,
  );

  static final RegExp _ignoreRegex = RegExp(
    r'\b(request|requested|reminded|collect|offer|scratch|reward|cashback\s+unlocked|mandate\s+created|otp|one[\s-]*time[\s-]*password|verification\s*code|mpin|cvv)\b',
    caseSensitive: false,
  );

  static final RegExp _creditRegex = RegExp(
    r'\b(received|paid\s+you|sent\s+you|credited|deposited|cr)\b',
    caseSensitive: false,
  );

  static final RegExp _debitRegex = RegExp(
    r'\b(paid(?!\s+you\b)|sent(?!\s+you\b)|debited|withdrawn|spent|deducted|dr)\b',
    caseSensitive: false,
  );

  static ParsedUpiNotification? parse({
    required String packageName,
    required String title,
    required String text,
    required DateTime timestamp,
  }) {
    final combined = '$title $text'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (combined.isEmpty ||
        _ignoreRegex.hasMatch(combined) ||
        _invalidStatusRegex.hasMatch(combined)) {
      return null;
    }

    final amountMatch = _amountRegex.firstMatch(combined);
    if (amountMatch == null) return null;

    final amountPaise = CurrencyUtils.parseRupeesToPaise(amountMatch.group(1)!);
    if (amountPaise <= 0) return null;

    final isCredit = _creditRegex.hasMatch(combined);
    final isDebit = _debitRegex.hasMatch(combined);

    if (!isCredit && !isDebit) return null;
    final type = isCredit && !isDebit ? 'credit' : 'debit';

    final upiVpa = _upiVpaRegex.firstMatch(combined)?.group(1);
    final payee =
        _extractPayee(title, text) ?? upiVpa ?? _appLabel(packageName);

    return ParsedUpiNotification(
      appName: _appLabel(packageName),
      type: type,
      amountPaise: amountPaise,
      payee: payee,
      upiVpa: upiVpa,
      timestamp: timestamp,
    );
  }

  static String? _extractPayee(String title, String text) {
    final combined = '$title $text';
    final match = RegExp(
      r'(?:to|from)\s+([A-Za-z0-9\s._@-]{2,40})(?:\s+on|\s+via|\.|!|$)',
      caseSensitive: false,
    ).firstMatch(combined);
    final raw = match?.group(1)?.trim();
    if (raw != null && raw.isNotEmpty) return raw;

    // GPay often puts payee name in title when body is "Paid ₹50"
    final cleanTitle = title.trim();
    if (cleanTitle.isNotEmpty &&
        !_amountRegex.hasMatch(cleanTitle) &&
        !cleanTitle.toLowerCase().contains('google pay') &&
        !cleanTitle.toLowerCase().contains('phonepe') &&
        !cleanTitle.toLowerCase().contains('paytm')) {
      return cleanTitle;
    }
    return null;
  }

  static String _appLabel(String packageName) {
    if (packageName.contains('nbu.paisa')) return 'Google Pay';
    if (packageName.contains('phonepe')) return 'PhonePe';
    if (packageName.contains('paytm')) return 'Paytm';
    if (packageName.contains('npci.upiapp')) return 'BHIM';
    if (packageName.contains('dreamplug')) return 'CRED';
    if (packageName.contains('canarabank')) return 'Canara ai1';
    if (packageName.contains('sbi')) return 'YONO SBI';
    if (packageName.contains('hdfc')) return 'HDFC Bank';
    if (packageName.contains('icici')) return 'ICICI iMobile';
    if (packageName.contains('axis')) return 'Axis Mobile';
    if (packageName.contains('kotak') || packageName.contains('kbank')) {
      return 'Kotak Bank';
    }
    if (packageName.contains('IndianBank')) return 'Indian Bank';
    if (packageName.contains('iob')) return 'IOB Mobile';
    if (packageName.contains('bankofbaroda')) return 'bob World';
    if (packageName == 'com.Version1') return 'PNB ONE';
    return 'Bank / UPI App';
  }
}
