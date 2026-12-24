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
  int get schemaVersion => 7;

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
      if (from < 7) {
        // Only untouched legacy seeds should yield to an older cloud edit.
        for (final (id, name, bucket, icon) in _defaults) {
          await (update(categories)..where(
                (c) =>
                    c.id.equals(id) &
                    c.name.equals(name) &
                    c.bucket.equals(bucket) &
                    c.iconName.equals(icon) &
                    c.isSystem.equals(true) &
                    c.isDeleted.equals(false),
              ))
              .write(
                CategoriesCompanion(
                  updatedAt: Value(DateTime.utc(2000)),
                  isSynced: const Value(true),
                ),
              );
        }
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // Also install on existing v6 ledgers. Never recreate on every write.
      for (final statement in ledgerIndexes) {
        await customStatement(statement);
      }
      await customStatement('''
        CREATE TABLE IF NOT EXISTS ledger_pull_cursor (
          scope TEXT PRIMARY KEY,
          rev INTEGER NOT NULL
        )
      ''');
    },
  );

  static const ledgerIndexes = [
    'CREATE INDEX IF NOT EXISTS ix_txn_date ON transactions(is_deleted, timestamp DESC)',
    'CREATE INDEX IF NOT EXISTS ix_txn_balance ON transactions(account_id, source, timestamp DESC)',
    'CREATE INDEX IF NOT EXISTS ix_txn_history ON transactions(account_id, is_deleted, timestamp DESC)',
    'CREATE INDEX IF NOT EXISTS ix_txn_match ON transactions(is_deleted, type, amount_paise, timestamp)',
    'CREATE INDEX IF NOT EXISTS ix_txn_adjustment ON transactions(is_deleted, type, source, payee, timestamp DESC)',
    'CREATE INDEX IF NOT EXISTS ix_txn_link ON transactions(note, is_deleted)',
    'CREATE INDEX IF NOT EXISTS ix_account_list ON accounts(is_deleted, is_active, is_cash DESC, name)',
    'CREATE INDEX IF NOT EXISTS ix_cycle_list ON salary_cycles(is_active, is_deleted, start_date DESC)',
    'CREATE INDEX IF NOT EXISTS ix_category_list ON categories(is_deleted, name)',
    'CREATE INDEX IF NOT EXISTS ix_rule_list ON payee_rules(is_deleted, display_name)',
    'CREATE INDEX IF NOT EXISTS ix_rule_match ON payee_rules(payee_pattern, is_deleted)',
    'CREATE INDEX IF NOT EXISTS ix_bill_list ON recurring_bills(is_deleted, next_due_date)',
    'CREATE INDEX IF NOT EXISTS ix_loan_list ON friend_loans(is_deleted, is_settled, created_at DESC)',
    'CREATE INDEX IF NOT EXISTS ix_loan_match ON friend_loans(is_deleted, is_settled, direction, amount_paise)',
    'CREATE INDEX IF NOT EXISTS ix_sms_list ON unreadable_sms(status, received_at DESC)',
    'CREATE INDEX IF NOT EXISTS ix_sms_match ON unreadable_sms(sender, received_at)',
    'CREATE INDEX IF NOT EXISTS ix_email_list ON email_review_items(owner_scope, status, received_at DESC)',
    'CREATE INDEX IF NOT EXISTS ix_alias_person ON person_aliases(person_id)',
    'CREATE INDEX IF NOT EXISTS ix_accounts_pending ON accounts(is_synced)',
    'CREATE INDEX IF NOT EXISTS ix_salary_cycles_pending ON salary_cycles(is_synced)',
    'CREATE INDEX IF NOT EXISTS ix_categories_pending ON categories(is_synced, is_system)',
    'CREATE INDEX IF NOT EXISTS ix_payee_rules_pending ON payee_rules(is_synced)',
    'CREATE INDEX IF NOT EXISTS ix_recurring_bills_pending ON recurring_bills(is_synced)',
    'CREATE INDEX IF NOT EXISTS ix_friend_loans_pending ON friend_loans(is_synced)',
    'CREATE INDEX IF NOT EXISTS ix_transactions_pending ON transactions(is_synced)',
  ];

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

    await resetCategories();
  }

  static const _defaults = [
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
    ('cat_inc_salary', 'Salary', 'income', 'payments'),
    ('cat_inc_freelance', 'Freelance', 'income', 'work'),
    ('cat_inc_cashback', 'Cashback & Rewards', 'income', 'redeem'),
    ('cat_inc_other', 'Other Income', 'income', 'attach_money'),
  ];
  Future<void> _seedIncomeCategories() => resetCategories();
  Future<void> resetCategories() async {
    await batch((batch) {
      batch.insertAll(categories, [
        for (final (id, name, bucket, icon) in _defaults)
          CategoriesCompanion.insert(
            id: id,
            name: name,
            bucket: bucket,
            iconName: Value(icon),
            isSystem: const Value(true),
            isSynced: const Value(true),
            updatedAt: Value(DateTime.utc(2000)),
          ),
      ], mode: InsertMode.insertOrIgnore);
    });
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
