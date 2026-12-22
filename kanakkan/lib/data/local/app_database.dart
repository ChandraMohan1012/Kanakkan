import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tables.dart';
import 'ledger_encryption.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Accounts,
    SalaryCycles,
    Categories,
    PayeeRules,
    Transactions,
    RecurringBills,
    UserSettings,
    UnreadableSms,
    FriendLoans,
    People,
    PersonAliases,
    EmailReviewItems,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? e]) : super(e ?? _openConnection());

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _seedDefaultData();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(friendLoans);
      }
      if (from < 3) {
        await m.addColumn(transactions, transactions.upiVpa);
        await m.addColumn(userSettings, userSettings.defaultUpiAccountId);
        await _seedIncomeCategories();
      }
      if (from < 4) {
        await m.addColumn(userSettings, userSettings.trackingStartAt);
      }
      if (from < 5) {
        await m.createTable(people);
        await m.createTable(personAliases);
      }
      if (from < 6) {
        await m.createTable(emailReviewItems);
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('''
        CREATE TABLE IF NOT EXISTS ledger_pull_cursor (
          scope TEXT PRIMARY KEY,
          rev INTEGER NOT NULL
        )
      ''');
    },
  );

  Future<void> _seedDefaultData() async {
    final now = DateTime.now();

    await into(userSettings).insertOnConflictUpdate(
      UserSettingsCompanion.insert(
        id: 'default',
        userName: const Value(''),
        onboardingCompleted: const Value(false),
        updatedAt: Value(now),
      ),
    );

    const defaultCategories = [
      ('cat_groceries', 'Groceries', 'need', 'shopping_basket'),
      ('cat_bills', 'Bills & Utilities', 'need', 'receipt_long'),
      ('cat_rent', 'Rent & Housing', 'need', 'home'),
      ('cat_transport', 'Transport & Fuel', 'need', 'directions_car'),
      ('cat_health', 'Health & Medical', 'need', 'medical_services'),
      ('cat_food', 'Food & Dining', 'want', 'restaurant'),
      ('cat_chai', 'Chai & Snacks', 'want', 'local_cafe'),
      ('cat_shopping', 'Shopping', 'want', 'shopping_bag'),
      ('cat_entertainment', 'Entertainment', 'want', 'movie'),
      ('cat_savings', 'Savings & SIP', 'saving', 'savings'),
      ('cat_other', 'Other', 'want', 'category'),
    ];

    for (final (id, name, bucket, icon) in defaultCategories) {
      await into(categories).insertOnConflictUpdate(
        CategoriesCompanion.insert(
          id: id,
          name: name,
          bucket: bucket,
          iconName: Value(icon),
          isSystem: const Value(true),
          updatedAt: Value(now),
        ),
      );
    }

    await _seedIncomeCategories();
  }

  Future<void> _seedIncomeCategories() async {
    final now = DateTime.now();
    const incomeCategories = [
      ('cat_inc_salary', 'Salary', 'income', 'payments'),
      ('cat_inc_freelance', 'Freelance', 'income', 'work'),
      ('cat_inc_cashback', 'Cashback & Rewards', 'income', 'redeem'),
      ('cat_inc_other', 'Other Income', 'income', 'attach_money'),
    ];

    for (final (id, name, bucket, icon) in incomeCategories) {
      await into(categories).insertOnConflictUpdate(
        CategoriesCompanion.insert(
          id: id,
          name: name,
          bucket: bucket,
          iconName: Value(icon),
          isSystem: const Value(true),
          updatedAt: Value(now),
        ),
      );
    }
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'kanakkan_ledger.sqlite'));
    final key = await ledgerKey(file);
    await Isolate.run(() => encryptLegacyLedger(file, key));
    return NativeDatabase.createInBackground(
      file,
      setup: (db) => unlockLedger(db, key),
    );
  });
}
