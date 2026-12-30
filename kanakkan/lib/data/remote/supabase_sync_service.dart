import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../sms/sms_bridge_service.dart';
import '../local/app_database.dart';
import '../local/daos/ledger_dao.dart';
import 'circuit_breaker.dart';
import 'error_reporter.dart';
import 'feature_usage_tracker.dart';
import 'retry_policy.dart';

class SyncResult {
  final int pushedCount;
  final int pulledCount;

  const SyncResult({required this.pushedCount, required this.pulledCount});
}

class SupabaseSyncService {
  static const _useDelta = bool.fromEnvironment('KANAKKAN_DELTA');
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://zbrzdthuuxjvwkrhobvw.supabase.co',
  );
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_nEDp87yicfRzTJHpfveMyQ_30Kj8eUl',
  );

  final LedgerDao dao;
  final bool isConfigured;
  final RetryPolicy _retry;
  final CircuitBreaker _circuitBreaker;
  final DateTime Function() _now;
  Future<SyncResult>? _inFlightSync;
  String? _inFlightSyncUserId;
  DateTime? _rateLimitedUntil;
  Future<void> _linkTail = Future<void>.value();
  Future<void>? _signOutInFlight;
  bool _isSigningOut = false;

  Future<void> _queueLinks(String uid, [Map<String, dynamic>? params]) {
    final job = _linkTail.then((_) async {
      final c = _client;
      bool same() => currentUser?.id == uid;
      if (c == null || !same()) throw StateError('Sign in first');
      if (params != null) {
        await c.rpc('change_person_link', params: params);
      }
      if (!same()) throw StateError('Session changed');
      final data = await c.rpc('read_person_links');
      final rows = (data as List).cast<Map<String, dynamic>>();
      if (!same() || rows.any((r) => r['owner'] != uid)) {
        throw StateError('Session changed');
      }
      await dao.replaceLinks(rows, same);
    });
    _linkTail = job.catchError((Object _) {});
    return job;
  }

  Future<void> changeLink({
    required String anchor,
    required String other,
    required String label,
    required String? expected,
    required bool remove,
  }) async {
    final uid = currentUser?.id;
    if (uid == null) throw StateError('Sign in first');
    await _queueLinks(uid, {
      'p_anchor': anchor,
      'p_other': other,
      'p_label': label,
      'p_expected': expected,
      'p_remove': remove,
    });
  }

  SupabaseSyncService({
    required this.dao,
    bool? isConfiguredOverride,
    RetryPolicy? retryPolicy,
    CircuitBreaker? circuitBreaker,
    DateTime Function()? now,
  }) : isConfigured =
           isConfiguredOverride ??
           (supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty),
       _retry = retryPolicy ?? RetryPolicy(),
       _circuitBreaker = circuitBreaker ?? CircuitBreaker(),
       _now = now ?? DateTime.now;

  SupabaseClient? get _client => isConfigured ? Supabase.instance.client : null;

  User? get currentUser => _client?.auth.currentUser;

  /// Safe background sync that never throws if offline or unauthenticated.
  Future<SyncResult?> tryBackgroundSync({void Function()? onFailure}) async {
    if (!isConfigured || currentUser == null || _isSigningOut) return null;
    try {
      _circuitBreaker.acquire();
      return await syncNow();
    } catch (_) {
      if (!_isSigningOut && currentUser != null) onFailure?.call();
      return null;
    }
  }

  Future<void> signIn({required String email, required String password}) async {
    final client = _client;
    if (client == null) {
      throw StateError('Supabase is not configured.');
    }
    await client.auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
  }

  Future<void> signUp({required String email, required String password}) async {
    final client = _client;
    if (client == null) {
      throw StateError('Supabase is not configured.');
    }
    await client.auth.signUp(
      email: email.trim().toLowerCase(),
      password: password,
      emailRedirectTo: authRedirectUrl,
    );
  }

  Future<void> updatePassword(String newPassword) async {
    final client = _client;
    if (client == null || currentUser == null) {
      throw StateError('Sign in before changing password.');
    }
    await client.auth.updateUser(UserAttributes(password: newPassword));
  }

  static String formatAuthError(Object error) {
    final msg = error.toString();
    if (msg.contains('invalid_credentials')) {
      return 'Wrong email or password. Check spelling and try again.';
    }
    if (msg.contains('user_already_exists')) {
      return 'Account already exists. Tap Sign In instead.';
    }
    if (msg.contains('email_not_confirmed')) {
      return 'Email not confirmed yet. Turn off "Confirm email" in Supabase or check your inbox.';
    }
    if (msg.contains('over_email_send_rate_limit')) {
      return 'Too many requests. Please wait a minute and try again.';
    }
    if (msg.contains('HandshakeException') || msg.contains('SocketException')) {
      return 'Network error while reaching Supabase. Check internet/Wi-Fi and retry.';
    }
    return msg;
  }

  Future<void> signOut({bool clearLocalData = true, bool force = false}) {
    final activeSignOut = _signOutInFlight;
    if (activeSignOut != null) return activeSignOut;

    final future = _runSignOut(clearLocalData: clearLocalData, force: force)
        .whenComplete(() {
          _signOutInFlight = null;
          _isSigningOut = false;
        });
    _signOutInFlight = future;
    return future;
  }

  Future<void> _runSignOut({
    required bool clearLocalData,
    required bool force,
  }) async {
    _isSigningOut = true;
    // Wait for any in-flight sync so capture/sync writes don't race with logout.
    final activeSync = _inFlightSync;
    if (activeSync != null) {
      try {
        await activeSync;
      } catch (_) {}
    }

    if (clearLocalData && !force) {
      final unsynced = await dao.getUnsyncedBundle();
      if (unsynced.totalCount > 0) {
        await syncNow();
      }
      // Recheck right before clearing local data in case a background capture arrived.
      final remaining = await dao.getUnsyncedBundle();
      if (remaining.totalCount > 0) {
        throw StateError(
          'You have ${remaining.totalCount} unsynced changes. Connect to internet and sync first.',
        );
      }
    } else {
      await _tryBestEffortSyncBeforeForcedSignOut();
    }
    FeatureUsageTracker.instance.setActiveUser(null);
    _circuitBreaker.reset();
    await _client?.auth.signOut();
    if (clearLocalData) {
      if (!force) {
        final finalCheck = await dao.getUnsyncedBundle();
        if (finalCheck.totalCount > 0) {
          throw StateError(
            'New local changes arrived during sign out (${finalCheck.totalCount} unsynced). Please retry.',
          );
        }
      }
      await dao.clearLocalUserData();
    }
  }

  Future<void> _tryBestEffortSyncBeforeForcedSignOut() async {
    if (!isConfigured || currentUser == null) return;
    try {
      await syncNow();
    } catch (_) {}
  }

  static const String authRedirectUrl = 'io.supabase.kanakkan://login-callback';

  Future<void> sendEmailOtp(String email) async {
    final client = _client;
    if (client == null) {
      throw StateError('Supabase is not configured.');
    }
    await client.auth.signInWithOtp(
      email: email.trim().toLowerCase(),
      emailRedirectTo: authRedirectUrl,
      shouldCreateUser: true,
    );
  }

  Future<void> verifyEmailOtp({
    required String email,
    required String token,
  }) async {
    final client = _client;
    if (client == null) {
      throw StateError('Supabase is not configured.');
    }
    await client.auth.verifyOTP(
      type: OtpType.email,
      email: email.trim().toLowerCase(),
      token: token.trim(),
    );
  }

  Future<SyncResult> syncNow() {
    final uid = currentUser?.id;
    final limitedUntil = _rateLimitedUntil;
    if (limitedUntil != null && _now().isBefore(limitedUntil)) {
      return Future.error(
        RateLimitException(retryAfter: limitedUntil.difference(_now())),
      );
    }
    final existing = _inFlightSync;
    if (existing != null && _inFlightSyncUserId == uid) return existing;

    _inFlightSyncUserId = uid;
    late final Future<SyncResult> future;
    future = _runSync().whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
        _inFlightSyncUserId = null;
      }
    });
    _inFlightSync = future;
    return future;
  }

  Future<SyncResult> _runSync() async {
    final client = _client;
    final user = currentUser;
    if (client == null || user == null) {
      throw StateError('Sign in to Supabase before syncing.');
    }

    final sw = Stopwatch()..start();
    final userId = user.id;
    FeatureUsageTracker.instance.setActiveUser(userId);
    bool sameSession() => currentUser?.id == userId;

    try {
      // Merge before collecting pending writes. A database trigger guards the
      // remaining race between this read and the server's row lock.
      var pulled = await _retry.run(
        () => _pull(client, userId),
        shouldAbort: () => !sameSession(),
      );
      var bundle = await dao.getUnsyncedBundle();
      if (!sameSession()) {
        throw StateError('Session changed during sync.');
      }
      try {
        await _retry.run(
          () => _push(client, userId, bundle),
          shouldAbort: () => !sameSession(),
        );
      } on PostgrestException catch (error) {
        if (error.code != 'K0001' || !sameSession()) rethrow;
        pulled += await _retry.run(
          () => _pull(client, userId, full: true),
          shouldAbort: () => !sameSession(),
        );
        bundle = await dao.getUnsyncedBundle();
        await _retry.run(
          () => _push(client, userId, bundle),
          shouldAbort: () => !sameSession(),
        );
      }
      if (!sameSession()) {
        throw StateError('Session changed during sync.');
      }
      await dao.markBundleSynced(bundle);
      await _queueLinks(userId);
      await _syncUsageAndHealth(client, userId);
      _circuitBreaker.recordSuccess();
      return SyncResult(pushedCount: bundle.totalCount, pulledCount: pulled);
    } catch (error, stack) {
      final retryAfter = _retry.extractRetryAfter(error);
      if (retryAfter != null && retryAfter > Duration.zero) {
        _rateLimitedUntil = _now().add(retryAfter);
      }
      _circuitBreaker.recordFailure(transient: _retry.isTransient(error));
      ErrorReporter.recordError(
        error,
        stack,
        operation: 'sync',
        duration: sw.elapsed,
      );
      rethrow;
    }
  }

  Future<void> _push(
    SupabaseClient client,
    String userId,
    UnsyncedBundle bundle,
  ) async {
    // Push in FK-safe order (accounts before user_settings; accounts, salary_cycles & categories before payee_rules & transactions)
    if (bundle.accounts.isNotEmpty) {
      await client.from('accounts').upsert([
        for (final a in bundle.accounts)
          {
            'id': a.id,
            'user_id': userId,
            'name': a.name,
            'last4': a.last4,
            'balance_paise': a.balancePaise,
            'is_cash': a.isCash,
            'is_active': a.isActive,
            'updated_at': a.updatedAt.toUtc().toIso8601String(),
            'is_deleted': a.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }

    if (bundle.userSettings != null &&
        bundle.userSettings!.onboardingCompleted) {
      final s = bundle.userSettings!;
      await client.from('user_settings').upsert({
        'user_id': userId,
        'user_name': s.userName,
        'onboarding_completed': s.onboardingCompleted,
        'default_upi_account_id': s.defaultUpiAccountId,
        'updated_at': s.updatedAt.toUtc().toIso8601String(),
      });
    }

    if (bundle.cycles.isNotEmpty) {
      await client.from('salary_cycles').upsert([
        for (final c in bundle.cycles)
          {
            'id': c.id,
            'user_id': userId,
            'salary_amount_paise': c.salaryAmountPaise,
            'savings_goal_paise': c.savingsGoalPaise,
            'start_date': c.startDate.toUtc().toIso8601String(),
            'expected_end_date': c.expectedEndDate.toUtc().toIso8601String(),
            'is_active': c.isActive,
            'updated_at': c.updatedAt.toUtc().toIso8601String(),
            'is_deleted': c.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }

    if (bundle.categories.isNotEmpty) {
      final unsyncedCats = bundle.categories.where((c) => !c.isSynced).toList();
      final syncedRefCats = bundle.categories.where((c) => c.isSynced).toList();
      final catsToPush = <Category>[...unsyncedCats];

      if (syncedRefCats.isNotEmpty) {
        final existingRemote = await client
            .from('categories')
            .select('id')
            .eq('user_id', userId)
            .inFilter('id', [for (final c in syncedRefCats) c.id]);
        final remoteIds = {
          for (final row in existingRemote) row['id'] as String,
        };
        for (final c in syncedRefCats) {
          if (!remoteIds.contains(c.id)) {
            catsToPush.add(c);
          }
        }
      }

      if (catsToPush.isNotEmpty) {
        await client.from('categories').upsert([
          for (final c in catsToPush)
            {
              'id': c.id,
              'user_id': userId,
              'name': c.name,
              'bucket': c.bucket,
              'icon_name': c.iconName,
              'is_system': c.isSystem,
              'updated_at': c.updatedAt.toUtc().toIso8601String(),
              'is_deleted': c.isDeleted,
            },
        ], onConflict: 'user_id,id');
      }
    }

    if (bundle.missingCategoryIds.isNotEmpty &&
        (bundle.rules.isNotEmpty || bundle.transactions.isNotEmpty)) {
      throw StateError(
        'Missing local category reference(s): ${bundle.missingCategoryIds.join(', ')}. '
        'Preserving pending transactions for retry without altering classifications.',
      );
    }

    if (bundle.rules.isNotEmpty) {
      await client.from('payee_rules').upsert([
        for (final r in bundle.rules)
          {
            'id': r.id,
            'user_id': userId,
            'payee_pattern': r.payeePattern,
            'display_name': r.displayName,
            'category_id': r.categoryId,
            'bucket': r.bucket,
            'updated_at': r.updatedAt.toUtc().toIso8601String(),
            'is_deleted': r.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }

    if (bundle.transactions.isNotEmpty) {
      await client.from('transactions').upsert([
        for (final t in bundle.transactions)
          {
            'id': t.id,
            'user_id': userId,
            'account_id': t.accountId,
            'cycle_id': t.cycleId,
            'type': t.type,
            'amount_paise': t.amountPaise,
            'payee': t.payee,
            'category_id': t.categoryId,
            'bucket': t.bucket,
            'source': t.source,
            'note': t.note,
            'upi_vpa': t.upiVpa,
            'timestamp': t.timestamp.toUtc().toIso8601String(),
            'updated_at': t.updatedAt.toUtc().toIso8601String(),
            'is_deleted': t.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }

    if (bundle.bills.isNotEmpty) {
      await client.from('recurring_bills').upsert([
        for (final b in bundle.bills)
          {
            'id': b.id,
            'user_id': userId,
            'title': b.title,
            'expected_amount_paise': b.expectedAmountPaise,
            'cadence': b.cadence,
            'next_due_date': b.nextDueDate.toUtc().toIso8601String(),
            'is_confirmed': b.isConfirmed,
            'updated_at': b.updatedAt.toUtc().toIso8601String(),
            'is_deleted': b.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }

    if (bundle.friendLoans.isNotEmpty) {
      await client.from('friend_loans').upsert([
        for (final f in bundle.friendLoans)
          {
            'id': f.id,
            'user_id': userId,
            'person_name': f.personName,
            'direction': f.direction,
            'amount_paise': f.amountPaise,
            'account_id': f.accountId,
            'note': f.note,
            'is_settled': f.isSettled,
            'created_at': f.createdAt.toUtc().toIso8601String(),
            'settled_at': f.settledAt?.toUtc().toIso8601String(),
            'updated_at': f.updatedAt.toUtc().toIso8601String(),
            'is_deleted': f.isDeleted,
          },
      ], onConflict: 'user_id,id');
    }
  }

  Future<int> _pull(
    SupabaseClient client,
    String userId, {
    bool full = false,
  }) async {
    final scope = '$supabaseUrl|$userId|v1';
    final local = await dao.db
        .customSelect(
          'SELECT rev FROM ledger_pull_cursor WHERE scope = ?',
          variables: [Variable.withString(scope)],
        )
        .getSingleOrNull();
    final prior = local?.read<int>('rev');
    int? upper;
    if (_useDelta) {
      final clock = await client
          .from('ledger_sync_clock')
          .select('rev')
          .eq('user_id', userId)
          .maybeSingle();
      upper = (clock?['rev'] as num?)?.toInt() ?? 0;
      if (prior != null && upper < prior) {
        throw StateError('Server revision moved backwards. Review restore.');
      }
    }
    final lower = full || !_useDelta ? null : prior;
    final high = upper;

    Future<List<Map<String, dynamic>>> rows(String table) async {
      final result = <Map<String, dynamic>>[];
      if (lower != null && high == lower) return result;
      String? cursor;
      while (true) {
        if (currentUser?.id != userId) throw StateError('Session changed');
        var query = client.from(table).select().eq('user_id', userId);
        if (lower != null) query = query.gt('sync_rev', lower);
        if (high != null) query = query.lte('sync_rev', high);
        if (cursor != null) query = query.gt('id', cursor);
        final page = await query.order('id').limit(500);
        if (page.isEmpty) break;
        result.addAll(page);
        cursor = page.last['id'] as String;
      }
      return result;
    }

    // Pull remote state for this user (last-write-wins merge)
    final remoteSettingsRow = await client
        .from('user_settings')
        .select()
        .eq('user_id', userId)
        .maybeSingle();
    // Share the same revision window. Keep page order within each table.
    final [remoteAccRows, remoteCycleRows, remoteRuleRows, remoteTxnRows,
        remoteBillRows, remoteLoanRows, remoteCatRows] = await Future.wait([
      for (final table in ['accounts', 'salary_cycles', 'payee_rules',
          'transactions', 'recurring_bills', 'friend_loans', 'categories'])
        rows(table),
    ]);

    if (currentUser?.id != userId) {
      throw StateError('Session changed during sync.');
    }
    return dao.db.transaction(() async {
      if (currentUser?.id != userId) throw StateError('Session changed');
      final applied = await dao.mergeRemoteData(
        remoteUserSetting: remoteSettingsRow == null
            ? null
            : UserSettingsCompanion(
                id: const Value('default'),
                userName: Value(
                  remoteSettingsRow['user_name'] as String? ?? '',
                ),
                onboardingCompleted: Value(
                  remoteSettingsRow['onboarding_completed'] as bool? ?? false,
                ),
                defaultUpiAccountId: Value(
                  remoteSettingsRow['default_upi_account_id'] as String?,
                ),
                updatedAt: Value(
                  DateTime.parse(remoteSettingsRow['updated_at'] as String)
                      .toLocal(),
                ),
                isSynced: const Value(true),
              ),
        remoteAccounts: [
          for (final m in remoteAccRows)
            AccountsCompanion(
              id: Value(m['id'] as String),
              name: Value(m['name'] as String),
              last4: Value(m['last4'] as String?),
              balancePaise: Value((m['balance_paise'] as num).toInt()),
              isCash: Value(m['is_cash'] as bool),
              isActive: Value(m['is_active'] as bool),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteCycles: [
          for (final m in remoteCycleRows)
            SalaryCyclesCompanion(
              id: Value(m['id'] as String),
              salaryAmountPaise: Value(
                (m['salary_amount_paise'] as num).toInt(),
              ),
              savingsGoalPaise: Value((m['savings_goal_paise'] as num).toInt()),
              startDate: Value(
                DateTime.parse(m['start_date'] as String).toLocal(),
              ),
              expectedEndDate: Value(
                DateTime.parse(m['expected_end_date'] as String).toLocal(),
              ),
              isActive: Value(m['is_active'] as bool),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteRules: [
          for (final m in remoteRuleRows)
            PayeeRulesCompanion(
              id: Value(m['id'] as String),
              payeePattern: Value(m['payee_pattern'] as String),
              displayName: Value(m['display_name'] as String),
              categoryId: Value(m['category_id'] as String?),
              bucket: Value(m['bucket'] as String),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteTxns: [
          for (final m in remoteTxnRows)
            TransactionsCompanion(
              id: Value(m['id'] as String),
              accountId: Value(m['account_id'] as String),
              cycleId: Value(m['cycle_id'] as String?),
              type: Value(m['type'] as String),
              amountPaise: Value((m['amount_paise'] as num).toInt()),
              payee: Value(m['payee'] as String),
              categoryId: Value(m['category_id'] as String?),
              bucket: Value(m['bucket'] as String?),
              source: Value(m['source'] as String),
              note: Value(m['note'] as String?),
              upiVpa: Value(m['upi_vpa'] as String?),
              timestamp: Value(
                DateTime.parse(m['timestamp'] as String).toLocal(),
              ),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteBills: [
          for (final m in remoteBillRows)
            RecurringBillsCompanion(
              id: Value(m['id'] as String),
              title: Value(m['title'] as String),
              expectedAmountPaise: Value(
                (m['expected_amount_paise'] as num).toInt(),
              ),
              cadence: Value(m['cadence'] as String),
              nextDueDate: Value(
                DateTime.parse(m['next_due_date'] as String).toLocal(),
              ),
              isConfirmed: Value(m['is_confirmed'] as bool),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteFriendLoans: [
          for (final m in remoteLoanRows)
            FriendLoansCompanion(
              id: Value(m['id'] as String),
              personName: Value(m['person_name'] as String),
              direction: Value(m['direction'] as String),
              amountPaise: Value((m['amount_paise'] as num).toInt()),
              accountId: Value(m['account_id'] as String?),
              note: Value(m['note'] as String?),
              isSettled: Value(m['is_settled'] as bool),
              createdAt: Value(
                DateTime.parse(m['created_at'] as String).toLocal(),
              ),
              settledAt: Value(
                m['settled_at'] != null
                    ? DateTime.parse(m['settled_at'] as String).toLocal()
                    : null,
              ),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
        remoteCategories: [
          for (final m in remoteCatRows)
            CategoriesCompanion(
              id: Value(m['id'] as String),
              name: Value(m['name'] as String),
              bucket: Value(m['bucket'] as String),
              iconName: Value(m['icon_name'] as String? ?? 'category'),
              isSystem: Value(m['is_system'] as bool? ?? false),
              updatedAt: Value(
                DateTime.parse(m['updated_at'] as String).toLocal(),
              ),
              isSynced: const Value(true),
              isDeleted: Value(m['is_deleted'] as bool),
            ),
        ],
      );
      if (currentUser?.id != userId) throw StateError('Session changed');
      if (high != null) {
        await dao.db.customStatement(
          'INSERT INTO ledger_pull_cursor(scope, rev) VALUES (?, ?) '
          'ON CONFLICT(scope) DO UPDATE SET rev = excluded.rev',
          [scope, high],
        );
      } else {
        await dao.db.customStatement(
          'DELETE FROM ledger_pull_cursor WHERE scope = ?',
          [scope],
        );
      }
      return applied;
    });
  }

  Future<void> _syncUsageAndHealth(SupabaseClient client, String userId) async {
    final nowUtc = DateTime.now().toUtc().toIso8601String();
    final pendingUsage = await FeatureUsageTracker.instance.drainPendingAsync(
      userId: userId,
    );

    if (pendingUsage.isNotEmpty) {
      try {
        final ids = [
          for (final u in pendingUsage)
            '${userId}_${u.localDate}_${u.featureName}',
        ];
        final existingRows = await client
            .from('feature_usage_daily')
            .select('id, tap_count')
            .inFilter('id', ids);
        final existingCounts = <String, int>{
          for (final row in existingRows)
            row['id'] as String: (row['tap_count'] as num?)?.toInt() ?? 0,
        };
        await client.from('feature_usage_daily').upsert([
          for (final u in pendingUsage)
            {
              'id': '${userId}_${u.localDate}_${u.featureName}',
              'user_id': userId,
              'local_date': u.localDate,
              'feature_name': u.featureName,
              'tap_count':
                  (existingCounts['${userId}_${u.localDate}_${u.featureName}'] ??
                      0) +
                  u.delta,
              'updated_at': nowUtc,
            },
        ], onConflict: 'user_id,id');
      } catch (_) {
        await FeatureUsageTracker.instance.restorePendingAsync(
          pendingUsage,
          userId: userId,
        );
      }
    }

    try {
      final allTxns = await dao.watchAllTransactions().first;
      final unreadable = await dao.watchPendingUnreadableSms().first;
      final nativeHealth = await SmsBridgeService.readNativeCaptureHealth();

      int parsedAutoCount = 0;
      DateTime? lastSmsAt;
      DateTime? lastUpiAt;

      for (final t in allTxns) {
        if (t.source == 'sms') {
          parsedAutoCount++;
          if (lastSmsAt == null || t.timestamp.isAfter(lastSmsAt)) {
            lastSmsAt = t.timestamp;
          }
        } else if (t.source == 'upi_notif') {
          parsedAutoCount++;
          if (lastUpiAt == null || t.timestamp.isAfter(lastUpiAt)) {
            lastUpiAt = t.timestamp;
          }
        }
      }

      await client.from('capture_health').upsert({
        'user_id': userId,
        'last_synced_at': nowUtc,
        'sms_permission_granted': nativeHealth.smsGranted,
        'notif_listener_enabled': nativeHealth.notifEnabled,
        'last_listener_bound_at': nativeHealth.lastListenerBoundAt
            ?.toUtc()
            .toIso8601String(),
        'last_sms_parsed_at': lastSmsAt?.toUtc().toIso8601String(),
        'last_upi_parsed_at': lastUpiAt?.toUtc().toIso8601String(),
        'parsed_count': parsedAutoCount,
        'unreadable_count': unreadable.length,
        'updated_at': nowUtc,
      });
    } catch (_) {
      // Telemetry/health sync is best-effort and must never fail main ledger sync.
    }
  }
}
