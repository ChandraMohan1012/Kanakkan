import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/data/remote/feature_usage_tracker.dart';

void main() {
  test('persists atomically across restarts and isolates users', () async {
    final tempDir = await Directory.systemTemp.createTemp('kanakkan_usage_');
    addTearDown(() => tempDir.delete(recursive: true));

    final tracker1 = FeatureUsageTracker.forTest(dirProvider: () async => tempDir);
    // Unauthenticated taps are ignored
    await tracker1.record('home', nowOverride: DateTime(2026, 12, 18, 23, 55));
    expect(await tracker1.drainPendingAsync(userId: 'user_a'), isEmpty);

    // Concurrent recording for user_a and user_b
    await Future.wait([
      tracker1.record('home', userId: 'user_a', nowOverride: DateTime(2026, 12, 18, 23, 55)),
      tracker1.record('home', userId: 'user_a', nowOverride: DateTime(2026, 12, 18, 23, 59)),
      tracker1.record('spends', userId: 'user_b', nowOverride: DateTime(2026, 12, 18, 23, 55)),
    ]);

    // Simulated app restart (new instance reading same directory)
    final tracker2 = FeatureUsageTracker.forTest(dirProvider: () async => tempDir);
    final drainedA = await tracker2.drainPendingAsync(userId: 'user_a');
    expect(drainedA.length, 1);
    expect(drainedA.single.localDate, '2026-12-18');
    expect(drainedA.single.featureName, 'home');
    expect(drainedA.single.delta, 2);

    // user_b counts remain intact and isolated
    final drainedB = await tracker2.drainPendingAsync(userId: 'user_b');
    expect(drainedB.length, 1);
    expect(drainedB.single.featureName, 'spends');
    expect(drainedB.single.delta, 1);

    // Restore on failed upload survives restart
    await tracker2.restorePendingAsync(drainedA, userId: 'user_a');
    final tracker3 = FeatureUsageTracker.forTest(dirProvider: () async => tempDir);
    final reDrainedA = await tracker3.drainPendingAsync(userId: 'user_a');
    expect(reDrainedA.single.delta, 2);
  });
}
