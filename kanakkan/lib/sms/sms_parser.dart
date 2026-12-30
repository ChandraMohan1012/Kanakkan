import '../core/utils/bank_time.dart';
import '../core/utils/currency_utils.dart';

enum SmsParseStatus { parsed, ignored, unreadable }

class ParsedSmsTransaction {
  final String bankName;
  final String type; // 'debit' or 'credit'
  final int amountPaise;
  final String? last4;
  final String payee;
  final String? upiRef;
  final String? upiVpa;
  final int? balancePaise;
  final DateTime timestamp;
  final bool hasBankTime;
  final bool isSalaryCandidate;
  final bool isAtmWithdrawal;

  const ParsedSmsTransaction({
    required this.bankName,
    required this.type,
    required this.amountPaise,
    this.last4,
    required this.payee,
    this.upiRef,
    this.upiVpa,
    this.balancePaise,
    required this.timestamp,
    this.hasBankTime = false,
    this.isSalaryCandidate = false,
    this.isAtmWithdrawal = false,
  });
}

class SmsParseResult {
  final SmsParseStatus status;
  final ParsedSmsTransaction? transaction;
  final String? reason;

  const SmsParseResult._({
    required this.status,
    this.transaction,
    this.reason,
  });

  factory SmsParseResult.parsed(ParsedSmsTransaction txn) =>
      SmsParseResult._(status: SmsParseStatus.parsed, transaction: txn);

  factory SmsParseResult.ignored(String reason) =>
      SmsParseResult._(status: SmsParseStatus.ignored, reason: reason);

  factory SmsParseResult.unreadable(String reason) =>
      SmsParseResult._(status: SmsParseStatus.unreadable, reason: reason);
}

/// Bank-agnostic parser for Indian bank & UPI transaction SMS.
class SmsParser {
  SmsParser();

  static final RegExp _otpRegex = RegExp(
    r'\b(otp|one[\s-]*time[\s-]*password|verification\s*code|cvv|mpin|tpin)\b',
    caseSensitive: false,
  );

  static final RegExp _promoRegex = RegExp(
    r'\b(pre-?approved|apply\s+now|cashback\s+offer|loan\s+offer|win\s+up\s*to|flat\s+\d+%\s+off|congratulations)\b',
    caseSensitive: false,
  );

  static final RegExp _mandateStatusRegex = RegExp(
    r'\b(?:mandate|autopay|auto-?pay|e-?mandate|standing\s+instruction)\b.*\b(?:revoked|cancelled|canceled|paused|suspended|created|registered|modified|expired|deactivated|deleted|set\s*up)\b|'
    r'\b(?:revoked|cancelled|canceled|paused|suspended)\b.*\b(?:mandate|autopay|auto-?pay|e-?mandate|standing\s+instruction)\b',
    caseSensitive: false,
  );

  static final RegExp _bankContextRegex = RegExp(
    r'\b(a/c|acct|account|card|debited|credited|upi|imps|neft|rtgs|withdrawn|spent|thru|avl\.?\s*bal|avail\.?\s*bal)\b',
    caseSensitive: false,
  );

