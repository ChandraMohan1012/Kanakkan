import 'package:kanakkan/data/remote/diagnostics.dart';
import 'package:kanakkan/data/remote/error_reporter.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:hugeicons/hugeicons.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/utils/currency_utils.dart';
import '../../data/local/app_database.dart';
import '../../data/remote/feature_usage_tracker.dart';
import '../../email/gmail_sync_service.dart' show GmailAuthException;
import '../../providers/ledger_providers.dart';
import '../../sms/sms_bridge_service.dart';
import '../home/home_screen.dart';
import '../regulars/regulars_screen.dart';
import '../settings/settings_screen.dart';
import '../spends/spends_screen.dart';
import '../transactions/add_transaction_sheet.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  Timer? _syncDebounce;
  DateTime? _lastGmailSyncAt;
  bool _gmailSyncInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applySystemUiPolicy();
    Diagnostics.tab('home');
    FeatureUsageTracker.instance.record('home');
    _initSmsBridge();
    _triggerAutoGmailSync();
    _triggerAutoSync();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkQuickSpendLaunch();
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    _syncDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _applySystemUiPolicy() {
    // Handled natively in MainActivity.applyImmersiveNavigation() so
    // navigationBars() stays hidden without Flutter's edgeToEdge re-showing it.
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Diagnostics.action(state.name);
    if (state == AppLifecycleState.resumed) {
      Diagnostics.retry();
      _applySystemUiPolicy();
      ref.invalidate(cycleSummaryProvider);
      _initSmsBridge();
      _triggerAutoGmailSync();
      _triggerAutoSync();
      _checkQuickSpendLaunch();
    } else if (state == AppLifecycleState.paused) {
      _triggerAutoSync();
    }
  }

  Future<void> _triggerAutoGmailSync() async {
    if (_gmailSyncInFlight) return;
    final now = DateTime.now();
    if (_lastGmailSyncAt != null &&
        now.difference(_lastGmailSyncAt!) < const Duration(minutes: 5)) {
      return;
    }
    _gmailSyncInFlight = true;
    String? email;
    try {
      final authClient = ref.read(gmailAuthClientProvider);
      if (!authClient.isConfigured) return;
      final account = await authClient.currentAccount();
      if (account == null || !mounted) return;
      final kanakkanUserId =
          ref.read(supabaseSyncProvider).currentUser?.id ?? 'local_user';
      email = account.email;
      final syncService = ref.read(gmailSyncServiceProvider);
      final allowed = await syncService.isAutoImportEnabled(
        kanakkanUserId: kanakkanUserId,
        gmailEmail: account.email,
      );
      if (!allowed || !mounted) return;
      final dao = ref.read(ledgerDaoProvider);
      final settings = await ref.read(userSettingsProvider.future);
      await syncService.syncToLedger(
        dao: dao,
        kanakkanUserId: kanakkanUserId,
        gmailEmail: account.email,
        minTrackingAt: settings?.trackingStartAt,
      );
      _lastGmailSyncAt = DateTime.now();
      if (mounted) ref.read(gmailReconnectProvider.notifier).mark(null);
    } on GmailAuthException catch (e, st) {
      ErrorReporter.recordError(e, st, operation: 'gmail_auth');
      if (mounted) ref.read(gmailReconnectProvider.notifier).mark(email);
    } catch (e, st) {
      ErrorReporter.recordError(e, st, operation: 'gmail_sync');
      // Silent background email sync: never disrupt Home UI.
    } finally {
      _gmailSyncInFlight = false;
    }
  }

  Future<void> _initSmsBridge() async {
    final bridge = ref.read(smsBridgeProvider);
    // Always start realtime listener so GPay/PhonePe notifications work even without SMS permission
    bridge.startRealtimeListener();
    try {
      await bridge.refreshInbox();
    } catch (e, st) {
      ErrorReporter.recordError(e, st, operation: 'sms_refresh');
      debugPrint('SMS inbox refresh failed. Will retry on resume.');
    }
  }

  void _scheduleDebouncedSync() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(seconds: 3), _triggerAutoSync);
  }

  bool _syncRunning = false;
  bool _syncQueued = false;
  bool _syncWarningShown = false;

  Future<void> _triggerAutoSync() async {
    if (!mounted) return;
    if (_syncRunning) {
      _syncQueued = true;
      return;
    }
    _syncRunning = true;
    try {
      final result = await ref.read(supabaseSyncProvider).tryBackgroundSync(
        onFailure: () {
          if (!mounted || _syncWarningShown ||
              WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
            return;
          }
          _syncWarningShown = true;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Cloud sync failed. Check your connection.'),
              action: SnackBarAction(label: 'Retry', onPressed: () {
                _syncWarningShown = false;
                _triggerAutoSync();
              }),
            ),
          );
        },
      );
      if (result != null) {
        _syncWarningShown = false;
        Diagnostics.retry();
      }
    } finally {
      _syncRunning = false;
      if (mounted && _syncQueued) {
        _syncQueued = false;
        _scheduleDebouncedSync();
      }
    }
  }

  Future<void> _checkQuickSpendLaunch() async {
    if (!mounted) return;
    final openQuick = await SmsBridgeService.consumeQuickSpendLaunch();
    if (!openQuick || !mounted) return;
    FeatureUsageTracker.instance.record('widget_quick_spend');
    await AddTransactionSheet.show(context);
  }

  void _syncHomeWidget(List<Account> accounts) {
    int totalPaise = 0;
    int cashPaise = 0;
    int bankPaise = 0;
    for (final a in accounts) {
      totalPaise += a.balancePaise;
      if (a.isCash) {
        cashPaise += a.balancePaise;
      } else {
        bankPaise += a.balancePaise;
      }
    }
    SmsBridgeService.updateHomeWidget(
      totalText: CurrencyUtils.formatPaise(totalPaise, showDecimals: true),
      cashText: CurrencyUtils.formatPaise(cashPaise, showDecimals: true),
      bankText: CurrencyUtils.formatPaise(bankPaise, showDecimals: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Auto-sync whenever local profile, accounts, cycles, transactions, rules, or bills change
    ref.listen(userSettingsProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(accountsProvider, (_, next) {
      final list = next.asData?.value;
      if (list != null) _syncHomeWidget(list);
      _scheduleDebouncedSync();
    });
    ref.listen(activeCycleProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(allTransactionsProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(payeeRulesProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(recurringBillsProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(pendingFriendLoansProvider, (_, _) => _scheduleDebouncedSync());
    ref.listen(categoriesProvider, (_, _) => _scheduleDebouncedSync());

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      ),
      child: Scaffold(
        body: pages(),
        floatingActionButtonLocation: FloatingActionButtonLocation.startFloat,
        floatingActionButton: (_currentIndex == 0 || _currentIndex == 1)
            ? _addButton()
            : null,
        bottomNavigationBar: bottomTabs(context),
      ),
    );
  }

  // Fields and helpers in the existing shell State. Reuse its _currentIndex.
  final _homeKey = GlobalKey<NavigatorState>();
  final _pages = PageController();
  static const _tabs = ['Home', 'Spends', 'Regulars', 'Settings'];
  static const _icons = [
    HugeIcons.strokeRoundedHome01,
    HugeIcons.strokeRoundedReceiptText,
    HugeIcons.strokeRoundedRefresh,
    HugeIcons.strokeRoundedSettings01,
  ];

  void _openTab(int i) {
    if (i == 0) {
      _homeKey.currentState?.popUntil((route) => route.isFirst);
    }
    if (!_pages.hasClients || i == _currentIndex) return;
    _pages.jumpToPage(i); // Avoid tracking intermediate tabs on long jumps.
  }

  void _pageChanged(int i) {
    if (i == _currentIndex) return;
    setState(() => _currentIndex = i);
    Diagnostics.tab(_tabs[i].toLowerCase());
    FeatureUsageTracker.instance.record(_tabs[i].toLowerCase());
  }

  Widget _addButton() => FloatingActionButton(
    heroTag: null,
    tooltip: 'Add transaction',
    onPressed: () {
      FeatureUsageTracker.instance.record('add_manual');
      AddTransactionSheet.show(context);
    },
    child: const AppIcon(HugeIcons.strokeRoundedAdd01),
  );
  Widget pages() => PageView(
    controller: _pages,
    onPageChanged: _pageChanged,
    children: [
      NavigatorPopHandler<Object?>(
        enabled: _currentIndex == 0,
        onPopWithResult: (v) => _homeKey.currentState?.pop(v),
        child: Navigator(
          key: _homeKey,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => HomeScreen(
              onOpenSpends: () => _openTab(1),
            ),
          ),
        ),
      ),
      const SpendsScreen(),
      const RegularsScreen(),
      const SettingsScreen(),
    ].map((child) => KeepTab(child: child)).toList(),
  );

  Widget bottomTabs(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return NavigationBar(
      labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
      selectedIndex: _currentIndex,
      onDestinationSelected: _openTab,
      indicatorColor: Colors.transparent,
      destinations: [
        for (int i = 0; i < _tabs.length; i++)
          NavigationDestination(
            label: _tabs[i],
            icon: HugeIcon(
              icon: _icons[i],
              size: 25,
              color: c.brightness == Brightness.dark
                  ? const Color(0xFFA1A1AA)
                  : const Color(0xFF71717A),
            ),
            selectedIcon: HugeIcon(
              icon: _icons[i],
              size: 25,
              color: c.brightness == Brightness.dark
                  ? const Color(0xFF5EEAD4)
                  : const Color(0xFF0F766E),
            ),
          ),
      ],
    );
  }
}

class KeepTab extends StatefulWidget {
  const KeepTab({super.key, required this.child});
  final Widget child;
  @override
  State<KeepTab> createState() => _KeepTabState();
}

class _KeepTabState extends State<KeepTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
