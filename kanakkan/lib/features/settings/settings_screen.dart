import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/constants/bank_catalog.dart';
import '../../core/utils/currency_utils.dart';
import '../../data/local/app_database.dart';
import '../../data/local/daos/ledger_dao.dart';
import '../../email/gmail_sync_service.dart' show GmailSyncService;
import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';
import '../../providers/theme_provider.dart';
import '../cycles/salary_goal_sheet.dart';
import '../onboarding/widgets/bank_setup_guide_sheet.dart';
import 'balance_adjustments_screen.dart';
import 'cloud_sync_screen.dart';
import 'email_review_queue_screen.dart';
import 'manage_categories_screen.dart';
import 'unreadable_sms_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _editName(
    BuildContext context,
    WidgetRef ref,
    String currentName,
  ) async {
    final ctrl = TextEditingController(text: currentName);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Name'),
        content: TextField(
          controller: ctrl,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Your Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (saved == true && ctrl.text.trim().isNotEmpty && context.mounted) {
      final name = ctrl.text.trim();
      await previewSave(context, ref, 'profile', name,
          () => ref.read(ledgerDaoProvider).updateUserName(name));
    }
    ctrl.dispose();
  }

  Future<void> _confirmDeleteAccount(
    BuildContext context,
    WidgetRef ref,
    String accountId,
    String accountName,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account?'),
        content: Text(
          'Remove "$accountName" and its transactions from your balance?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await ref.read(ledgerDaoProvider).deleteAccount(accountId);
    }
  }

  Future<void> _addBankDialog(BuildContext context, WidgetRef ref) async {
    final nameCtrl = TextEditingController();
    final last4Ctrl = TextEditingController();
    final balCtrl = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Bank Account'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Bank Name'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: last4Ctrl,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              decoration: const InputDecoration(
                labelText: 'Last 3 or 4 digits (optional)',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: balCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Current Balance',
                prefixText: '₹ ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final digits = last4Ctrl.text.trim();
              if (digits.isNotEmpty && digits.length < 3) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Enter 3 or 4 digits, or leave blank')),
                );
                return;
              }
              Navigator.of(ctx).pop(true);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty && context.mounted) {
      await previewSave(context, ref, 'bank:new', nameCtrl.text.trim(),
          () => ref.read(ledgerDaoProvider).addAccount(
            BankSetupInput(
              name: nameCtrl.text.trim(),
              last4: last4Ctrl.text.trim().isEmpty ? null : last4Ctrl.text.trim(),
              balancePaise: CurrencyUtils.parseRupeesToPaise(balCtrl.text),
            ),
          ));
    }

    nameCtrl.dispose();
    last4Ctrl.dispose();
    balCtrl.dispose();
  }

  Future<void> _editAccountBalanceDialog(
    BuildContext context,
    WidgetRef ref,
    Account account,
  ) async {
    final nameCtrl = TextEditingController(text: account.name);
    final last4Ctrl = TextEditingController(text: account.last4 ?? '');
    final balCtrl = TextEditingController(
      text: (account.balancePaise / 100).toStringAsFixed(2),
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Configure ${account.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!account.isCash) ...[
              TextField(
                controller: nameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Bank Name',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: last4Ctrl,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: const InputDecoration(
                  labelText: 'Last 3 or 4 digits (for SMS/Email matching)',
                ),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: balCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Actual Balance',
                prefixText: '₹ ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final digits = last4Ctrl.text.trim();
              if (digits.isNotEmpty && digits.length < 3) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Enter 3 or 4 digits, or leave blank')),
                );
                return;
              }
              Navigator.of(ctx).pop(true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (saved == true && context.mounted) {
      final nextPaise = CurrencyUtils.parseRupeesToPaise(balCtrl.text);
      await previewSave(context, ref, 'bank:${account.id}',
          '${nameCtrl.text.trim()} • ${CurrencyUtils.formatPaise(nextPaise, showDecimals: true)}', () {
      if (account.isCash) {
        return ref.read(ledgerDaoProvider).updateAccountBalance(
              accountId: account.id,
              balancePaise: nextPaise,
            );
      } else {
        final nextName = nameCtrl.text.trim();
        return ref.read(ledgerDaoProvider).updateAccountDetails(
              accountId: account.id,
              name: nextName.isEmpty ? account.name : nextName,
              last4: last4Ctrl.text.trim(),
              balancePaise: nextPaise,
            );
      }
      });
    }
    nameCtrl.dispose();
    last4Ctrl.dispose();
    balCtrl.dispose();
  }

  Future<void> _showLinkedAccountsSheet(
    BuildContext context,
    WidgetRef ref,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Consumer(
        builder: (ctx, sheetRef, _) {
          final accounts =
              sheetRef.watch(accountsProvider).asData?.value ?? const [];
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Linked Accounts (${accounts.length})',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    TextButton.icon(
                      onPressed: () => _addBankDialog(ctx, sheetRef),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add Bank'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const PendingRows('bank:'),
                for (final Account a in accounts.where((a) => !sheetRef.watch(draftsProvider).containsKey('bank:${a.id}')))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor:
                          Theme.of(ctx).colorScheme.primaryContainer,
                      child: Icon(
                        a.isCash
                            ? Icons.account_balance_wallet_outlined
                            : Icons.account_balance_outlined,
                        size: 20,
                        color: Theme.of(ctx).colorScheme.onPrimaryContainer,
                      ),
                    ),
                    title: Text(a.name),
                    subtitle: Text(
                      a.isCash
                          ? 'Cash Wallet'
                          : 'A/c ${a.last4 != null ? '••${a.last4}' : 'Bank'}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          CurrencyUtils.formatPaise(
                            a.balancePaise,
                            showDecimals: true,
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (!a.isCash)
                          IconButton(
                            icon: const Icon(Icons.help_outline_rounded, size: 18),
                            tooltip: 'Bank setup guide',
                            onPressed: () => showBankSetupGuideSheet(
                              ctx,
                              BankCatalog.findByName(a.name) ?? BankCatalog.other,
                            ),
                          ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          tooltip: 'Configure account',
                          onPressed: () =>
                              _editAccountBalanceDialog(ctx, sheetRef, a),
                        ),
                        if (accounts.length > 1)
                          IconButton(
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                            ),
                            onPressed: () => _confirmDeleteAccount(
                              ctx,
                              sheetRef,
                              a.id,
                              a.name,
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showPayeeRulesSheet(
    BuildContext context,
    WidgetRef ref,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Consumer(
        builder: (ctx, sheetRef, _) {
          final rules =
              sheetRef.watch(payeeRulesProvider).asData?.value ?? const [];
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Learned Payee Rules (${rules.length})',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 8),
                if (rules.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No learned rules yet. Tag a transaction and enable "Remember" to auto-tag future payments.',
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: rules.length,
                      itemBuilder: (_, index) {
                        final r = rules[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(r.displayName),
                          subtitle: Text('Bucket: ${r.bucket.toUpperCase()}'),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => sheetRef
                                .read(ledgerDaoProvider)
                                .deletePayeeRule(r.id),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickThemeMode(
    BuildContext context,
    WidgetRef ref,
    ThemeMode currentMode,
  ) async {
    final picked = await showDialog<ThemeMode>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Choose Theme'),
        children: [
          for (final option in const [
            (ThemeMode.system, 'System default'),
            (ThemeMode.light, 'Light'),
            (ThemeMode.dark, 'Dark'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(option.$1),
              child: Row(
                children: [
                  Icon(
                    currentMode == option.$1
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Text(option.$2),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) {
      if (!context.mounted) return;
      try {
        await ref.read(themeModeProvider.notifier).setThemeMode(picked);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Theme could not be saved. Previous theme restored.')),
          );
        }
      }
    }
  }

  String _csvCell(String raw) {
    final clean = raw.replaceAll('"', '""');
    return '"$clean"';
  }

  Future<void> _exportCsv(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final txns = ref.read(allTransactionsProvider).asData?.value ?? const [];
    final accounts = ref.read(accountsProvider).asData?.value ?? const [];
    final categories = ref.read(categoriesProvider).asData?.value ?? const [];

    if (txns.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('No transactions to export yet.')),
      );
      return;
    }

    final accMap = {for (final a in accounts) a.id: a.name};
    final catMap = {for (final c in categories) c.id: c.name};
    final dateFmt = DateFormat('yyyy-MM-dd HH:mm');

    final buf = StringBuffer()
      ..writeln(
        'Date,Payee,Type,Bucket,Category,Account,Amount(INR),Source,Note',
      );
    for (final t in txns) {
      if (t.isDeleted) continue;
      final amt = (t.amountPaise / 100).toStringAsFixed(2);
      buf.writeln(
        [
          _csvCell(dateFmt.format(t.timestamp)),
          _csvCell(t.payee),
          _csvCell(t.type),
          _csvCell(t.bucket ?? ''),
          _csvCell(t.categoryId != null ? (catMap[t.categoryId] ?? '') : ''),
          _csvCell(accMap[t.accountId] ?? ''),
          _csvCell(t.type == 'debit' ? '-$amt' : amt),
          _csvCell(t.source),
          _csvCell(t.note ?? ''),
        ].join(','),
      );
    }

    final csvContent = buf.toString();
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final fileName = 'kanakkan_ledger_$stamp.csv';

    if (kIsWeb) {
      await Clipboard.setData(ClipboardData(text: csvContent));
      messenger.showSnackBar(
        const SnackBar(content: Text('CSV copied to clipboard!')),
      );
      return;
    }

    String? savedPath;
    try {
      final downloads = Directory('/storage/emulated/0/Download');
      if (Platform.isAndroid && await downloads.exists()) {
        final file = File(p.join(downloads.path, fileName));
        await file.writeAsString(csvContent);
        savedPath = file.path;
      }
    } catch (_) {}

    if (savedPath == null) {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, fileName));
      await file.writeAsString(csvContent);
      savedPath = file.path;
    }

    messenger.showSnackBar(
      SnackBar(
        content: Text('Exported to $savedPath'),
        action: SnackBarAction(
          label: 'Copy CSV',
          onPressed: () => Clipboard.setData(ClipboardData(text: csvContent)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final settings = ref.watch(userSettingsProvider).asData?.value;
    final cycle = ref.watch(activeCycleProvider).asData?.value;
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final balanceAdjustments =
        ref.watch(balanceAdjustmentsProvider).asData?.value ?? const [];
    final rules = ref.watch(payeeRulesProvider).asData?.value ?? const [];
    final unreadable =
        ref.watch(pendingUnreadableSmsProvider).asData?.value ?? const [];
    final sync = ref.watch(supabaseSyncProvider);
    final gmailAccount = ref.watch(gmailAccountProvider).asData?.value;
    final gmailAutoImport =
        ref.watch(gmailAutoImportEnabledProvider).asData?.value ?? false;
    final kanakkanUserId = sync.currentUser?.id ?? 'local_user';
    final emailScope = gmailAccount != null
        ? GmailSyncService.accountScopeHash(kanakkanUserId, gmailAccount.email)
        : null;
    final pendingEmailReviews = emailScope == null
        ? const <EmailReviewItem>[]
        : (ref.watch(pendingEmailReviewItemsProvider(emailScope)).asData?.value ??
            const <EmailReviewItem>[]);
    final themeMode = ref.watch(themeModeProvider);

    final drafts = ref.watch(draftsProvider);
    final userName = drafts['profile'] ?? ((settings?.userName.trim().isNotEmpty ?? false)
        ? settings!.userName.trim()
        : 'User');
    final initial = userName.substring(0, 1).toUpperCase();
    final signedInEmail = sync.currentUser?.email;
    final themeLabel = switch (themeMode) {
      ThemeMode.light => 'Light',
      ThemeMode.dark => 'Dark',
      ThemeMode.system => 'System default',
    };

    Account? defaultUpiAccount;
    for (final a in accounts) {
      if (a.id == (drafts['upi'] ?? settings?.defaultUpiAccountId)) {
        defaultUpiAccount = a;
        break;
      }
    }
    final sheetBg = theme.cardTheme.color ?? scheme.surfaceContainerLow;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      CircleAvatar(
                        radius: 28,
                        backgroundColor: scheme.primaryContainer,
                        child: Text(
                          initial,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          if (signedInEmail != null) {
                            final confirm = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Sign out?'),
                                content: const Text(
                                  'Your data will sync to the cloud first, then local data on this device will be cleared so another user can sign in safely.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(false),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(true),
                                    child: const Text('Sign out'),
                                  ),
                                ],
                              ),
                            );
                            if (confirm == true) {
                              try {
                                await sync.signOut();
                              } catch (e) {
                                if (!context.mounted) return;
                                final force = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('Unsynced Changes'),
                                    content: Text(
                                      '$e\n\nSigning out now will discard unsynced local changes.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(true),
                                        child: const Text('Force Sign Out'),
                                      ),
                                    ],
                                  ),
                                );
                                if (force == true) {
                                  await sync.signOut(force: true);
                                }
                              }
                            }
                          } else {
                            await Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const CloudSyncScreen(),
                              ),
                            );
                          }
                        },
                        icon: Icon(
                          signedInEmail != null
                              ? Icons.logout_rounded
                              : Icons.login_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        label: Text(
                          signedInEmail != null ? 'Sign out' : 'Sign in',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          userName,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _editName(context, ref, userName),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.edit_outlined,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    signedInEmail ?? 'Local Ledger • Offline mode',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: sheetBg,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(28),
                  ),
                  border: Border(
                    top: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.3),
                    ),
                  ),
                ),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 100),
                  children: [
                    const _SectionHeader('LEDGER & ACCOUNTS'),
                    _SettingsRow(
                      icon: Icons.savings_outlined,
                      title: 'Monthly Salary & Goal',
                      trailingText: cycle == null
                          ? 'Not set'
                          : CurrencyUtils.formatPaise(cycle.salaryAmountPaise),
                      onTap: () => SalaryGoalSheet.show(context),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.account_balance_outlined,
                      title: 'Linked Accounts',
                      trailingText: '${accounts.length}',
                      onTap: () => _showLinkedAccountsSheet(context, ref),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.sync_alt_rounded,
                      title: 'Balance Adjustment History',
                      trailingText: balanceAdjustments.isEmpty
                          ? null
                          : '${balanceAdjustments.length}',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const BalanceAdjustmentsScreen(),
                        ),
                      ),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.category_outlined,
                      title: 'Manage Categories',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const ManageCategoriesScreen(),
                        ),
                      ),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.auto_awesome_outlined,
                      title: 'Learned Payee Rules',
                      trailingText: '${rules.length}',
                      onTap: () => _showPayeeRulesSheet(context, ref),
                    ),
                    const SizedBox(height: 24),
                    const _SectionHeader('AUTO-TRACKING'),
                    _SettingsRow(
                      icon: Icons.sms_outlined,
                      title: 'Enable & Scan Bank SMS',
                      onTap: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final bridge = ref.read(smsBridgeProvider);
                        final granted = await bridge.requestPermissions();
                        if (!granted) {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'SMS permission denied or unavailable on this device.',
                              ),
                            ),
                          );
                          return;
                        }
                        final count = await bridge.scanInbox(
                          minTimestamp: settings?.trackingStartAt ??
                              settings?.updatedAt ??
                              DateTime.now(),
                        );
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              'Imported $count new SMS transaction(s).',
                            ),
                          ),
                        );
                      },
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.mark_email_unread_outlined,
                      title: 'Unrecognized SMS Queue',
                      trailingText:
                          unreadable.isEmpty ? null : '${unreadable.length}',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const UnreadableSmsScreen(),
                        ),
                      ),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.notifications_active_outlined,
                      title: 'GPay / PhonePe Access',
                      onTap: () async {
                        await ref
                            .read(smsBridgeProvider)
                            .openNotificationSettings();
                      },
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.mail_outline_rounded,
                      title: 'Gmail Bank Alerts',
                      trailingText: gmailAccount?.email ?? 'Connect',
                      onTap: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final auth = ref.read(gmailAuthClientProvider);
                        try {
                          if (gmailAccount != null) {
                            final disconnect = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Disconnect Gmail?'),
                                content: Text(
                                  'Connected as ${gmailAccount.email}. Disconnect read-only bank alert access?',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(false),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(true),
                                    child: const Text('Disconnect'),
                                  ),
                                ],
                              ),
                            );
                            if (disconnect == true) {
                              await ref
                                  .read(gmailSyncServiceProvider)
                                  .setAutoImportEnabled(
                                    kanakkanUserId: kanakkanUserId,
                                    gmailEmail: gmailAccount.email,
                                    enabled: false,
                                  );
                              await auth.disconnect();
                              ref.invalidate(gmailAccountProvider);
                              ref.invalidate(gmailAutoImportEnabledProvider);
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Gmail disconnected.'),
                                ),
                              );
                            }
                          } else {
                            final connected = await auth.connect();
                            ref.invalidate(gmailAccountProvider);
                            ref.invalidate(gmailAutoImportEnabledProvider);
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Gmail connected: ${connected.email} (Auto-import is OFF until you preview & enable)',
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text('Gmail sign-in failed: $e'),
                            ),
                          );
                        }
                      },
                    ),
                    if (gmailAccount != null && ref.watch(gmailReconnectProvider) == gmailAccount.email)
                      ListTile(
                        title: const Text('Reconnect Gmail'),
                        subtitle: Text(gmailAccount.email),
                        onTap: () async {
                          try {
                            final headers = await ref.read(gmailAuthClientProvider)
                                .getAuthorizationHeaders(promptIfNecessary: true);
                            if (headers == null) throw StateError('Wrong account');
                            if (context.mounted) ref.read(gmailReconnectProvider.notifier).mark(null);
                          } catch (_) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Reconnect with the same Gmail account.')),
                              );
                            }
                          }
                        },
                      ),
                    if (gmailAccount != null) ...[
                      const _ThinDivider(),
                      _SettingsRow(
                        icon: Icons.sync_lock_outlined,
                        title: 'Auto-Import Bank Emails',
                        trailingText: drafts['gmail:$emailScope'] ?? (gmailAutoImport ? 'Enabled' : 'Preview'),
                        onTap: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final syncSvc = ref.read(gmailSyncServiceProvider);
                          if (drafts.containsKey('gmail:$emailScope')) return;
                          Future<bool> toggle(bool enabled) => previewSave(
                            context, ref, 'gmail:$emailScope', enabled ? 'Enabled' : 'Preview',
                            () async {
                              await syncSvc.setAutoImportEnabled(
                                kanakkanUserId: kanakkanUserId,
                                gmailEmail: gmailAccount.email,
                                enabled: enabled,
                              );
                              if (context.mounted) ref.invalidate(gmailAutoImportEnabledProvider);
                            },
                          );
                          if (gmailAutoImport) {
                            if (!await toggle(false) || !messenger.mounted) return;
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Gmail auto-import disabled.'),
                              ),
                            );
                            return;
                          }
                          try {
                            final preview = await syncSvc.syncToLedger(
                              dao: ref.read(ledgerDaoProvider),
                              kanakkanUserId: kanakkanUserId,
                              gmailEmail: gmailAccount.email,
                              minTrackingAt: settings?.trackingStartAt,
                              promptIfNecessary: true,
                              dryRun: true,
                            );
                            if (!context.mounted) return;
                            final approve = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Read-Only Email Preview'),
                                content: Text(
                                  'No transactions were written.\n\n'
                                  'Fetched: ${preview.fetchedCount}\n'
                                  'Ready to import: ${preview.importedCount}\n'
                                  'Already in ledger: ${preview.deduplicatedCount}\n'
                                  'Needs review: ${preview.reviewCount}\n'
                                  'Ignored: ${preview.ignoredCount}\n\n'
                                  'Enable automatic email import for ${gmailAccount.email}?',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(false),
                                    child: const Text('Keep Disabled'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(true),
                                    child: const Text('Approve & Enable'),
                                  ),
                                ],
                              ),
                            );
                            if (approve == true && context.mounted) {
                              if (!await toggle(true) || !messenger.mounted) return;
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Gmail auto-import enabled.'),
                                ),
                              );
                            }
                          } catch (e) {
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text('Preview failed: $e'),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                    if (emailScope != null) ...[
                      const _ThinDivider(),
                      _SettingsRow(
                        icon: Icons.rate_review_outlined,
                        title: 'Email Review Queue',
                        trailingText: pendingEmailReviews.isEmpty
                            ? null
                            : '${pendingEmailReviews.length}',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                EmailReviewQueueScreen(ownerScope: emailScope),
                          ),
                        ),
                      ),
                    ],
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.verified_outlined,
                      title: 'Verify Transaction Capture',
                      onTap: () async {
                        final smsGranted = await ref
                            .read(smsBridgeProvider)
                            .checkPermissions();
                        final authClient = ref.read(gmailAuthClientProvider);
                        final gmail = await authClient.currentAccount();
                        String emailResult = 'Not connected';
                        if (gmail != null && !authClient.isConfigured) {
                          emailResult = 'OAuth not configured in this build';
                        } else if (gmail != null) {
                          try {
                            final summary = await ref
                                .read(gmailSyncServiceProvider)
                                .syncToLedger(
                                  dao: ref.read(ledgerDaoProvider),
                                  kanakkanUserId: kanakkanUserId,
                                  gmailEmail: gmail.email,
                                  minTrackingAt: settings?.trackingStartAt,
                                  promptIfNecessary: true,
                                  dryRun: !gmailAutoImport,
                                );
                            final modeLabel =
                                gmailAutoImport ? 'Live' : 'Preview only';
                            final statusNote = summary.isComplete &&
                                    summary.failedCount == 0
                                ? 'Complete'
                                : 'Incomplete (${summary.failedCount} failed)';
                            emailResult =
                                '$modeLabel • $statusNote • Fetched ${summary.fetchedCount} • Imported ${summary.importedCount} • Deduped ${summary.deduplicatedCount} • Review ${summary.reviewCount} • Ignored ${summary.ignoredCount}';
                          } catch (e) {
                            emailResult = 'Sync error: $e';
                          }
                        }
                        if (!context.mounted) return;
                        await showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Capture Verification'),
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Bank SMS Permission: ${smsGranted ? 'Granted' : 'Not granted'}',
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Gmail Alerts (${gmail?.email ?? 'Disconnected'}): $emailResult',
                                ),
                                const SizedBox(height: 6),
                                const Text(
                                  'UPI Notifications: Managed in GPay / PhonePe Access.',
                                ),
                              ],
                            ),
                            actions: [
                              FilledButton(
                                onPressed: () => Navigator.of(ctx).pop(),
                                child: const Text('Done'),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (accounts.isNotEmpty) ...[
                      const _ThinDivider(),
                      _SettingsRow(
                        icon: Icons.qr_code_2_rounded,
                        title: 'Default UPI Account',
                        trailingText: defaultUpiAccount?.name ?? 'Auto',
                        onTap: () async {
                          final chosen = await showDialog<String>(
                            context: context,
                            builder: (ctx) => SimpleDialog(
                              title: const Text('Default GPay / UPI Account'),
                              children: [
                                for (final acc in accounts)
                                  SimpleDialogOption(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(acc.id),
                                    child: Text(
                                      acc.last4 != null
                                          ? '${acc.name} (••${acc.last4})'
                                          : acc.name,
                                    ),
                                  ),
                              ],
                            ),
                          );
                          if (chosen != null && context.mounted) {
                            await previewSave(context, ref, 'upi', chosen,
                                () => ref.read(ledgerDaoProvider).setDefaultUpiAccount(chosen));
                          }
                        },
                      ),
                    ],
                    const SizedBox(height: 24),
                    const _SectionHeader('PREFERENCES & CLOUD'),
                    _SettingsRow(
                      icon: themeMode == ThemeMode.dark
                          ? Icons.dark_mode_outlined
                          : Icons.brightness_6_outlined,
                      title: 'Appearance',
                      trailingText: themeLabel,
                      onTap: () => _pickThemeMode(context, ref, themeMode),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.cloud_outlined,
                      title: 'Cloud Backup & Sync',
                      trailingText:
                          signedInEmail != null ? 'Connected' : 'Off',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const CloudSyncScreen(),
                        ),
                      ),
                    ),
                    const _ThinDivider(),
                    _SettingsRow(
                      icon: Icons.download_outlined,
                      title: 'Export Statement (CSV)',
                      onTap: () => _exportCsv(context, ref),
                    ),
                    const SizedBox(height: 28),
                    Center(
                      child: Text(
                        'Kanakkan v1.0.0',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 1.1,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? trailingText;
  final VoidCallback onTap;

  const _SettingsRow({
    required this.icon,
    required this.title,
    this.trailingText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 22, color: scheme.onSurfaceVariant),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThinDivider extends StatelessWidget {
  const _ThinDivider();

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.6,
      color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.3),
    );
  }
}
