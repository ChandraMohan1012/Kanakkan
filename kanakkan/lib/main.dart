import 'data/remote/diagnostics.dart';
import 'providers/palette_provider.dart';

import 'dart:async';
import 'dart:io';

import 'core/device_lock.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/theme/app_theme.dart';
import 'core/widgets/skeleton_widgets.dart';
import 'data/remote/error_reporter.dart';
import 'data/remote/feature_usage_tracker.dart';
import 'data/remote/supabase_sync_service.dart';
import 'data/remote/sync_http_client.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/shell/app_shell.dart';
import 'providers/ledger_providers.dart';
import 'providers/theme_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    ErrorReporter.recordError(
      details.exception,
      details.stack,
      operation: 'flutter_error',
    );
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    ErrorReporter.recordError(error, stack, operation: 'platform_error');
    return true;
  };
  await initializeDateFormatting('en_IN');
  if (SupabaseSyncService.supabaseUrl.isNotEmpty &&
      SupabaseSyncService.supabaseAnonKey.isNotEmpty) {
    await Supabase.initialize(
      url: SupabaseSyncService.supabaseUrl,
      publishableKey: SupabaseSyncService.supabaseAnonKey,
      httpClient: BoundedHttpClient(),
    );
    Diagnostics.attach(Supabase.instance.client);
  }
  runApp(
    ProviderScope(
      child: KanakkanApp(
        requireUnlock:
            Platform.isAndroid ||
            Platform.isIOS ||
            Platform.isWindows ||
            Platform.isMacOS,
      ),
    ),
  );
}

class KanakkanApp extends ConsumerWidget {
  const KanakkanApp({super.key, this.requireUnlock = true});
  final bool requireUnlock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Warm local streams while the native prompt protects the navigator.
    ref.watch(userSettingsProvider.future);
    ref.watch(accountsProvider.future);
    ref.watch(allTransactionsProvider.future);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Kanakkan',
      builder: requireUnlock
          ? (context, child) => DeviceLock(child: child!)
          : null,
      debugShowCheckedModeBanner: false,
      theme: themeFor(ref.watch(paletteProvider), Brightness.light),
      darkTheme: themeFor(ref.watch(paletteProvider), Brightness.dark),
      themeMode: themeMode,
      home: const AppGate(),
    );
  }
}

class AppGate extends ConsumerStatefulWidget {
  const AppGate({super.key});

  @override
  ConsumerState<AppGate> createState() => _AppGateState();
}

class _AppGateState extends ConsumerState<AppGate> {
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    final sync = ref.read(supabaseSyncProvider);
    if (sync.isConfigured) {
      _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.signedIn) {
          FeatureUsageTracker.instance.setActiveUser(data.session?.user.id);
          if (mounted) {
            Navigator.of(
              context,
              rootNavigator: true,
            ).popUntil((route) => route.isFirst);
          }
          sync.tryBackgroundSync();
        }
      });
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(userSettingsProvider);

    return settingsAsync.when(
      loading: () => const HomeSkeletonScreen(),
      error: (err, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Database error: $err'),
          ),
        ),
      ),
      data: (settings) {
        final completed = settings?.onboardingCompleted ?? false;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: completed ? const AppShell() : const OnboardingScreen(),
        );
      },
    );
  }
}
