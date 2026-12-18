import 'dart:convert';

import 'package:crypto/crypto.dart';

class DedupeEngine {
  DedupeEngine._();

  static String computeHash({
    required String type,
    required int amountPaise,
    required String last4,
    required DateTime timestamp,
    required String payee,
    String? upiRef,
  }) {
    final cleanRef = upiRef?.trim() ?? '';
    if (cleanRef.isNotEmpty) {
      return _sha256('ref:$type:${cleanRef.toLowerCase()}');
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
