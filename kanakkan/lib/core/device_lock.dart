import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';
import 'package:local_auth/local_auth.dart';

class DeviceLock extends StatefulWidget {
  const DeviceLock({
    super.key,
    required this.child,
    this.authenticate,
    this.now,
  });
  final Widget child;
  final DateTime Function()? now;
  DateTime get _now => now?.call() ?? DateTime.now();
  final Future<bool> Function()? authenticate;
  @override
  State<DeviceLock> createState() => _DeviceLockState();
}

class _DeviceLockState extends State<DeviceLock> with WidgetsBindingObserver {
  bool _locked = true, _busy = false, _started = false;
  bool _awayWhileLocked = false;
  DateTime? _backgroundedAt;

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
    if (_locked) {
      if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
        _awayWhileLocked = true;
      } else if (state == AppLifecycleState.resumed && _awayWhileLocked) {
        _awayWhileLocked = false;
        if (!_busy) _unlock();
      }
      return;
    }
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_backgroundedAt != null) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _backgroundedAt = widget._now);
      return;
    }
    // Notification shade and biometric dialogs can briefly lose focus.
    final since = _backgroundedAt;
    if (state != AppLifecycleState.resumed || since == null) return;
    final elapsed = widget._now.difference(since);
    setState(() {
      _backgroundedAt = null;
      _locked = elapsed.isNegative || elapsed >= const Duration(seconds: 30);
    });
    if (_locked) _unlock();
  }

  Future<void> _unlock() async {
    if (_busy) return;
    _busy = true;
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
      }
    } catch (_) {
      // Authentication errors must never expose the ledger.
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_locked && widget.authenticate == null &&
            Theme.of(context).platform == TargetPlatform.android) {
          await SystemNavigator.pop();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (_started)
        Offstage(
          offstage: _locked || _backgroundedAt != null,
          child: ExcludeFocus(
            excluding: _locked || _backgroundedAt != null,
            child: widget.child,
          ),
        ),
      if (_locked || _backgroundedAt != null) const Material(),
    ],
  );
}
