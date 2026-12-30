import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kanakkan/data/remote/circuit_breaker.dart';
import 'package:kanakkan/data/remote/error_reporter.dart';
import 'package:kanakkan/data/remote/retry_policy.dart';
import 'package:kanakkan/data/remote/sync_http_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FixedRandom implements Random {
  final double value;
  _FixedRandom(this.value);

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => value >= 0.5;

  @override
  int nextInt(int max) => (value * max).floor().clamp(0, max - 1);
}

void main() {
  group('C01/C03/C04 RetryPolicy & Rate limiting', () {
    test(
      'retries transient failures up to 3 times with jittered backoff',
      () async {
        final sleeps = <Duration>[];
        var calls = 0;
        final policy = RetryPolicy(
          maxRetries: 3,
          random: _FixedRandom(0.5),
          sleep: (d) async => sleeps.add(d),
        );

        final result = await policy.run(() async {
          calls++;
          if (calls <= 3) throw const SocketException('offline');
          return 'ok';
        });

        expect(result, 'ok');
        expect(calls, 4);
        expect(sleeps, const [
          Duration(milliseconds: 500),
          Duration(milliseconds: 1000),
          Duration(milliseconds: 2000),
        ]);
      },
    );

    test('longer server Retry-After takes precedence over jitter', () async {
      final sleeps = <Duration>[];
      var calls = 0;
      final policy = RetryPolicy(
        maxRetries: 3,
        random: _FixedRandom(0.5),
        sleep: (d) async => sleeps.add(d),
      );

      await policy.run(() async {
        calls++;
        if (calls == 1) {
          throw const RateLimitException(retryAfter: Duration(seconds: 7));
        }
        return 'ok';
      });

      expect(sleeps, const [Duration(seconds: 7)]);
    });

    test('does not retry 401, 403, 400, K0001, or StateError', () async {
      final sleeps = <Duration>[];
      final policy = RetryPolicy(sleep: (d) async => sleeps.add(d));

      for (final err in <Object>[
        const PostgrestException(message: 'unauthorized', code: '401'),
        const PostgrestException(message: 'forbidden', code: '403'),
        const PostgrestException(message: 'bad input', code: '400'),
        const PostgrestException(message: 'conflict', code: 'K0001'),
        StateError('invalid'),
      ]) {
        var calls = 0;
        await expectLater(
          policy.run(() async {
            calls++;
            throw err;
          }),
          throwsA(anything),
        );
        expect(calls, 1);
      }
      expect(sleeps, isEmpty);
    });

    test('aborts retry loop immediately if account changes', () async {
      var aborted = false;
      var calls = 0;
      final policy = RetryPolicy(
        random: _FixedRandom(0.5),
        sleep: (_) async {
          aborted = true;
        },
      );

      await expectLater(
        policy.run(() async {
          calls++;
          throw const SocketException('offline');
        }, shouldAbort: () => aborted),
        throwsStateError,
      );
      expect(calls, 1);
    });

    test('parses integer and HTTP-date Retry-After headers', () {
      final now = DateTime.utc(2026, 12, 18, 12, 0, 0);
      final policy = RetryPolicy(now: () => now);
      expect(policy.parseRetryAfter('12'), const Duration(seconds: 12));
      expect(
        policy.parseRetryAfter(
          HttpDate.format(now.add(const Duration(seconds: 9))),
        ),
        const Duration(seconds: 9),
      );
    });
  });

  group('C02 BoundedHttpClient timeouts', () {
    test('aborts stalled server response within responseTimeout', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        // Intentionally hang without sending response headers/body.
      });

      final client = BoundedHttpClient(
        connectTimeout: const Duration(milliseconds: 200),
        responseTimeout: const Duration(milliseconds: 150),
      );
      addTearDown(client.close);

      await expectLater(
        client.send(
          http.Request(
            'GET',
            Uri.parse('http://127.0.0.1:${server.port}/slow'),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  group('C05 CircuitBreaker', () {
    test(
      'opens after 5 transient failures, waits 60s, then allows 1 probe',
      () {
        var now = DateTime.utc(2026, 12, 18, 10, 0, 0);
        final cb = CircuitBreaker(now: () => now);

        // Non-transient failure does not count
        cb.recordFailure(transient: false);
        expect(cb.consecutiveFailures, 0);
        expect(cb.isOpen, isFalse);

        for (var i = 0; i < 4; i++) {
          cb.recordFailure(transient: true);
          expect(cb.isOpen, isFalse);
        }
        cb.recordFailure(transient: true);
        expect(cb.isOpen, isTrue);
        expect(() => cb.acquire(), throwsA(isA<CircuitOpenException>()));

        // 59s later still open
        now = now.add(const Duration(seconds: 59));
        expect(() => cb.acquire(), throwsA(isA<CircuitOpenException>()));

        // 60s later allows one probe, blocks concurrent second probe
        now = now.add(const Duration(seconds: 1));
        cb.acquire();
        expect(() => cb.acquire(), throwsA(isA<CircuitOpenException>()));

        // Probe succeeds -> closes circuit
        cb.recordSuccess();
        expect(cb.isOpen, isFalse);
        expect(cb.consecutiveFailures, 0);
      },
    );
  });

  group('C09 ErrorReporter PII redaction', () {
    test('strips emails, VPAs, currency amounts, tokens, and JSON fields', () {
      ErrorReporter.clearEvents();
      const raw =
          'Sync failed for chandru@okicici (test@gmail.com) amount ₹1,250.50 '
          'Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.sig '
          '{"payee":"Arun","upi_vpa":"arun@ybl","balance_paise":500000} acct 9876543210';
      final event = ErrorReporter.recordError(
        StateError(raw),
        StackTrace.current,
        operation: 'sync',
        duration: const Duration(milliseconds: 42),
      );

      expect(event.operation, 'sync');
      expect(event.durationMs, 42);
      expect(event.errorClass, 'StateError');
      expect(event.message, isNot(contains('chandru@okicici')));
      expect(event.message, isNot(contains('test@gmail.com')));
      expect(event.message, isNot(contains('1,250.50')));
      expect(event.message, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(event.message, isNot(contains('"Arun"')));
      expect(event.message, isNot(contains('9876543210')));
      expect(event.message, contains('"payee":"[REDACTED]"'));
    });
  });
}
