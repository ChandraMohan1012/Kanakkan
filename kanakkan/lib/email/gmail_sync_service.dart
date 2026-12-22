import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../core/constants/bank_catalog.dart';
import '../data/local/daos/ledger_dao.dart';
import '../sms/dedupe_engine.dart';
import 'bank_email_parser.dart';
import 'gmail_auth_service.dart';

class GmailAuthException implements Exception {
  final String message;
  const GmailAuthException(this.message);
  @override
  String toString() => message;
}

class RawGmailMessage {
  final String id;
  final String from;
  final String subject;
  final String body;
  final DateTime receivedAt;
  final String? authenticationResults;

  const RawGmailMessage({
    required this.id,
    required this.from,
    required this.subject,
    required this.body,
    required this.receivedAt,
    this.authenticationResults,
  });
}

class EmailReviewItem {
  final String messageId;
  final String senderDomain;
  final String reason;
  final String? bankName;
  final int? amountPaise;
  final DateTime receivedAt;

  const EmailReviewItem({
    required this.messageId,
    required this.senderDomain,
    required this.reason,
    this.bankName,
    this.amountPaise,
    required this.receivedAt,
  });
}

class GmailSyncSummary {
  final int fetchedCount;
  final int importedCount;
  final int deduplicatedCount;
  final int ignoredCount;
  final int reviewCount;
  final int beforeCutoffCount;
  final int failedCount;
  final bool isComplete;
  final List<EmailReviewItem> reviewItems;

  const GmailSyncSummary({
    required this.fetchedCount,
    required this.importedCount,
    required this.deduplicatedCount,
    required this.ignoredCount,
    this.reviewCount = 0,
    this.beforeCutoffCount = 0,
    this.failedCount = 0,
    this.isComplete = true,
    this.reviewItems = const [],
  });
}

class GmailFetchPageResult {
  final List<RawGmailMessage> messages;
  final int failedCount;
  final bool isComplete;

  const GmailFetchPageResult({
    required this.messages,
    required this.failedCount,
    required this.isComplete,
  });
}

class GmailSyncService {
  GmailSyncService({
    required this.authClient,
    BankEmailParser? parser,
    http.Client? httpClient,
    FlutterSecureStorage? secureStorage,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delayFn,
  })  : _parser = parser ?? BankEmailParser(),
        _http = httpClient ?? http.Client(),
        _storage = secureStorage,
        _clock = clock ?? DateTime.now,
        _delayFn = delayFn ?? Future<void>.delayed;

  final GmailAuthClient authClient;
  final BankEmailParser _parser;
  final http.Client _http;
  final FlutterSecureStorage? _storage;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _delayFn;

  static const _baseUrl = 'https://gmail.googleapis.com/gmail/v1/users/me';
  static final Set<String> _inFlightAccounts = <String>{};

  static String accountScopeHash(String kanakkanUserId, String gmailEmail) {
    final uid = kanakkanUserId.trim();
    final email = gmailEmail.trim().toLowerCase();
    if (uid.isEmpty || email.isEmpty) {
      throw StateError('Both Kanakkan user ID and Gmail email are required.');
    }
    return sha256.convert(utf8.encode('$uid|$email')).toString().substring(0, 24);
  }

  static String cursorKeyForAccount({
    required String kanakkanUserId,
    required String gmailEmail,
  }) {
    return 'kanakkan_gmail_last_sync_ms_${accountScopeHash(kanakkanUserId, gmailEmail)}';
  }

  static String optInKeyForAccount({
    required String kanakkanUserId,
    required String gmailEmail,
  }) {
    return 'kanakkan_gmail_auto_import_${accountScopeHash(kanakkanUserId, gmailEmail)}';
  }