  static final RegExp _amountRegex = RegExp(
    r'(?:INR|Rs\.?|₹)\s*([0-9,]+(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );

  static final RegExp _last4Regex = RegExp(
    r'\b(?:a/c|acct|account|card)\s*(?:no\.?\s*)?[:\-]?\s*(?:ending\s*(?:with|in)?\s*)?(?:[xX*•]+[\s-]*)?(\d{3,4})\b',
    caseSensitive: false,
  );

  static final RegExp _upiRefRegex = RegExp(
    r'(?:upi\s*(?:ref|txn)?(?:\s*no\.?)?[:\s-]*|ref\s*(?:no\.?)?[:\s-]*)(\d{9,16})',
    caseSensitive: false,
  );

  static final RegExp _upiVpaRegex = RegExp(
    r'\b([a-zA-Z0-9._-]{2,}@[a-zA-Z0-9]{2,})\b',
  );

  static final RegExp _balanceRegex = RegExp(
    r'(?:total\s+)?(?:avl\.?|avail\.?)?\s*bal(?:ance)?\s*(?:is|:)?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );

  static final RegExp _salaryRegex = RegExp(
    r'\b(salary|sal\s*cr|payroll)\b',
    caseSensitive: false,
  );

  static final RegExp _atmRegex = RegExp(
    r'\b(atm|cash\s*w/?d|cash\s*withdrawal|nfs)\b',
    caseSensitive: false,
  );

  static final RegExp _debitKeywords = RegExp(
    r'\b(debited|dr|withdrawn|spent|paid|sent|transferred|deducted)\b',
    caseSensitive: false,
  );

  static final RegExp _creditKeywords = RegExp(
    r'\b(credited|cr|received|deposited|refunded)\b',
    caseSensitive: false,
  );

  SmsParseResult parse({
    required String sender,
    required String body,
    required DateTime receivedAt,
  }) {
    final normalized = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) {
      return SmsParseResult.ignored('Empty message');
    }

    if (_otpRegex.hasMatch(normalized)) {
      return SmsParseResult.ignored('OTP / security code');
    }

    if (_promoRegex.hasMatch(normalized)) {
      return SmsParseResult.ignored('Promotional message');
    }

    if (_mandateStatusRegex.hasMatch(normalized)) {
      return SmsParseResult.ignored('UPI mandate status notice');
    }

    if (!_bankContextRegex.hasMatch(normalized)) {
      return SmsParseResult.ignored('Not a banking SMS');
    }

    final amountMatch = _amountRegex.firstMatch(normalized);
    if (amountMatch == null) {
      return SmsParseResult.unreadable('Banking SMS without parseable amount');
    }

    final amountPaise = CurrencyUtils.parseRupeesToPaise(amountMatch.group(1)!);
    if (amountPaise <= 0) {
      return SmsParseResult.unreadable('Invalid amount');
    }

    final isCredit = _creditKeywords.hasMatch(normalized);
    final isDebit = _debitKeywords.hasMatch(normalized);

    if (!isCredit && !isDebit) {
      return SmsParseResult.unreadable('Unclear debit/credit direction');
    }

    // Prefer debit if both appear (e.g. "debited ... credited to merchant") unless only credit
    final type = isCredit && !isDebit ? 'credit' : 'debit';
    final isAtm = type == 'debit' && _atmRegex.hasMatch(normalized);
    final last4 = _extractFirst(_last4Regex, normalized);
    final bankName = _inferBankLabel(sender);
    final upiVpa = _extractFirst(_upiVpaRegex, normalized);
    final payee = isAtm
        ? 'ATM Cash Withdrawal'
        : (_inferPayee(normalized, type) ?? upiVpa ?? bankName);

    // Some alerts separate the printed date and time with a comma or
    // dash instead of a space. Normalize only a date next to a clock.
    final timed = normalized.replaceAllMapped(
      RegExp(
        r'\b(\d{1,2}[-/](?:\d{1,2}|[A-Za-z]{3,9})[-/](?:20\d{2}|\d{2}))\s*[,-]\s*(?=\d{1,2}:\d{2})',
      ),
      (m) => '${m[1]} ',
    );
    final at = BankTime.extractExplicitTransactionTimestamp(timed);
    return SmsParseResult.parsed(
      ParsedSmsTransaction(
        bankName: bankName,
        type: type,
        amountPaise: amountPaise,
        last4: last4,
        payee: payee,
        upiRef: _extractFirst(_upiRefRegex, normalized),
        upiVpa: upiVpa,
        balancePaise: _extractPaise(_balanceRegex, normalized),
        timestamp: at ?? receivedAt,
        hasBankTime: at != null && !at.isAfter(receivedAt.add(const Duration(minutes: 5))),
        isSalaryCandidate:
            type == 'credit' && _salaryRegex.hasMatch(normalized),
        isAtmWithdrawal: isAtm,
      ),
    );
  }

  String? _extractFirst(RegExp regex, String text) {
    return regex.firstMatch(text)?.group(1);
  }

  int? _extractPaise(RegExp regex, String text) {
    final raw = _extractFirst(regex, text);
    if (raw == null) return null;
    final parsed = CurrencyUtils.parseRupeesToPaise(raw);
    return parsed > 0 ? parsed : null;
  }

  String? _cleanPayee(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim().replaceAll(RegExp(r'^[:\s-]+|[:\s-]+$'), '');
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == 'your account' || lower == 'a/c' || lower.startsWith('a/c ')) {
      return null;
    }
    return trimmed;
  }

  String? _inferPayee(String body, String type) {
    final patterns = [
      RegExp(
        r'(?:trf\s+to|towards|to|at)\s+(?!your\s+account)([A-Za-z0-9\s._@-]{2,35}?)(?=\s+(?:on|via|Ref|UPI|Avl|Avail|Bal)\b|\.|,|;|$)',
        caseSensitive: false,
      ),
      if (type == 'credit')
        RegExp(
          r'(?:from|by|info[:\s]*)\s*([A-Za-z0-9\s._@-]{2,35}?)(?=\s+(?:on|via|Ref|UPI|Avl|Avail|Bal)\b|\.|,|;|$)',
          caseSensitive: false,
        ),
    ];

    for (final regex in patterns) {
      final candidate = _cleanPayee(regex.firstMatch(body)?.group(1));
      if (candidate != null) return candidate;
    }
    return null;
  }

  String _inferBankLabel(String sender) {
    final clean = sender.replaceAll(RegExp(r'^[A-Z]{2}-|-[A-Z]$'), '').trim();
    return clean.isEmpty ? 'Bank' : clean;
  }
}
