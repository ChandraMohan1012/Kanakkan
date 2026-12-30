import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/bank_catalog.dart';
import '../../../core/utils/transaction_semantics.dart';
import '../app_database.dart';
import '../../../sms/dedupe_engine.dart';

enum EmailRecordOutcome { inserted, deduplicated, review, beforeCutoff }

class BankSetupInput {
  final String name;
  final String? last4;
  final int balancePaise;

  const BankSetupInput({
    required this.name,
    this.last4,
    required this.balancePaise,
  });
}

class TransferAlert implements Exception {
  final Transaction transaction;
  const TransferAlert(this.transaction);
}

// Lives inside a single SQLite transaction, never across users or scans.
class _ImportPage {
  final Map<String, Account> accounts;
  final List<PayeeRule> rules;
  final SalaryCycle? cycle;
  final List<FriendLoan> loans;
  final Map<String, DateTime> latest;
  final Map<String, DateTime> balances;
  final Map<String, EmailReviewItem> reviews;
  final Set<String> hashes;
  final Map<String, Transaction> nearby = {};
  final Set<(String, String, int)> unreadable = {};
  _ImportPage(this.accounts, this.rules, this.cycle, this.loans,
      this.latest, this.balances, this.reviews, this.hashes);
}

class LedgerDao {
  LedgerDao(this.db) : _page = null;
  LedgerDao._pageDao(this.db, this._page);
  final _ImportPage? _page;

  Future<T> importPage<T>({
    required Iterable<String> hashes,
    required Iterable<DateTime> eventTimes,
    Iterable<DateTime> receiptTimes = const [],
    required Future<T> Function(LedgerDao) run,
    String? ownerScope,
    Iterable<String> messageIds = const [],
  }) => db.transaction(() async {
    final accounts = await (db.select(db.accounts)
          ..where((a) => a.isActive.equals(true) & a.isDeleted.equals(false))).get();
    final rules = await (db.select(db.payeeRules)
          ..where((r) => r.isDeleted.equals(false))).get();
    final cycle = await (db.select(db.salaryCycles)
          ..where((c) => c.isDeleted.equals(false) & c.isActive.equals(true))
          ..orderBy([(c) => OrderingTerm.desc(c.startDate)])
          ..limit(1)).getSingleOrNull();
    final loans = await (db.select(db.friendLoans)
          ..where((f) => f.isDeleted.equals(false) & f.isSettled.equals(false) &
              f.direction.equals('lent'))).get();
    final t = db.transactions;
    Future<Map<String, DateTime>> times(Expression<bool> predicate) async {
      final maxTime = t.timestamp.max();
      final rows = await (db.selectOnly(t)
            ..addColumns([t.accountId, maxTime])
            ..where(predicate)
            ..groupBy([t.accountId])).get();
      return {for (final row in rows) row.read(t.accountId)!: row.read(maxTime)!};
    }
    final latest = await times(t.isDeleted.equals(false));
    final balances = await times(t.isDeleted.equals(false) & t.source.equals('sms') & t.note.contains('[bank-balance:'));
    final reviews = <String, EmailReviewItem>{};
    if (ownerScope != null) {
      for (final ids in _chunks(messageIds)) {
        final rows = await (db.select(db.emailReviewItems)
              ..where((r) => r.ownerScope.equals(ownerScope) & r.messageId.isIn(ids))).get();
        for (final row in rows) {
          reviews[row.messageId] = row;
        }
      }
    }
    final known = <String>{};
    final keys = hashes.toSet();
    for (final ids in _chunks([
      ...keys,
      for (final account in accounts.where((a) => !a.isCash))
        for (final key in keys) 'bal-adj:${account.id}:$key',
    ])) {
      final rows = await (db.selectOnly(t)
            ..addColumns([t.dedupeHash])..where(t.dedupeHash.isIn(ids))).get();
      known.addAll(rows.map((r) => r.read(t.dedupeHash)!));
    }
    final page = _ImportPage({for (final a in accounts) a.id: a},
        rules, cycle, loans, latest, balances, reviews, known);
    final received = receiptTimes.toSet().toList();
    for (var offset = 0; offset < received.length; offset += 400) {
      final rows = await (db.select(db.unreadableSms)
            ..where((r) => r.receivedAt.isIn(received.skip(offset).take(400)))).get();
      for (final row in rows) {
        page.unreadable.add((row.sender, row.body, _second(row.receivedAt)));
      }
    }
    // Limit each lookup to the matching windows, even for a sparse inbox.
    final timesToCheck = {...eventTimes, ...received}.toList();
    for (var start = 0; start < timesToCheck.length; start += 50) {
      final windows = timesToCheck.skip(start).take(50).map<Expression<bool>>((at) =>
          t.timestamp.isBiggerOrEqualValue(at.subtract(const Duration(minutes: 5))) &
          t.timestamp.isSmallerOrEqualValue(at.add(const Duration(minutes: 5))));
      final rows = await (db.select(t)
            ..where((_) => windows.reduce((a, b) => a | b))).get();
      for (final row in rows) {
        page.nearby[row.id] = row;
      }
    }
    return run(LedgerDao._pageDao(db, page));
  });

  static int _second(DateTime at) => at.millisecondsSinceEpoch ~/ 1000;

  Future<bool> _knownHash(String hash) async {
    final page = _page;
    if (page != null) return page.hashes.contains(hash);
    return (await (db.select(db.transactions)
          ..where((t) => t.dedupeHash.equals(hash))
          ..limit(1)).getSingleOrNull()) != null;
  }

  void _rememberAlert(Account account, int balance, DateTime at,
      String hash, bool verified) {
    final page = _page;
    if (page == null) return;
    page.hashes.add(hash);
    page.accounts[account.id] = account.copyWith(balancePaise: balance);
    final latest = page.latest[account.id];
    if (latest == null || at.isAfter(latest)) page.latest[account.id] = at;
    if (verified) page.balances[account.id] = at;
  }

  final AppDatabase db;
  static const _uuid = Uuid();

  Stream<Map<String, ({String id, String label})>> watchLinks() {
    final p = db.people;
    final a = db.personAliases;
    return (db.select(a).join([innerJoin(p, p.id.equalsExp(a.personId))]))
        .watch()
        .map(
          (rows) => {
            for (final row in rows)
              row.readTable(a).aliasKey: (
                id: row.readTable(p).id,
                label: row.readTable(p).displayName,
              ),
          },
        );
  }

  Future<void> replaceLinks(
    List<Map<String, dynamic>> rows,
    bool Function() sameSession,
  ) async {
    await db.transaction(() async {
      if (!sameSession()) throw StateError('Session changed');
      await db.delete(db.personAliases).go();
      await db.delete(db.people).go();
      final people = <String, PeopleCompanion>{};
      final aliases = <PersonAliasesCompanion>[];
      for (final r in rows) {
        final pid = r['pid'] as String;
        people.putIfAbsent(pid, () => PeopleCompanion.insert(
          id: pid, displayName: r['label'] as String,
        ));
        aliases.add(PersonAliasesCompanion.insert(
          aliasKey: r['key'] as String, personId: pid,
        ));
      }
      await db.batch((b) {
        b.insertAll(db.people, people.values.toList());
        b.insertAll(db.personAliases, aliases);
      });
      if (!sameSession()) throw StateError('Session changed');
    });
  }

  Stream<UserSetting?> watchSettings() {
    return (db.select(
      db.userSettings,
    )..where((t) => t.id.equals('default'))).watchSingleOrNull();
  }

  Stream<List<Account>> watchAccounts() {
    return (db.select(db.accounts)
          ..where((a) => a.isDeleted.equals(false) & a.isActive.equals(true))
          ..orderBy([
            (a) => OrderingTerm.desc(a.isCash),
            (a) => OrderingTerm.asc(a.name),
          ]))
        .watch();
  }

  Stream<SalaryCycle?> watchActiveCycle() {
    return (db.select(db.salaryCycles)
          ..where((c) => c.isDeleted.equals(false) & c.isActive.equals(true))
          ..orderBy([(c) => OrderingTerm.desc(c.startDate)])
          ..limit(1))
        .watchSingleOrNull();
  }

