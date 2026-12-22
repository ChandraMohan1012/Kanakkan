import '../core/constants/bank_catalog.dart';
import '../sms/sms_parser.dart';

enum EmailParseStatus { parsed, ignored, review, unreadable }

class ParsedEmailTransaction {
  final String messageId;
  final String bankName;
  final String senderDomain;
  final String type; // 'debit' or 'credit'
  final int amountPaise;
  final String? last4;
  final String payee;
  final String? upiRef;
  final String? upiVpa;
  final int? balancePaise;
  final DateTime timestamp;
  final DateTime receivedAt;
  final bool isSalaryCandidate;
  final bool isAtmWithdrawal;

  const ParsedEmailTransaction({
    required this.messageId,
    required this.bankName,
    required this.senderDomain,
    required this.type,
    required this.amountPaise,
    this.last4,
    required this.payee,
    this.upiRef,
    this.upiVpa,
    this.balancePaise,
    required this.timestamp,
    required this.receivedAt,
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

  factory EmailParseResult.review(String reason, {ParsedEmailTransaction? candidate}) =>
      EmailParseResult._(
        status: EmailParseStatus.review,
        transaction: candidate,
        reason: reason,
      );

  factory EmailParseResult.unreadable(String reason) =>
      EmailParseResult._(status: EmailParseStatus.unreadable, reason: reason);
}

/// Universal parser for Indian bank & card transaction alert emails (plain text or HTML).
class BankEmailParser {
  BankEmailParser({SmsParser? smsParser})
      : _smsParser = smsParser ?? SmsParser();

  final SmsParser _smsParser;

  static final RegExp _invalidStatusRegex = RegExp(
    r'\b(?:transaction\s+(?:has\s+)?(?:failed|declined)|payment\s+(?:failed|declined|pending|unsuccessful)|'
    r'(?:is|was)\s+(?:failed|unsuccessful|declined|pending|cancelled|canceled|rejected|timed\s*out)|'
    r'will\s+be\s+refunded|refund\s+initiated)\b',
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

  static final RegExp _mailboxRegex = RegExp(
    r'([A-Za-z0-9.!#$%&*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)',
  );

  static final RegExp _isoTimestampRegex = RegExp(
    r'\b(\d{4})-(\d{2})-(\d{2})[T\s](\d{2}):(\d{2})(?::(\d{2}))?(Z|[+-]\d{2}:?\d{2})?\b',
  );

  static final RegExp _numericDateTimeRegex = RegExp(
    r'\b(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})(?:\s+(?:at\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?\b',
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
    r'\b(\d{1,2})[-\s](Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*[-\s,]*(20\d{2}|\d{2})(?:\s+(?:at\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?\b',
    caseSensitive: false,
  );

  /// Strips HTML markup and normalizes whitespace into readable text.
  static String stripHtml(String raw) {
    if (!raw.contains('<') && !raw.contains('&')) {
      return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    var text = raw
        .replaceAll(
          RegExp(r'<style[^>]*>.*?</style>', caseSensitive: false, dotAll: true),
          ' ',
        )
        .replaceAll(
          RegExp(r'<script[^>]*>.*?</script>', caseSensitive: false, dotAll: true),
          ' ',
        )
        .replaceAll(
          RegExp(r'<(?:br|p|div|tr|li|h[1-6])[^>]*>', caseSensitive: false),
          ' ',
        )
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

  /// Extracts the actual mailbox domain from a `From` header, ignoring display names.
  static String? extractSenderDomain(String fromHeader) {
    final bracketMatch = RegExp(r'<([^<>]+)>').firstMatch(fromHeader);
    final candidate = bracketMatch?.group(1) ?? fromHeader;
    final mailbox = _mailboxRegex.firstMatch(candidate)?.group(1);
    if (mailbox == null) return null;
    final atIndex = mailbox.lastIndexOf('@');
    if (atIndex <= 0 || atIndex == mailbox.length - 1) return null;
    return mailbox.substring(atIndex + 1).trim().toLowerCase();
  }

  static bool domainMatchesAllowed(String actualDomain, String allowedDomain) {
    final actual = actualDomain.trim().toLowerCase();
    final allowed = allowedDomain.trim().toLowerCase();
    if (actual.isEmpty || allowed.isEmpty) return false;
    return actual == allowed || actual.endsWith('.$allowed');
  }

  /// Verifies sender solely by mailbox domain against [BankCatalog.supportedBanks].
  static BankProfile? matchVerifiedBankByFrom(String fromHeader) {
    final domain = extractSenderDomain(fromHeader);
    if (domain == null) return null;
    for (final bank in BankCatalog.supportedBanks) {
      for (final allowed in bank.emailDomains) {
        if (domainMatchesAllowed(domain, allowed)) {
          return bank;
        }
      }
    }
    return null;
  }

  /// Verifies aligned DMARC/DKIM/SPF authentication evidence from Gmail's
  /// `Authentication-Results` header. Absent, failed, or unaligned evidence
  /// returns false so the message is routed to manual review.
  static bool hasValidAlignedAuthentication(
    String? authResultsHeader,
    String senderDomain,
  ) {
    if (authResultsHeader == null || authResultsHeader.trim().isEmpty) {
      return false;
    }
    final lower = authResultsHeader.toLowerCase();
    if (RegExp(r'\b(?:spf|dkim|dmarc)=(?:fail|softfail|permerror|temperror)\b')
        .hasMatch(lower)) {
      return false;
    }

    // 1. DMARC pass (aligned with From domain by definition; verify header.from if present).
    final dmarcMatch = RegExp(
      r'\bdmarc=pass\b(?:[^;]*\bheader\.from=([a-z0-9.-]+))?',
    ).firstMatch(lower);
    if (dmarcMatch != null) {
      final headerFrom = dmarcMatch.group(1);
      if (headerFrom == null || domainMatchesAllowed(headerFrom, senderDomain) || domainMatchesAllowed(senderDomain, headerFrom)) {
        return true;
      }
      return false;
    }

    // 2. DKIM pass with aligned header.d or header.i domain.
    for (final m in RegExp(r'\bdkim=pass\b[^;]*\bheader\.d=([a-z0-9.-]+)')
        .allMatches(lower)) {
      final dkimDomain = m.group(1)!;
      if (domainMatchesAllowed(senderDomain, dkimDomain) ||
          domainMatchesAllowed(dkimDomain, senderDomain)) {
        return true;
      }
    }

    // 3. SPF pass with aligned smtp.mailfrom domain.
    for (final m in RegExp(
      r'\bspf=pass\b[^;]*\bsmtp\.mailfrom=[^;\s]*@([a-z0-9.-]+)',
    ).allMatches(lower)) {
      final spfDomain = m.group(1)!;
      if (domainMatchesAllowed(spfDomain, senderDomain) ||
          domainMatchesAllowed(senderDomain, spfDomain)) {
        return true;
      }
    }

    return false;
  }

  /// Parses an explicit Indian bank transaction date/time from email text.
  /// Confirmed Indian local times are interpreted in IST (UTC+05:30).
  static DateTime? extractExplicitTransactionTimestamp(String text) {
    final isoMatch = _isoTimestampRegex.firstMatch(text);
    if (isoMatch != null) {
      final parsed = DateTime.tryParse(isoMatch.group(0)!);
      if (parsed != null) return parsed.toLocal();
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
      // Construct IST (UTC+05:30) and convert to local DateTime.
      final utc = DateTime.utc(year, month, day, hour, minute, second)
          .subtract(const Duration(hours: 5, minutes: 30));
      return utc.toLocal();
    }

    int resolveHour(int rawHour, String? amPm) {
      if (amPm == null) return rawHour;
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
      final rawHour = int.tryParse(namedMatch.group(4) ?? '') ?? 12;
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
      final rawHour = int.tryParse(numMatch.group(4) ?? '') ?? 12;
      final minute = int.tryParse(numMatch.group(5) ?? '') ?? 0;
      final second = int.tryParse(numMatch.group(6) ?? '') ?? 0;
      final hour = resolveHour(rawHour, numMatch.group(7));
      return buildIst(year, month, day, hour, minute, second);
    }

    return null;
  }

  EmailParseResult parse({
    required String messageId,
    required String from,
    required String subject,
    required String body,
    required DateTime receivedAt,
    String? authenticationResults,
  }) {
    final cleanSubject = stripHtml(subject);
    final cleanBody = stripHtml(body);
    final combined = '$cleanSubject $cleanBody'.trim();

    if (combined.isEmpty) {
      return EmailParseResult.ignored('Empty email');
    }
    if (_statementOrPromoRegex.hasMatch(cleanSubject)) {
      return EmailParseResult.ignored('Statement or promotional email');
    }
    if (_invalidStatusRegex.hasMatch(combined)) {
      return EmailParseResult.ignored('Failed, pending, or declined transaction');
    }

    final senderDomain = extractSenderDomain(from);
    if (senderDomain == null) {
      return EmailParseResult.review('Missing sender email domain');
    }

    final verifiedBank = matchVerifiedBankByFrom(from);
    final bankLabel = verifiedBank?.shortName ?? 'Unknown Bank';

    final smsResult = _smsParser.parse(
      sender: bankLabel,
      body: combined,
      receivedAt: receivedAt,
    );

    if (smsResult.status == SmsParseStatus.ignored) {
      return EmailParseResult.ignored(smsResult.reason ?? 'Ignored email');
    }

    ParsedEmailTransaction? buildCandidate(DateTime ts) {
      if (smsResult.status != SmsParseStatus.parsed ||
          smsResult.transaction == null) {
        return null;
      }
      final base = smsResult.transaction!;
      final last4 = base.last4 ?? _emailLast4Regex.firstMatch(combined)?.group(1);
      final upiRef = base.upiRef ?? _emailRefRegex.firstMatch(combined)?.group(1);
      var payee = base.payee;
      if (!base.isAtmWithdrawal &&
          (payee == bankLabel || payee == 'Bank' || payee.isEmpty)) {
        final emailPayee = _emailPayeeRegex.firstMatch(combined)?.group(1)?.trim();
        if (emailPayee != null && emailPayee.isNotEmpty) {
          payee = emailPayee;
        }
      }
      return ParsedEmailTransaction(
        messageId: messageId,
        bankName: bankLabel,
        senderDomain: senderDomain,
        type: base.type,
        amountPaise: base.amountPaise,
        last4: last4,
        payee: payee,
        upiRef: upiRef,
        upiVpa: base.upiVpa,
        balancePaise: base.balancePaise,
        timestamp: ts,
        receivedAt: receivedAt,
        isSalaryCandidate: base.isSalaryCandidate,
        isAtmWithdrawal: base.isAtmWithdrawal,
      );
    }

    final explicitTs = extractExplicitTransactionTimestamp(combined);
    final candidate = buildCandidate(explicitTs ?? receivedAt);

    if (verifiedBank == null) {
      return EmailParseResult.review(
        'Unverified sender domain ($senderDomain)',
        candidate: candidate,
      );
    }

    if (!hasValidAlignedAuthentication(authenticationResults, senderDomain)) {
      return EmailParseResult.review(
        'Missing or unaligned email authentication ($senderDomain)',
        candidate: candidate,
      );
    }

    if (smsResult.status == SmsParseStatus.unreadable ||
        smsResult.transaction == null ||
        candidate == null) {
      return EmailParseResult.unreadable(
        smsResult.reason ?? 'Unreadable banking email',
      );
    }

    if (explicitTs == null) {
      return EmailParseResult.review(
        'Missing or ambiguous transaction date',
        candidate: candidate,
      );
    }

    if (candidate.last4 == null || candidate.last4!.trim().isEmpty) {
      return EmailParseResult.review(
        'Missing account suffix (last 3 or 4 digits)',
        candidate: candidate,
      );
    }

    return EmailParseResult.parsed(candidate);
  }
}
