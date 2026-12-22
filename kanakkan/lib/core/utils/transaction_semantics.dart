import '../../data/local/app_database.dart';

const String bankBalanceSyncPayee = 'Bank Balance Sync';
const String legacyAdjustmentNotePrefix = 'Auto-reconciled ';
const String versionedAdjustmentNotePrefix = 'bal-adj:v1:';

/// Classifies internal bank balance reconciliation audit entries.
/// Genuine user transfers retain their normal behavior.
bool isBankBalanceAdjustment({
  required String type,
  required String source,
  required String payee,
  required String? note,
}) {
  if (type != 'transfer' || source != 'sms' || payee != bankBalanceSyncPayee) {
    return false;
  }
  final n = note ?? '';
  return n.startsWith(legacyAdjustmentNotePrefix) ||
      n.startsWith(versionedAdjustmentNotePrefix);
}

bool isTransactionBalanceAdjustment(Transaction txn) {
  return isBankBalanceAdjustment(
    type: txn.type,
    source: txn.source,
    payee: txn.payee,
    note: txn.note,
  );
}

String buildAdjustmentNote(int signedDriftPaise) {
  final sign = signedDriftPaise >= 0 ? '+' : '-';
  final rupees = (signedDriftPaise.abs() / 100).toStringAsFixed(2);
  return '$versionedAdjustmentNotePrefix$sign₹$rupees drift';
}

/// Extracts signed paise from a reconciliation note, or null if unparseable.
int? parseAdjustmentSignedPaise(String? note) {
  if (note == null) return null;
  final m = RegExp(r'([+-])₹([0-9]+(?:\.[0-9]{1,2})?)').firstMatch(note);
  if (m == null) return null;
  final sign = m.group(1) == '-' ? -1 : 1;
  final parts = m.group(2)!.split('.');
  final rupees = int.tryParse(parts[0]) ?? 0;
  final paise = parts.length > 1
      ? int.tryParse(parts[1].padRight(2, '0').substring(0, 2)) ?? 0
      : 0;
  return sign * (rupees * 100 + paise);
}

bool isOwnMove(Transaction t) =>
    t.payee == 'Own transfer' && (t.note ?? '').startsWith('own-transfer:');

String transferLabel(Transaction t) {
  final line = t.note!.split('\n').first;
  final separator = line.indexOf(' | ');
  return separator < 0 ? 'Own transfer' : 'Transfer • ${line.substring(separator + 3)}';
}
