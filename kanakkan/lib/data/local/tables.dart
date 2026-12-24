import 'package:drift/drift.dart';

/// User accounts: Cash wallet and bank accounts.
class Accounts extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get last4 => text().nullable()();
  IntColumn get balancePaise => integer().withDefault(const Constant(0))();
  BoolColumn get isCash => boolean().withDefault(const Constant(false))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Active and historical salary cycles.
class SalaryCycles extends Table {
  TextColumn get id => text()();
  IntColumn get salaryAmountPaise => integer()();
  IntColumn get savingsGoalPaise => integer().withDefault(const Constant(0))();
  DateTimeColumn get startDate => dateTime()();
  DateTimeColumn get expectedEndDate => dateTime()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Spending/saving categories.
class Categories extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();

  /// 'need', 'want', or 'saving'
  TextColumn get bucket => text()();
  TextColumn get iconName => text().withDefault(const Constant('category'))();
  BoolColumn get isSystem => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Learned payee rules for auto-tagging future transactions.
class PayeeRules extends Table {
  TextColumn get id => text()();
  TextColumn get payeePattern => text()();
  TextColumn get displayName => text()();
  TextColumn get categoryId => text().nullable().references(Categories, #id)();
  TextColumn get bucket => text()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// All manual and SMS transactions (stored in integer paise).
@TableIndex(name: 'idx_txn_timestamp', columns: {#timestamp})
@TableIndex(name: 'idx_txn_account', columns: {#accountId})
@TableIndex(name: 'idx_txn_cycle', columns: {#cycleId})
class Transactions extends Table {
  TextColumn get id => text()();
  TextColumn get accountId => text().references(Accounts, #id)();
  TextColumn get cycleId => text().nullable().references(SalaryCycles, #id)();

  /// 'debit', 'credit', or 'transfer'
  TextColumn get type => text()();
  IntColumn get amountPaise => integer()();
  TextColumn get payee => text()();
  TextColumn get categoryId => text().nullable().references(Categories, #id)();

  /// 'need', 'want', 'saving', or null when untagged
  TextColumn get bucket => text().nullable()();

  /// 'sms', 'gpay', or 'manual'
  TextColumn get source => text()();
  TextColumn get note => text().nullable()();
  TextColumn get upiVpa => text().nullable()();
  TextColumn get rawSms => text().nullable()();
  TextColumn get dedupeHash => text().nullable().unique()();
  DateTimeColumn get timestamp => dateTime()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Confirmed and candidate recurring bills.
class RecurringBills extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  IntColumn get expectedAmountPaise => integer()();

  /// 'weekly', 'monthly', or 'yearly'
  TextColumn get cadence => text()();
  DateTimeColumn get nextDueDate => dateTime()();
  BoolColumn get isConfirmed => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Local user profile and onboarding status.
class UserSettings extends Table {
  TextColumn get id => text()();
  TextColumn get userName => text().withDefault(const Constant(''))();
  BoolColumn get onboardingCompleted =>
      boolean().withDefault(const Constant(false))();
  TextColumn get defaultUpiAccountId => text().nullable()();
  DateTimeColumn get trackingStartAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Quarantine store for unrecognized bank SMS messages.
class UnreadableSms extends Table {
  TextColumn get id => text()();
  TextColumn get sender => text()();
  TextColumn get body => text()();
  DateTimeColumn get receivedAt => dateTime()();

  /// 'pending', 'resolved', or 'ignored'
  TextColumn get status => text().withDefault(const Constant('pending'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Money lent to or borrowed from friends (tracked separately from monthly spend).
class FriendLoans extends Table {
  TextColumn get id => text()();
  TextColumn get personName => text()();

  /// 'lent' (they owe user) or 'borrowed' (user owes them)
  TextColumn get direction => text()();
  IntColumn get amountPaise => integer()();
  TextColumn get accountId => text().nullable()();
  TextColumn get note => text().nullable()();
  BoolColumn get isSettled => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get settledAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('LocalPerson')
class People extends Table {
  TextColumn get id => text()();
  TextColumn get displayName => text()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('LocalAlias')
class PersonAliases extends Table {
  TextColumn get aliasKey => text()();
  TextColumn get personId => text().references(People, #id)();
  @override
  Set<Column> get primaryKey => {aliasKey};
}

/// Persistent local review queue for unverified or ambiguous bank alert emails.
class EmailReviewItems extends Table {
  TextColumn get id => text()();
  TextColumn get ownerScope => text()();
  TextColumn get messageId => text()();
  TextColumn get bankName => text()();
  TextColumn get senderDomain => text()();
  TextColumn get type => text()();
  IntColumn get amountPaise => integer()();
  TextColumn get last4 => text().nullable()();
  TextColumn get payee => text().nullable()();
  TextColumn get upiRef => text().nullable()();
  TextColumn get upiVpa => text().nullable()();
  TextColumn get reason => text()();
  DateTimeColumn get transactionTimestamp => dateTime()();
  DateTimeColumn get receivedAt => dateTime()();

  /// 'pending', 'approved', or 'dismissed'
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
        {ownerScope, messageId},
      ];
}
