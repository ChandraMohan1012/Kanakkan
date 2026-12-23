import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/local/app_database.dart';
import '../data/local/daos/ledger_dao.dart';
import '../data/remote/supabase_sync_service.dart';
import '../email/gmail_auth_service.dart';
import '../email/gmail_sync_service.dart' show GmailSyncService;
import '../logic/cycle_analytics.dart';
import '../sms/sms_bridge_service.dart';
import '../sms/sms_parser.dart';

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final ledgerDaoProvider = Provider<LedgerDao>((ref) {
  return LedgerDao(ref.watch(databaseProvider));
});

final personLinksProvider =
    StreamProvider<Map<String, ({String id, String label})>>((ref) {
      return ref.watch(ledgerDaoProvider).watchLinks();
    });

final userSettingsProvider = StreamProvider<UserSetting?>((ref) {
  return ref.watch(ledgerDaoProvider).watchSettings();
});

final accountsProvider = StreamProvider<List<Account>>((ref) {
  return ref.watch(ledgerDaoProvider).watchAccounts();
});

final activeCycleProvider = StreamProvider<SalaryCycle?>((ref) {
  return ref.watch(ledgerDaoProvider).watchActiveCycle();
});

final recentTransactionsProvider = Provider<AsyncValue<List<Transaction>>>((ref) {
  return ref.watch(allTransactionsProvider).whenData(
    (rows) => rows.take(50).toList(growable: false),
  );
});

final allTransactionsProvider = StreamProvider<List<Transaction>>((ref) {
  return ref.watch(ledgerDaoProvider).watchAllTransactions();
});

final balanceAdjustmentsProvider = StreamProvider<List<Transaction>>((ref) {
  return ref.watch(ledgerDaoProvider).watchBalanceAdjustments();
});

final categoriesProvider = StreamProvider<List<Category>>((ref) {
  return ref.watch(ledgerDaoProvider).watchCategories();
});

final payeeRulesProvider = StreamProvider<List<PayeeRule>>((ref) {
  return ref.watch(ledgerDaoProvider).watchPayeeRules();
});

final recurringBillsProvider = StreamProvider<List<RecurringBill>>((ref) {
  return ref.watch(ledgerDaoProvider).watchRecurringBills();
});

final pendingUnreadableSmsProvider = StreamProvider<List<UnreadableSm>>((ref) {
  return ref.watch(ledgerDaoProvider).watchPendingUnreadableSms();
});

final pendingFriendLoansProvider = StreamProvider<List<FriendLoan>>((ref) {
  return ref.watch(ledgerDaoProvider).watchPendingFriendLoans();
});

final smsBridgeProvider = Provider<SmsBridgeService>((ref) {
  final bridge = SmsBridgeService(
    parser: SmsParser(),
    dao: ref.watch(ledgerDaoProvider),
  );
  ref.onDispose(bridge.stopRealtimeListener);
  return bridge;
});

final supabaseSyncProvider = Provider<SupabaseSyncService>((ref) {
  return SupabaseSyncService(dao: ref.watch(ledgerDaoProvider));
});

final gmailAuthClientProvider = Provider<GmailAuthClient>((ref) {
  return GoogleSignInGmailAuthClient(
    serverClientId: const String.fromEnvironment('GOOGLE_WEB_CLIENT_ID'),
  );
});

final gmailAccountProvider = FutureProvider<GmailAccountInfo?>((ref) {
  return ref.watch(gmailAuthClientProvider).currentAccount();
});

final gmailSyncServiceProvider = Provider<GmailSyncService>((ref) {
  return GmailSyncService(
    authClient: ref.watch(gmailAuthClientProvider),
    secureStorage: const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
    ),
  );
});

final gmailAutoImportEnabledProvider = FutureProvider<bool>((ref) async {
  final account = await ref.watch(gmailAccountProvider.future);
  if (account == null) return false;
  final uid = ref.watch(supabaseSyncProvider).currentUser?.id ?? 'local_user';
  return ref.watch(gmailSyncServiceProvider).isAutoImportEnabled(
        kanakkanUserId: uid,
        gmailEmail: account.email,
      );
});

final pendingEmailReviewItemsProvider =
    StreamProvider.family<List<EmailReviewItem>, String>((ref, ownerScope) {
  return ref.watch(ledgerDaoProvider).watchPendingEmailReviewItems(ownerScope);
});

final totalBalancePaiseProvider = Provider<int>((ref) {
  final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
  return accounts.fold(0, (sum, account) => sum + account.balancePaise);
});

final cycleSummaryProvider = Provider<CycleSummary?>((ref) {
  final cycle = ref.watch(activeCycleProvider).asData?.value;
  if (cycle == null) return null;

  final transactions = ref.watch(allTransactionsProvider).asData?.value;
  final bills = ref.watch(recurringBillsProvider).asData?.value;
  final accounts = ref.watch(accountsProvider).asData?.value;
  if (transactions == null || bills == null || accounts == null) return null;
  final totalBalancePaise = accounts
      .where((a) => a.isActive && !a.isDeleted)
      .fold<int>(0, (sum, a) => sum + a.balancePaise);

  return CycleAnalytics.computeCycleSummary(
    cycle: cycle,
    transactions: transactions,
    recurringBills: bills,
    totalAvailableBalancePaise: totalBalancePaise,
  );
});

final frequentHabitsProvider = Provider<List<HabitSpendSummary>>((ref) {
  final transactions =
      ref.watch(allTransactionsProvider).asData?.value ?? const [];
  return CycleAnalytics.computeFrequentHabits(transactions);
});

class GmailReconnect extends Notifier<String?> {
  @override
  String? build() => null;
  void mark(String? email) => state = email;
}

final gmailReconnectProvider = NotifierProvider<GmailReconnect, String?>(GmailReconnect.new);
