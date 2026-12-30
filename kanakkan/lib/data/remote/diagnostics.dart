import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

class Diagnostics {
  Diagnostics._();
  static const _storage = FlutterSecureStorage();
  static final _actions = <Map<String, String>>[];
  static String _tab = 'startup';
  static String? _sheet;
  static SupabaseClient? _client;
  static String? _owner;
  static Future<void> _tail = Future.value();
  static final _inFlight = <String>{};

  static void attach(SupabaseClient client) {
    _client = client;
    retry();
    client.auth.onAuthStateChange.listen((_) => retry());
  }

  static void _identify() {
    final id = _client?.auth.currentUser?.id;
    if (_owner == id) return;
    _owner = id;
    _actions.clear();
    _tab = 'startup';
    _sheet = null;
  }

  static void action(String name) {
    _identify();
    if (!RegExp(r'^[a-z_]{1,48}$').hasMatch(name)) return;
    _actions.add({'at': DateTime.now().toUtc().toIso8601String(), 'action': name});
    if (_actions.length > 20) _actions.removeAt(0);
  }

  static void tab(String name) {
    action('open_$name');
    _tab = name;
  }

  static void sheet(String? name) {
    action(name == null ? 'close_sheet' : 'open_$name');
    _sheet = name;
  }

  static List<String> frames(StackTrace? stack) {
    if (stack == null) return [];
    final pattern = RegExp(
      r'^#\d+\s+([\w.$<>]+).*?\(package:kanakkan/([\w/.-]+\.dart:\d+(?::\d+)?)\)',
      multiLine: true,
    );
    return pattern.allMatches(stack.toString()).take(8)
        .map((m) => '${m[1]} (${m[2]})')
        .where((s) => s.length <= 240).toList();
  }

  static Map<String, Object> snapshot(String operation, String build,
      String errorClass, StackTrace? stack) {
    String label(String s) =>
        RegExp(r'^[a-zA-Z0-9_.-]{1,64}$').hasMatch(s) ? s : 'unknown';
    return {
      'id': const Uuid().v4(),
      'occurred_at': DateTime.now().toUtc().toIso8601String(),
      'screen': label(_sheet ?? _tab),
      'lifecycle': WidgetsBinding.instance.lifecycleState?.name ?? 'unknown',
      'operation': label(operation),
      'build': label(build),
      'error_class': label(errorClass),
      'frames': frames(stack),
      'actions': List.of(_actions),
    };
  }

  static void report(String operation, String build, String errorClass, StackTrace? stack) {
    _identify();
    final uid = _owner;
    if (uid == null) return;
    final event = snapshot(operation, build, errorClass, stack);
    event['user_id'] = uid;
    _serialize(() async {
      final queue = await _read(uid);
      queue.add(event);
      if (queue.length > 50) queue.removeAt(0);
      await _write(uid, queue);
      _send(uid);
    });
  }

  static void _serialize(Future<void> Function() task) {
    _tail = _tail.then((_) => task()).catchError((Object _) {
      // Never recurse into error reporting or block a ledger write.
    });
  }

  static Future<List<Map<String, dynamic>>> _read(String uid) async {
    final raw = await _storage.read(key: 'diag_v1_$uid');
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<Map<String, dynamic>>().toList();
  }

  static Future<void> _write(String uid, List<Map<String, dynamic>> rows) =>
      _storage.write(key: 'diag_v1_$uid', value: jsonEncode(rows));

  static void retry() {
    _identify();
    final uid = _owner;
    if (uid != null) _send(uid);
  }

  static void _send(String uid) {
    if (!_inFlight.add(uid)) return;
    _serialize(() async {
      try {
        final rows = await _read(uid);
        if (rows.isEmpty || _client?.auth.currentUser?.id != uid) {
          _inFlight.remove(uid);
          return;
        }
        unawaited(_upload(uid, rows));
      } catch (_) {
        _inFlight.remove(uid);
      }
    });
  }

  static Future<void> _upload(String uid, List<Map<String, dynamic>> rows) async {
    try {
      await _client!.from('app_error_events').upsert(
        rows, onConflict: 'user_id,id', ignoreDuplicates: true,
      ).timeout(const Duration(seconds: 12));
      final sent = rows.map((r) => r['id']).toSet();
      _serialize(() async {
        final pending = await _read(uid);
        pending.removeWhere((r) => sent.contains(r['id']));
        await _write(uid, pending);
        if (pending.isNotEmpty && _owner == uid) _send(uid);
      });
    } catch (_) {
      // Retry on resume, auth or the next sync.
    } finally {
      _inFlight.remove(uid);
    }
  }
}
