import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/device_lock.dart';

void main() {
  testWidgets('denial keeps ledger hidden, unlock and background relock', (
    tester,
  ) async {
    var now = DateTime.utc(2026);
    var prompts = 0;
    bool granted = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: DeviceLock(
          now: () => now,
          authenticate: () async {
            prompts++;
            return granted;
          },
          child: const Text('Private ledger'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsNothing);
    granted = true;
    expect(find.text('Unlock'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsOneWidget);
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    now = now.add(const Duration(minutes: 1));
    change(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsOneWidget);
    expect(prompts, 2);

    change(AppLifecycleState.hidden);
    now = now.add(const Duration(seconds: 29));
    change(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsOneWidget);
    expect(prompts, 2);

    granted = false;
    change(AppLifecycleState.hidden);
    now = now.add(const Duration(seconds: 1));
    change(AppLifecycleState.paused);
    now = now.add(const Duration(seconds: 29));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(prompts, 3);
  });

  testWidgets('unlocks when system prompt leaves lifecycle inactive', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: DeviceLock(
          authenticate: () async {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            return true;
          },
          child: const Text('Private ledger'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsOneWidget);
  });
}
