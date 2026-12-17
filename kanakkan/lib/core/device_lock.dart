import 'package:material_ui/material_ui.dart';
import 'package:local_auth/local_auth.dart';

class DeviceLock extends StatefulWidget {
  const DeviceLock({super.key, required this.child, this.authenticate});
  final Widget child;
  final Future<bool> Function()? authenticate;
  @override
  State<DeviceLock> createState() => _DeviceLockState();
}

class _DeviceLockState extends State<DeviceLock> with WidgetsBindingObserver {
  bool _locked = true, _busy = false, _started = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _unlock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !_locked) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _locked = true);
    }
  }

  Future<void> _unlock() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final ok =
          await (widget.authenticate?.call() ??
              LocalAuthentication().authenticate(
                localizedReason: 'Unlock your Kanakkan ledger',
                biometricOnly: false,
              ));
      if (!mounted) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final inForeground =
          lifecycle == AppLifecycleState.resumed ||
          lifecycle == AppLifecycleState.inactive;
      if (ok && inForeground) {
        _started = true;
        _locked = false;
      } else {
        _message = 'Unlock cancelled. Try again.';
      }
    } catch (_) {
      _message = 'Set up a screen lock in device settings, then try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (_started)
        Offstage(
          offstage: _locked,
          child: ExcludeFocus(excluding: _locked, child: widget.child),
        ),
      if (_locked)
        Material(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock_outline, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    'Kanakkan is locked',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _message ??
                        'Use biometrics or your device PIN or passcode.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _unlock,
                    child: Text(_busy ? 'Unlocking…' : 'Unlock'),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );
}
