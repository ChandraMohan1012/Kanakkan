import 'dart:math' as math;

class StringUtils {
  StringUtils._();

  static String normalizeAlphaNum(String input) {
    return input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  /// Computes Levenshtein edit distance between two strings.
  static int levenshtein(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    var prev = List<int>.generate(b.length + 1, (i) => i);
    var curr = List<int>.filled(b.length + 1, 0);

    for (int i = 1; i <= a.length; i++) {
      curr[0] = i;
      for (int j = 1; j <= b.length; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        curr[j] = math.min(
          math.min(curr[j - 1] + 1, prev[j] + 1),
          prev[j - 1] + cost,
        );
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[b.length];
  }

  /// Returns true when two payee strings are likely spelling variations
  /// (e.g. "Petroal Bunk" vs "Petrol Bunk").
  static bool isFuzzyPayeeMatch(String a, String b) {
    final normA = normalizeAlphaNum(a);
    final normB = normalizeAlphaNum(b);
    if (normA.isEmpty || normB.isEmpty) return false;
    if (normA == normB) return true;
    if (normA.length >= 6 && normB.length >= 6) {
      if (normA.contains(normB) || normB.contains(normA)) return true;
      final maxLen = math.max(normA.length, normB.length);
      final dist = levenshtein(normA, normB);
      return dist <= 2 && (dist / maxLen) <= 0.25;
    }
    return false;
  }
}
