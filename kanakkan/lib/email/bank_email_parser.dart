import '../core/constants/bank_catalog.dart';
import '../sms/sms_parser.dart';

enum EmailParseStatus { parsed, ignored, unreadable }

class ParsedEmailTransaction {
  final String messageId;
  final String bankName;
  final String type; // 'debit' or 'credit'
  final int amountPaise;
  final String? last4;
  final String payee;
  final String? upiRef;
  final String? upiVpa;
  final int? balancePaise;
  final DateTime timestamp;
  final bool isSalaryCandidate;
  final bool isAtmWithdrawal;

  const ParsedEmailTransaction({
    required this.messageId,
    required this.bankName,
    required this.type,
    required this.amountPaise,
    this.last4,
    required this.payee,
    this.upiRef,
    this.upiVpa,
    this.balancePaise,
    required this.timestamp,
    this.isSalaryCandidate = false,
    this.isAtmWithdrawal = false,
  });
}

class EmailParseResult {
  final EmailParseStatus status;
  final ParsedEmailTransaction? transaction;
  final String? reason;

  const EmailParseResult._({
    required this.status,
    this.transaction,
    this.reason,
  });

  factory EmailParseResult.parsed(ParsedEmailTransaction txn) =>
      EmailParseResult._(status: EmailParseStatus.parsed, transaction: txn);

  factory EmailParseResult.ignored(String reason) =>
      EmailParseResult._(status: EmailParseStatus.ignored, reason: reason);

  factory EmailParseResult.unreadable(String reason) =>
      EmailParseResult._(status: EmailParseStatus.unreadable, reason: reason);
}

/// Universal parser for Indian bank & card transaction alert emails (plain text or HTML).
class BankEmailParser {
  BankEmailParser({SmsParser? smsParser})
      : _smsParser = smsParser ?? SmsParser();

  final SmsParser _smsParser;

  static final RegExp _invalidStatusRegex = RegExp(
    r'\b(?:failed|unsuccessful|declined|pending|processing|'
    r'cancelled|canceled|rejected|timed out|not successful|'
    r'will be refunded|refund initiated)\b',
    caseSensitive: false,
  );

  static final RegExp _statementOrPromoRegex = RegExp(
    r'\b(?:e-?statement|monthly\s+statement|account\s+statement|'
    r'credit\s+card\s+statement|payment\s+due\s+reminder|'
    r'pre-?approved|apply\s+now|loan\s+offer|cashback\s+offer)\b',
    caseSensitive: false,
  );

  static final RegExp _emailLast4Regex = RegExp(
    r'(?:a/c|acct|account|card)\s*(?:no\.?\s*)?(?:ending\s*(?:with|in)?\s*)?(?:[xX*•]+\s*)?(\d{3,4})\b',
    caseSensitive: false,
  );

  static final RegExp _emailRefRegex = RegExp(
    r'(?:upi\s*(?:ref|txn)?(?:\s*no\.?)?|reference\s*(?:no\.?|number)?|rrn|txn\s*id)[:\s#-]*([A-Za-z0-9]{8,22})',
    caseSensitive: false,
  );

  static final RegExp _emailPayeeRegex = RegExp(
    r'(?:to\s+vpa|vpa|merchant|at|towards|trf\s+to|to)\s+([A-Za-z0-9\s._@-]{2,40}?)(?=\s+(?:on|via|for|ref|rrn|upi|avl|avail|bal)\b|\.|,|;|$)',
    caseSensitive: false,
  );

  /// Strips HTML markup and normalizes whitespace into readable text.
  static String stripHtml(String raw) {
    if (!raw.contains('<') && !raw.contains('&')) {
      return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    var text = raw
        .replaceAll(RegExp(r'<style[^>]*>.*?</style>', caseSensitive: false, dotAll: true), ' ')
        .replaceAll(RegExp(r'<script[^>]*>.*?</script>', caseSensitive: false, dotAll: true), ' ')
        .replaceAll(RegExp(r'<(?:br|p|div|tr|li|h[1-6])[^>]*>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ');

    text = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#8377;', '₹')
        .replaceAll('&#x20b9;', '₹');

    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String inferBankName({
    required String from,
    required String subject,
    required String body,
  }) {
    final fromLower = from.toLowerCase();
    for (final bank in BankCatalog.supportedBanks) {
      for (final domain in bank.emailDomains) {
        if (fromLower.contains(domain.toLowerCase())) {
          return bank.shortName;
        }
      }
    }
    final bySubject = BankCatalog.findByName('$from $subject');
    if (bySubject != null) return bySubject.shortName;

    final byBody = BankCatalog.findByName(body);
    if (byBody != null) return byBody.shortName;

    return 'Bank';
  }

  EmailParseResult parse({
    required String messageId,
    required String from,
    required String subject,
    required String body,
    required DateTime receivedAt,
  }) {
    final cleanSubject = stripHtml(subject);
    final cleanBody = stripHtml(body);
    final combined = '$cleanSubject $cleanBody'.trim();

    if (combined.isEmpty) {
      return EmailParseResult.ignored('Empty email');
    }
    if (_invalidStatusRegex.hasMatch(combined)) {
      return EmailParseResult.ignored('Failed, pending, or declined transaction');
    }
    if (_statementOrPromoRegex.hasMatch(cleanSubject)) {
      return EmailParseResult.ignored('Statement or promotional email');
    }

    final bankName = inferBankName(
      from: from,
      subject: cleanSubject,
      body: cleanBody,
    );

    final smsResult = _smsParser.parse(
      sender: bankName,
      body: combined,
      receivedAt: receivedAt,
    );

    if (smsResult.status == SmsParseStatus.ignored) {
      return EmailParseResult.ignored(smsResult.reason ?? 'Ignored email');
    }
    if (smsResult.status == SmsParseStatus.unreadable ||
        smsResult.transaction == null) {
      return EmailParseResult.unreadable(
        smsResult.reason ?? 'Unreadable banking email',
      );
    }

    final base = smsResult.transaction!;
    final last4 = base.last4 ?? _emailLast4Regex.firstMatch(combined)?.group(1);
    final upiRef = base.upiRef ?? _emailRefRegex.firstMatch(combined)?.group(1);
    var payee = base.payee;
    if (!base.isAtmWithdrawal &&
        (payee == bankName || payee == 'Bank' || payee.isEmpty)) {
      final emailPayee = _emailPayeeRegex.firstMatch(combined)?.group(1)?.trim();
      if (emailPayee != null && emailPayee.isNotEmpty) {
        payee = emailPayee;
      }
    }

    return EmailParseResult.parsed(
      ParsedEmailTransaction(
        messageId: messageId,
        bankName: bankName,
        type: base.type,
        amountPaise: base.amountPaise,
        last4: last4,
        payee: payee,
        upiRef: upiRef,
        upiVpa: base.upiVpa,
        balancePaise: base.balancePaise,
        timestamp: receivedAt,
        isSalaryCandidate: base.isSalaryCandidate,
        isAtmWithdrawal: base.isAtmWithdrawal,
      ),
    );
  }
}
