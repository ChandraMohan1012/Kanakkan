import 'dart:convert';

import 'package:crypto/crypto.dart';

class DedupeEngine {
  DedupeEngine._();

  static String? normalizeRef(String? rawRef) {
    final trimmed = rawRef?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final cleaned = trimmed.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toLowerCase();
    return cleaned.isEmpty ? null : cleaned;
  }

  static String computeHash({
    required String type,
    required int amountPaise,
    required String last4,
    required DateTime timestamp,
    required String payee,
    String? upiRef,
  }) {
    final cleanRef = normalizeRef(upiRef);
    if (cleanRef != null) {
      return _sha256('ref:$type:$cleanRef');
    }

    final eventMs = timestamp.millisecondsSinceEpoch;
    final cleanPayee = payee.trim().toLowerCase();
    return _sha256(
      'fb2:$type|$amountPaise|${last4.trim()}|$eventMs|$cleanPayee',
    );
  }

  static String _sha256(String input) {
    return sha256.convert(utf8.encode(input)).toString();
  }
}
