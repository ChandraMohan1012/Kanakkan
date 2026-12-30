import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:kanakkan/core/utils/currency_utils.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/data/remote/supabase_sync_service.dart';
import 'package:kanakkan/main.dart';
import 'package:kanakkan/providers/ledger_providers.dart';

class _FakeLedgerDao implements LedgerDao {
  final _settingsCtrl = StreamController<UserSetting?>.broadcast();
  final _accountsCtrl = StreamController<List<Account>>.broadcast();
  final _txnsCtrl = StreamController<List<Transaction>>.broadcast();
  final _cycleCtrl = StreamController<SalaryCycle?>.broadcast();

  UserSetting? _settings = UserSetting(
    id: 'default',
    userName: '',
    onboardingCompleted: false,
    trackingStartAt: DateTime(2026),
    updatedAt: DateTime(2026),
    isSynced: false,
  );
  List<Account> _accounts = [];

  @override
  AppDatabase get db => throw UnimplementedError();

  @override
  Stream<UserSetting?> watchSettings() async* {
    yield _settings;
    yield* _settingsCtrl.stream;
  }

  @override
  Stream<List<Account>> watchAccounts() async* {
    yield _accounts;
    yield* _accountsCtrl.stream;
  }

  @override
  Stream<SalaryCycle?> watchActiveCycle() async* {
    yield null;
    yield* _cycleCtrl.stream;
  }

  @override
  Stream<List<Transaction>> watchRecentTransactions({int limit = 50}) async* {
    yield const [];
    yield* _txnsCtrl.stream;
  }

  @override
  Stream<List<Transaction>> watchAllTransactions() async* {
    yield const [];
    yield* _txnsCtrl.stream;
  }

  @override
  Stream<List<Category>> watchCategories() async* {
    yield const [];
  }

  @override
  Stream<List<PayeeRule>> watchPayeeRules() async* {
    yield const [];
  }

  @override
  Stream<List<RecurringBill>> watchRecurringBills() async* {
    yield const [];
  }

  @override
  Stream<List<UnreadableSm>> watchPendingUnreadableSms() async* {
    yield const [];
  }

  @override
  Stream<List<FriendLoan>> watchPendingFriendLoans() async* {
    yield const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<void> completeOnboarding({
    required String userName,
    required int cashBalancePaise,
    required List<BankSetupInput> banks,
  }) async {
    final now = DateTime.now();
    _settings = UserSetting(
      id: 'default',
      userName: userName,
      onboardingCompleted: true,
      trackingStartAt: now,
      updatedAt: now,
      isSynced: false,
    );
    _accounts = [
      Account(
        id: 'cash',
        name: 'Cash Wallet',
        last4: null,
        balancePaise: cashBalancePaise,
        isCash: true,
        isActive: true,
        updatedAt: now,
        isSynced: false,
        isDeleted: false,
      ),
      for (int i = 0; i < banks.length; i++)
        Account(
          id: 'bank_$i',
          name: banks[i].name,
          last4: banks[i].last4,
          balancePaise: banks[i].balancePaise,
          isCash: false,
          isActive: true,
          updatedAt: now,
          isSynced: false,
          isDeleted: false,
        ),
    ];
    _settingsCtrl.add(_settings);
    _accountsCtrl.add(_accounts);
  }

  Future<void> dispose() async {
    await _settingsCtrl.close();
    await _accountsCtrl.close();
    await _txnsCtrl.close();
    await _cycleCtrl.close();
  }
}

void main() {
  group('CurrencyUtils', () {
    test('parses positive and negative rupee strings accurately', () {
      expect(CurrencyUtils.parseRupeesToPaise('1,250.50'), 125050);
      expect(CurrencyUtils.parseRupeesToPaise('-100.50'), -10050);
      expect(CurrencyUtils.parseRupeesToPaise('-0.50'), -50);
      expect(CurrencyUtils.parseRupeesToPaise(''), 0);
    });

    test('formats paise with and without symbol cleanly', () {
      expect(
        CurrencyUtils.formatPaise(4350000, showDecimals: true),
        '₹43,500.00',
      );
      expect(
        CurrencyUtils.formatPaise(
          -10050,
          includeSymbol: false,
          showDecimals: true,
        ),
        '-100.50',
      );
    });
  });

  test(
    'LedgerDao.completeOnboarding persists user, wallet, and banks',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final dao = LedgerDao(db);

      await dao.completeOnboarding(
        userName: 'Chandru',
        cashBalancePaise: 150000,
        banks: const [
          BankSetupInput(
            name: 'Canara Bank',
            last4: '1234',
            balancePaise: 4200000,
          ),
        ],
      );

      final settings = await dao.watchSettings().first;
      final accounts = await dao.watchAccounts().first;

      expect(settings?.userName, 'Chandru');
      expect(settings?.onboardingCompleted, true);
      expect(accounts.length, 2);
      expect(accounts.fold<int>(0, (s, a) => s + a.balancePaise), 4350000);

      await db.close();
    },
  );

  testWidgets('Onboarding flow saves user, wallet, and bank then opens Home', (
    WidgetTester tester,
  ) async {
    final fakeDao = _FakeLedgerDao();
    addTearDown(fakeDao.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ledgerDaoProvider.overrideWithValue(fakeDao),
          supabaseSyncProvider.overrideWithValue(
            SupabaseSyncService(dao: fakeDao, isConfiguredOverride: false),
          ),
        ],
        child: const KanakkanApp(requireUnlock: false),
      ),
    );
    await tester.pumpAndSettle();

    // Let the splash screen's final delay expire. Offline setup skips cloud login.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to Kanakkan'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Chandru');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    // Step 2: Cash Wallet + Bank
    expect(find.text('Wallet & Bank Balances'), findsOneWidget);
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '1500'); // Cash Wallet
    await tester.enterText(fields.at(1), 'Canara Bank'); // Bank Name
    await tester.enterText(fields.at(2), '1234'); // Last 4
    await tester.enterText(fields.at(3), '42000'); // Balance

    await tester.tap(find.text('Go to Home'));
    await tester.pumpAndSettle();

    // Verify Home Screen renders live data
    expect(find.text('Total balance'), findsOneWidget);
    expect(find.text('₹43,500.00'), findsOneWidget);
    await tester.tap(find.text('Bank'));
    await tester.pumpAndSettle();
    expect(find.text('Cash Wallet'), findsOneWidget);
    expect(find.text('Canara Bank'), findsOneWidget);
    expect(find.text('A/c ••1234'), findsOneWidget);
  });
}
