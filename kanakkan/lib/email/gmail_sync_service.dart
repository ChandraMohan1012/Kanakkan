import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../data/local/daos/ledger_dao.dart';
import '../sms/dedupe_engine.dart';
import 'bank_email_parser.dart';
import 'gmail_auth_service.dart';

class RawGmailMessage {
  final String id;
  final String from;
  final String subject;
  final String body;
  final DateTime receivedAt;

  const RawGmailMessage({
    required this.id,
    required this.from,
    required this.subject,
    required this.body,
    required this.receivedAt,
  });
}

class GmailSyncSummary {
  final int fetchedCount;
  final int importedCount;
  final int deduplicatedCount;
  final int ignoredCount;
  final int unreadableCount;

  const GmailSyncSummary({
    required this.fetchedCount,
    required this.importedCount,
    required this.deduplicatedCount,
    required this.ignoredCount,
    required this.unreadableCount,
  });
}

class GmailSyncService {
  GmailSyncService({
    required this.authClient,
    BankEmailParser? parser,
    http.Client? httpClient,
    FlutterSecureStorage? secureStorage,
  })  : _parser = parser ?? BankEmailParser(),
        _http = httpClient ?? http.Client(),
        _storage = secureStorage;

  final GmailAuthClient authClient;
  final BankEmailParser _parser;
  final http.Client _http;
  final FlutterSecureStorage? _storage;

  static const _lastSyncStorageKey = 'kanakkan_gmail_last_sync_ms';

  static const _baseUrl = 'https://gmail.googleapis.com/gmail/v1/users/me';

  static String buildBankAlertQuery({DateTime? since}) {
    final buffer = StringBuffer(
      '(debited OR credited OR UPI OR "a/c" OR transaction) '
      '-category:promotions -category:social',
    );
    if (since != null) {
      final epochSeconds = since.toUtc().millisecondsSinceEpoch ~/ 1000;
      buffer.write(' after:$epochSeconds');
    }
    return buffer.toString();
  }

  Future<List<RawGmailMessage>> fetchBankAlertEmails({
    DateTime? since,
    int maxResults = 25,
    bool promptIfNecessary = false,
  }) async {
    final headers = await authClient.getAuthorizationHeaders(
      promptIfNecessary: promptIfNecessary,
    );
    if (headers == null) {
      throw StateError('Gmail is not connected or authorization expired.');
    }

    final query = buildBankAlertQuery(since: since);
    final listUri = Uri.parse('$_baseUrl/messages').replace(
      queryParameters: {
        'q': query,
        'maxResults': maxResults.toString(),
      },
    );

    final listRes = await _http.get(listUri, headers: headers);
    if (listRes.statusCode == 401 || listRes.statusCode == 403) {
      throw StateError('Gmail authorization expired. Reconnect Gmail.');
    }
    if (listRes.statusCode != 200) {
      throw Exception('Gmail list failed (${listRes.statusCode}).');
    }

    final listJson = jsonDecode(listRes.body) as Map<String, dynamic>;
    final messageRefs =
        (listJson['messages'] as List<dynamic>?) ?? const <dynamic>[];

    final results = <RawGmailMessage>[];
    for (final item in messageRefs) {
      final id = (item as Map<String, dynamic>)['id'] as String?;
      if (id == null || id.isEmpty) continue;

      final msgUri = Uri.parse('$_baseUrl/messages/$id?format=full');
      final msgRes = await _http.get(msgUri, headers: headers);
      if (msgRes.statusCode != 200) continue;

      final msgJson = jsonDecode(msgRes.body) as Map<String, dynamic>;
      results.add(_decodeMessage(id, msgJson));
    }
    return results;
  }

