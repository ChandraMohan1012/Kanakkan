import 'dart:io';
import 'package:drift/native.dart';
import 'package:kanakkan/data/local/app_database.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:kanakkan/data/local/ledger_encryption.dart';

void main() {
  test('Drift creates and reopens a keyed database on its worker', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/fresh.db');
    for (var i = 0; i < 2; i++) {
      final db = AppDatabase(NativeDatabase.createInBackground(file,
          setup: (db) => unlockLedger(db, 'ab' * 32)));
      try {
        await db.select(db.accounts).get();
      } finally {
        await db.close();
      }
      expect(String.fromCharCodes(file.readAsBytesSync().take(6)), isNot('SQLite'));
    }
  });
  test(
    'encrypts an existing ledger, preserves rows and rejects wrong keys',
    () {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/ledger.db');
      final db = sqlite3.open(file.path);
      db.execute('PRAGMA journal_mode=WAL');
      db.execute(
        "CREATE TABLE ledger(name TEXT); INSERT INTO ledger VALUES ('private_payee')",
      );
      db.userVersion = 4;
      db.close();
      final key = 'ab' * 32;
      encryptLegacyLedger(file, key);
      encryptLegacyLedger(file, key);
      expect(
        String.fromCharCodes(file.readAsBytesSync()),
        isNot(contains('private_payee')),
      );
      final wrong = sqlite3.open(file.path);
      expect(() => unlockLedger(wrong, 'cc' * 32), throwsStateError);
      wrong.close();
      final restored = sqlite3.open(file.path);
      unlockLedger(restored, key);
      expect(restored.userVersion, 4);
      expect(
        restored.select('SELECT name FROM ledger').single['name'],
        'private_payee',
      );
      restored.close();
    },
  );
}
