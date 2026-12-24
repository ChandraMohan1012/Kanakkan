import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Exception thrown when an HTTP 429 rate-limit response is received.
class RateLimitException implements Exception {
  final Duration? retryAfter;
  final String message;

  const RateLimitException({this.retryAfter, this.message = 'Rate limited'});

  @override
  String toString() => retryAfter == null
      ? message
      : '$message (retry after ${retryAfter!.inSeconds}s)';
}

/// Shared retry policy with exponential backoff + jitter and Retry-After support (C03, C04).
class RetryPolicy {
  final int maxRetries;
  final List<Duration> baseBackoffs;
  final Random _random;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  RetryPolicy({
    this.maxRetries = 3,
    this.baseBackoffs = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
    Random? random,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? now,
  }) : _random = random ?? Random(),
       _sleep = sleep ?? Future<void>.delayed,
       _now = now ?? DateTime.now;

  /// Parses an HTTP `Retry-After` header (integer seconds or HTTP-date).
  Duration? parseRetryAfter(String? header) {
    if (header == null) return null;
    final trimmed = header.trim();
    if (trimmed.isEmpty) return null;
    final seconds = int.tryParse(trimmed);
    if (seconds != null) {
      return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
    }
    try {
      final target = HttpDate.parse(trimmed);
      final diff = target.difference(_now());
      return diff.isNegative ? Duration.zero : diff;
    } catch (_) {
      return null;
    }
  }

  /// Extracts a `Retry-After` duration from known exception types if present.
  Duration? extractRetryAfter(Object error) {
    if (error is RateLimitException) return error.retryAfter;
    if (error is PostgrestException) {
      if (error.code == '429') {
        final match = RegExp(
          r'retry[- ]after[:\s]+(\d+)',
          caseSensitive: false,
        ).firstMatch('${error.message} ${error.details ?? ''}');
        if (match != null) {
          final secs = int.tryParse(match.group(1)!);
          if (secs != null) return Duration(seconds: secs);
        }
      }
    }
    return null;
  }

  /// Returns true only for transient connectivity/timeout/408/429/5xx failures.
  /// Permission (401/403), validation (400/422), conflict (K0001), and StateError
  /// are never retried.
  bool isTransient(Object error) {
    if (error is StateError || error is ArgumentError) return false;
    if (error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is http.ClientException ||
        error is RateLimitException) {
      return true;
    }
    if (error is PostgrestException) {
      if (error.code == 'K0001') return false;
      final codeNum = int.tryParse(error.code ?? '');
      if (codeNum != null) {
        return codeNum == 408 ||
            codeNum == 429 ||
            (codeNum >= 500 && codeNum < 600);
      }
      final msg = error.message.toLowerCase();
      return msg.contains('timeout') ||
          msg.contains('temporarily unavailable') ||
          msg.contains('too many requests') ||
          msg.contains('connection');
    }
    return false;
  }

  /// Computes jittered delay in `[0, base]` or uses [retryAfter] if longer.
  Duration nextDelay(int retryIndex, {Duration? retryAfter}) {
    final idx = retryIndex.clamp(0, baseBackoffs.length - 1);
    final maxMs = baseBackoffs[idx].inMilliseconds;
    final jitterMs = maxMs <= 0 ? 0 : (_random.nextDouble() * maxMs).round();
    final jittered = Duration(milliseconds: jitterMs);
    if (retryAfter != null && retryAfter > jittered) {
      return retryAfter;
    }
    return jittered;
  }

  /// Executes [action] with at most [maxRetries] retries for transient errors.
  /// Aborts immediately if [shouldAbort] returns true (e.g., account switched).
  Future<T> run<T>(
    Future<T> Function() action, {
    bool Function()? shouldAbort,
  }) async {
    var attempt = 0;
    while (true) {
      if (shouldAbort != null && shouldAbort()) {
        throw StateError('Operation aborted.');
      }
      try {
        return await action();
      } catch (error) {
        if (attempt >= maxRetries || !isTransient(error)) {
          rethrow;
        }
        if (shouldAbort != null && shouldAbort()) {
          throw StateError('Operation aborted.');
        }
        final delay = nextDelay(attempt, retryAfter: extractRetryAfter(error));
        attempt++;
        if (delay > Duration.zero) {
          await _sleep(delay);
        }
      }
    }
  }
}