  Future<List<ParsedEmailTransaction>> fetchAndParseBankAlerts({
    DateTime? since,
    int maxResults = 25,
    bool promptIfNecessary = false,
  }) async {
    final rawMessages = await fetchBankAlertEmails(
      since: since,
      maxResults: maxResults,
      promptIfNecessary: promptIfNecessary,
    );
    final parsed = <ParsedEmailTransaction>[];
    for (final msg in rawMessages) {
      final result = _parser.parse(
        messageId: msg.id,
        from: msg.from,
        subject: msg.subject,
        body: msg.body,
        receivedAt: msg.receivedAt,
      );
      if (result.status == EmailParseStatus.parsed &&
          result.transaction != null) {
        parsed.add(result.transaction!);
      }
    }
    return parsed;
  }

  Future<DateTime?> _readLastSyncAt() async {
    final storage = _storage;
    if (storage == null) return null;
    try {
      final raw = await storage.read(key: _lastSyncStorageKey);
      final ms = int.tryParse(raw ?? '');
      if (ms == null || ms <= 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeLastSyncAt(DateTime timestamp) async {
    final storage = _storage;
    if (storage == null) return;
    try {
      await storage.write(
        key: _lastSyncStorageKey,
        value: timestamp.toUtc().millisecondsSinceEpoch.toString(),
      );
    } catch (_) {}
  }

  /// Syncs Gmail bank alerts into [dao] with multi-source deduplication.
  /// Never imports emails older than [minTrackingAt] (or 7 days ago when unset).
  Future<GmailSyncSummary> syncToLedger({
    required LedgerDao dao,
    DateTime? minTrackingAt,
    int maxResults = 25,
    bool promptIfNecessary = false,
  }) async {
    final now = DateTime.now().toUtc();
    final baseline =
        minTrackingAt?.toUtc() ?? now.subtract(const Duration(days: 7));
    final lastSync = await _readLastSyncAt();
    var since = lastSync != null && lastSync.isAfter(baseline)
        ? lastSync.subtract(const Duration(minutes: 10))
        : baseline;
    if (since.isBefore(baseline)) {
      since = baseline;
    }

    final rawMessages = await fetchBankAlertEmails(
      since: since,
      maxResults: maxResults,
      promptIfNecessary: promptIfNecessary,
    );

    var imported = 0;
    var deduplicated = 0;
    var ignored = 0;
    var unreadable = 0;

    for (final msg in rawMessages) {
      final res = _parser.parse(
        messageId: msg.id,
        from: msg.from,
        subject: msg.subject,
        body: msg.body,
        receivedAt: msg.receivedAt,
      );
      if (res.status == EmailParseStatus.ignored) {
        ignored++;
        continue;
      }
      if (res.status == EmailParseStatus.unreadable || res.transaction == null) {
        unreadable++;
        continue;
      }

      final txn = res.transaction!;
      final cleanRef = txn.upiRef?.trim() ?? '';
      final hash = cleanRef.isNotEmpty
          ? DedupeEngine.computeHash(
              type: txn.type,
              amountPaise: txn.amountPaise,
              last4: txn.last4 ?? '',
              timestamp: txn.timestamp,
              payee: txn.payee,
              upiRef: cleanRef,
            )
          : 'email:${txn.messageId}';

      final inserted = await dao.recordEmailTransaction(
        bankName: txn.bankName,
        type: txn.type,
        amountPaise: txn.amountPaise,
        payee: txn.payee,
        timestamp: txn.timestamp,
        dedupeHash: hash,
        last4: txn.last4,
        upiVpa: txn.upiVpa,
        reportedBalancePaise: txn.balancePaise,
        isAtmWithdrawal: txn.isAtmWithdrawal,
      );
      if (inserted) {
        imported++;
      } else {
        deduplicated++;
      }
    }

    await _writeLastSyncAt(now);
    return GmailSyncSummary(
      fetchedCount: rawMessages.length,
      importedCount: imported,
      deduplicatedCount: deduplicated,
      ignoredCount: ignored,
      unreadableCount: unreadable,
    );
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

    return RawGmailMessage(
      id: id,
      from: headerValue('From'),
      subject: headerValue('Subject'),
      body: body.isNotEmpty ? body : fallbackSnippet,
      receivedAt: receivedAt,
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
