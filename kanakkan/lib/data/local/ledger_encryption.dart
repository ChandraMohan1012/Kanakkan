import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqlite3/sqlite3.dart';

const _keyName = 'kanakkan.ledger.v1';

bool _plain(File file) {
  if (!file.existsSync() || file.lengthSync() == 0) return false;
  final handle = file.openSync();
  try {
    return String.fromCharCodes(handle.readSync(16)) == 'SQLite format 3\x00';
  } finally {
    handle.closeSync();
  }
}

Future<String> ledgerKey(File file) async {
  const store = FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: false));
  var key = await store.read(key: _keyName);
  if (key == null) {
    if (file.existsSync() && file.lengthSync() > 0 && !_plain(file)) {
      throw StateError(
        'Ledger key unavailable. Restore device access before retrying.',
      );
    }
    final random = Random.secure();
    key = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await store.write(key: _keyName, value: key);
    if (await store.read(key: _keyName) != key) {
      throw StateError('Cannot save ledger key.');
    }
  }
  return key;
}

void _cipher(Database db, String key) {
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
    throw StateError('Invalid ledger key');
  }
  // A stock SQLite engine silently ignores PRAGMA key. Require the MC extension.
  db.execute("PRAGMA cipher='chacha20'");
}

void unlockLedger(Database db, String key) {
  _cipher(db, key);
  try {
    db.execute("PRAGMA key='$key'");
    db.select('SELECT sqlite3mc_version()');
    db.select('SELECT count(*) FROM sqlite_master');
    db.execute('PRAGMA temp_store=MEMORY');
  } catch (_) {
    throw StateError('Cannot unlock ledger. Existing data was retained.');
  }
}

// Called before Drift opens the file. A failed migration leaves the source intact.
void encryptLegacyLedger(File file, String key) {
  if (!_plain(file)) return;
  final copy = File('${file.path}.encrypting');
  final original = sqlite3.open(file.path);
  try {
    _cipher(original, key);
    original.select('SELECT sqlite3mc_version()');
    if (original.select('PRAGMA journal_mode=DELETE').single.values.first !=
        'delete') {
      throw StateError('Ledger is busy');
    }
    original.execute('BEGIN EXCLUSIVE');
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final stale = File(copy.path + suffix);
      if (stale.existsSync()) stale.deleteSync();
    }
    file.copySync(copy.path);
    final target = sqlite3.open(copy.path);
    try {
      _cipher(target, key);
      target.execute('PRAGMA synchronous=FULL');
      target.execute("PRAGMA rekey='$key'");
    } catch (_) {
      throw StateError('Ledger encryption failed');
    } finally {
      target.close();
    }
    if (_plain(copy)) throw StateError('Ledger encryption unavailable');
    final verify = sqlite3.open(copy.path);
    try {
      unlockLedger(verify, key);
      if (verify.select('PRAGMA integrity_check').single.values.first != 'ok' ||
          verify.userVersion != original.userVersion) {
        throw StateError('Ledger integrity check failed');
      }
    } finally {
      verify.close();
    }
  } catch (_) {
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final temporary = File(copy.path + suffix);
      if (temporary.existsSync()) temporary.deleteSync();
    }
    rethrow;
  } finally {
    original.close();
  }
  copy.renameSync(file.path);
}
