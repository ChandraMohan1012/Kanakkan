import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/remote/supabase_sync_service.dart';
import '../../providers/ledger_providers.dart';

class CloudSyncScreen extends ConsumerStatefulWidget {
  const CloudSyncScreen({super.key});

  @override
  ConsumerState<CloudSyncScreen> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends ConsumerState<CloudSyncScreen> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  bool _useOtp = false;
  bool _otpSent = false;
  bool _obscurePassword = true;
  bool _isBusy = false;
  String? _statusMessage;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _otpCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendOtp() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _statusMessage = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      await ref.read(supabaseSyncProvider).sendEmailOtp(email);
      _otpSent = true;
      _statusMessage = 'OTP sent to $email. Check your inbox.';
    } catch (e) {
      _statusMessage = 'Could not send OTP: $e';
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _verifyOtp() async {
    final email = _emailCtrl.text.trim();
    final token = _otpCtrl.text.trim();
    if (token.length < 6) {
      setState(() => _statusMessage = 'Enter the 6-digit OTP.');
      return;
    }
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      final sync = ref.read(supabaseSyncProvider);
      await sync.verifyEmailOtp(email: email, token: token);
      final res = await sync.syncNow();
      _statusMessage =
          'Signed in & synced! Pushed ${res.pushedCount}, pulled ${res.pulledCount}.';
    } catch (e) {
      _statusMessage = 'OTP verification failed: $e';
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _auth({required bool isSignUp}) async {
    final email = _emailCtrl.text.trim();
    final pass = _passwordCtrl.text;
    if (email.isEmpty || pass.length < 6) {
      setState(() => _statusMessage = 'Enter a valid email and 6+ char password.');
      return;
    }

    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      final sync = ref.read(supabaseSyncProvider);
      if (isSignUp) {
        await sync.signUp(email: email, password: pass);
        if (sync.currentUser != null) {
          final res = await sync.syncNow();
          _statusMessage =
              'Account created & synced! Pushed ${res.pushedCount} record(s).';
        } else {
          _statusMessage = 'Account created. Check your email or turn off Confirm Email in Supabase.';
        }
      } else {
        await sync.signIn(email: email, password: pass);
        final res = await sync.syncNow();
        _statusMessage =
            'Signed in & synced! Pushed ${res.pushedCount}, pulled ${res.pulledCount}.';
      }
    } catch (e) {
      _statusMessage = SupabaseSyncService.formatAuthError(e);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _changePasswordDialog() async {
    final passCtrl = TextEditingController();
    bool obscure = true;
    final newPass = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Change Password'),
          content: TextField(
            controller: passCtrl,
            obscureText: obscure,
            decoration: InputDecoration(
              labelText: 'New Password (6+ chars)',
              suffixIcon: IconButton(
                icon: Icon(
                  obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setDialogState(() => obscure = !obscure),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(passCtrl.text),
              child: const Text('Update'),
            ),
          ],
        ),
      ),
    );
    passCtrl.dispose();

    if (newPass == null || newPass.length < 6) return;
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      await ref.read(supabaseSyncProvider).updatePassword(newPass);
      _statusMessage = 'Password updated successfully!';
    } catch (e) {
      _statusMessage = SupabaseSyncService.formatAuthError(e);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _syncNow() async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      final res = await ref.read(supabaseSyncProvider).syncNow();
      _statusMessage =
          'Synced! Pushed ${res.pushedCount} local change(s), pulled ${res.pulledCount} remote record(s).';
    } catch (e) {
      _statusMessage = 'Sync error: $e';
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sync = ref.watch(supabaseSyncProvider);
    final user = sync.currentUser;

    return Scaffold(
      appBar: AppBar(title: const Text('Cloud Backup & Sync')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!sync.isConfigured)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Supabase Keys Not Configured',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Local SQLite works 100% offline. To enable optional cloud backup, run the SQL in supabase/schema.sql on your Supabase project and launch with:\n\n'
                      'flutter run --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...',
                    ),
                  ],
                ),
              ),
            )
          else if (user == null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Sign in to Sync',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        ChoiceChip(
                          label: const Text('Email OTP'),
                          selected: _useOtp,
                          onSelected: (_) => setState(() {
                            _useOtp = true;
                            _statusMessage = null;
                          }),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Password'),
                          selected: !_useOtp,
                          onSelected: (_) => setState(() {
                            _useOtp = false;
                            _statusMessage = null;
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _emailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(labelText: 'Email'),
                    ),
                    const SizedBox(height: 10),
                    if (_useOtp) ...[
                      if (_otpSent) ...[
                        TextField(
                          controller: _otpCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '6-digit OTP from email',
                          ),
                        ),
                        const SizedBox(height: 14),
                        FilledButton(
                          onPressed: _isBusy ? null : _verifyOtp,
                          child: const Text('Verify OTP & Sync'),
                        ),
                      ] else ...[
                        const SizedBox(height: 4),
                        FilledButton(
                          onPressed: _isBusy ? null : _sendOtp,
                          child: const Text('Send 6-Digit OTP'),
                        ),
                      ],
                    ] else ...[
                      TextField(
                        controller: _passwordCtrl,
                        obscureText: _obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _isBusy ? null : () => _auth(isSignUp: false),
                        child: const Text('Sign In'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: _isBusy ? null : () => _auth(isSignUp: true),
                        child: const Text('Create Account'),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.verified_user_outlined),
                      title: Text(
                        user.email ?? user.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: const Text(
                        'Auto-syncs in background • Raw SMS stays on-device',
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _isBusy ? null : _syncNow,
                      icon: const Icon(Icons.cloud_sync_outlined),
                      label: Text(_isBusy ? 'Syncing...' : 'Sync Now'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _isBusy ? null : _changePasswordDialog,
                      icon: const Icon(Icons.lock_reset_rounded),
                      label: const Text('Change Password'),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: _isBusy
                          ? null
                          : () async {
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
                                if (force != true) return;
                                await sync.signOut(force: true);
                              }
                              if (context.mounted) {
                                Navigator.of(context)
                                    .popUntil((route) => route.isFirst);
                              }
                            },
                      child: const Text('Sign Out'),
                    ),
                  ],
                ),
              ),
            ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_statusMessage!),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