  Future<bool> isAutoImportEnabled({
    required String kanakkanUserId,
    required String gmailEmail,
  }) async {
    final storage = _storage;
    if (storage == null) return false;
    try {
      final key = optInKeyForAccount(
        kanakkanUserId: kanakkanUserId,
        gmailEmail: gmailEmail,
      );
      return (await storage.read(key: key)) == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<void> setAutoImportEnabled({
    required String kanakkanUserId,
    required String gmailEmail,
    required bool enabled,
  }) async {
    final storage = _storage;
    if (storage == null) {
      throw StateError('Secure storage unavailable to save Gmail import setting.');
    }
    final key = optInKeyForAccount(
      kanakkanUserId: kanakkanUserId,
      gmailEmail: gmailEmail,
    );
    if (enabled) {
      await storage.write(key: key, value: 'true');
      final verified = await storage.read(key: key);
      if (verified != 'true') {
        throw StateError('Failed to persist Gmail auto-import preference.');
      }
    } else {
      await storage.delete(key: key);
    }
  }

  static String buildBankAlertQuery({
    DateTime? since,
    DateTime? until,
  }) {
    final domains = <String>{
      for (final bank in BankCatalog.supportedBanks) ...bank.emailDomains,
    }.toList()
      ..sort();
    final fromClause = domains.isNotEmpty ? 'from:(${domains.join(' OR ')}) ' : '';
    final buffer = StringBuffer(
      '$fromClause(debited OR credited OR UPI OR "a/c" OR transaction) '
      '-category:promotions -category:social',
    );
    if (since != null) {
      final epochSeconds = since.toUtc().millisecondsSinceEpoch ~/ 1000;
      buffer.write(' after:$epochSeconds');
    }
    if (until != null) {
      final epochSeconds = until.toUtc().millisecondsSinceEpoch ~/ 1000;
      buffer.write(' before:$epochSeconds');
    }
    return buffer.toString();
  }

  Future<http.Response> _getWithRetry(
    Uri uri,
    Map<String, String> headers, {
    int maxAttempts = 3,
  }) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final res = await _http.get(uri, headers: headers);
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw const GmailAuthException(
          'Gmail authorization expired. Reconnect Gmail.',
        );
      }
      if ((res.statusCode == 429 || res.statusCode >= 500) &&
          attempt < maxAttempts - 1) {
        await _delayFn(Duration(milliseconds: 250 * (1 << attempt)));
        continue;
      }
      return res;
    }
    throw Exception('Gmail request failed after retries.');
  }

  Future<GmailFetchPageResult> fetchBankAlertEmailsPaged({
    DateTime? since,
    DateTime? until,
    int pageSize = 25,
    int maxPages = 10,
    bool promptIfNecessary = false,
  }) async {
    final headers = await authClient.getAuthorizationHeaders(
      promptIfNecessary: promptIfNecessary,
    );
    if (headers == null) {
      throw const GmailAuthException(
        'Gmail is not connected or authorization expired.',
      );
    }

    final query = buildBankAlertQuery(since: since, until: until);
    final results = <RawGmailMessage>[];
    var failedCount = 0;
    var pageCount = 0;
    var isComplete = true;
    String? pageToken;

    do {
      if (pageCount >= maxPages) {
        isComplete = false;
        break;
      }
      pageCount++;

      final params = <String, String>{
        'q': query,
        'maxResults': pageSize.toString(),
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };
      final listUri = Uri.parse('$_baseUrl/messages').replace(
        queryParameters: params,
      );

      final listRes = await _getWithRetry(listUri, headers);
      if (listRes.statusCode != 200) {
        throw Exception('Gmail list failed (${listRes.statusCode}).');
      }

      final listJson = jsonDecode(listRes.body) as Map<String, dynamic>;
      final messageRefs =
          (listJson['messages'] as List<dynamic>?) ?? const <dynamic>[];

      for (final item in messageRefs) {
        final id = (item as Map<String, dynamic>)['id'] as String?;
        if (id == null || id.isEmpty) continue;

        final msgUri = Uri.parse('$_baseUrl/messages/$id?format=full');
        try {
          final msgRes = await _getWithRetry(msgUri, headers);
          if (msgRes.statusCode != 200) {
            failedCount++;
            isComplete = false;
            continue;
          }
          final msgJson = jsonDecode(msgRes.body) as Map<String, dynamic>;
          results.add(_decodeMessage(id, msgJson));
        } on GmailAuthException {
          rethrow;
        } catch (_) {
          failedCount++;
          isComplete = false;
        }
      }

      pageToken = listJson['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);

    return GmailFetchPageResult(
      messages: results,
      failedCount: failedCount,
      isComplete: isComplete,
    );
  }

  Future<List<RawGmailMessage>> fetchBankAlertEmails({
    DateTime? since,
    DateTime? until,
    int maxResults = 25,
    bool promptIfNecessary = false,
  }) async {
    final paged = await fetchBankAlertEmailsPaged(
      since: since,
      until: until,
      pageSize: maxResults,
      promptIfNecessary: promptIfNecessary,
    );
    return paged.messages;
  }

  Future<DateTime?> _readLastSyncAt(String cursorKey) async {
    final storage = _storage;
    if (storage == null) return null;
    try {
      final raw = await storage.read(key: cursorKey);
      final ms = int.tryParse(raw ?? '');
      if (ms == null || ms <= 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeLastSyncAt(String cursorKey, DateTime timestamp) async {
    final storage = _storage;
    if (storage == null) return;
    try {
      await storage.write(
        key: cursorKey,
        value: timestamp.toUtc().millisecondsSinceEpoch.toString(),
      );
    } catch (_) {}
  }

  /// Syncs or previews Gmail bank alerts into [dao] with account-scoped cursor
  /// tracking, opt-in gating, strict sender/date verification, and multi-source dedupe.
  /// When [dryRun] is true, no ledger rows, review items, or checkpoints are written.
  Future<GmailSyncSummary> syncToLedger({
    required LedgerDao dao,
    required String kanakkanUserId,
    String? gmailEmail,
    DateTime? minTrackingAt,
    int pageSize = 25,
    int maxPages = 10,
    bool promptIfNecessary = false,
    bool dryRun = false,
    bool requireOptIn = true,
  }) async {
    final activeAccount = await authClient.currentAccount();
    final resolvedEmail = (gmailEmail ?? activeAccount?.email ?? '')
        .trim()
        .toLowerCase();
    if (resolvedEmail.isEmpty ||
        (activeAccount != null &&
            activeAccount.email.trim().toLowerCase() != resolvedEmail)) {
      throw const GmailAuthException(
        'Connected Gmail account does not match the expected mailbox.',
      );
    }

    final scopeHash = accountScopeHash(kanakkanUserId, resolvedEmail);
    final cursorKey = cursorKeyForAccount(
      kanakkanUserId: kanakkanUserId,
      gmailEmail: resolvedEmail,
    );

    if (!dryRun &&
        requireOptIn &&
        !(await isAutoImportEnabled(
          kanakkanUserId: kanakkanUserId,
          gmailEmail: resolvedEmail,
        ))) {
      throw StateError(
        'Gmail auto-import is disabled. Run a read-only preview and enable it first.',
      );
    }

    if (_inFlightAccounts.contains(scopeHash)) {
      throw StateError('Gmail sync already in progress for this account.');
    }
    _inFlightAccounts.add(scopeHash);

    try {
      final syncStartedAt = _clock().toUtc();
      final baseline = minTrackingAt?.toUtc() ?? syncStartedAt;
      final lastSync = await _readLastSyncAt(cursorKey);
      var since = lastSync != null && lastSync.isAfter(baseline)
          ? lastSync.subtract(const Duration(minutes: 10))
          : baseline;
      if (since.isBefore(baseline)) {
        since = baseline;
      }

      final pageResult = await fetchBankAlertEmailsPaged(
        since: since,
        until: syncStartedAt.add(const Duration(seconds: 1)),
        pageSize: pageSize,
        maxPages: maxPages,
        promptIfNecessary: promptIfNecessary,
      );

      var imported = 0;
      var deduplicated = 0;
      var ignored = 0;
      var review = 0;
      var beforeCutoff = 0;
      final reviewItems = <EmailReviewItem>[];

      for (final msg in pageResult.messages) {
        final res = _parser.parse(
          messageId: msg.id,
          from: msg.from,
          subject: msg.subject,
          body: msg.body,
          receivedAt: msg.receivedAt,
          authenticationResults: msg.authenticationResults,
        );
        if (res.status == EmailParseStatus.ignored) {
          ignored++;
          continue;
        }
        if (res.status == EmailParseStatus.review ||
            res.status == EmailParseStatus.unreadable ||
            res.transaction == null) {
          review++;
          final candidate = res.transaction;
          final domain =
              BankEmailParser.extractSenderDomain(msg.from) ?? 'unknown';
          final reason = res.reason ?? 'Requires manual review';
          reviewItems.add(
            EmailReviewItem(
              messageId: msg.id,
              senderDomain: domain,
              reason: reason,
              bankName: candidate?.bankName,
              amountPaise: candidate?.amountPaise,
              receivedAt: msg.receivedAt,
            ),
          );
          if (!dryRun && candidate != null && candidate.amountPaise > 0) {
            await dao.upsertEmailReviewItem(
              ownerScope: scopeHash,
              messageId: msg.id,
              bankName: candidate.bankName,
              senderDomain: domain,
              type: candidate.type,
              amountPaise: candidate.amountPaise,
              last4: candidate.last4,
              payee: candidate.payee,
              upiRef: candidate.upiRef,
              upiVpa: candidate.upiVpa,
              reason: reason,
              transactionTimestamp: candidate.timestamp,
              receivedAt: msg.receivedAt,
            );
          }
          continue;
        }

        final txn = res.transaction!;
        final cleanRef = DedupeEngine.normalizeRef(txn.upiRef);
        final hash = cleanRef != null
            ? DedupeEngine.computeHash(
                type: txn.type,
                amountPaise: txn.amountPaise,
                last4: txn.last4 ?? '',
                timestamp: txn.timestamp,
                payee: txn.payee,
                upiRef: cleanRef,
              )
            : 'email:$scopeHash:${txn.messageId}';

        final outcome = await dao.recordEmailTransaction(
          bankName: txn.bankName,
          type: txn.type,
          amountPaise: txn.amountPaise,
          payee: txn.payee,
          timestamp: txn.timestamp,
          receivedAt: txn.receivedAt,
          dedupeHash: hash,
          last4: txn.last4,
          upiVpa: txn.upiVpa,
          reportedBalancePaise: txn.balancePaise,
          isAtmWithdrawal: txn.isAtmWithdrawal,
          minTrackingAt: minTrackingAt,
          dryRun: dryRun,
        );

        switch (outcome) {
          case EmailRecordOutcome.inserted:
            imported++;
          case EmailRecordOutcome.deduplicated:
            deduplicated++;
          case EmailRecordOutcome.beforeCutoff:
            beforeCutoff++;
          case EmailRecordOutcome.review:
            review++;
            const reason = 'Account match ambiguous or missing';
            reviewItems.add(
              EmailReviewItem(
                messageId: msg.id,
                senderDomain: txn.senderDomain,
                reason: reason,
                bankName: txn.bankName,
                amountPaise: txn.amountPaise,
                receivedAt: txn.receivedAt,
              ),
            );
            if (!dryRun) {
              await dao.upsertEmailReviewItem(
                ownerScope: scopeHash,
                messageId: msg.id,
                bankName: txn.bankName,
                senderDomain: txn.senderDomain,
                type: txn.type,
                amountPaise: txn.amountPaise,
                last4: txn.last4,
                payee: txn.payee,
                upiRef: txn.upiRef,
                upiVpa: txn.upiVpa,
                reason: reason,
                transactionTimestamp: txn.timestamp,
                receivedAt: txn.receivedAt,
              );
            }
        }
      }

      if (!dryRun && pageResult.isComplete && pageResult.failedCount == 0) {
        await _writeLastSyncAt(cursorKey, syncStartedAt);
      }

      return GmailSyncSummary(
        fetchedCount: pageResult.messages.length,
        importedCount: imported,
        deduplicatedCount: deduplicated,
        ignoredCount: ignored,
        reviewCount: review,
        beforeCutoffCount: beforeCutoff,
        failedCount: pageResult.failedCount,
        isComplete: pageResult.isComplete,
        reviewItems: reviewItems,
      );
    } finally {
      _inFlightAccounts.remove(scopeHash);
    }
  }

  static RawGmailMessage _decodeMessage(
    String id,
    Map<String, dynamic> msgJson,
  ) {
    final payload =
        (msgJson['payload'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final headers = (payload['headers'] as List<dynamic>?) ?? const <dynamic>[];

    String headerValue(String name) {
      final lower = name.toLowerCase();
      for (final h in headers) {
        final map = h as Map<String, dynamic>;
        if ((map['name'] as String?)?.toLowerCase() == lower) {
          return (map['value'] as String?) ?? '';
        }
      }
      return '';
    }

    final internalMs = int.tryParse(
      (msgJson['internalDate'] as String?) ?? '',
    );
    final receivedAt = internalMs != null
        ? DateTime.fromMillisecondsSinceEpoch(internalMs, isUtc: true).toLocal()
        : DateTime.now();

    final body = _extractBody(payload);
    final fallbackSnippet = (msgJson['snippet'] as String?) ?? '';
    final authResults = headerValue('Authentication-Results');

    return RawGmailMessage(
      id: id,
      from: headerValue('From'),
      subject: headerValue('Subject'),
      body: body.isNotEmpty ? body : fallbackSnippet,
      receivedAt: receivedAt,
      authenticationResults: authResults.isEmpty ? null : authResults,
    );
  }

  static String _extractBody(Map<String, dynamic> part) {
    final mimeType = (part['mimeType'] as String?)?.toLowerCase() ?? '';
    final bodyMap = part['body'] as Map<String, dynamic>?;
    final data = bodyMap?['data'] as String?;

    if (data != null &&
        data.isNotEmpty &&
        (mimeType == 'text/plain' || mimeType == 'text/html' || mimeType.isEmpty)) {
      return _decodeBase64Url(data);
    }

    final parts = (part['parts'] as List<dynamic>?) ?? const <dynamic>[];
    String? htmlFallback;
    for (final child in parts) {
      final childMap = child as Map<String, dynamic>;
      final childMime = (childMap['mimeType'] as String?)?.toLowerCase() ?? '';
      if (childMime == 'text/plain') {
        final plain = _extractBody(childMap);
        if (plain.isNotEmpty) return plain;
      } else {
        final candidate = _extractBody(childMap);
        if (candidate.isNotEmpty) {
          if (!childMime.contains('html')) return candidate;
          htmlFallback ??= candidate;
        }
      }
    }
    return htmlFallback ?? '';
  }

  static String _decodeBase64Url(String raw) {
    try {
      final normalized = base64Url.normalize(raw.trim());
      return utf8.decode(base64Url.decode(normalized), allowMalformed: true);
    } catch (_) {
      return '';
    }
  }
}
