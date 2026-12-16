import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Privacy-safe daily feature usage accumulator with local file persistence.
/// Uses the phone's local calendar date (YYYY-MM-DD) so midnight usage
/// never shifts across UTC day boundaries, and persists pending deltas
/// across app restarts until synced to Supabase.
class FeatureUsageTracker {
  FeatureUsageTracker._();

  static final FeatureUsageTracker instance = FeatureUsageTracker._();

  final Map<String, int> _pending = {};
  bool _loadedFromDisk = false;

  Future<File?> _storageFile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/feature_usage_pending.json');
    } catch (_) {
      return null;
    }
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
        if (count > 0) {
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
        await file.writeAsString(jsonEncode(_pending), flush: true);
      }
    } catch (_) {
      // Ignore disk write errors in headless/test environments.
    }
  }

  void record(String featureName, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final localDate =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final key = '$localDate|$featureName';
    _pending[key] = (_pending[key] ?? 0) + 1;
    _persistToDisk();
  }

  /// Loads any persisted counts, drains all pending entries, and clears disk.
  Future<List<({String localDate, String featureName, int delta})>>
      drainPendingAsync() async {
    await _ensureLoaded();
    if (_pending.isEmpty) return const [];
    final entries = _pending.entries.map((e) {
      final parts = e.key.split('|');
      return (localDate: parts[0], featureName: parts[1], delta: e.value);
    }).toList();
    _pending.clear();
    await _persistToDisk();
    return entries;
  }

  /// Restores entries to memory & disk if a network flush failed.
  Future<void> restorePendingAsync(
    List<({String localDate, String featureName, int delta})> items,
  ) async {
    for (final item in items) {
      final key = '${item.localDate}|${item.featureName}';
      _pending[key] = (_pending[key] ?? 0) + item.delta;
    }
    await _persistToDisk();
  }
}