  Stream<List<Transaction>> watchRecentTransactions({int limit = 50}) {
    return (db.select(db.transactions)
          ..where((t) => t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.desc(t.timestamp)])
          ..limit(limit))
        .watch();
  }

  Stream<List<Transaction>> watchAllTransactions() {
    return (db.select(db.transactions)
          ..where((t) => t.isDeleted.equals(false))
          ..orderBy([(t) => OrderingTerm.desc(t.timestamp)]))
        .watch();
  }

  Stream<List<Transaction>> watchBalanceAdjustments() {
    return (db.select(db.transactions)
          ..where(
            (t) =>
                t.isDeleted.equals(false) &
                t.type.equals('transfer') &
                t.source.equals('sms') &
                t.payee.equals(bankBalanceSyncPayee) &
                (t.note.like('$legacyAdjustmentNotePrefix%') |
                    t.note.like('$versionedAdjustmentNotePrefix%')),
          )
          ..orderBy([(t) => OrderingTerm.desc(t.timestamp)]))
        .watch();
  }

  Stream<List<Category>> watchCategories() {
    return (db.select(db.categories)
          ..where((c) => c.isDeleted.equals(false))
          ..orderBy([(c) => OrderingTerm.asc(c.name)]))
        .watch();
  }

  Stream<List<PayeeRule>> watchPayeeRules() {
    return (db.select(db.payeeRules)
          ..where((r) => r.isDeleted.equals(false))
          ..orderBy([(r) => OrderingTerm.asc(r.displayName)]))
        .watch();
  }

  Stream<List<RecurringBill>> watchRecurringBills() {
    return (db.select(db.recurringBills)
          ..where((b) => b.isDeleted.equals(false))
          ..orderBy([(b) => OrderingTerm.asc(b.nextDueDate)]))
        .watch();
  }

  Stream<List<UnreadableSm>> watchPendingUnreadableSms() {
    return (db.select(db.unreadableSms)
          ..where((u) => u.status.equals('pending'))
          ..orderBy([(u) => OrderingTerm.desc(u.receivedAt)]))
        .watch();
  }

  Stream<List<FriendLoan>> watchPendingFriendLoans() {
    return (db.select(db.friendLoans)
          ..where((f) => f.isDeleted.equals(false) & f.isSettled.equals(false))
          ..orderBy([(f) => OrderingTerm.desc(f.createdAt)]))
        .watch();
  }

  Future<void> completeOnboarding({
    required String userName,
    required int cashBalancePaise,
    required List<BankSetupInput> banks,
  }) async {
    final now = DateTime.now();
    await db.transaction(() async {
      await db
          .into(db.userSettings)
          .insertOnConflictUpdate(
            UserSettingsCompanion.insert(
              id: 'default',
              userName: Value(userName.trim()),
              onboardingCompleted: const Value(true),
              trackingStartAt: Value(now),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );

      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              id: _uuid.v4(),
              name: 'Cash Wallet',
              last4: const Value(null),
              balancePaise: Value(cashBalancePaise),
              isCash: const Value(true),
              isActive: const Value(true),
              updatedAt: Value(now),
            ),
          );

      await db.batch((b) {
        b.insertAll(db.accounts, [
          for (final bank in banks)
            AccountsCompanion.insert(
              id: _uuid.v4(),
              name: bank.name.trim(),
              last4: Value((bank.last4?.trim().isEmpty ?? true) ? null : bank.last4!.trim()),
              balancePaise: Value(bank.balancePaise),
              isCash: const Value(false),
              isActive: const Value(true),
              updatedAt: Value(now),
            ),
        ]);
      });
    });
  }

  Future<void> updateUserName(String userName) async {
    await (db.update(
      db.userSettings,
    )..where((t) => t.id.equals('default'))).write(
      UserSettingsCompanion(
        userName: Value(userName.trim()),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> setDefaultUpiAccount(String? accountId) async {
    await (db.update(
      db.userSettings,
    )..where((t) => t.id.equals('default'))).write(
      UserSettingsCompanion(
        defaultUpiAccountId: Value(accountId),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> addCategory({
    required String name,
    required String bucket, // 'need', 'want', 'saving', or 'income'
  }) async {
    await db.transaction(() async {
      await validateCategory(name, bucket);
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              id: _uuid.v4(),
              name: name.trim(),
              bucket: bucket,
              isSystem: const Value(false),
              updatedAt: Value(DateTime.now()),
            ),
          );
    });
  }

  Future<void> validateCategory(
    String name,
    String bucket, {
    String? exceptId,
  }) async {
    if (name.trim().isEmpty ||
        !const {'need', 'want', 'saving', 'income'}.contains(bucket)) {
      throw ArgumentError('Enter a name and choose a valid type.');
    }
    final rows = await (db.select(
      db.categories,
    )..where((c) => c.isDeleted.equals(false) & c.bucket.equals(bucket))).get();
    if (rows.any(
      (c) =>
          c.id != exceptId &&
          c.name.trim().toLowerCase() == name.trim().toLowerCase(),
    )) {
      throw StateError('This category already exists in that type.');
    }
  }

  Future<void> changeCategory(
    Category original, {
    required String name,
    required String bucket,
    bool remove = false,
  }) async {
    await db.transaction(() async {
      final current = await (db.select(
        db.categories,
      )..where((c) => c.id.equals(original.id))).getSingleOrNull();
      if (current == null || current.isDeleted || current != original) {
        throw StateError('Category changed. Reopen it and try again.');
      }
      if (!remove) await validateCategory(name, bucket, exceptId: current.id);
      final now = DateTime.now();
      if (remove || bucket != current.bucket) {
        await (db.update(db.payeeRules)..where(
              (r) =>
                  r.categoryId.equals(current.id) & r.isDeleted.equals(false),
            ))
            .write(
              PayeeRulesCompanion(
                categoryId: const Value(null),
                updatedAt: Value(now),
                isSynced: const Value(false),
              ),
            );
      }
      await (db.update(
        db.categories,
      )..where((c) => c.id.equals(current.id))).write(
        CategoriesCompanion(
          name: Value(remove ? current.name : name.trim()),
          bucket: Value(remove ? current.bucket : bucket),
          isDeleted: Value(remove),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
    });
  }

  Future<void> deleteCategory(String id) async {
    final c = await (db.select(
      db.categories,
    )..where((r) => r.id.equals(id))).getSingle();
    await changeCategory(c, name: c.name, bucket: c.bucket, remove: true);
  }

  Future<void> addAccount(BankSetupInput input) async {
    final trimmedLast4 = input.last4?.trim();
    await db
        .into(db.accounts)
        .insert(
          AccountsCompanion.insert(
            id: _uuid.v4(),
            name: input.name.trim(),
            last4: Value(
              trimmedLast4 != null && trimmedLast4.isNotEmpty
                  ? trimmedLast4
                  : null,
            ),
            balancePaise: Value(input.balancePaise),
            isCash: const Value(false),
            isActive: const Value(true),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<void> deleteAccount(String accountId) async {
    final now = DateTime.now();
    await db.transaction(() async {
      await (db.update(
        db.accounts,
      )..where((a) => a.id.equals(accountId))).write(
        AccountsCompanion(
          isDeleted: const Value(true),
          isActive: const Value(false),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
      await (db.update(
        db.transactions,
      )..where((t) => t.accountId.equals(accountId))).write(
        TransactionsCompanion(
          isDeleted: const Value(true),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
    });
  }

  Future<void> startSalaryCycle({
    required int salaryAmountPaise,
    required int savingsGoalPaise,
    required DateTime startDate,
    required DateTime expectedEndDate,
  }) async {
    final now = DateTime.now();
    await db.transaction(() async {
      await (db.update(
        db.salaryCycles,
      )..where((c) => c.isActive.equals(true))).write(
        SalaryCyclesCompanion(
          isActive: const Value(false),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      await db
          .into(db.salaryCycles)
          .insert(
            SalaryCyclesCompanion.insert(
              id: _uuid.v4(),
              salaryAmountPaise: salaryAmountPaise,
              savingsGoalPaise: Value(savingsGoalPaise),
              startDate: startDate,
              expectedEndDate: expectedEndDate,
              isActive: const Value(true),
              updatedAt: Value(now),
            ),
          );
    });
  }

  // Checkpoints travel with their source row through the existing ledger sync.
  Future<DateTime?> latestBankTime(String accountId) async {
    if (_page != null) return _page.balances[accountId];
    final rows = await (db.select(db.transactions)
          ..where((t) => t.accountId.equals(accountId) &
              t.isDeleted.equals(false) &
              t.source.equals('sms') &
              t.note.contains('[bank-balance:'))
          ..orderBy([(t) => OrderingTerm.desc(t.timestamp)])
          ..limit(1))
        .get();
    return rows.firstOrNull?.timestamp;
  }

  Future<bool> _covered(String accountId, DateTime time) async {
    final checkpoint = await latestBankTime(accountId);
    return checkpoint != null && time.isBefore(checkpoint);
  }

  String _captureNote(String? label, int? balance, DateTime? receivedAt, DateTime recorded) =>
      [
        ?label,
        if (balance != null) '[bank-balance:$balance]',
        if (receivedAt != null) '[received:${receivedAt.toUtc().toIso8601String()}]',
        '[recorded:${recorded.toUtc().toIso8601String()}]',
      ].join(' ');

  Future<List<Transaction>> _nearby(
    String accountId, String type, int amount, DateTime at,
  ) => (db.select(db.transactions)..where((t) =>
      t.accountId.equals(accountId) & t.type.equals(type) &
      t.amountPaise.equals(amount) & t.isDeleted.equals(false) &
      t.timestamp.isBiggerOrEqualValue(at.subtract(const Duration(minutes: 3))) &
      t.timestamp.isSmallerOrEqualValue(at.add(const Duration(minutes: 3)))))
      .get();

  Future<bool> _matchesTransfer(String id, String type, int amount, DateTime at) async {
    final rows = _page?.nearby.values.where((t) => !t.isDeleted &&
        t.accountId == id && t.type == type && t.amountPaise == amount &&
        (_second(t.timestamp) - _second(at)).abs() <= 180) ??
        await _nearby(id, type, amount, at);
    return rows.any(isOwnMove);
  }

  Future<void> moveOwnMoney(String from, String to, int amount, {
    DateTime? timestamp,
    String? person,
    String? memo,
    Set<String> confirmedAlerts = const {},
  }) async {
    if (from == to || amount <= 0) throw ArgumentError('Invalid transfer');
    await db.transaction(() async {
      final rows =
          await (db.select(db.accounts)..where(
                (a) =>
                    a.id.isIn([from, to]) &
                    a.isActive.equals(true) &
                    a.isDeleted.equals(false),
              ))
              .get();
      if (rows.length != 2) throw StateError('Account unavailable');
      final detail = [person, memo].whereType<String>()
          .map((s) => s.trim()).where((s) => s.isNotEmpty).join(' • ');
      final link = 'own-transfer:${_uuid.v4()}${detail.isEmpty ? '' : ' | $detail'}';
      final at = timestamp ?? DateTime.now();
      final reused = <String>{};
      for (final out in [true, false]) {
        final id = out ? from : to;
        final direction = out ? 'debit' : 'credit';
        final candidates = (await _nearby(id, direction, amount, at))
            .where((t) => t.source == 'sms' || t.source == 'gpay').toList();
        if (candidates.length > 1) {
          throw StateError('Multiple matching alerts. Check the transfer time.');
        }
        if (candidates.isNotEmpty) {
          final alert = candidates.single;
          if (isOwnMove(alert)) throw StateError('Already linked to a transfer');
          if (!confirmedAlerts.contains(alert.id)) {
            throw TransferAlert(alert);
          }
          reused.add(alert.id);
          await (db.update(db.transactions)..where((t) => t.id.equals(alert.id)))
              .write(TransactionsCompanion(
                payee: const Value('Own transfer'),
                note: Value('$link\n${alert.note ?? ''}'),
                bucket: const Value(null),
                categoryId: const Value(null),
                updatedAt: Value(DateTime.now()),
                isSynced: const Value(false),
              ));
          continue;
        }
        await addTransaction(
          accountId: out ? from : to,
          type: out ? 'debit' : 'credit',
          amountPaise: amount,
          payee: 'Own transfer',
          note: link,
          timestamp: at,
        );
      }
      if (!reused.containsAll(confirmedAlerts)) throw StateError('Alert changed. Retry.');
    });
  }

  Future<void> editOwnMove(
    Transaction debit, Transaction credit, {
    required String from,
    required String to,
    required int amount,
    required DateTime at,
    required String memo,
  }) async {
    if (from == to || amount <= 0 || !isOwnMove(debit) ||
        !isOwnMove(credit) || debit.type != 'debit' || credit.type != 'credit' ||
        debit.amountPaise != credit.amountPaise || debit.accountId == credit.accountId) {
      throw ArgumentError('Invalid transfer');
    }
    String key(Transaction t) => t.note!.split('\n').first.split(' | ').first;
    final link = key(debit);
    if (link != key(credit)) throw StateError('Transfer mismatch');
    final detail = memo.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final label = detail.isEmpty ? link : '$link | $detail';
    await db.transaction(() async {
      final pair = (await (db.select(db.transactions)..where((t) =>
          t.note.like('$link%') & t.payee.equals('Own transfer') &
          t.isDeleted.equals(false))).get()).where((t) => key(t) == link).toList();
      if (pair.length != 2 || !pair.contains(debit) || !pair.contains(credit)) {
        throw StateError('Transfer changed. Reopen it and try again.');
      }
      final ids = {from, to, debit.accountId, credit.accountId};
      final accounts = await (db.select(db.accounts)..where((a) =>
          a.id.isIn(ids) & a.isActive.equals(true) & a.isDeleted.equals(false))).get();
      if (accounts.length != ids.length) throw StateError('Account unavailable');
      final now = DateTime.now();
      final changes = {for (final id in ids) id: 0};
      for (final leg in pair) {
        final id = leg.type == 'debit' ? from : to;
        final time = at == debit.timestamp ? leg.timestamp : at;
        final split = leg.note!.indexOf('\n');
        final suffix = split < 0 ? '' : leg.note!.substring(split);
        if (!await _covered(leg.accountId, leg.timestamp)) {
          changes[leg.accountId] = changes[leg.accountId]! - _transactionBalanceDelta(leg);
        }
        if (!await _covered(id, time)) {
          changes[id] = changes[id]! + (leg.type == 'debit' ? -amount : amount);
        }
        await (db.update(db.transactions)..where((t) => t.id.equals(leg.id)))
            .write(TransactionsCompanion(
              accountId: Value(id), timestamp: Value(time), amountPaise: Value(amount),
              note: Value('$label$suffix'), updatedAt: Value(now), isSynced: const Value(false),
            ));
      }
      for (final account in accounts) {
        final delta = changes[account.id]!;
        if (delta == 0) continue;
        await (db.update(db.accounts)..where((a) => a.id.equals(account.id)))
            .write(AccountsCompanion(
              balancePaise: Value(account.balancePaise + delta),
              updatedAt: Value(now), isSynced: const Value(false),
            ));
      }
    });
  }

  Future<void> undoOwnMove(String link, {List<Transaction>? expected}) async {
    if (!link.startsWith('own-transfer:')) throw ArgumentError('Invalid link');
    await db.transaction(() async {
      final rows =
          await (db.select(db.transactions)..where(
                (t) =>
                    t.note.like('${link.split('\n').first.split(' | ').first}%') &
                    t.payee.equals('Own transfer') &
                    t.isDeleted.equals(false),
              ))
              .get();
      if (expected != null && !expected.every(rows.contains)) {
        throw StateError('Transfer changed. Reopen it before deleting.');
      }
      if (rows.isEmpty) return;
      if (rows.length != 2 ||
          rows.first.accountId == rows.last.accountId ||
          rows.first.amountPaise != rows.last.amountPaise ||
          !rows.any((t) => t.type == 'debit') ||
          !rows.any((t) => t.type == 'credit')) {
        throw StateError('Incomplete transfer. Reconcile first.');
      }
      for (final row in rows) {
        await softDeleteTransaction(row.id);
      }
    });
  }

  Future<void> addTransaction({
    required String accountId,
    required String type,
    required int amountPaise,
    required String payee,
    String? cycleId,
    String? categoryId,
    String? bucket,
    String source = 'manual',
    String? note,
    DateTime? timestamp,
    bool savePayeeRule = false,
  }) async {
    final now = DateTime.now();
    final txnTime = timestamp ?? now;
    final cleanPayee = payee.trim();
    if (!const {'debit', 'credit', 'transfer'}.contains(type)) {
      throw ArgumentError.value(
        type,
        'type',
        'Must be debit, credit, or transfer',
      );
    }
    if (amountPaise <= 0) {
      throw ArgumentError.value(
        amountPaise,
        'amountPaise',
        'Amount must be positive',
      );
    }
    if (bucket != null &&
        !const {'need', 'want', 'saving', 'income'}.contains(bucket)) {
      throw ArgumentError.value(
        bucket,
        'bucket',
        'Must be need, want, saving, or income',
      );
    }

    await db.transaction(() async {
      final covered = await _covered(accountId, txnTime);
      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              id: _uuid.v4(),
              accountId: accountId,
              cycleId: Value(cycleId),
              type: type,
              amountPaise: amountPaise,
              payee: cleanPayee,
              categoryId: Value(categoryId),
              bucket: Value(bucket),
              source: source,
              note: Value(note?.trim().isEmpty ?? true ? null : note?.trim()),
              timestamp: txnTime,
              updatedAt: Value(now),
            ),
          );

      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account != null && !covered) {
        final delta = type == 'debit' ? -amountPaise : amountPaise;
        await (db.update(
          db.accounts,
        )..where((a) => a.id.equals(accountId))).write(
          AccountsCompanion(
            balancePaise: Value(account.balancePaise + delta),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
      }

      if (savePayeeRule && bucket != null && cleanPayee.isNotEmpty) {
        await _upsertPayeeRule(
          patternKey: cleanPayee,
          displayName: cleanPayee,
          categoryId: categoryId,
          bucket: bucket,
          now: now,
        );
      }
    });
  }

  static const _genericPayees = {
    'unknown sender',
    'unknown recipient',
    'unknown',
    'upi',
    'gpay',
    'google pay',
    'phonepe',
    'paytm',
    'cred',
    'bhim',
    'bank',
  };

  bool _hasCrossSourceMatch(
    List<Transaction> candidates,
    String incomingPayee, {
    String? incomingUpiVpa,
  }) {
    if (candidates.isEmpty) return false;
    String normalize(String? value) {
      return (value ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    }

    final incomingVpa = normalize(incomingUpiVpa);
    final payee = normalize(incomingPayee);

    return candidates.any((candidate) {
      final existingVpa = normalize(candidate.upiVpa);
      final existingPayee = normalize(candidate.payee);

      // Prefer UPI identity when both VPAs are available.
      if (incomingVpa.isNotEmpty && existingVpa.isNotEmpty) {
        return incomingVpa == existingVpa;
      }

      // Generic names cannot establish a duplicate.
      if (payee.isEmpty ||
          existingPayee.isEmpty ||
          _genericPayees.contains(payee) ||
          _genericPayees.contains(existingPayee)) {
        return false;
      }

      return payee == existingPayee;
    });
  }

  int _transactionBalanceDelta(Transaction txn) {
    if (txn.type == 'debit') return -txn.amountPaise;
    if (txn.type == 'credit') return txn.amountPaise;
    // 'transfer' (Friend lend / repay)
    final isOutflow =
        txn.payee.startsWith('Lent to ') || txn.payee.startsWith('Repaid to ');
    return isOutflow ? -txn.amountPaise : txn.amountPaise;
  }

  Future<void> updateTransactionTag({
    void Function()? onProtectedBalance,
    required String transactionId,
    required String bucket,
    String? categoryId,
    String? payeeName,
    String? rulePattern,
    bool savePayeeRule = false,
    String? accountId,
    int? amountPaise,
    String? type,
  }) async {
    if (amountPaise != null && amountPaise <= 0) {
      throw ArgumentError.value(
        amountPaise,
        'amountPaise',
        'Amount must be positive',
      );
    }
    final now = DateTime.now();
    final cleanDisplay = payeeName?.trim();
    var protectedBalance = false;
    await db.transaction(() async {
      final existing = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(transactionId))).getSingleOrNull();
      if (existing == null || existing.isDeleted) {
        throw StateError('Transaction not found');
      }

      final nextType = type ?? existing.type;
      if (nextType != existing.type &&
          (!{'debit', 'credit'}.contains(nextType) ||
              !{'debit', 'credit'}.contains(existing.type) ||
              (existing.note ?? '').startsWith('own-transfer:'))) {
        throw ArgumentError('Only ordinary debits and credits can switch type');
      }
      final nextAmountPaise = amountPaise ?? existing.amountPaise;
      final isOwnTransfer =
          (existing.note ?? '').startsWith('own-transfer:') &&
          nextAmountPaise != existing.amountPaise;

      if (isOwnTransfer) {
        final pairRows =
            await (db.select(db.transactions)..where(
                  (t) =>
                      t.note.equals(existing.note!) & t.isDeleted.equals(false),
                ))
                .get();
        for (final leg in pairRows) {
          final oldDelta = _transactionBalanceDelta(leg);
          final newDelta = _transactionBalanceDelta(
            leg.copyWith(amountPaise: nextAmountPaise),
          );
          final diff = await _covered(leg.accountId, leg.timestamp)
              ? 0 : newDelta - oldDelta;
          final acc = await (db.select(
            db.accounts,
          )..where((a) => a.id.equals(leg.accountId))).getSingleOrNull();
          if (acc != null && diff != 0) {
            await (db.update(
              db.accounts,
            )..where((a) => a.id.equals(acc.id))).write(
              AccountsCompanion(
                balancePaise: Value(acc.balancePaise + diff),
                updatedAt: Value(now),
                isSynced: const Value(false),
              ),
            );
          }
          await (db.update(
            db.transactions,
          )..where((t) => t.id.equals(leg.id))).write(
            TransactionsCompanion(
              amountPaise: Value(nextAmountPaise),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
        return;
      }

      final nextPayee = (cleanDisplay != null && cleanDisplay.isNotEmpty)
          ? cleanDisplay
          : existing.payee;
      final alreadyIncluded = (existing.note ?? '').startsWith('[balance-included]') ||
          await _covered(existing.accountId, existing.timestamp);
      final oldImpact = alreadyIncluded ? 0 : _transactionBalanceDelta(existing);
      final skipNew = accountId == null || accountId == existing.accountId
          ? alreadyIncluded : await _covered(accountId, existing.timestamp);
      final newImpact = skipNew ? 0 : _transactionBalanceDelta(
        existing.copyWith(
          type: nextType,
          amountPaise: nextAmountPaise,
          payee: nextPayee,
        ),
      );

      protectedBalance = (alreadyIncluded || skipNew) &&
          ((accountId != null && accountId != existing.accountId) ||
              nextType != existing.type || nextAmountPaise != existing.amountPaise);
      String? nextAccountId;
      if (accountId != null && accountId != existing.accountId) {
        final newAccount = await (db.select(
          db.accounts,
        )..where((a) => a.id.equals(accountId))).getSingleOrNull();
        if (newAccount == null || newAccount.isDeleted || !newAccount.isActive) {
          throw StateError('Destination account unavailable');
        } else {
          final oldAccount = await (db.select(
            db.accounts,
          )..where((a) => a.id.equals(existing.accountId))).getSingleOrNull();
          if (oldAccount == null) {
            throw StateError('Original account unavailable');
          } else {
            await (db.update(
              db.accounts,
            )..where((a) => a.id.equals(oldAccount.id))).write(
              AccountsCompanion(
                balancePaise: Value(oldAccount.balancePaise - oldImpact),
                updatedAt: Value(now),
                isSynced: const Value(false),
              ),
            );
          }
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(newAccount.id))).write(
            AccountsCompanion(
              balancePaise: Value(newAccount.balancePaise + newImpact),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
          nextAccountId = newAccount.id;
        }
      } else if (newImpact != oldImpact) {
        final acc = await (db.select(
          db.accounts,
        )..where((a) => a.id.equals(existing.accountId))).getSingleOrNull();
        if (acc != null) {
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(acc.id))).write(
            AccountsCompanion(
              balancePaise: Value(acc.balancePaise + (newImpact - oldImpact)),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
      }

      await (db.update(
        db.transactions,
      )..where((t) => t.id.equals(transactionId))).write(
        TransactionsCompanion(
          // Balance markers belong to the original account only.
          note: nextAccountId == null || existing.note == null
              ? const Value.absent()
              : Value(existing.note!
                  .replaceFirst('[balance-included]', '')
                  .replaceAll(RegExp(r'\[bank-balance:-?\d+\]'), '')
                  .trim()),
          accountId: nextAccountId != null
              ? Value(nextAccountId)
              : const Value.absent(),
          amountPaise: Value(nextAmountPaise),
          type: Value(nextType),
          bucket: Value(switch (nextType) {
            'transfer' => existing.bucket,
            'credit' => 'income',
            _ => bucket,
          }),
          categoryId: Value(categoryId),
          payee: cleanDisplay != null && cleanDisplay.isNotEmpty
              ? Value(cleanDisplay)
              : const Value.absent(),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      final patternSource = (rulePattern?.trim().isNotEmpty ?? false)
          ? rulePattern!.trim()
          : cleanDisplay;
      if (savePayeeRule &&
          nextType == 'debit' &&
          patternSource != null &&
          patternSource.isNotEmpty &&
          cleanDisplay != null &&
          cleanDisplay.isNotEmpty) {
        await _upsertPayeeRule(
          patternKey: patternSource,
          displayName: cleanDisplay,
          categoryId: categoryId,
          bucket: bucket,
          now: now,
        );
      }
    });
    if (protectedBalance) onProtectedBalance?.call();
  }

  Future<void> updateAccountBalance({
    required String accountId,
    required int balancePaise,
  }) async {
    await (db.update(db.accounts)..where((a) => a.id.equals(accountId))).write(
      AccountsCompanion(
        balancePaise: Value(balancePaise),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> updateAccountDetails({
    required String accountId,
    required String name,
    String? last4,
    required int balancePaise,
  }) async {
    final cleanLast4 = last4?.trim();
    await (db.update(db.accounts)..where((a) => a.id.equals(accountId))).write(
      AccountsCompanion(
        name: Value(name.trim()),
        last4: Value(cleanLast4 == null || cleanLast4.isEmpty ? null : cleanLast4),
        balancePaise: Value(balancePaise),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  /// Clears all user-specific local records on sign-out so a different user
  /// signing in on the same device starts clean without mixing data.
  Future<void> clearLocalUserData() async {
    await db.transaction(() async {
      await db.delete(db.personAliases).go();
      await db.delete(db.people).go();
      await db.customStatement('DELETE FROM ledger_pull_cursor');
      await db.delete(db.transactions).go();
      await db.delete(db.friendLoans).go();
      await db.delete(db.recurringBills).go();
      await db.delete(db.payeeRules).go();
      await db.delete(db.salaryCycles).go();
      await db.delete(db.accounts).go();
      await db.delete(db.unreadableSms).go();
      await db.delete(db.categories).go();
      await db.resetCategories();
      await db
          .into(db.userSettings)
          .insertOnConflictUpdate(
            UserSettingsCompanion.insert(
              id: 'default',
              userName: const Value(''),
              onboardingCompleted: const Value(false),
              defaultUpiAccountId: const Value(null),
              trackingStartAt: const Value(null),
              updatedAt: Value(DateTime.now()),
              isSynced: const Value(false),
            ),
          );
    });
  }

  Future<void> softDeleteTransaction(
    String transactionId, {
    bool reverseBalance = true,
  }) async {
    final now = DateTime.now();
    await db.transaction(() async {
      final txn = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(transactionId))).getSingleOrNull();
      if (txn == null || txn.isDeleted) return;

      await (db.update(
        db.transactions,
      )..where((t) => t.id.equals(transactionId))).write(
        TransactionsCompanion(
          isDeleted: const Value(true),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      if (!reverseBalance || (txn.note ?? '').startsWith('[balance-included]') ||
          await _covered(txn.accountId, txn.timestamp)) {
        return;
      }

      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(txn.accountId))).getSingleOrNull();
      if (account != null) {
        final reverseDelta = -_transactionBalanceDelta(txn);
        await (db.update(
          db.accounts,
        )..where((a) => a.id.equals(txn.accountId))).write(
          AccountsCompanion(
            balancePaise: Value(account.balancePaise + reverseDelta),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
      }
    });
  }

  /// Merges [duplicateTxnId] into [targetTxnId], preserving target's name/tag
  /// while copying SMS/UPI metadata and reversing the duplicate's balance delta.
  Future<void> mergeDuplicateTransaction({
    required String duplicateTxnId,
    required String targetTxnId,
  }) async {
    if (duplicateTxnId == targetTxnId) return;
    final now = DateTime.now();

    await db.transaction(() async {
      final dup = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(duplicateTxnId))).getSingleOrNull();
      final target = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(targetTxnId))).getSingleOrNull();
      if (dup == null || target == null || dup.isDeleted || target.isDeleted) {
        return;
      }
      if (dup.accountId != target.accountId ||
          dup.type != target.type ||
          dup.amountPaise != target.amountPaise ||
          dup.type == 'transfer') {
        throw StateError('Review both account entries before merging.');
      }

      // Attach any missing UPI/SMS metadata from duplicate onto target
      await (db.update(
        db.transactions,
      )..where((t) => t.id.equals(target.id))).write(
        TransactionsCompanion(
          upiVpa: Value(target.upiVpa ?? dup.upiVpa),
          rawSms: Value(target.rawSms ?? dup.rawSms),
          dedupeHash: Value(target.dedupeHash ?? dup.dedupeHash),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      // Learn payee rule if target is already classified
      final rulePattern = (dup.upiVpa?.isNotEmpty ?? false)
          ? dup.upiVpa!
          : dup.payee;
      if (target.bucket != null && rulePattern.trim().isNotEmpty) {
        await _upsertPayeeRule(
          patternKey: rulePattern,
          displayName: target.payee,
          categoryId: target.categoryId,
          bucket: target.bucket!,
          now: now,
        );
      }

      // Soft-delete duplicate & reverse its balance effect
      await (db.update(
        db.transactions,
      )..where((t) => t.id.equals(dup.id))).write(
        TransactionsCompanion(
          isDeleted: const Value(true),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(dup.accountId))).getSingleOrNull();
      if (account != null) {
        final int reverseDelta;
        if (dup.type == 'debit') {
          reverseDelta = dup.amountPaise;
        } else if (dup.type == 'credit') {
          reverseDelta = -dup.amountPaise;
        } else {
          reverseDelta = 0;
        }
        if (reverseDelta != 0) {
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(dup.accountId))).write(
            AccountsCompanion(
              balancePaise: Value(account.balancePaise + reverseDelta),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
      }
    });
  }

  /// Applies a group split / friend reimbursement onto [spendTxnId].
  /// Selected GPay/bank [creditTxnIds] are removed as fake income without
  /// altering bank balance, optional [cashAmountPaise] is added to [cashAccountId],
  /// and [spendTxnId]'s amount is reduced to the user's net share (min 0).
  Future<void> applyGroupSplit({
    required String spendTxnId,
    required List<String> creditTxnIds,
    int cashAmountPaise = 0,
    String? cashAccountId,
  }) async {
    final now = DateTime.now();
    await db.transaction(() async {
      final spend = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(spendTxnId))).getSingleOrNull();
      if (spend == null || spend.isDeleted) return;

      int totalOffsetPaise = cashAmountPaise > 0 ? cashAmountPaise : 0;

      for (final ids in _chunks(creditTxnIds)) {
        final credits = await (db.select(db.transactions)..where((t) =>
            t.id.isIn(ids) & t.type.equals('credit') & t.isDeleted.equals(false))).get();
        final offsets = credits.where((t) => !isOwnMove(t)).toList();
        if (offsets.isEmpty) continue;
        totalOffsetPaise += offsets.fold<int>(0, (sum, t) => sum + t.amountPaise);
        await (db.update(db.transactions)
              ..where((t) => t.id.isIn(offsets.map((c) => c.id))))
            .write(TransactionsCompanion(
              isDeleted: const Value(true),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ));
      }

      if (cashAmountPaise > 0 && cashAccountId != null) {
        final cashAcc = await (db.select(
          db.accounts,
        )..where((a) => a.id.equals(cashAccountId))).getSingleOrNull();
        if (cashAcc != null) {
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(cashAcc.id))).write(
            AccountsCompanion(
              balancePaise: Value(cashAcc.balancePaise + cashAmountPaise),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
      }

      if (totalOffsetPaise > 0) {
        final nextAmount = spend.amountPaise - totalOffsetPaise;
        await (db.update(
          db.transactions,
        )..where((t) => t.id.equals(spend.id))).write(
          TransactionsCompanion(
            amountPaise: Value(nextAmount > 0 ? nextAmount : 0),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
      }
    });
  }

  Future<void> addRecurringBill({
    required String title,
    required int expectedAmountPaise,
    required String cadence,
    required DateTime nextDueDate,
  }) async {
    if (expectedAmountPaise <= 0) {
      throw ArgumentError.value(
        expectedAmountPaise,
        'expectedAmountPaise',
        'Amount must be positive',
      );
    }
    if (!const {'weekly', 'monthly', 'yearly'}.contains(cadence)) {
      throw ArgumentError.value(
        cadence,
        'cadence',
        'Must be weekly, monthly, or yearly',
      );
    }
    await db
        .into(db.recurringBills)
        .insert(
          RecurringBillsCompanion.insert(
            id: _uuid.v4(),
            title: title.trim(),
            expectedAmountPaise: expectedAmountPaise,
            cadence: cadence,
            nextDueDate: nextDueDate,
            isConfirmed: const Value(true),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<void> deleteRecurringBill(String id) async {
    await (db.update(db.recurringBills)..where((b) => b.id.equals(id))).write(
      RecurringBillsCompanion(
        isDeleted: const Value(true),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> deletePayeeRule(String id) async {
    await (db.update(db.payeeRules)..where((r) => r.id.equals(id))).write(
      PayeeRulesCompanion(
        isDeleted: const Value(true),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> saveUnreadableSms({
    required String sender,
    required String body,
    required DateTime receivedAt,
  }) async {
    if (_page != null) {
      if (!_page.unreadable.add((sender, body, _second(receivedAt)))) return;
    } else {
      final duplicate = await (db.select(db.unreadableSms)
          ..where((r) => r.sender.equals(sender) & r.body.equals(body))
          ..limit(1))
        .getSingleOrNull();
      if (duplicate != null) return;
    }
    await db
        .into(db.unreadableSms)
        .insert(
          UnreadableSmsCompanion.insert(
            id: _uuid.v4(),
            sender: sender,
            body: body,
            receivedAt: receivedAt,
          ),
        );
  }

  Future<void> updateUnreadableSmsStatus(String id, String status) async {
    await (db.update(db.unreadableSms)..where((u) => u.id.equals(id))).write(
      UnreadableSmsCompanion(status: Value(status)),
    );
  }

  Future<void> addFriendLoan({
    required String personName,
    required String direction, // 'lent' or 'borrowed'
    required int amountPaise,
    String? accountId,
    bool adjustAccountBalance = true,
    String? note,
    DateTime? timestamp,
  }) async {
    final now = DateTime.now();
    final txnTime = timestamp ?? now;
    final cleanName = personName.trim();
    final cleanNote = note?.trim().isEmpty ?? true ? null : note?.trim();
    if (!const {'lent', 'borrowed'}.contains(direction)) {
      throw ArgumentError.value(
        direction,
        'direction',
        'Must be lent or borrowed',
      );
    }
    if (amountPaise <= 0) {
      throw ArgumentError.value(
        amountPaise,
        'amountPaise',
        'Amount must be positive',
      );
    }

    await db.transaction(() async {
      await db
          .into(db.friendLoans)
          .insert(
            FriendLoansCompanion.insert(
              id: _uuid.v4(),
              personName: cleanName,
              direction: direction,
              amountPaise: amountPaise,
              accountId: Value(accountId),
              note: Value(cleanNote),
              createdAt: txnTime,
              updatedAt: Value(now),
            ),
          );

      if (adjustAccountBalance && accountId != null) {
        final account = await (db.select(
          db.accounts,
        )..where((a) => a.id.equals(accountId))).getSingleOrNull();
        if (account != null) {
          final delta = direction == 'lent' ? -amountPaise : amountPaise;
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(accountId))).write(
            AccountsCompanion(
              balancePaise: Value(account.balancePaise + delta),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }

        await db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                id: _uuid.v4(),
                accountId: accountId,
                type: 'transfer',
                amountPaise: amountPaise,
                payee: direction == 'lent'
                    ? 'Lent to $cleanName'
                    : 'Borrowed from $cleanName',
                source: 'manual',
                note: Value(cleanNote),
                timestamp: txnTime,
                updatedAt: Value(now),
              ),
            );
      }
    });
  }

  Future<void> settleFriendLoan({
    required String loanId,
    required String accountId,
  }) async {
    final now = DateTime.now();
    await db.transaction(() async {
      final loan = await (db.select(
        db.friendLoans,
      )..where((f) => f.id.equals(loanId))).getSingleOrNull();
      if (loan == null || loan.isSettled || loan.isDeleted) return;

      await (db.update(
        db.friendLoans,
      )..where((f) => f.id.equals(loanId))).write(
        FriendLoansCompanion(
          isSettled: const Value(true),
          settledAt: Value(now),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account != null) {
        // When a lent loan is returned, balance increases; when borrowed is repaid, balance decreases.
        final delta = loan.direction == 'lent'
            ? loan.amountPaise
            : -loan.amountPaise;
        await (db.update(
          db.accounts,
        )..where((a) => a.id.equals(accountId))).write(
          AccountsCompanion(
            balancePaise: Value(account.balancePaise + delta),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
      }

      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              id: _uuid.v4(),
              accountId: accountId,
              type: 'transfer',
              amountPaise: loan.amountPaise,
              payee: loan.direction == 'lent'
                  ? 'Returned by ${loan.personName}'
                  : 'Repaid to ${loan.personName}',
              source: 'manual',
              timestamp: now,
              updatedAt: Value(now),
            ),
          );
    });
  }

  Future<void> deleteFriendLoan(String loanId) async {
    await (db.update(db.friendLoans)..where((f) => f.id.equals(loanId))).write(
      FriendLoansCompanion(
        isDeleted: const Value(true),
        updatedAt: Value(DateTime.now()),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> _queueMatch({
    required String hash,
    required String source,
    required String type,
    required int amountPaise,
    required DateTime timestamp,
    required String payee,
  }) async {
    final expectedBody = '$type | $amountPaise paise | $payee';
    final windowStart = timestamp.subtract(const Duration(minutes: 5));
    final windowEnd = timestamp.add(const Duration(minutes: 5));
    final existing = await (db.select(db.unreadableSms)
          ..where(
            (r) =>
                r.sender.like('REVIEW-%') &
                r.body.equals(expectedBody) &
                r.receivedAt.isBiggerOrEqualValue(windowStart) &
                r.receivedAt.isSmallerOrEqualValue(windowEnd),
          )
          ..limit(1))
        .getSingleOrNull();
    if (existing != null) return;

    await db
        .into(db.unreadableSms)
        .insert(
          UnreadableSmsCompanion.insert(
            id: 'review-$hash',
            sender: 'REVIEW-$source',
            body: expectedBody,
            receivedAt: timestamp,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<void> resolveCapture({
    required String id,
    required bool keep,
    required String accountId,
    required String type,
    required int amountPaise,
    required String payee,
  }) async {
    await db.transaction(() async {
      final row = await (db.select(
        db.unreadableSms,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (row == null ||
          !id.startsWith('review-') ||
          !row.sender.startsWith('REVIEW-') ||
          row.status != 'pending') {
        return;
      }
      if (keep) {
        if (amountPaise <= 0 || !{'credit', 'debit'}.contains(type)) {
          throw ArgumentError('Invalid reviewed payment');
        }
        final account =
            await (db.select(db.accounts)..where(
                  (a) =>
                      a.id.equals(accountId) &
                      a.isDeleted.equals(false) &
                      a.isActive.equals(true),
                ))
                .getSingleOrNull();
        if (account == null) throw StateError('Select an active account');
        await addTransaction(
          accountId: accountId,
          type: type,
          amountPaise: amountPaise,
          payee: payee,
          timestamp: row.receivedAt,
        );
      }
      await updateUnreadableSmsStatus(id, keep ? 'resolved' : 'ignored');
    });
  }

  static final _suffix = RegExp(r'^\d{3,4}$');

  Future<Account?> _matchBankAccount(String label, String? digits) async {
    final incoming = digits?.trim() ?? '';
    if (!_suffix.hasMatch(incoming)) return null;
    final key = label.trim().toLowerCase();
    if (key.isEmpty) return null;
    final banks = BankCatalog.supportedBanks.where((bank) =>
        bank.displayName.toLowerCase() == key ||
        bank.shortName.toLowerCase() == key ||
        bank.smsSenders.any((s) => s.toLowerCase() == key) ||
        bank.aliases.any((s) => s.toLowerCase() == key));
    if (banks.length != 1) return null;
    final bankId = banks.single.id;
    final accounts = _page?.accounts.values.where((a) => !a.isCash) ??
        await (db.select(db.accounts)..where(
          (a) => a.isDeleted.equals(false) &
              a.isActive.equals(true) &
              a.isCash.equals(false),
        )).get();
    final matches = accounts.where((account) {
      if (BankCatalog.findByName(account.name)?.id != bankId) return false;
      final saved = account.last4?.trim() ?? '';
      if (!_suffix.hasMatch(saved)) return false;
      // Two four-digit values must match in full. Never guess on a collision.
      return saved.endsWith(incoming) || incoming.endsWith(saved);
    }).toList();
    return matches.length == 1 ? matches.single : null;
  }

  /// Reject duplicates and unmatched alerts before changing balances.
  Future<bool> recordSmsTransaction({
    bool dateOnly = false,
    required String bankName,
    required String type,
    required int amountPaise,
    required String payee,
    required DateTime timestamp,
    required String rawSms,
    required String dedupeHash,
    String? last4,
    String? upiVpa,
    DateTime? receivedAt,
    String? legacyHash,
    int? reportedBalancePaise,
    bool isAtmWithdrawal = false,
  }) {
    return _recordAutoCapturedBankTransaction(
      dateOnly: dateOnly,
      bankName: bankName,
      type: type,
      amountPaise: amountPaise,
      payee: payee,
      timestamp: timestamp,
      dedupeHash: dedupeHash,
      rawSms: rawSms,
      last4: last4,
      upiVpa: upiVpa,
      receivedAt: receivedAt,
      legacyHash: legacyHash,
      reportedBalancePaise: reportedBalancePaise,
      isAtmWithdrawal: isAtmWithdrawal,
      crossSourceWindow: const Duration(minutes: 3),
      crossSources: const ['gpay', 'upi_notif', 'phonepe', 'paytm'],
    );
  }

  /// Atomically records a parsed bank alert email transaction with strict
  /// canonical bank + exact 4-digit account matching, opening-balance cutoff
  /// protection, and multi-source deduplication.
  /// When [dryRun] is true, performs read-only validation without writing rows.
  Future<EmailRecordOutcome> recordEmailTransaction({
    required String bankName,
    required String type,
    required int amountPaise,
    required String payee,
    required DateTime timestamp,
    required String dedupeHash,
    String? last4,
    String? upiVpa,
    DateTime? receivedAt,
    int? reportedBalancePaise,
    bool isAtmWithdrawal = false,
    DateTime? minTrackingAt,
    bool dryRun = false,
  }) async {
    if (amountPaise <= 0) return EmailRecordOutcome.review;
    final now = DateTime.now();

    return db.transaction(() async {
      if (await _knownHash(dedupeHash)) return EmailRecordOutcome.deduplicated;

      final matchedAccount = await _matchBankAccount(bankName, last4);
      if (matchedAccount == null) return EmailRecordOutcome.review;

      if (minTrackingAt != null && timestamp.isBefore(minTrackingAt)) {
        return EmailRecordOutcome.beforeCutoff;
      }

      if (await _matchesTransfer(matchedAccount.id, type, amountPaise, timestamp)) {
        return EmailRecordOutcome.review;
      }
      final windowStart = timestamp.subtract(const Duration(minutes: 5));
      final windowEnd = timestamp.add(const Duration(minutes: 5));
      final recentSame =
          _page?.nearby.values.where((t) => !t.isDeleted &&
              t.accountId == matchedAccount.id &&
              const {'sms', 'gpay', 'upi_notif', 'phonepe', 'paytm'}.contains(t.source) &&
              t.type == type && t.amountPaise == amountPaise &&
              _second(t.timestamp) >= _second(windowStart) &&
              _second(t.timestamp) <= _second(windowEnd)).toList() ??
          await (db.select(db.transactions)..where(
                (t) =>
                    t.isDeleted.equals(false) &
                    t.accountId.equals(matchedAccount.id) &
                    t.source.isIn(['sms', 'gpay', 'upi_notif', 'phonepe', 'paytm']) &
                    t.type.equals(type) &
                    t.amountPaise.equals(amountPaise) &
                    t.timestamp.isBiggerOrEqualValue(windowStart) &
                    t.timestamp.isSmallerOrEqualValue(windowEnd),
              ))
              .get();

      if (_hasCrossSourceMatch(recentSame, payee, incomingUpiVpa: upiVpa)) {
        if (!dryRun) {
          await _queueMatch(
            hash: dedupeHash,
            source: 'sms',
            type: type,
            amountPaise: amountPaise,
            timestamp: timestamp,
            payee: payee,
          );
        }
        return EmailRecordOutcome.deduplicated;
      }

      final incomingLower = payee.trim().toLowerCase();
      if (recentSame.isNotEmpty &&
          (incomingLower.isEmpty || _genericPayees.contains(incomingLower))) {
        return EmailRecordOutcome.review;
      }

      if (dryRun) {
        return EmailRecordOutcome.inserted;
      }

      final hasNewer = _page != null
          ? (_page.latest[matchedAccount.id]?.isAfter(timestamp) ?? false)
          : (await (db.select(db.transactions)
                ..where(
                  (t) =>
                      t.isDeleted.equals(false) &
                      t.accountId.equals(matchedAccount.id) &
                      t.timestamp.isBiggerThanValue(timestamp),
                )
                ..limit(1))
              .getSingleOrNull()) != null;

      final delta = type == 'debit' ? -amountPaise : amountPaise;
      final covered = await _covered(matchedAccount.id, timestamp);
      final expectedBalance = matchedAccount.balancePaise + (covered ? 0 : delta);
      final nextBalance = hasNewer || covered
          ? expectedBalance
          : (reportedBalancePaise ?? expectedBalance);

      await (db.update(
        db.accounts,
      )..where((a) => a.id.equals(matchedAccount.id))).write(
        AccountsCompanion(
          balancePaise: Value(nextBalance),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      if (!covered && !hasNewer &&
          reportedBalancePaise != null &&
          matchedAccount.balancePaise > 0) {
        final drift = reportedBalancePaise - expectedBalance;
        if (drift.abs() >= 100) {
          final adjHash = 'bal-adj:${matchedAccount.id}:$dedupeHash';
          if (!await _knownHash(adjHash)) {
            _page?.hashes.add(adjHash);
            await db
                .into(db.transactions)
                .insert(
                  TransactionsCompanion.insert(
                    id: _uuid.v4(),
                    accountId: matchedAccount.id,
                    type: 'transfer',
                    amountPaise: drift.abs(),
                    payee: bankBalanceSyncPayee,
                    source: 'sms',
                    note: Value(buildAdjustmentNote(drift)),
                    dedupeHash: Value(adjHash),
                    timestamp: timestamp,
                    updatedAt: Value(now),
                  ),
                );
          }
        }
      }

      _rememberAlert(matchedAccount, nextBalance, timestamp, dedupeHash,
          !hasNewer && !covered && reportedBalancePaise != null);
      final matchedRule = isAtmWithdrawal
          ? null
          : await _findMatchingRule(payee: payee, upiVpa: upiVpa);
      final effectivePayee = payee.trim();
      final resolved = isAtmWithdrawal
          ? (type: 'transfer', bucket: null)
          : await _resolveIncomingCreditAsFriendOrLoan(
              type: type,
              amountPaise: amountPaise,
              payee: payee,
              effectivePayee: effectivePayee,
              ruleBucket: matchedRule?.bucket,
              now: now,
            );

      if (isAtmWithdrawal) {
        final cashWallet = _page != null
            ? _page.accounts.values.where((a) => a.isCash).firstOrNull
            : await (db.select(db.accounts)
                  ..where(
                    (a) =>
                        a.isDeleted.equals(false) &
                        a.isActive.equals(true) &
                        a.isCash.equals(true),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (cashWallet != null) {
          _page?.accounts[cashWallet.id] = cashWallet.copyWith(
            balancePaise: cashWallet.balancePaise + amountPaise,
          );
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(cashWallet.id))).write(
            AccountsCompanion(
              balancePaise: Value(cashWallet.balancePaise + amountPaise),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
      }

      final activeCycle = _page != null ? _page.cycle :
          await (db.select(db.salaryCycles)
                ..where(
                  (c) => c.isDeleted.equals(false) & c.isActive.equals(true),
                )
                ..orderBy([(c) => OrderingTerm.desc(c.startDate)])
                ..limit(1))
              .getSingleOrNull();

      final captured = await db
          .into(db.transactions)
          .insertReturning(
            TransactionsCompanion.insert(
              id: _uuid.v4(),
              accountId: matchedAccount.id,
              cycleId: Value(activeCycle?.id),
              type: resolved.type,
              amountPaise: amountPaise,
              payee: effectivePayee,
              categoryId: Value(matchedRule?.categoryId),
              bucket: Value(resolved.bucket),
              source: 'sms',
              note: Value(_captureNote('Gmail alert ($bankName)', !hasNewer && !covered ? reportedBalancePaise : null, receivedAt, now)),
              upiVpa: Value(upiVpa),
              dedupeHash: Value(dedupeHash),
              timestamp: timestamp,
              updatedAt: Value(now),
            ),
          );
      _page?.nearby[captured.id] = captured;

      return EmailRecordOutcome.inserted;
    });
  }

  /// Idempotently stores minimal metadata for an email requiring review.
  /// Already approved or dismissed items are preserved.
  Future<void> upsertEmailReviewItem({
    required String ownerScope,
    required String messageId,
    required String bankName,
    required String senderDomain,
    required String type,
    required int amountPaise,
    String? last4,
    String? payee,
    String? upiRef,
    String? upiVpa,
    required String reason,
    required DateTime transactionTimestamp,
    required DateTime receivedAt,
  }) async {
    final existing = _page != null ? _page.reviews[messageId] :
        await (db.select(db.emailReviewItems)..where(
              (r) =>
                  r.ownerScope.equals(ownerScope) &
                  r.messageId.equals(messageId),
            ))
            .getSingleOrNull();

    if (existing != null) {
      if (existing.status != 'pending') return;
      await (db.update(db.emailReviewItems)
            ..where((r) => r.id.equals(existing.id)))
          .write(
        EmailReviewItemsCompanion(
          bankName: Value(bankName),
          senderDomain: Value(senderDomain),
          type: Value(type),
          amountPaise: Value(amountPaise),
          last4: Value(last4),
          payee: Value(payee),
          upiRef: Value(upiRef),
          upiVpa: Value(upiVpa),
          reason: Value(reason),
          transactionTimestamp: Value(transactionTimestamp),
          receivedAt: Value(receivedAt),
        ),
      );
      return;
    }

    await db.into(db.emailReviewItems).insert(
          EmailReviewItemsCompanion.insert(
            id: _uuid.v4(),
            ownerScope: ownerScope,
            messageId: messageId,
            bankName: bankName,
            senderDomain: senderDomain,
            type: type,
            amountPaise: amountPaise,
            last4: Value(last4),
            payee: Value(payee),
            upiRef: Value(upiRef),
            upiVpa: Value(upiVpa),
            reason: reason,
            transactionTimestamp: transactionTimestamp,
            receivedAt: receivedAt,
          ),
        );
  }

  Stream<List<EmailReviewItem>> watchPendingEmailReviewItems(
    String ownerScope,
  ) {
    return (db.select(db.emailReviewItems)
          ..where(
            (r) =>
                r.ownerScope.equals(ownerScope) &
                r.status.equals('pending'),
          )
          ..orderBy([(r) => OrderingTerm.desc(r.receivedAt)]))
        .watch();
  }

  Future<void> dismissEmailReviewItem({
    required String id,
    required String ownerScope,
  }) async {
    await (db.update(db.emailReviewItems)
          ..where(
            (r) => r.id.equals(id) & r.ownerScope.equals(ownerScope),
          ))
        .write(const EmailReviewItemsCompanion(status: Value('dismissed')));
  }

  Future<EmailRecordOutcome> approveEmailReviewItem({
    required String id,
    required String ownerScope,
    String? overrideBankName,
    String? overrideLast4,
    DateTime? minTrackingAt,
  }) async {
    final item =
        await (db.select(db.emailReviewItems)..where(
              (r) =>
                  r.id.equals(id) &
                  r.ownerScope.equals(ownerScope) &
                  r.status.equals('pending'),
            ))
            .getSingleOrNull();
    if (item == null) {
      return EmailRecordOutcome.deduplicated;
    }

    final bankName = (overrideBankName ?? item.bankName).trim();
    final last4 = (overrideLast4 ?? item.last4 ?? '').trim();
    final payee = (item.payee ?? '').trim().isEmpty ? bankName : item.payee!;
    final cleanRef = DedupeEngine.normalizeRef(item.upiRef);
    final hash = cleanRef != null
        ? DedupeEngine.computeHash(
            type: item.type,
            amountPaise: item.amountPaise,
            last4: last4,
            timestamp: item.transactionTimestamp,
            payee: payee,
            upiRef: cleanRef,
          )
        : 'email:$ownerScope:${item.messageId}';

    final outcome = await recordEmailTransaction(
      bankName: bankName,
      type: item.type,
      amountPaise: item.amountPaise,
      payee: payee,
      timestamp: item.transactionTimestamp,
      dedupeHash: hash,
      last4: last4,
      upiVpa: item.upiVpa,
      minTrackingAt: minTrackingAt,
    );

    if (outcome == EmailRecordOutcome.inserted ||
        outcome == EmailRecordOutcome.deduplicated) {
      await (db.update(db.emailReviewItems)
            ..where((r) => r.id.equals(item.id)))
          .write(const EmailReviewItemsCompanion(status: Value('approved')));
    }
    return outcome;
  }

  Future<bool> _recordAutoCapturedBankTransaction({
    bool dateOnly = false,
    required String bankName,
    required String type,
    required int amountPaise,
    required String payee,
    required DateTime timestamp,
    required String dedupeHash,
    required Duration crossSourceWindow,
    required List<String> crossSources,
    String? rawSms,
    String? note,
    String? last4,
    String? upiVpa,
    DateTime? receivedAt,
    String? legacyHash,
    int? reportedBalancePaise,
    bool isAtmWithdrawal = false,
  }) async {
    final now = DateTime.now();

    return db.transaction(() async {
      if (await _knownHash(dedupeHash)) return false;

      final matchedAccount = await _matchBankAccount(bankName, last4);
      if (matchedAccount == null) return false;
      final accountId = matchedAccount.id;
      // A delayed alert can arrive after the user entered the payment.
      // Hold ambiguous matches for review instead of changing the balance twice.
      if (dateOnly && rawSms != null) {
        const window = Duration(minutes: 5);
        final start = timestamp.subtract(window);
        final end = timestamp.add(window);
        final manual = _page != null
            ? _page.nearby.values.any((t) =>
                !t.isDeleted && t.source == 'manual' && t.accountId == accountId &&
                t.type == type && t.amountPaise == amountPaise &&
                !t.timestamp.isBefore(start) && !t.timestamp.isAfter(end))
            : (await (db.select(db.transactions)
                  ..where((t) => t.isDeleted.equals(false) &
                      t.source.equals('manual') & t.accountId.equals(accountId) &
                      t.type.equals(type) & t.amountPaise.equals(amountPaise) &
                      t.timestamp.isBiggerOrEqualValue(start) &
                      t.timestamp.isSmallerOrEqualValue(end))
                  ..limit(1)).getSingleOrNull()) != null;
        if (manual) {
          await saveUnreadableSms(sender: bankName, body: rawSms, receivedAt: timestamp);
          return false;
        }
      }
      // Earlier versions keyed SMS by delivery time. A rescan must not
      // post the same message again after switching to bank timestamps.
      if (legacyHash != null && legacyHash != dedupeHash) {
        if (await _knownHash(legacyHash)) return false;
      }
      if (receivedAt != null) {
        final synced = _page != null
            ? _page.nearby.values.where((t) => t.accountId == accountId &&
                t.source == 'sms' && t.amountPaise == amountPaise &&
                t.type == type && t.payee == payee &&
                (_second(t.timestamp) == _second(timestamp) ||
                 _second(t.timestamp) == _second(receivedAt))).firstOrNull
            : await (db.select(db.transactions)
              ..where((t) => t.accountId.equals(accountId) &
                  t.source.equals('sms') & t.amountPaise.equals(amountPaise) &
                  t.type.equals(type) & t.payee.equals(payee) &
                  (t.timestamp.equals(timestamp) | t.timestamp.equals(receivedAt)))
              ..limit(1))
            .getSingleOrNull();
        if (synced != null) return false;
      }

      if (await _matchesTransfer(accountId, type, amountPaise, timestamp)) {
        await _queueMatch(hash: dedupeHash, source: 'sms', type: type,
            amountPaise: amountPaise, timestamp: timestamp, payee: payee);
        return false;
      }
      // Cross-source dedupe: if another capture channel already logged the same
      // amount+type within the window with a compatible payee/VPA, skip duplicate.
      final windowStart = timestamp.subtract(crossSourceWindow);
      final windowEnd = timestamp.add(crossSourceWindow);
      final recentSame =
          _page?.nearby.values.where((t) => !t.isDeleted &&
              crossSources.contains(t.source) &&
              t.type == type && t.amountPaise == amountPaise &&
              _second(t.timestamp) >= _second(windowStart) &&
              _second(t.timestamp) <= _second(windowEnd)).toList() ??
          await (db.select(db.transactions)..where(
                (t) =>
                    t.isDeleted.equals(false) &
                    t.source.isIn(crossSources) &
                    t.type.equals(type) &
                    t.amountPaise.equals(amountPaise) &
                    t.timestamp.isBiggerOrEqualValue(windowStart) &
                    t.timestamp.isSmallerOrEqualValue(windowEnd),
              ))
              .get();
      if (_hasCrossSourceMatch(recentSame, payee, incomingUpiVpa: upiVpa)) {
        await _queueMatch(
          hash: dedupeHash,
          source: 'sms',
          type: type,
          amountPaise: amountPaise,
          timestamp: timestamp,
          payee: payee,
        );
        return false;
      }

      final hasNewer = _page != null
          ? (_page.latest[matchedAccount.id]?.isAfter(timestamp) ?? false)
          : (await (db.select(db.transactions)
                ..where(
                  (t) =>
                      t.isDeleted.equals(false) &
                      t.accountId.equals(accountId) &
                      t.timestamp.isBiggerThanValue(timestamp),
                )
                ..limit(1))
              .getSingleOrNull()) != null;

      final delta = type == 'debit' ? -amountPaise : amountPaise;
      final covered = await _covered(matchedAccount.id, timestamp);
      final expectedBalance = matchedAccount.balancePaise + (covered ? 0 : delta);
      final nextBalance = hasNewer || covered
          ? expectedBalance
          : (reportedBalancePaise ?? expectedBalance);
      await (db.update(
        db.accounts,
      )..where((a) => a.id.equals(accountId))).write(
        AccountsCompanion(
          balancePaise: Value(nextBalance),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      // Dual-sensor drift heal: record an idempotent audit transfer only for
      // latest-in-order balance observations.
      if (!covered && !hasNewer &&
          reportedBalancePaise != null &&
          matchedAccount.balancePaise > 0) {
        final drift = reportedBalancePaise - expectedBalance;
        if (drift.abs() >= 100) {
          final adjHash = 'bal-adj:$accountId:$dedupeHash';
          if (!await _knownHash(adjHash)) {
            _page?.hashes.add(adjHash);
            await db
                .into(db.transactions)
                .insert(
                  TransactionsCompanion.insert(
                    id: _uuid.v4(),
                    accountId: accountId,
                    type: 'transfer',
                    amountPaise: drift.abs(),
                    payee: bankBalanceSyncPayee,
                    source: 'sms',
                    note: Value(buildAdjustmentNote(drift)),
                    dedupeHash: Value(adjHash),
                    timestamp: timestamp,
                    updatedAt: Value(now),
                  ),
                );
          }
        }
      }

      // Use verified exact keys for tagging only. Never overwrite the captured name.
      _rememberAlert(matchedAccount, nextBalance, timestamp, dedupeHash,
          !hasNewer && !covered && reportedBalancePaise != null);
      final matchedRule = isAtmWithdrawal
          ? null
          : await _findMatchingRule(payee: payee, upiVpa: upiVpa);
      final effectivePayee = payee.trim();
      final resolved = isAtmWithdrawal
          ? (type: 'transfer', bucket: null)
          : await _resolveIncomingCreditAsFriendOrLoan(
              type: type,
              amountPaise: amountPaise,
              payee: payee,
              effectivePayee: effectivePayee,
              ruleBucket: matchedRule?.bucket,
              now: now,
            );
      final bucket = resolved.bucket;
      final categoryId = matchedRule?.categoryId;

      // Move ATM cash withdrawal into Cash Wallet so it isn't double-counted
      if (isAtmWithdrawal) {
        final cashWallet = _page != null
            ? _page.accounts.values.where((a) => a.isCash).firstOrNull
            : await (db.select(db.accounts)
                  ..where(
                    (a) =>
                        a.isDeleted.equals(false) &
                        a.isActive.equals(true) &
                        a.isCash.equals(true),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (cashWallet != null) {
          _page?.accounts[cashWallet.id] = cashWallet.copyWith(
            balancePaise: cashWallet.balancePaise + amountPaise,
          );
          await (db.update(
            db.accounts,
          )..where((a) => a.id.equals(cashWallet.id))).write(
            AccountsCompanion(
              balancePaise: Value(cashWallet.balancePaise + amountPaise),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
          );
        }
      }

      // Link to active cycle if any
      final activeCycle = _page != null ? _page.cycle :
          await (db.select(db.salaryCycles)
                ..where(
                  (c) => c.isDeleted.equals(false) & c.isActive.equals(true),
                )
                ..orderBy([(c) => OrderingTerm.desc(c.startDate)])
                ..limit(1))
              .getSingleOrNull();

      final captured = await db
          .into(db.transactions)
          .insertReturning(
            TransactionsCompanion.insert(
              id: _uuid.v4(),
              accountId: accountId,
              cycleId: Value(activeCycle?.id),
              type: resolved.type,
              amountPaise: amountPaise,
              payee: effectivePayee,
              categoryId: Value(categoryId),
              bucket: Value(bucket),
              source: 'sms',
              note: Value(_captureNote(note, !hasNewer && !covered ? reportedBalancePaise : null, receivedAt, now)),
              upiVpa: Value(upiVpa),
              rawSms: Value(rawSms),
              dedupeHash: Value(dedupeHash),
              timestamp: timestamp,
              updatedAt: Value(now),
            ),
          );
      _page?.nearby[captured.id] = captured;

      return true;
    });
  }

  /// Records a transaction captured from GPay / PhonePe / Paytm notification
  /// when no bank SMS was received. Uses UserSettings.defaultUpiAccountId (or first bank).
  Future<bool> recordUpiNotificationTransaction({
    required String appName,
    required String type,
    required int amountPaise,
    required String payee,
    required DateTime timestamp,
    required String dedupeHash,
    String? upiVpa,
  }) async {
    final now = DateTime.now();

    return db.transaction(() async {
      final existingTxn = await (db.select(
        db.transactions,
      )..where((t) => t.dedupeHash.equals(dedupeHash))).getSingleOrNull();
      if (existingTxn != null) return false;

      // Cross-source dedupe: if Bank SMS (or earlier notif) already recorded same
      // amount+type+compatible payee within +-3 min, skip duplicate.
      final windowStart = timestamp.subtract(const Duration(minutes: 3));
      final windowEnd = timestamp.add(const Duration(minutes: 3));
      final recentSms =
          await (db.select(db.transactions)..where(
                (t) =>
                    t.isDeleted.equals(false) &
                    t.source.equals('sms') &
                    t.type.equals(type) &
                    t.amountPaise.equals(amountPaise) &
                    t.timestamp.isBiggerOrEqualValue(windowStart) &
                    t.timestamp.isSmallerOrEqualValue(windowEnd),
              ))
              .get();
      if (_hasCrossSourceMatch(recentSms, payee, incomingUpiVpa: upiVpa)) {
        await _queueMatch(
          hash: dedupeHash,
          source: 'gpay',
          type: type,
          amountPaise: amountPaise,
          timestamp: timestamp,
          payee: payee,
        );
        return false;
      }

      final settings = await (db.select(
        db.userSettings,
      )..where((s) => s.id.equals('default'))).getSingleOrNull();
      final accounts =
          await (db.select(db.accounts)..where(
                (a) => a.isDeleted.equals(false) & a.isActive.equals(true),
              ))
              .get();

      Account? targetAccount;
      if (settings?.defaultUpiAccountId != null) {
        targetAccount = accounts
            .where((a) => a.id == settings!.defaultUpiAccountId)
            .firstOrNull;
      }
      targetAccount ??=
          accounts.where((a) => !a.isCash).firstOrNull ?? accounts.firstOrNull;
      if (targetAccount == null) return false;
      if (await _matchesTransfer(targetAccount.id, type, amountPaise, timestamp)) {
        await _queueMatch(hash: dedupeHash, source: 'gpay', type: type,
            amountPaise: amountPaise, timestamp: timestamp, payee: payee);
        return false;
      }

      final delta = type == 'debit' ? -amountPaise : amountPaise;
      await (db.update(
        db.accounts,
      )..where((a) => a.id.equals(targetAccount!.id))).write(
        AccountsCompanion(
          balancePaise: Value(targetAccount.balancePaise +
                (await _covered(targetAccount.id, timestamp) ? 0 : delta)),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );

      final matchedRule = await _findMatchingRule(payee: payee, upiVpa: upiVpa);
      final effectivePayee = payee.trim();
      final resolved = await _resolveIncomingCreditAsFriendOrLoan(
        type: type,
        amountPaise: amountPaise,
        payee: payee,
        effectivePayee: effectivePayee,
        ruleBucket: matchedRule?.bucket,
        now: now,
      );

      final activeCycle =
          await (db.select(db.salaryCycles)
                ..where(
                  (c) => c.isDeleted.equals(false) & c.isActive.equals(true),
                )
                ..orderBy([(c) => OrderingTerm.desc(c.startDate)])
                ..limit(1))
              .getSingleOrNull();

      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              id: _uuid.v4(),
              accountId: targetAccount.id,
              cycleId: Value(activeCycle?.id),
              type: resolved.type,
              amountPaise: amountPaise,
              payee: effectivePayee,
              categoryId: Value(matchedRule?.categoryId),
              bucket: Value(resolved.bucket),
              source: 'gpay',
              note: Value('Via $appName notification'),
              upiVpa: Value(upiVpa),
              dedupeHash: Value(dedupeHash),
              timestamp: timestamp,
              updatedAt: Value(now),
            ),
          );

      return true;
    });
  }

  /// Auto-matches incoming credits with exact-amount pending friend loans or
  /// learned 'friend' rules so repayments aren't counted as fake Income.
  Future<({String type, String? bucket})> _resolveIncomingCreditAsFriendOrLoan({
    required String type,
    required int amountPaise,
    required String payee,
    required String effectivePayee,
    required String? ruleBucket,
    required DateTime now,
  }) async {
    if (type != 'credit') {
      return (type: type, bucket: ruleBucket);
    }

    final pendingLoans = _page?.loans.where((f) => f.amountPaise == amountPaise).toList() ??
        await (db.select(db.friendLoans)..where(
              (f) =>
                  f.isDeleted.equals(false) &
                  f.isSettled.equals(false) &
                  f.direction.equals('lent') &
                  f.amountPaise.equals(amountPaise),
            ))
            .get();

    final rawLower = payee.trim().toLowerCase();
    final effLower = effectivePayee.trim().toLowerCase();
    for (final loan in pendingLoans) {
      final personLower = loan.personName.trim().toLowerCase();
      if (personLower.isEmpty) continue;
      final nameMatches =
          !_genericPayees.contains(rawLower) &&
          rawLower == personLower &&
          effLower == personLower;
      if (nameMatches) {
        _page?.loans.remove(loan);
        await (db.update(
          db.friendLoans,
        )..where((f) => f.id.equals(loan.id))).write(
          FriendLoansCompanion(
            isSettled: const Value(true),
            settledAt: Value(now),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
        return (type: 'transfer', bucket: 'friend');
      }
    }

    if (ruleBucket == 'friend') {
      return (type: 'transfer', bucket: 'friend');
    }

    return (type: type, bucket: ruleBucket);
  }

  Future<PayeeRule?> _findMatchingRule({
    required String payee,
    String? upiVpa,
  }) async {
    final vpa = upiVpa?.trim().toLowerCase() ?? '';
    final name = payee.trim().toLowerCase();
    final key = vpa.isNotEmpty ? vpa : name;
    if (key.isEmpty || _genericPayees.contains(key)) return null;
    final rows = _page?.rules.where((r) => r.payeePattern == key).toList() ??
        await (db.select(db.payeeRules)..where(
              (r) => r.isDeleted.equals(false) & r.payeePattern.equals(key),
            ))
            .get();
    if (rows.length != 1) return null;
    final rule = rows.single;
    if (vpa.isEmpty && rule.displayName.trim().toLowerCase() != name) {
      return null;
    }
    return rule;
  }

  Future<void> _upsertPayeeRule({
    required String patternKey,
    required String displayName,
    required String? categoryId,
    required String bucket,
    required DateTime now,
  }) async {
    final pattern = patternKey.trim().toLowerCase();
    if (_genericPayees.contains(pattern)) return;
    final existing =
        await (db.select(db.payeeRules)..where(
              (r) => r.payeePattern.equals(pattern) & r.isDeleted.equals(false),
            ))
            .getSingleOrNull();

    if (existing != null) {
      await (db.update(
        db.payeeRules,
      )..where((r) => r.id.equals(existing.id))).write(
        PayeeRulesCompanion(
          displayName: Value(displayName.trim()),
          categoryId: Value(categoryId),
          bucket: Value(bucket),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
    } else {
      await db
          .into(db.payeeRules)
          .insert(
            PayeeRulesCompanion.insert(
              id: _uuid.v4(),
              payeePattern: pattern,
              displayName: displayName.trim(),
              categoryId: Value(categoryId),
              bucket: bucket,
              updatedAt: Value(now),
            ),
          );
    }
  }

  Future<UnsyncedBundle> getUnsyncedBundle() async {
    final settings =
        await (db.select(db.userSettings)
              ..where((s) => s.id.equals('default') & s.isSynced.equals(false)))
            .getSingleOrNull();
    final accounts = await (db.select(
      db.accounts,
    )..where((a) => a.isSynced.equals(false))).get();
    final cycles = await (db.select(
      db.salaryCycles,
    )..where((c) => c.isSynced.equals(false))).get();
    final rules = await (db.select(
      db.payeeRules,
    )..where((r) => r.isSynced.equals(false))).get();
    final txns = await (db.select(
      db.transactions,
    )..where((t) => t.isSynced.equals(false))).get();
    final bills = await (db.select(
      db.recurringBills,
    )..where((b) => b.isSynced.equals(false))).get();
    final loans = await (db.select(
      db.friendLoans,
    )..where((f) => f.isSynced.equals(false))).get();
    final dirtyCategories = await (db.select(
      db.categories,
    )..where((c) => c.isSynced.equals(false))).get();

    final referencedCatIds = <String>{
      for (final t in txns)
        if (t.categoryId != null && t.categoryId!.isNotEmpty) t.categoryId!,
      for (final r in rules)
        if (r.categoryId != null && r.categoryId!.isNotEmpty) r.categoryId!,
    };

    final categoriesById = <String, Category>{
      for (final c in dirtyCategories) c.id: c,
    };
    final missingCategoryIds = <String>[];
    if (referencedCatIds.isNotEmpty) {
      for (final ids in _chunks(referencedCatIds)) {
        final rows = await (db.select(db.categories)
              ..where((c) => c.id.isIn(ids))).get();
        for (final c in rows) {
          categoriesById.putIfAbsent(c.id, () => c);
        }
      }
      for (final id in referencedCatIds) {
        if (!categoriesById.containsKey(id)) {
          missingCategoryIds.add(id);
        }
      }
    }

    return UnsyncedBundle(
      userSettings: settings,
      accounts: accounts,
      cycles: cycles,
      rules: rules,
      transactions: txns,
      bills: bills,
      friendLoans: loans,
      categories: categoriesById.values.toList(),
      missingCategoryIds: missingCategoryIds,
    );
  }

  Future<void> markBundleSynced(UnsyncedBundle bundle) async {
    await db.transaction(() async {
      // Compare complete snapshots inside the transaction. Drift stores time
      // to seconds, so timestamps alone can miss edits during an upload.
      final current = await getUnsyncedBundle();
      if (bundle.userSettings != null &&
          bundle.userSettings == current.userSettings) {
        await (db.update(db.userSettings)..where((t) => t.id.equals('default')))
            .write(const UserSettingsCompanion(isSynced: Value(true)));
      }
      if (bundle.accounts.isNotEmpty) {
        final pending = current.accounts.toSet();
        final ids = bundle.accounts
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.accounts)..where((t) => t.id.isIn(chunk))).write(
            const AccountsCompanion(isSynced: Value(true)),
          );
        }
      }
      if (bundle.cycles.isNotEmpty) {
        final pending = current.cycles.toSet();
        final ids = bundle.cycles
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.salaryCycles)..where((t) => t.id.isIn(chunk))).write(
            const SalaryCyclesCompanion(isSynced: Value(true)),
          );
        }
      }
      if (bundle.rules.isNotEmpty) {
        final pending = current.rules.toSet();
        final ids = bundle.rules
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.payeeRules)..where((t) => t.id.isIn(chunk))).write(
            const PayeeRulesCompanion(isSynced: Value(true)),
          );
        }
      }
      if (bundle.transactions.isNotEmpty) {
        final pending = current.transactions.toSet();
        final ids = bundle.transactions
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.transactions)..where((t) => t.id.isIn(chunk))).write(
            const TransactionsCompanion(isSynced: Value(true)),
          );
        }
      }
      if (bundle.bills.isNotEmpty) {
        final pending = current.bills.toSet();
        final ids = bundle.bills
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.recurringBills)..where((t) => t.id.isIn(chunk)))
              .write(const RecurringBillsCompanion(isSynced: Value(true)));
        }
      }
      if (bundle.friendLoans.isNotEmpty) {
        final pending = current.friendLoans.toSet();
        final ids = bundle.friendLoans
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.friendLoans)..where((t) => t.id.isIn(chunk))).write(
            const FriendLoansCompanion(isSynced: Value(true)),
          );
        }
      }
      if (bundle.categories.isNotEmpty) {
        final pending = current.categories.toSet();
        final ids = bundle.categories
            .where(pending.contains)
            .map((e) => e.id)
            .toList();
        for (final chunk in _chunks(ids)) {
          await (db.update(db.categories)..where((t) => t.id.isIn(chunk))).write(
            const CategoriesCompanion(isSynced: Value(true)),
          );
        }
      }
    });
  }

  // Bound variables well below the SQLite limit, including on older devices.
  static Iterable<List<String>> _chunks(Iterable<String> keys) sync* {
    final ids = keys.toSet().toList();
    for (var start = 0; start < ids.length; start += 400) {
      yield ids.sublist(start, start + 400 > ids.length ? ids.length : start + 400);
    }
  }

  Future<int> mergeRemoteData({
    UserSettingsCompanion? remoteUserSetting,
    required List<AccountsCompanion> remoteAccounts,
    required List<SalaryCyclesCompanion> remoteCycles,
    required List<PayeeRulesCompanion> remoteRules,
    required List<TransactionsCompanion> remoteTxns,
    required List<RecurringBillsCompanion> remoteBills,
    List<FriendLoansCompanion> remoteFriendLoans = const [],
    List<CategoriesCompanion> remoteCategories = const [],
  }) async {
    int applied = 0;
    await db.transaction(() async {
      if (remoteUserSetting != null) {
        final existing = await (db.select(
          db.userSettings,
        )..where((t) => t.id.equals('default'))).getSingleOrNull();
        final shouldApplyRemote =
            existing == null ||
            (!existing.onboardingCompleted &&
                remoteUserSetting.onboardingCompleted.value) ||
            (remoteUserSetting.onboardingCompleted.value &&
                (remoteUserSetting.updatedAt.value.isAfter(
                      existing.updatedAt,
                    ) ||
                    (existing.isSynced &&
                        remoteUserSetting.updatedAt.value.isAtSameMomentAs(
                          existing.updatedAt,
                        ) &&
                        existing.copyWithCompanion(remoteUserSetting) !=
                            existing)));
        if (shouldApplyRemote) {
          final mergedSettings = remoteUserSetting.copyWith(
            trackingStartAt: Value(
              existing?.trackingStartAt ?? remoteUserSetting.updatedAt.value,
            ),
          );
          await db.into(db.userSettings).insertOnConflictUpdate(mergedSettings);
          applied++;
        }
      }
      if (remoteAccounts.isNotEmpty) {
        final byId = <String, Account>{};
        for (final ids in _chunks(remoteAccounts.map((r) => r.id.value))) {
          final local = await (db.select(db.accounts)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <AccountsCompanion>[];
        for (final incoming in remoteAccounts) {
          final acc = incoming.copyWith(updatedAt: Value(incoming.updatedAt.value.toLocal()));
          final existing = byId[acc.id.value];
          if (existing == null ||
              (acc.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      acc.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(acc) != existing))) {
            writes.add(acc);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.accounts, writes));
        }
      }
      if (remoteCycles.isNotEmpty) {
        final byId = <String, SalaryCycle>{};
        for (final ids in _chunks(remoteCycles.map((r) => r.id.value))) {
          final local = await (db.select(db.salaryCycles)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <SalaryCyclesCompanion>[];
        for (final cycle in remoteCycles) {
          final existing = byId[cycle.id.value];
          if (existing == null ||
              (cycle.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      cycle.updatedAt.value.isAtSameMomentAs(
                        existing.updatedAt,
                      ) &&
                      existing.copyWithCompanion(cycle) != existing))) {
            writes.add(cycle);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.salaryCycles, writes));
        }
      }
      if (remoteCategories.isNotEmpty) {
        final byId = <String, Category>{};
        for (final ids in _chunks(remoteCategories.map((r) => r.id.value))) {
          final local = await (db.select(db.categories)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <CategoriesCompanion>[];
        for (final cat in remoteCategories) {
          final existing = byId[cat.id.value];
          if (existing == null ||
              (cat.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      cat.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(cat) != existing))) {
            writes.add(cat);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.categories, writes));
        }
      }
      if (remoteRules.isNotEmpty) {
        final byId = <String, PayeeRule>{};
        for (final ids in _chunks(remoteRules.map((r) => r.id.value))) {
          final local = await (db.select(db.payeeRules)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <PayeeRulesCompanion>[];
        for (final rule in remoteRules) {
          final existing = byId[rule.id.value];
          if (existing == null ||
              (rule.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      rule.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(rule) != existing))) {
            writes.add(rule);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.payeeRules, writes));
        }
      }
      if (remoteTxns.isNotEmpty) {
        final byId = <String, Transaction>{};
        for (final ids in _chunks(remoteTxns.map((r) => r.id.value))) {
          final local = await (db.select(db.transactions)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <TransactionsCompanion>[];
        for (final txn in remoteTxns) {
          final existing = byId[txn.id.value];
          if (existing != null &&
              !existing.isSynced &&
              !txn.updatedAt.value.isBefore(existing.updatedAt) &&
              existing.copyWithCompanion(txn).copyWith(isSynced: false) !=
                  existing) {
            throw StateError(
              'Conflicting local and remote transaction. Review both.',
            );
          }
          if (existing == null ||
              (txn.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      txn.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(txn) != existing))) {
            writes.add(txn);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.transactions, writes));
        }
      }
      if (remoteBills.isNotEmpty) {
        final byId = <String, RecurringBill>{};
        for (final ids in _chunks(remoteBills.map((r) => r.id.value))) {
          final local = await (db.select(db.recurringBills)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <RecurringBillsCompanion>[];
        for (final bill in remoteBills) {
          final existing = byId[bill.id.value];
          if (existing == null ||
              (bill.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      bill.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(bill) != existing))) {
            writes.add(bill);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.recurringBills, writes));
        }
      }
      if (remoteFriendLoans.isNotEmpty) {
        final byId = <String, FriendLoan>{};
        for (final ids in _chunks(remoteFriendLoans.map((r) => r.id.value))) {
          final local = await (db.select(db.friendLoans)
                ..where((t) => t.id.isIn(ids))).get();
          for (final row in local) {
            byId[row.id] = row;
          }
        }
        final writes = <FriendLoansCompanion>[];
        for (final loan in remoteFriendLoans) {
          final existing = byId[loan.id.value];
          if (existing == null ||
              (loan.updatedAt.value.isAfter(existing.updatedAt) ||
                  (existing.isSynced &&
                      loan.updatedAt.value.isAtSameMomentAs(existing.updatedAt) &&
                      existing.copyWithCompanion(loan) != existing))) {
            writes.add(loan);
            applied++;
          }
        }
        if (writes.isNotEmpty) {
          await db.batch((b) => b.insertAllOnConflictUpdate(db.friendLoans, writes));
        }
      }
    });
    return applied;
  }
}

class UnsyncedBundle {
  final UserSetting? userSettings;
  final List<Account> accounts;
  final List<SalaryCycle> cycles;
  final List<PayeeRule> rules;
  final List<Transaction> transactions;
  final List<RecurringBill> bills;
  final List<FriendLoan> friendLoans;
  final List<Category> categories;
  final List<String> missingCategoryIds;

  const UnsyncedBundle({
    this.userSettings,
    required this.accounts,
    required this.cycles,
    required this.rules,
    required this.transactions,
    required this.bills,
    this.friendLoans = const [],
    this.categories = const [],
    this.missingCategoryIds = const [],
  });

  int get totalCount =>
      (userSettings != null ? 1 : 0) +
      accounts.length +
      cycles.length +
      rules.length +
      transactions.length +
      bills.length +
      friendLoans.length +
      categories.length;
}
