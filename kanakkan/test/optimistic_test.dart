import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/providers/optimistic.dart';

void main() {
  test('optimistic edits appear immediately and roll back independently', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final drafts = container.read(draftsProvider.notifier);
    final slow = Completer<void>();
    final ok = Completer<void>();
    var failures = 0;
    final a = drafts.save('profile', 'Test', () => slow.future, () => failures++);
    final b = drafts.save('upi', 'Bank', () => ok.future, () => failures++);
    expect(container.read(draftsProvider), {'profile': 'Test', 'upi': 'Bank'});
    slow.completeError(StateError('write failed'));
    expect(await a, isFalse);
    expect(container.read(draftsProvider), {'upi': 'Bank'});
    ok.complete();
    expect(await b, isTrue);
    expect(container.read(draftsProvider), isEmpty);
    expect(failures, 1);
  });
}
