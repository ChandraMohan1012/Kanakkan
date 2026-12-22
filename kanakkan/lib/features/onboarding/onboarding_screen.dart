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
  final _nameFormKey = GlobalKey<FormState>();
  final _accountsFormKey = GlobalKey<FormState>();

  final _nameController = TextEditingController();
  final _cashController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final List<_BankFormEntry> _banks = [_BankFormEntry()];

  int _step = 0;
  bool _isSaving = false;
  bool _skipCloud = false;
  bool _isCreateMode = false;
  bool _obscurePassword = true;
  bool _authBusy = false;
  String? _authError;

  @override
  void initState() {
    super.initState();
    final sync = ref.read(supabaseSyncProvider);
    if (!sync.isConfigured || sync.currentUser != null) {
      _step = 1;
    }
  }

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

  void _nextFromName() {
    if (_nameFormKey.currentState?.validate() ?? false) {
      setState(() => _step = 2);
    }
  }

  Future<void> _submitAuth() async {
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
      if (sync.currentUser != null) {
        await sync.syncNow();
      }
      final settings = await ref.read(ledgerDaoProvider).watchSettings().first;
      if (!mounted) return;
      if (!(settings?.onboardingCompleted ?? false)) {
        setState(() {
          _authBusy = false;
          _step = 1;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _isCreateMode
                  ? 'Account created! Enter your name and balances.'
                  : 'Signed in! No cloud backup yet — complete setup below.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _authBusy = false;
          _authError = SupabaseSyncService.formatAuthError(e);
        });
      }
    }
  }

  Future<void> _submitOnboarding() async {
    if (!(_accountsFormKey.currentState?.validate() ?? false)) return;
    setState(() => _isSaving = true);

    try {
      final cashPaise = CurrencyUtils.parseRupeesToPaise(_cashController.text);
      final bankInputs = <BankSetupInput>[];

      for (final bank in _banks) {
        final name = bank.nameController.text.trim();
        if (name.isEmpty) continue;
        final last4 = bank.last4Controller.text.trim();
        final balancePaise =
            CurrencyUtils.parseRupeesToPaise(bank.balanceController.text);
        bankInputs.add(
          BankSetupInput(
            name: name,
            last4: last4.isEmpty ? null : last4,
            balancePaise: balancePaise,
          ),
        );
      }

      await ref.read(ledgerDaoProvider).completeOnboarding(
            userName: _nameController.text.trim(),
            cashBalancePaise: cashPaise,
            banks: bankInputs,
          );
      await ref.read(supabaseSyncProvider).tryBackgroundSync();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save setup: $e')),
        );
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
    final sync = ref.watch(supabaseSyncProvider);
    final showCloudStep = sync.isConfigured && !_skipCloud && sync.currentUser == null;
    final totalSteps = showCloudStep || _step == 0 ? 3 : 2;
    final displayStep = totalSteps == 3 ? _step + 1 : _step;
    final canGoBack = _step == 2 || (_step == 1 && _skipCloud);

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (canGoBack)
                    IconButton(
                      onPressed: _isSaving
                          ? null
                          : () => setState(() {
                                if (_step == 2) {
                                  _step = 1;
                                } else {
                                  _skipCloud = false;
                                  _step = 0;
                                }
                              }),
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: displayStep / totalSteps,
                        minHeight: 7,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Step $displayStep of $totalSteps',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Expanded(
                child: _step == 0
                    ? _buildAuthStep(theme)
                    : _step == 1
                        ? _buildNameStep(theme)
                        : _buildAccountsStep(theme),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAuthStep(ThemeData theme) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.centerLeft,
            child: CircleAvatar(
              radius: 28,
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(
                Icons.account_balance_wallet_rounded,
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
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Email Address',
              prefixIcon: Icon(Icons.email_outlined),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: InputDecoration(
              labelText: 'Password (6+ chars)',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
            onSubmitted: (_) => _submitAuth(),
          ),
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
                      _step = 1;
                    }),
            child: const Text('Continue offline without cloud'),
          ),
        ],
      ),
    );
  }

  Widget _buildNameStep(ThemeData theme) {
    final sync = ref.watch(supabaseSyncProvider);
    final signedInEmail = sync.currentUser?.email;

    return Form(
      key: _nameFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'What should we call you?',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Your private, on-device ledger for salary, daily spends, and savings.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          TextFormField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Your Name',
              hintText: 'e.g., Chandru',
              prefixIcon: Icon(Icons.person_outline_rounded),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Please enter your name';
              }
              return null;
            },
            onFieldSubmitted: (_) => _nextFromName(),
          ),
          if (signedInEmail != null) ...[
            const SizedBox(height: 16),
            Card(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: CircleAvatar(
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  child: Icon(
                    Icons.verified_user_rounded,
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
                title: Text(
                  'Signed in as $signedInEmail',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                trailing: TextButton(
                  onPressed: () async {
                    await ref.read(supabaseSyncProvider).signOut();
                    if (mounted) {
                      setState(() {
                        _skipCloud = false;
                        _step = 0;
                      });
                    }
                  },
                  child: const Text('Switch'),
                ),
              ),
            ),
          ],
          const Spacer(),
          FilledButton(
            onPressed: _nextFromName,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: const Text(
              'Continue',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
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
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Cash Wallet (in hand)',
                        hintText: '0',
                        prefixText: '₹ ',
                        prefixIcon: Icon(Icons.account_balance_wallet_outlined),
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
                      icon: const Icon(Icons.add_rounded, size: 18),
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
                Icon(
                  Icons.account_balance_outlined,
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
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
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
                final next = auto ??
                    (value.trim().isEmpty ? null : BankCatalog.other);
                if (next?.id != entry.selectedBank?.id) {
                  setState(() => entry.selectedBank = next);
                }
              },
              validator: (value) {
                final hasBalance =
                    entry.balanceController.text.trim().isNotEmpty;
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
                      labelText: 'Last 3 or 4 digits',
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
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Current Balance',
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
                  color: theme.colorScheme.primaryContainer
                      .withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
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
