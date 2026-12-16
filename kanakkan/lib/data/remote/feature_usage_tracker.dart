/// Privacy-safe, in-memory daily feature usage accumulator.
/// Uses the phone's local calendar date (YYYY-MM-DD) so midnight usage
/// never shifts across UTC day boundaries.
class FeatureUsageTracker {
  FeatureUsageTracker._();

  static final FeatureUsageTracker instance = FeatureUsageTracker._();

  final Map<String, int> _pending = {};

  void record(String featureName, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final localDate =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final key = '$localDate|$featureName';
    _pending[key] = (_pending[key] ?? 0) + 1;
  }

  /// Returns pending `(localDate, featureName, delta)` entries and clears buffer.
  List<({String localDate, String featureName, int delta})> drainPending() {
    if (_pending.isEmpty) return const [];
    final entries = _pending.entries.map((e) {
      final parts = e.key.split('|');
      return (localDate: parts[0], featureName: parts[1], delta: e.value);
    }).toList();
    _pending.clear();
    return entries;
  }

  /// Restores entries if a network flush failed so counts are not lost.
  void restorePending(
    List<({String localDate, String featureName, int delta})> items,
  ) {
    for (final item in items) {
      final key = '${item.localDate}|${item.featureName}';
      _pending[key] = (_pending[key] ?? 0) + item.delta;
    }
  }
}
