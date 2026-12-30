import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/sms/sms_bridge_service.dart';
import 'package:kanakkan/sms/sms_parser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('masked accounts and explicit bank clock separators', () {
    final parser = SmsParser();
    SmsParseResult parse(String body) => parser.parse(
      sender: 'VM-CANBNK-S',
      body: body,
      receivedAt: DateTime.utc(2026, 12, 23, 10),
    );
    final debit = parse('Rs.25 debited A/c: XX-0123 on 23-12-26,13:44 UPI')
        .transaction!;
    expect(debit.last4, '0123');
    expect(debit.bankName, 'CANBNK');
    expect(debit.hasBankTime, isTrue);
    expect(debit.timestamp.toUtc(), DateTime.utc(2026, 12, 23, 8, 14));
    final credit = parse(
      'INR 100 credited to A/C No. XX123 on 23-Dec-2026-11:23:00',
    ).transaction!;
    expect(credit.last4, '123');
    expect(credit.hasBankTime, isTrue);
    expect(
      parse('Rs.25 debited A/C XX123 on 23-12-26').transaction!.hasBankTime,
      isFalse,
    );
    expect(
      parse('OTP for Rs.25 debited A/C XX123 on 23-12-26 12:30').status,
      SmsParseStatus.ignored,
    );
  });

  test('inbox fallback recovers missed SMS and ignores repeat delivery and other banks', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Test',
      cashBalancePaise: 0,
      banks: [
        BankSetupInput(name: 'Canara Bank', last4: '0123', balancePaise: 10000),
      ],
    );
    final bridge = SmsBridgeService(parser: SmsParser(), dao: dao);
    const channel = MethodChannel('com.kanakkan/sms_methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final time = DateTime.now().toUtc().add(const Duration(minutes: 2));
    final message = <String, Object>{
      'sender': 'VM-CANBNK-S',
      'body':
          'Rs.25 debited A/c: XX-0123 on ${time.toIso8601String().split('.').first}Z UPI',
      'timestamp': time.millisecondsSinceEpoch,
    };
    var allowed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'checkPermissions') return allowed;
      expect(call.method, 'scanInbox');
      expect(allowed, isTrue);
      return [
        {
          ...message,
          'sender': 'VM-AXISBK-S',
          'body': (message['body'] as String).replaceFirst(
            '25 debited',
            '35 debited',
          ),
        },
        message,
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await bridge.refreshInbox(), 0);
    allowed = true;
    expect(await bridge.refreshInbox(limit: 20), 1);
    expect(
      await bridge.processIncomingSms(RawSmsMessage.fromMap(message)),
      isFalse,
    );
    expect(await bridge.refreshInbox(), 0);
    expect((await dao.watchAllTransactions().first).single.amountPaise, 2500);
    expect(
      (await dao.watchAccounts().first)
          .singleWhere((a) => !a.isCash)
          .balancePaise,
      7500,
    );
  });
}
