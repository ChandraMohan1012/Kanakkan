import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/sms/dedupe_engine.dart';
import 'package:kanakkan/sms/sms_bridge_service.dart';
import 'package:kanakkan/sms/sms_parser.dart';
import 'package:kanakkan/sms/upi_notification_parser.dart';

void main() {
  group('SmsParser', () {
    final parser = SmsParser();
    final now = DateTime(2026, 12, 11, 10, 30);

    test('parses Canara Bank debit SMS with balance and UPI ref', () {
      final res = parser.parse(
        sender: 'VM-CANBNK',
        body:
            'Rs.250.00 debited from A/c XX1234 to Swiggy. UPI Ref 412345678901. Avl Bal Rs.41750.00',
        receivedAt: now,
      );

      expect(res.status, SmsParseStatus.parsed);
      expect(res.transaction!.bankName, 'CANBNK');
      expect(res.transaction!.type, 'debit');
      expect(res.transaction!.amountPaise, 25000);
      expect(res.transaction!.last4, '1234');
      expect(res.transaction!.payee, 'Swiggy');
      expect(res.transaction!.upiRef, '412345678901');
      expect(res.transaction!.balancePaise, 4175000);
    });

    test('parses any bank format (INR DEBITED to account XXX3300, KVB, IOB)', () {
      final res1 = parser.parse(
        sender: 'JD-CANBNK-S',
        body:
            'An amount of INR 50.00 has been DEBITED to your account XXX3300 on 14/12/2026. Total Avail.bal INR 13,774.14.',
        receivedAt: now,
      );
      expect(res1.status, SmsParseStatus.parsed);
      expect(res1.transaction!.amountPaise, 5000);
      expect(res1.transaction!.last4, '3300');
      expect(res1.transaction!.balancePaise, 1377414);

      final res2 = parser.parse(
        sender: 'AX-KVBLTX-S',
        body:
            'Rs.120.00 debited from A/c *5678 towards Metro Rail via UPI Ref 987654321012.',
        receivedAt: now,
      );
      expect(res2.status, SmsParseStatus.parsed);
      expect(res2.transaction!.bankName, 'KVBLTX');
      expect(res2.transaction!.last4, '5678');
      expect(res2.transaction!.payee, 'Metro Rail');
    });

    test('parses SBI debit SMS', () {
      final res = parser.parse(
        sender: 'AD-SBIINB',
        body:
            'Your A/c X9876 debited by INR 500.00 on 11Dec26 trf to Chai Point Ref 998877665544.',
        receivedAt: now,
      );

      expect(res.status, SmsParseStatus.parsed);
      expect(res.transaction!.bankName, 'SBIINB');
      expect(res.transaction!.last4, '9876');
      expect(res.transaction!.amountPaise, 50000);
      expect(res.transaction!.payee, 'Chai Point');
    });

    test('ignores OTPs and non-bank Dr. appointment SMS', () {
      final otp = parser.parse(
        sender: 'VK-HDFCBK',
        body: '123456 is your OTP for transaction of Rs.500. Do not share.',
        receivedAt: now,
      );
      expect(otp.status, SmsParseStatus.ignored);

      final clinic = parser.parse(
        sender: 'CLINIC',
        body: 'Reminder: Dr. Sharma appointment fee Rs.500 at 5 PM.',
        receivedAt: now,
      );
      expect(clinic.status, SmsParseStatus.ignored);
    });

    test('quarantines unclear banking SMS as unreadable', () {
      final res = parser.parse(
        sender: 'AX-AXISBK',
        body: 'Your A/c XX4321 has an update regarding UPI mandate.',
        receivedAt: now,
      );
      expect(res.status, SmsParseStatus.unreadable);
    });
  });

  test('DedupeEngine distinguishes same-amount transactions at different minutes',
      () {
    final t1 = DateTime(2026, 12, 11, 10, 0);
    final t2 = DateTime(2026, 12, 11, 10, 5);
    final h1 = DedupeEngine.computeHash(
      type: 'credit',
      amountPaise: 10000,
      last4: '1234',
      timestamp: t1,
      payee: 'Friend',
    );
    final h2 = DedupeEngine.computeHash(
      type: 'credit',
      amountPaise: 10000,
      last4: '1234',
      timestamp: t2,
      payee: 'Friend',
    );
    expect(h1, isNot(equals(h2)));
  });

  test('SmsBridgeService ingests, auto-tags, dedupes, and quarantines',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);
    final bridge = SmsBridgeService(parser: SmsParser(), dao: dao);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 100000,
      banks: const [
        BankSetupInput(
          name: 'Canara Bank',
          last4: '1234',
          balancePaise: 4200000,
        ),
      ],
    );

    // Seed a payee rule for Swiggy
    final accounts = await dao.watchAccounts().first;
    final canaraId = accounts.firstWhere((a) => !a.isCash).id;
    await dao.addTransaction(
      accountId: canaraId,
      type: 'debit',
      amountPaise: 10000,
      payee: 'Swiggy',
      bucket: 'want',
      savePayeeRule: true,
    );

    final sms = RawSmsMessage(
      sender: 'VM-CANBNK',
      body:
          'Rs.250.00 debited from A/c XX1234 to Swiggy. UPI Ref 412345678901. Avl Bal Rs.41650.00 on 11/12/2026 at 11:45 AM',
      timestamp: DateTime(2026, 12, 11, 12, 0),
    );

    // First ingestion succeeds and auto-tags as 'want'
    final inserted = await bridge.processIncomingSms(sms);
    expect(inserted, true);

    // Duplicate ingestion is rejected
    final duplicate = await bridge.processIncomingSms(sms);
    expect(duplicate, false);

    final txns = await dao.watchAllTransactions().first;
    final smsTxn = txns.firstWhere((t) => t.source == 'sms');
    expect(smsTxn.amountPaise, 25000);
    expect(smsTxn.timestamp.toUtc(), DateTime.utc(2026, 12, 11, 6, 15));
    expect(smsTxn.bucket, 'want');

    final updatedAccounts = await dao.watchAccounts().first;
    final updatedCanara = updatedAccounts.firstWhere((a) => !a.isCash);
    expect(updatedCanara.balancePaise, 4165000);

    // Unreadable banking SMS gets persisted in UnreadableSms table
    await bridge.processIncomingSms(
      RawSmsMessage(
        sender: 'VM-CANBNK',
        body: 'Your A/c XX1234 UPI alert without amount',
        timestamp: DateTime(2026, 12, 11, 12, 5),
      ),
    );
    final unreadable = await dao.watchPendingUnreadableSms().first;
    expect(unreadable.length, 1);
    final uncertain = RawSmsMessage(
      sender: 'VM-CANBNK',
      body: 'Rs.50 debited from A/c XX1234 on 11/12/2026.',
      timestamp: sms.timestamp,
    );
    expect(await bridge.processIncomingSms(uncertain), isFalse);
    expect(await bridge.processIncomingSms(uncertain), isFalse);
    expect(await dao.watchPendingUnreadableSms().first, hasLength(2));

    // Verify onboarding records trackingStartAt so pre-onboarding SMS are excluded
    final settings = await dao.watchSettings().first;
    expect(settings?.trackingStartAt, isNotNull);

    await db.close();
  });

  test('UPI VPA rules rename & auto-tag, GPay notifications parse & cross-dedupe',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dao = LedgerDao(db);
    final bridge = SmsBridgeService(parser: SmsParser(), dao: dao);

    await dao.completeOnboarding(
      userName: 'Chandru',
      cashBalancePaise: 50000,
      banks: const [
        BankSetupInput(
          name: 'Canara Bank',
          last4: '1234',
          balancePaise: 1000000,
        ),
      ],
    );

    // Custom income & spend categories
    await dao.addCategory(name: 'Bus Pass', bucket: 'need');
    await dao.addCategory(name: 'Bonus', bucket: 'income');
    final cats = await dao.watchCategories().first;
    final busCat = cats.firstWhere((c) => c.name == 'Bus Pass');
    expect(cats.any((c) => c.name == 'Bonus' && c.bucket == 'income'), true);

    // First bus SMS comes with raw UPI VPA
    final busTime = DateTime.utc(2026, 12, 12, 3, 30).toLocal();
    await bridge.processIncomingSms(
      RawSmsMessage(
        sender: 'VM-CANBNK',
        body:
            'Rs.40.00 debited from A/c XX1234 to q987654@ybl. UPI Ref 111222333444. 12/12/26 09:00',
        timestamp: busTime,
      ),
    );
    var txns = await dao.watchAllTransactions().first;
    expect(txns.first.upiVpa, 'q987654@ybl');

    // User renames to "Bus" and saves rule on UPI ID
    await dao.updateTransactionTag(
      transactionId: txns.first.id,
      bucket: 'need',
      categoryId: busCat.id,
      payeeName: 'Bus',
      rulePattern: txns.first.upiVpa,
      savePayeeRule: true,
    );

    // GPay notification for the SAME ₹40 within 1 minute is cross-deduped
    final gpayDup = await bridge.processIncomingUpiNotification(
      RawUpiNotification(
        packageName: 'com.google.android.apps.nbu.paisa.user',
        title: 'Paid ₹40.00',
        text: 'to q987654@ybl',
        timestamp: busTime.add(const Duration(seconds: 20)),
      ),
    );
    expect(gpayDup, false);

    // Next day GPay-only notification (no SMS) tags 'need' while preserving captured identity
    final gpayOnly = await bridge.processIncomingUpiNotification(
      RawUpiNotification(
        packageName: 'com.google.android.apps.nbu.paisa.user',
        title: 'Paid ₹40.00',
        text: 'to q987654@ybl',
        timestamp: busTime.add(const Duration(days: 1)),
      ),
    );
    expect(gpayOnly, true);

    txns = await dao.watchAllTransactions().first;
    expect(txns.length, 2);
    expect(txns.first.payee, 'q987654@ybl');
    expect(txns.first.bucket, 'need');
    expect(txns.first.source, 'gpay');

    // Verify UPI request notifications are ignored
    final req = UpiNotificationParser.parse(
      packageName: 'com.google.android.apps.nbu.paisa.user',
      title: 'Ravi requested ₹500',
      text: 'Tap to pay',
      timestamp: busTime,
    );
    expect(req, isNull);

    // Verify onboarding records trackingStartAt so pre-onboarding SMS are excluded
    final settings = await dao.watchSettings().first;
    expect(settings?.trackingStartAt, isNotNull);

    await db.close();
  });

  test('UpiNotificationParser classifies "paid you" / "sent you" as credit',
      () {
    final now = DateTime(2026, 12, 16, 14, 0);
    final paidYou = UpiNotificationParser.parse(
      packageName: 'com.google.android.apps.nbu.paisa.user',
      title: 'Kailash paid you ₹500',
      text: 'Money added to your bank account',
      timestamp: now,
    );
    expect(paidYou, isNotNull);
    expect(paidYou!.type, 'credit');
    expect(paidYou.amountPaise, 50000);

    final sentYou = UpiNotificationParser.parse(
      packageName: 'com.phonepe.app',
      title: 'Money Received',
      text: 'Ravi sent you ₹200',
      timestamp: now,
    );
    expect(sentYou, isNotNull);
    expect(sentYou!.type, 'credit');
    expect(sentYou.amountPaise, 20000);
  });
}
