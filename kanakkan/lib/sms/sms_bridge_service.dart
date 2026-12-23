import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import '../data/local/daos/ledger_dao.dart';
import 'dedupe_engine.dart';
import 'sms_parser.dart';
import 'upi_notification_parser.dart';

class RawSmsMessage {
  final String sender;
  final String body;
  final DateTime timestamp;

  const RawSmsMessage({
    required this.sender,
    required this.body,
    required this.timestamp,
  });

  factory RawSmsMessage.fromMap(Map<dynamic, dynamic> map) {
    final tsMillis = (map['timestamp'] as num?)?.toInt();
    return RawSmsMessage(
      sender: (map['sender'] as String?) ?? '',
      body: (map['body'] as String?) ?? '',
      timestamp: tsMillis != null
          ? DateTime.fromMillisecondsSinceEpoch(tsMillis)
          : DateTime.now(),
    );
  }
}

class RawUpiNotification {
  final String packageName;
  final String title;
  final String text;
  final DateTime timestamp;

  const RawUpiNotification({
    required this.packageName,
    required this.title,
    required this.text,
    required this.timestamp,
  });

  factory RawUpiNotification.fromMap(Map<dynamic, dynamic> map) {
    final tsMillis = (map['timestamp'] as num?)?.toInt();
    return RawUpiNotification(
      packageName: (map['packageName'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      text: (map['text'] as String?) ?? '',
      timestamp: tsMillis != null
          ? DateTime.fromMillisecondsSinceEpoch(tsMillis)
          : DateTime.now(),
    );
  }
}

class SmsBridgeService {
  static const MethodChannel _methodChannel = MethodChannel(
    'com.kanakkan/sms_methods',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.kanakkan/sms_stream',
  );
  static const EventChannel _upiNotifChannel = EventChannel(
    'com.kanakkan/upi_notif_stream',
  );

  final SmsParser parser;
  final LedgerDao dao;

  StreamSubscription<dynamic>? _subscription;
  StreamSubscription<dynamic>? _upiNotifSubscription;
  Future<void> _serialQueue = Future.value();

  SmsBridgeService({required this.parser, required this.dao});

  Future<bool> checkPermissions() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'checkPermissions',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<
    ({bool smsGranted, bool notifEnabled, DateTime? lastListenerBoundAt})
  >
  readNativeCaptureHealth() async {
    bool smsGranted = false;
    bool notifEnabled = false;
    DateTime? lastBoundAt;
    try {
      smsGranted =
          (await _methodChannel.invokeMethod<bool>('checkPermissions')) ??
          false;
      final res = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getCaptureHealthNative',
      );
      if (res != null) {
        notifEnabled = (res['notifAccess'] as bool?) ?? false;
        final boundMs = (res['lastListenerBoundAt'] as num?)?.toInt() ?? 0;
        if (boundMs > 0) {
          lastBoundAt = DateTime.fromMillisecondsSinceEpoch(boundMs);
        }
      }
    } on MissingPluginException {
      // Desktop / test environment without Android channel
    } catch (_) {
      // Ignore native channel errors
    }
    return (
      smsGranted: smsGranted,
      notifEnabled: notifEnabled,
      lastListenerBoundAt: lastBoundAt,
    );
  }

  static Future<void> updateHomeWidget({
    required String totalText,
    required String cashText,
    required String bankText,
  }) async {
    try {
      await _methodChannel.invokeMethod<bool>('updateHomeWidget', {
        'totalText': totalText,
        'cashText': cashText,
        'bankText': bankText,
      });
    } on MissingPluginException {
      // Desktop / test environment
    } catch (_) {
      // Ignore widget sync errors
    }
  }

  static Future<bool> consumeQuickSpendLaunch() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'consumeQuickSpendLaunch',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestPermissions() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'requestPermissions',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> checkNotificationAccess() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'checkNotificationAccess',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> openNotificationSettings() async {
    try {
      await _methodChannel.invokeMethod<bool>('openNotificationSettings');
    } on MissingPluginException {
      // Non-Android platform
    } on PlatformException {
      // Ignore
    }
  }

  Future<int> refreshInbox({int limit = 200}) async {
    if (!await checkPermissions()) return 0;
    final settings = await dao.watchSettings().first;
    if (settings == null || !settings.onboardingCompleted) return 0;
    return scanInbox(
      limit: limit,
      minTimestamp: settings.trackingStartAt ?? settings.updatedAt,
    );
  }

  Future<void> _receive(Map<dynamic, dynamic> event) async {
    try {
      if (event['inboxChanged'] == true) {
        await refreshInbox(limit: 20);
        return;
      }
      final sms = RawSmsMessage.fromMap(event);
      await _enqueue(() async {
        final settings = await dao.watchSettings().first;
        if (settings == null || !settings.onboardingCompleted) return false;
        final cutoff = settings.trackingStartAt ?? settings.updatedAt;
        if (sms.timestamp.isBefore(cutoff)) return false;
        return processIncomingSms(sms, minTimestamp: cutoff);
      });
    } catch (_) {
      // No raw message in logs. The next resume scan can retry the import.
      debugPrint('SMS processing failed. Will retry on resume.');
    }
  }

  void startRealtimeListener() {
    if (_subscription == null) {
      try {
        _subscription = _eventChannel.receiveBroadcastStream().listen((
          dynamic event,
        ) {
          if (event is Map) {
            unawaited(_receive(event));
          }
        }, onError: (_) {});
      } on MissingPluginException {
        // Non-Android platform
      }
    }

    if (_upiNotifSubscription == null) {
      try {
        _upiNotifSubscription = _upiNotifChannel
            .receiveBroadcastStream()
            .listen((dynamic event) {
              if (event is Map) {
                final notif = RawUpiNotification.fromMap(event);
                _enqueue(() => processIncomingUpiNotification(notif));
              }
            }, onError: (_) {});
      } on MissingPluginException {
        // Non-Android platform
      }
    }
  }

  Future<void> stopRealtimeListener() async {
    await _subscription?.cancel();
    _subscription = null;
    await _upiNotifSubscription?.cancel();
    _upiNotifSubscription = null;
  }

  Future<int> scanInbox({
    int limit = 200,
    int daysBack = 60,
    DateTime? minTimestamp,
  }) async {
    try {
      final rawList = await _methodChannel.invokeMethod<List<dynamic>>(
        'scanInbox',
        {'limit': limit, 'daysBack': daysBack},
      );
      if (rawList == null || rawList.isEmpty) return 0;

      final page = <(RawSmsMessage, SmsParseResult)>[];
      final hashes = <String>{};
      for (final item in rawList) {
        if (item is! Map) continue;
        final msg = RawSmsMessage.fromMap(item);
        if (minTimestamp != null && msg.timestamp.isBefore(minTimestamp)) continue;
        final result = parser.parse(sender: msg.sender, body: msg.body, receivedAt: msg.timestamp);
        if (result.status == SmsParseStatus.ignored) continue;
        page.add((msg, result));
        final txn = result.transaction;
        if (txn == null || (!txn.hasBankTime && !allowReceiptTime(msg, txn, DateTime.now()))) continue;
        hashes.add(_hash(txn, txn.timestamp));
        hashes.add(_hash(txn, msg.timestamp));
      }
      if (page.isEmpty) return 0;
      return await _enqueue(() => dao.importPage<int>(
        hashes: hashes,
        receiptTimes: page.map((p) => p.$1.timestamp),
        eventTimes: page.map((p) => p.$2.transaction?.timestamp).whereType<DateTime>(),
        run: (batchDao) async {
          var imported = 0;
          for (final (msg, result) in page) {
            if (await _saveSms(batchDao, msg, result, minTimestamp)) {
              imported++;
            }
          }
          return imported;
        },
      ));
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _serialQueue = _serialQueue.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Parses and persists a single SMS. Returns true if a new transaction was saved.
  Future<bool> processIncomingSms(RawSmsMessage sms, {DateTime? minTimestamp}) async {
    final result = parser.parse(
      sender: sms.sender,
      body: sms.body,
      receivedAt: sms.timestamp,
    );

    return _saveSms(dao, sms, result, minTimestamp);
  }


  // Canara prints only a calendar date in these two UPI templates.
  // Keep hasBankTime truthful and never infer a clock for historical scans.
  static bool allowReceiptTime(RawSmsMessage sms, ParsedSmsTransaction txn,
      DateTime now) {
    final age = now.difference(sms.timestamp);
    if (age.isNegative || age > const Duration(minutes: 5) ||
        txn.timestamp != sms.timestamp || txn.upiRef == null ||
        txn.last4 == null || txn.balancePaise == null ||
        !RegExp(r'^(?:[A-Z]{2}-)?CANBNK(?:-S)?ParsedSmsTransaction txn, DateTime at) => DedupeEngine.computeHash(
    type: txn.type, amountPaise: txn.amountPaise, last4: txn.last4 ?? '0000',
    timestamp: at, payee: txn.payee, upiRef: txn.upiRef,
  );

  Future<bool> _saveSms(LedgerDao dao, RawSmsMessage sms, SmsParseResult result,
      DateTime? minTimestamp) async {
    if (result.status == SmsParseStatus.ignored) {
      return false;
    }

    if (result.status == SmsParseStatus.unreadable ||
        result.transaction == null) {
      await dao.saveUnreadableSms(
        sender: sms.sender,
        body: sms.body,
        receivedAt: sms.timestamp,
      );
      return false;
    }

    final txn = result.transaction!;
    if (!txn.hasBankTime && !allowReceiptTime(sms, txn, DateTime.now())) {
      await dao.saveUnreadableSms(
        sender: sms.sender,
        body: sms.body,
        receivedAt: sms.timestamp,
      );
      return false;
    }
    if (minTimestamp != null && txn.timestamp.isBefore(minTimestamp)) return false;
    final hash = _hash(txn, txn.timestamp);
    return dao.recordSmsTransaction(
      bankName: txn.bankName,
      type: txn.type,
      amountPaise: txn.amountPaise,
      payee: txn.payee,
      timestamp: txn.timestamp,
      receivedAt: sms.timestamp,
      legacyHash: _hash(txn, sms.timestamp),
      rawSms: sms.body,
      dedupeHash: hash,
      last4: txn.last4,
      upiVpa: txn.upiVpa,
      reportedBalancePaise: txn.hasBankTime ? txn.balancePaise : null,
      isAtmWithdrawal: txn.isAtmWithdrawal,
    );
  }

  /// Parses and persists a GPay/PhonePe/Paytm notification when no bank SMS arrived.
  Future<bool> processIncomingUpiNotification(RawUpiNotification notif) async {
    final parsed = UpiNotificationParser.parse(
      packageName: notif.packageName,
      title: notif.title,
      text: notif.text,
      timestamp: notif.timestamp,
    );
    if (parsed == null) return false;

    final hash = DedupeEngine.computeHash(
      type: parsed.type,
      amountPaise: parsed.amountPaise,
      last4: 'gpay',
      timestamp: parsed.timestamp,
      payee: parsed.payee,
    );

    return dao.recordUpiNotificationTransaction(
      appName: parsed.appName,
      type: parsed.type,
      amountPaise: parsed.amountPaise,
      payee: parsed.payee,
      timestamp: parsed.timestamp,
      dedupeHash: hash,
      upiVpa: parsed.upiVpa,
    );
  }
}
).hasMatch(sms.sender.toUpperCase())) {
      return false;
    }
    final body = sms.body.replaceAll(RegExp(r'\s+'), ' ').trim();
    final match = RegExp(
      r'^(?:Dear Customer,? )?Acct X+\d{3,4} (Dr\.?|credited with) INR '
      r'[\d,]+(?:\.\d{1,2})? on (\d{2})/(\d{2})/(\d{2}|\d{4}) '
      r'(to|from) [^;]+; ?UPI:\s*(\d{9,16}); ?Bal INR [\d,]+(?:\.\d{1,2})?\b',
      caseSensitive: false,
    ).firstMatch(body);
    if (match == null || match[6] != txn.upiRef ||
        RegExp(r'\d{1,2}:\d{2}|\b(?:failed|pending|declined|reversed)\b',
            caseSensitive: false).hasMatch(body)) {
      return false;
    }
    final debit = match[1]!.toLowerCase().startsWith('dr');
    if (txn.type != (debit ? 'debit' : 'credit') ||
        match[5]!.toLowerCase() != (debit ? 'to' : 'from')) return false;
    final ist = sms.timestamp.toUtc().add(const Duration(hours: 5, minutes: 30));
    final year = int.parse(match[4]!);
    return ist.day == int.parse(match[2]!) && ist.month == int.parse(match[3]!) &&
        ist.year == (year < 100 ? 2000 + year : year);
  }

  String _hash(ParsedSmsTransaction txn, DateTime at) => DedupeEngine.computeHash(
    type: txn.type, amountPaise: txn.amountPaise, last4: txn.last4 ?? '0000',
    timestamp: at, payee: txn.payee, upiRef: txn.upiRef,
  );

  Future<bool> _saveSms(LedgerDao dao, RawSmsMessage sms, SmsParseResult result,
      DateTime? minTimestamp) async {
    if (result.status == SmsParseStatus.ignored) {
      return false;
    }

    if (result.status == SmsParseStatus.unreadable ||
        result.transaction == null) {
      await dao.saveUnreadableSms(
        sender: sms.sender,
        body: sms.body,
        receivedAt: sms.timestamp,
      );
      return false;
    }

    final txn = result.transaction!;
    if (!txn.hasBankTime) {
      await dao.saveUnreadableSms(
        sender: sms.sender,
        body: sms.body,
        receivedAt: sms.timestamp,
      );
      return false;
    }
    if (minTimestamp != null && txn.timestamp.isBefore(minTimestamp)) return false;
    final hash = _hash(txn, txn.timestamp);
    return dao.recordSmsTransaction(
      bankName: txn.bankName,
      type: txn.type,
      amountPaise: txn.amountPaise,
      payee: txn.payee,
      timestamp: txn.timestamp,
      receivedAt: sms.timestamp,
      legacyHash: _hash(txn, sms.timestamp),
      rawSms: sms.body,
      dedupeHash: hash,
      last4: txn.last4,
      upiVpa: txn.upiVpa,
      reportedBalancePaise: txn.balancePaise,
      isAtmWithdrawal: txn.isAtmWithdrawal,
    );
  }

  /// Parses and persists a GPay/PhonePe/Paytm notification when no bank SMS arrived.
  Future<bool> processIncomingUpiNotification(RawUpiNotification notif) async {
    final parsed = UpiNotificationParser.parse(
      packageName: notif.packageName,
      title: notif.title,
      text: notif.text,
      timestamp: notif.timestamp,
    );
    if (parsed == null) return false;

    final hash = DedupeEngine.computeHash(
      type: parsed.type,
      amountPaise: parsed.amountPaise,
      last4: 'gpay',
      timestamp: parsed.timestamp,
      payee: parsed.payee,
    );

    return dao.recordUpiNotificationTransaction(
      appName: parsed.appName,
      type: parsed.type,
      amountPaise: parsed.amountPaise,
      payee: parsed.payee,
      timestamp: parsed.timestamp,
      dedupeHash: hash,
      upiVpa: parsed.upiVpa,
    );
  }
}
