import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/utils/transaction_semantics.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/features/transactions/widgets/category_grid_selector.dart';
import 'package:kanakkan/sms/sms_parser.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('Bug Fixes Regression Tests', () {
    test(
      'SmsParser ignores revoked UPI mandate notice and parses actual AutoPay debit',
      () {
        final parser = SmsParser();
        final now = DateTime(2026, 4, 10, 10, 30);

        final mandateNotice = parser.parse(
          sender: 'CANBNK',
          body:
              'Your UPI Mandate for Rs 499.00 towards Spotify is revoked on 10-04-26.',
          receivedAt: now,
        );
        expect(mandateNotice.status, SmsParseStatus.ignored);

        final actualDebit = parser.parse(
          sender: 'CANBNK',
          body:
              'Rs 499.00 debited from A/c XX1234 on 10-04-26 towards Spotify AutoPay. UPI Ref 123456789012.',
          receivedAt: now,
        );
        expect(actualDebit.status, SmsParseStatus.parsed);
        expect(actualDebit.transaction?.amountPaise, 49900);
        expect(actualDebit.transaction?.type, 'debit');
      },
    );

    test(
      'LedgerDao.saveUnreadableSms deduplicates identical sender and body across timestamps',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final dao = LedgerDao(db);
        addTearDown(db.close);

        await dao.completeOnboarding(
          userName: 'Test User',
          cashBalancePaise: 10000,
          banks: const [
            BankSetupInput(
              name: 'Canara Bank',
              last4: '1234',
              balancePaise: 50000,
            ),
          ],
        );

        final t1 = DateTime(2026, 4, 10, 10, 30, 0, 100);
        final t2 = DateTime(2026, 4, 10, 10, 30, 0, 750);

        await dao.saveUnreadableSms(
          sender: 'CANBNK',
          body: 'Unusual bank alert without standard format',
          receivedAt: t1,
        );
        await dao.saveUnreadableSms(
          sender: 'CANBNK',
          body: 'Unusual bank alert without standard format',
          receivedAt: t2,
        );

        final rows = await db.select(db.unreadableSms).get();
        expect(rows, hasLength(1));
      },
    );

    test(
      'isTransactionBalanceAdjustment identifies Bank Balance Sync entries for exclusion',
      () {
        final now = DateTime(2026, 4, 10, 10, 30);
        final adjustment = Transaction(
          id: 'adj-1',
          accountId: 'a1',
          type: 'transfer',
          amountPaise: 5000,
          payee: bankBalanceSyncPayee,
          note: buildAdjustmentNote(5000),
          source: 'sms',
          timestamp: now,
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        );
        final genuineTransfer = Transaction(
          id: 'tx-1',
          accountId: 'a1',
          type: 'transfer',
          amountPaise: 5000,
          payee: 'Savings Transfer',
          note: 'Monthly savings',
          source: 'manual',
          timestamp: now,
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        );

        expect(isTransactionBalanceAdjustment(adjustment), isTrue);
        expect(isTransactionBalanceAdjustment(genuineTransfer), isFalse);
      },
    );

    testWidgets(
      'CategoryGridSelector renders full long category labels without ellipsis or overflow',
      (tester) async {
        final now = DateTime(2026, 4, 10, 10, 30);
        final categories = [
          Category(
            id: 'cat-1',
            name: 'Bills & Utilities',
            bucket: 'need',
            iconName: 'bill',
            isSystem: true,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
          Category(
            id: 'cat-2',
            name: 'Rent & Housing',
            bucket: 'need',
            iconName: 'home',
            isSystem: true,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
          Category(
            id: 'cat-3',
            name: 'Transport & Fuel',
            bucket: 'need',
            iconName: 'car',
            isSystem: true,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
          Category(
            id: 'cat-4',
            name: 'Groceries',
            bucket: 'need',
            iconName: 'cart',
            isSystem: true,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
          Category(
            id: 'cat-5',
            name: 'Health',
            bucket: 'need',
            iconName: 'health',
            isSystem: true,
            updatedAt: now,
            isSynced: false,
            isDeleted: false,
          ),
        ];

        String? selectedId = 'cat-1';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    return CategoryGridSelector(
                      categories: categories,
                      selectedCategoryId: selectedId,
                      onSelected: (id) => setState(() => selectedId = id),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        expect(find.text('Bills & Utilities'), findsOneWidget);
        expect(find.text('Rent & Housing'), findsOneWidget);
        expect(find.text('Transport & Fuel'), findsOneWidget);
        expect(tester.takeException(), isNull);

        for (final label in [
          'Bills & Utilities',
          'Rent & Housing',
          'Transport & Fuel',
        ]) {
          final textWidget = tester.widget<Text>(find.text(label));
          expect(textWidget.overflow, isNot(TextOverflow.ellipsis));
          expect(textWidget.softWrap, isTrue);
        }

        await tester.tap(find.text('Rent & Housing'));
        await tester.pump();
        expect(selectedId, 'cat-2');
      },
    );
  });
}
