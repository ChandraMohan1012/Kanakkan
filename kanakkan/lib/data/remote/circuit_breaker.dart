/// Exception thrown when the sync circuit breaker is open (C05).
class CircuitOpenException implements Exception {
  final Duration retryAfter;

  const CircuitOpenException(this.retryAfter);

  @override
  String toString() =>
      'Sync paused after repeated failures. Try again in ${retryAfter.inSeconds}s.';
}

/// Simple three-state circuit breaker (closed -> open -> half-open probe).
class CircuitBreaker {
  final int failureThreshold;
  final Duration openDuration;
  final DateTime Function() _now;

  int _consecutiveFailures = 0;
  DateTime? _openedAt;
  bool _probeInFlight = false;

  CircuitBreaker({
    this.failureThreshold = 5,
    this.openDuration = const Duration(seconds: 60),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  bool get isOpen {
    final openedAt = _openedAt;
    if (openedAt == null) return false;
    return _now().difference(openedAt) < openDuration;
  }

  int get consecutiveFailures => _consecutiveFailures;

  /// Checks whether an operation may proceed. Throws [CircuitOpenException]
  /// while open or if a half-open probe is already running.
  void acquire() {
    final openedAt = _openedAt;
    if (openedAt == null) return;
    final elapsed = _now().difference(openedAt);
    if (elapsed < openDuration) {
      throw CircuitOpenException(openDuration - elapsed);
    }
    if (_probeInFlight) {
      throw const CircuitOpenException(Duration(seconds: 1));
    }
    _probeInFlight = true;
  }

  void recordSuccess() {
    _consecutiveFailures = 0;
    _openedAt = null;
    _probeInFlight = false;
  }

  void recordFailure({bool transient = true}) {
    _probeInFlight = false;
    if (!transient) return;
    _consecutiveFailures++;
    if (_consecutiveFailures >= failureThreshold || _openedAt != null) {
      _openedAt = _now();
    }
  }

  void reset() {
    _consecutiveFailures = 0;
    _openedAt = null;
    _probeInFlight = false;
  }
}
