import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/remote/diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('timeline is bounded and exports only app frames and labels', () {
    Diagnostics.tab('spends');
    Diagnostics.sheet('edit_transaction');
    for (var i = 0; i < 24; i++) {
      Diagnostics.action('change_account');
    }
    Diagnostics.action('save_entry');
    Diagnostics.action('₹123.45');
    final event = Diagnostics.snapshot('edit_entry', 'test', 'StateError',
        StackTrace.fromString('#0      LedgerDao.update (package:kanakkan/data/dao.dart:42:7)\n'
            '#1      secret (file:///private/email:9:1)'));
    expect(event['screen'], 'edit_transaction');
    expect(event['frames'], ['LedgerDao.update (data/dao.dart:42:7)']);
    expect(event['actions'], hasLength(20));
    expect(jsonEncode(event), isNot(contains('private')));
    expect(jsonEncode(event), isNot(contains('123.45')));
    Diagnostics.sheet(null);
    expect(Diagnostics.snapshot('sync', 'test', 'Error', null)['screen'], 'spends');
  });
}
