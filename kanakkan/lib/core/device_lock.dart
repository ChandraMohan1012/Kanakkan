import 'package:flutter/services.dart';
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
  static const _screen = MethodChannel('com.kanakkan/screen_lock');
  bool _locked = true, _busy = false, _started = false;
  bool _retry = false, _covered = false;
  Stopwatch? _away;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _screen.setMethodCallHandler((call) async {
      if (call.method == 'screenOff' && mounted) {
        _epoch++;
        setState(() {
          _locked = true;
          _retry = false;
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _auto());
  }

  @override
  void dispose() {
    _screen.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _auto() {
    if (!mounted || _busy || _retry || !_locked || _covered) return;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _unlock();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final elapsed = _away?.elapsed ?? Duration.zero;
      _away = null;
      setState(() {
        _covered = false;
        if (elapsed >= const Duration(seconds: 30)) {
          _locked = true;
          _retry = false;
        }
      });
      _auto();
      return;
    }
    if (state == AppLifecycleState.inactive) return;
    if (_away == null) {
      _away = Stopwatch()..start();
      _epoch++;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _covered = true);
  }

  Future<void> _unlock() async {
    if (_busy || !_locked || _covered) return;
    final token = _epoch;
    setState(() {
      _busy = true;
      _retry = false;
    });
    bool ok = false;
    try {
      ok =
          await (widget.authenticate?.call() ??
              LocalAuthentication().authenticate(
                localizedReason: 'Unlock Kanakkan',
                biometricOnly: false,
              ));
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (token == _epoch && ok && !_covered) {
        _started = true;
        _locked = false;
      } else {
        _retry = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final hidden = _locked || _covered;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_started)
          Offstage(
            offstage: hidden,
            child: ExcludeFocus(excluding: hidden, child: widget.child),
          ),
        if (hidden)
          Material(
            child: Center(
              child: _retry && !_covered
                  ? FilledButton(onPressed: _unlock, child: const Text('Retry'))
                  : const SizedBox.shrink(),
            ),
          ),
      ],
    );
  }
}
