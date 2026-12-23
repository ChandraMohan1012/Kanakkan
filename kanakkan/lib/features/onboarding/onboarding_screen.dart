import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants/bank_catalog.dart';
import '../../core/utils/currency_utils.dart';
import '../../data/local/daos/ledger_dao.dart';
import '../../data/remote/supabase_sync_service.dart';
import '../../providers/ledger_providers.dart';
import 'widgets/bank_setup_guide_sheet.dart';

class _BankFormEntry {
  final TextEditingController nameController = TextEditingController();
  final TextEditingController last4Controller = TextEditingController();
  final TextEditingController balanceController = TextEditingController();
  BankProfile? selectedBank;

  void dispose() {
    nameController.dispose();
    last4Controller.dispose();
    balanceController.dispose();
  }
}

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _accountsFormKey = GlobalKey<FormState>();

  final _nameController = TextEditingController();
  final _cashController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final List<_BankFormEntry> _banks = [_BankFormEntry()];

  int _step = 0;
  bool _isSaving = false;
  bool _skipCloud = false;
  bool _isCreateMode = true;
  bool _obscurePassword = true;
  bool _authBusy = false;
  String? _authError;

  @override
  void dispose() {
    _nameController.dispose();
    _cashController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    for (final bank in _banks) {
      bank.dispose();
    }
    super.dispose();
  }

  void _addBankRow() {
    setState(() {
      _banks.add(_BankFormEntry());
    });
  }

  void _removeBankRow(int index) {
    if (_banks.length <= 1) return;
    setState(() {
      final removed = _banks.removeAt(index);
      removed.dispose();
    });
  }

  bool _restorePending = false;
  bool requireName() {
    if (_nameController.text.trim().isNotEmpty) return true;
    setState(() => _authError = 'Enter your name.');
    return false;
  }

  Future<void> _submitAuth() async {
    if (_authBusy || (_isCreateMode && !requireName())) return;
    final email = _emailController.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _authError = 'Enter a valid email address.');
      return;
    }
    if (_passwordController.text.length < 6) {
      setState(() => _authError = 'Password must be at least 6 characters.');
      return;
    }

    setState(() {
      _authBusy = true;
      _authError = null;
    });

    try {
      final sync = ref.read(supabaseSyncProvider);
      if (_isCreateMode) {
        await sync.signUp(email: email, password: _passwordController.text);
      } else {
        await sync.signIn(email: email, password: _passwordController.text);
      }

      if (sync.currentUser == null) {
        if (mounted) {
          setState(() {
            _isCreateMode = false;
            _authError =
                'Check your email to verify your account, then sign in.';
          });
        }
        return;
      }
      if (mounted) await _restore();
    } catch (e) {
      if (mounted) {
        setState(() => _authError = SupabaseSyncService.formatAuthError(e));
      }
    } finally {
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _restore() async {
    setState(() {
      _restorePending = true;
      _authBusy = true;
    });
    try {
      await ref.read(supabaseSyncProvider).syncNow();
      if (!mounted) return;
      final settings = await ref.read(ledgerDaoProvider).watchSettings().first;
      if (!mounted) return;
      setState(() {
        _restorePending = false;
        _authError = null;
        if (settings?.onboardingCompleted == true) return;
        if (_nameController.text.trim().isNotEmpty) _step = 1;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _authError = 'Restore failed. Retry before continuing.');
      }
    } finally {
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _submitOnboarding() async {
    if (_isSaving || !(_accountsFormKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() => _isSaving = true);

    try {
      final cashPaise = CurrencyUtils.parseRupeesToPaise(_cashController.text);
      final bankInputs = <BankSetupInput>[];

      for (final bank in _banks) {
        final name = bank.nameController.text.trim();
        if (name.isEmpty) continue;
        final last4 = bank.last4Controller.text.trim();
        final balancePaise = CurrencyUtils.parseRupeesToPaise(
          bank.balanceController.text,
        );
        bankInputs.add(
          BankSetupInput(
            name: name,
            last4: last4.isEmpty ? null : last4,
            balancePaise: balancePaise,
          ),
        );
      }

      await ref
          .read(ledgerDaoProvider)
          .completeOnboarding(
            userName: _nameController.text.trim(),
            cashBalancePaise: cashPaise,
            banks: bankInputs,
          );
      if (mounted && !_skipCloud) {
        final sync = ref.read(supabaseSyncProvider);
        if (sync.isConfigured && sync.currentUser != null) {
          await sync.tryBackgroundSync();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save setup: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              theme.colorScheme.primaryContainer,
              theme.scaffoldBackgroundColor,
            ],
            stops: const [0, .45],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: _step == 0
                ? _buildAuthStep(theme)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        icon: const AppIcon(HugeIcons.strokeRoundedArrowLeft01),
                        onPressed: _isSaving
                            ? () {}
                            : () => setState(() => _step = 0),
                      ),
                      Expanded(child: _buildAccountsStep(theme)),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuthStep(ThemeData theme) {
    final sync = ref.watch(supabaseSyncProvider);
    final cloud = sync.isConfigured && sync.currentUser == null && !_skipCloud;
    return SingleChildScrollView(
      padding: const EdgeInsets.only(top: 28, bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.centerLeft,
            child: CircleAvatar(
              radius: 28,
              backgroundColor: theme.colorScheme.surface,
              child: AppIcon(
                HugeIcons.strokeRoundedWallet01,
                size: 28,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Welcome to Kanakkan',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          if (cloud) ...[
            Text(
              'Sign in to restore your cloud ledger, or create a new account to get started.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text('Sign In')),
                    selected: !_isCreateMode,
                    showCheckmark: false,
                    onSelected: _authBusy
                        ? null
                        : (_) => setState(() {
                            _isCreateMode = false;
                            _authError = null;
                          }),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text('Create Account')),
                    selected: _isCreateMode,
                    showCheckmark: false,
                    onSelected: _authBusy
                        ? null
                        : (_) => setState(() {
                            _isCreateMode = true;
                            _authError = null;
                          }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
          ],
          if (!cloud || _isCreateMode) ...[
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Your name'),
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 14),
          ],
          if (cloud) ...[
            TextField(
              controller: _emailController,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Email Address',
                prefixIcon: AppIcon(HugeIcons.strokeRoundedMail01),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Password (6+ chars)',
                prefixIcon: const AppIcon(HugeIcons.strokeRoundedSquareLock01),
                suffixIcon: IconButton(
                  icon: AppIcon(
                    _obscurePassword
                        ? HugeIcons.strokeRoundedViewOff
                        : HugeIcons.strokeRoundedView,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              onSubmitted: (_) => _submitAuth(),
            ),
          ],
          if (_authError != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _authError!,
                style: TextStyle(
                  color: theme.colorScheme.onErrorContainer,
                  fontSize: 12,
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          if (!cloud) ...[
            FilledButton(
              onPressed: _authBusy
                  ? null
                  : () {
                      if (_restorePending) {
                        _restore();
                        return;
                      }
                      if (requireName()) setState(() => _step = 1);
                    },
              child: Text(_restorePending ? 'Retry restore' : 'Continue'),
            ),
            if (_skipCloud)
              TextButton(
                onPressed: () => setState(() {
                  _skipCloud = false;
                  _authError = null;
                }),
                child: const Text('Back to sign in'),
              ),
          ] else ...[
            FilledButton(
              onPressed: _authBusy ? null : _submitAuth,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: _authBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      _isCreateMode ? 'Create Account' : 'Sign In & Restore',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: _authBusy
                  ? null
                  : () => setState(() {
                      _skipCloud = true;
                      _authError = null;
                    }),
              child: const Text('Continue offline without cloud'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAccountsStep(ThemeData theme) {
    return Form(
      key: _accountsFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Wallet & Bank Balances',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Enter how much cash you have in hand and in your bank accounts right now.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: ListView(
              children: [
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: TextFormField(
                      controller: _cashController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Cash Wallet (in hand)',
                        hintText: '0',
                        prefixText: '₹ ',
                        prefixIcon: AppIcon(HugeIcons.strokeRoundedWallet01),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Bank Accounts',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _addBankRow,
                      icon: const AppIcon(
                        HugeIcons.strokeRoundedAdd01,
                        size: 18,
                      ),
                      label: const Text('Add Bank'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (int i = 0; i < _banks.length; i++)
                  _buildBankCard(i, theme),
              ],
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _isSaving ? null : _submitOnboarding,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: _isSaving
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text(
                    'Go to Home',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildBankCard(int index, ThemeData theme) {
    final entry = _banks[index];
    final bankChoices = [...BankCatalog.supportedBanks, BankCatalog.other];
    final matchedBank = entry.selectedBank;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppIcon(
                  HugeIcons.strokeRoundedBank,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Bank ${index + 1}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (_banks.length > 1)
                  IconButton(
                    onPressed: () => _removeBankRow(index),
                    icon: const AppIcon(
                      HugeIcons.strokeRoundedDelete02,
                      size: 20,
                    ),
                    tooltip: 'Remove bank',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Quick Pick Bank',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final bank in bankChoices)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(
                          bank.id == 'other' ? 'Other' : bank.shortName,
                        ),
                        selected: matchedBank?.id == bank.id,
                        onSelected: (selected) {
                          if (!selected) return;
                          setState(() {
                            entry.selectedBank = bank;
                            if (bank.id != 'other') {
                              entry.nameController.text = bank.shortName;
                            } else {
                              final current = entry.nameController.text.trim();
                              if (BankCatalog.findByName(current) != null) {
                                entry.nameController.clear();
                              }
                            }
                          });
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: entry.nameController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Bank Name',
                hintText: 'e.g., Canara Bank, HDFC',
              ),
              onChanged: (value) {
                final auto = BankCatalog.findByName(value);
                final next =
                    auto ?? (value.trim().isEmpty ? null : BankCatalog.other);
                if (next?.id != entry.selectedBank?.id) {
                  setState(() => entry.selectedBank = next);
                }
              },
              validator: (value) {
                final hasBalance = entry.balanceController.text
                    .trim()
                    .isNotEmpty;
                if (hasBalance && (value == null || value.trim().isEmpty)) {
                  return 'Enter bank name';
                }
                return null;
              },
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    controller: entry.last4Controller,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Last 3/4',
                      labelStyle: TextStyle(fontSize: 13),
                      hintText: 'Optional',
                    ),
                    validator: (value) {
                      final trimmed = value?.trim() ?? '';
                      if (trimmed.isNotEmpty && trimmed.length < 3) {
                        return '3 or 4 digits';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 3,
                  child: TextFormField(
                    controller: entry.balanceController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Balance',
                      hintText: '0',
                      prefixText: '₹ ',
                    ),
                  ),
                ),
              ],
            ),
            if (matchedBank != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: 0.35,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    AppIcon(
                      HugeIcons.strokeRoundedSparkles,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        matchedBank.captureSummary,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () =>
                          showBankSetupGuideSheet(context, matchedBank),
                      child: const Text('Setup Guide'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
