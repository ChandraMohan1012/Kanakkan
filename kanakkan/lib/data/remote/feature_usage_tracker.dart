import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Privacy-safe daily feature usage accumulator with atomic, user-scoped
/// local file persistence (Task 6).
class FeatureUsageTracker {
  FeatureUsageTracker._() : _dirProvider = null;

  static final FeatureUsageTracker instance = FeatureUsageTracker._();

  /// Test-only isolated instance constructor.
  FeatureUsageTracker.forTest({required this._dirProvider});

  final Future<Directory?> Function()? _dirProvider;
  final Map<String, int> _pending = {};
  bool _loadedFromDisk = false;
  String? _activeUserId;
  Future<void> _ioChain = Future<void>.value();

  void setActiveUser(String? userId) {
    _activeUserId = userId;
  }

  Future<File?> _storageFile() async {
    try {
      final dir = _dirProvider != null
          ? await _dirProvider()
          : await getApplicationDocumentsDirectory();
      if (dir == null) return null;
      return File('${dir.path}/feature_usage_pending.json');
    } catch (_) {
      return null;
    }
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = _ioChain.then((_) => action());
    _ioChain = completer.then((_) {}, onError: (_) {});
    return completer;
  }

  Future<void> _ensureLoaded() async {
    if (_loadedFromDisk) return;
    _loadedFromDisk = true;
    try {
      final file = await _storageFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      for (final entry in decoded.entries) {
        final count = (entry.value as num?)?.toInt() ?? 0;
        if (count > 0 && entry.key.split('|').length == 3) {
          _pending[entry.key] = (_pending[entry.key] ?? 0) + count;
        }
      }
    } catch (_) {
      // Ignore disk read errors; in-memory tracking still works.
    }
  }

  Future<void> _persistToDisk() async {
    try {
      final file = await _storageFile();
      if (file == null) return;
      if (_pending.isEmpty) {
        if (await file.exists()) await file.delete();
      } else {
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(_pending), flush: true);
        await tmp.rename(file.path);
      }
    } catch (_) {
      // Ignore disk write errors in headless/test environments.
    }
  }

  /// Records a feature tap scoped to [userId] (or current active user).
  /// Never attaches taps when no user is signed in.
  Future<void> record(
    String featureName, {
    DateTime? nowOverride,
    String? userId,
  }) {
    final uid = userId ?? _activeUserId;
    if (uid == null || uid.isEmpty) return Future<void>.value();
    final now = nowOverride ?? DateTime.now();
    final localDate =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final key = '$uid|$localDate|$featureName';
    return _serialized(() async {
      await _ensureLoaded();
      _pending[key] = (_pending[key] ?? 0) + 1;
      await _persistToDisk();
    });
  }

  /// Loads any persisted counts, drains entries for [userId], and persists atomically.
  Future<List<({String localDate, String featureName, int delta})>>
  drainPendingAsync({String? userId}) {
    final uid = userId ?? _activeUserId;
    if (uid == null || uid.isEmpty) return Future.value(const []);
    return _serialized(() async {
      await _ensureLoaded();
      final prefix = '$uid|';
      final matchingKeys = _pending.keys
          .where((k) => k.startsWith(prefix))
          .toList();
      if (matchingKeys.isEmpty) return const [];
      final entries = <({String localDate, String featureName, int delta})>[];
      for (final k in matchingKeys) {
        final parts = k.split('|');
        if (parts.length == 3) {
          entries.add((
            localDate: parts[1],
            featureName: parts[2],
            delta: _pending[k]!,
          ));
        }
        _pending.remove(k);
      }
      await _persistToDisk();
      return entries;
    });
  }

  /// Restores entries to memory & disk if a network flush failed.
  Future<void> restorePendingAsync(
    List<({String localDate, String featureName, int delta})> items, {
    String? userId,
  }) {
    final uid = userId ?? _activeUserId;
    if (uid == null || uid.isEmpty || items.isEmpty) {
      return Future<void>.value();
    }
    return _serialized(() async {
      await _ensureLoaded();
      for (final item in items) {
        final key = '$uid|${item.localDate}|${item.featureName}';
        _pending[key] = (_pending[key] ?? 0) + item.delta;
      }
      await _persistToDisk();
    });
  }
}
