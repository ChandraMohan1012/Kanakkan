import 'diagnostics.dart';
import 'package:flutter/foundation.dart';

/// Structured error & sync failure event with PII redaction (C09).
class RedactedErrorEvent {
  final DateTime timestamp;
  final String operation;
  final String build;
  final int? durationMs;
  final String errorClass;
  final String message;

  const RedactedErrorEvent({
    required this.timestamp,
    required this.operation,
    required this.build,
    this.durationMs,
    required this.errorClass,
    required this.message,
  });

  Map<String, Object?> toJson() => {
    'timestamp': timestamp.toUtc().toIso8601String(),
    'operation': operation,
    'build': build,
    'duration_ms': durationMs,
    'error_class': errorClass,
    'message': message,
  };
}

/// Redacts sensitive financial and identity fields before logging or reporting.
class ErrorReporter {
  ErrorReporter._();

  static const String buildLabel = String.fromEnvironment(
    'KANAKKAN_BUILD',
    defaultValue: 'dev',
  );

  static final List<RedactedErrorEvent> _recentEvents = [];

  static List<RedactedErrorEvent> get recentEvents =>
      List.unmodifiable(_recentEvents);

  static void clearEvents() => _recentEvents.clear();

  static final RegExp _emailOrVpaRegex = RegExp(
    r'\b[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\b',
  );
  static final RegExp _jwtOrBearerRegex = RegExp(
    r'(?:Bearer\s+)?eyJ[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+',
  );
  static final RegExp _currencyRegex = RegExp(
    r'(?:₹|Rs\.?|INR)\s*[0-9,]+(?:\.[0-9]{1,2})?',
    caseSensitive: false,
  );
  static final RegExp _phoneOrAccountDigitsRegex = RegExp(r'\b\d{6,}\b');
  static final RegExp _kvSensitiveRegex = RegExp(
    r'''("(?:payee|display_name|user_name|upi_vpa|body|raw_text|token|password|balance_paise|amount_paise)"\s*:\s*)(?:"[^"]*"|\d+)''',
    caseSensitive: false,
  );

  /// Strips emails, UPI VPAs, currency amounts, JWT tokens, long digit strings,
  /// and sensitive JSON fields from [raw].
  static String redact(String raw) {
    var clean = raw
        .replaceAll(_jwtOrBearerRegex, '[REDACTED_TOKEN]')
        .replaceAll(_emailOrVpaRegex, '[REDACTED_ID]')
        .replaceAll(_currencyRegex, '[REDACTED_AMT]')
        .replaceAllMapped(_kvSensitiveRegex, (m) => '${m.group(1)}"[REDACTED]"')
        .replaceAll(_phoneOrAccountDigitsRegex, '[REDACTED_NUM]');
    if (clean.length > 240) {
      clean = '${clean.substring(0, 240)}...';
    }
    return clean;
  }

  static RedactedErrorEvent recordError(
    Object error,
    StackTrace? stack, {
    required String operation,
    Duration? duration,
  }) {
    final event = RedactedErrorEvent(
      timestamp: DateTime.now().toUtc(),
      operation: operation,
      build: buildLabel,
      durationMs: duration?.inMilliseconds,
      errorClass: error.runtimeType.toString(),
      message: redact(error.toString()),
    );
    Diagnostics.report(operation, buildLabel, event.errorClass, stack);
    _recentEvents.add(event);
    if (_recentEvents.length > 50) {
      _recentEvents.removeAt(0);
    }
    debugPrint(
      '[ErrorReporter] op=${event.operation} build=${event.build} '
      'dur=${event.durationMs ?? 0}ms class=${event.errorClass} '
      'event recorded',
    );
    return event;
  }
}
