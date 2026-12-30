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
    if (_amountRegex.allMatches(text).length > 1 ||
        _amountRegex.allMatches(title).length > 1) {
      return null;
    }
    final bodyHasAmount = _amountRegex.hasMatch(text);
    final bodyHasAction =
        _creditRegex.hasMatch(text) || _debitRegex.hasMatch(text);
    if (_amountRegex.hasMatch(title) &&
        bodyHasAmount &&
        _amountRegex.firstMatch(title)?.group(1) !=
            _amountRegex.firstMatch(text)?.group(1)) {
      return null;
    }
    final event = bodyHasAmount && bodyHasAction ? text : '$title $text';
    final combined = event.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (combined.isEmpty ||
        _invalidStatusRegex.hasMatch(title) ||
        _ignoreRegex.hasMatch(title) ||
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

    if (isCredit == isDebit) return null;
    final type = isCredit && !isDebit ? 'credit' : 'debit';

    final upiVpa = _upiVpaRegex.firstMatch(combined)?.group(1);
    final payee =
        _extractPayee(text, isCredit) ??
        (_amountRegex.hasMatch(title) && !bodyHasAmount
            ? _extractPayee(title, isCredit)
            : null) ??
        upiVpa ??
        (isCredit ? 'Unknown Sender' : 'Unknown Recipient');

    return ParsedUpiNotification(
      appName: _appLabel(packageName),
      type: type,
      amountPaise: amountPaise,
      payee: payee,
      upiVpa: upiVpa,
      timestamp: timestamp,
    );
  }

  static String? _extractPayee(String message, bool credit) {
    final line = message.trim().replaceAll(RegExp(r'\s+'), ' ');
    final marker = RegExp(
      credit ? r'\bfrom\s+' : r'\bto\s+',
      caseSensitive: false,
    );
    final m = marker.firstMatch(line);
    String? value;
    if (m != null) {
      value = line
          .substring(m.end)
          .split(
            RegExp(
              r'\s+(?:via|on|using|at|ref|upi|to|for|into)\b|[!,;()]|₹|\b(?:Rs\.?|INR)\s*\d',
              caseSensitive: false,
            ),
          )
          .first;
    } else if (credit) {
      value = RegExp(
        r'^(.{1,60}?)\s+(?:paid|sent)\s+you\b',
        caseSensitive: false,
      ).firstMatch(line)?.group(1);
    }
    final name = value?.trim().replaceFirst(RegExp(r'[.]+$'), '');
    if (name == null ||
        name.isEmpty ||
        name.length > 60 ||
        RegExp(
          r'\d{7,}|₹|https?:|^a/c\b|^account\b',
          caseSensitive: false,
        ).hasMatch(name)) {
      return null;
    }
    return name;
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
