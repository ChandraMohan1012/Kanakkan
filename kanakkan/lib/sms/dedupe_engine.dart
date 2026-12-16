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

    final minuteBucket =
        '${timestamp.year}-${timestamp.month.toString().padLeft(2, '0')}-${timestamp.day.toString().padLeft(2, '0')}T'
        '${timestamp.hour.toString().padLeft(2, '0')}:${timestamp.minute.toString().padLeft(2, '0')}';
    final cleanPayee = payee.trim().toLowerCase();
    final cleanLast4 = last4.trim();

    return _sha256('fb:$type|$amountPaise|$cleanLast4|$minuteBucket|$cleanPayee');
  }

  static String _sha256(String input) {
    return sha256.convert(utf8.encode(input)).toString();
  }
}
