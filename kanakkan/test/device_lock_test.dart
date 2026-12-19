import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/device_lock.dart';

void main() {
  testWidgets('denial keeps ledger hidden, unlock and background relock', (
    tester,
  ) async {
    bool granted = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: DeviceLock(
          authenticate: () async => granted,
          child: const Text('Private ledger'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsNothing);
    granted = true;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Private ledger'), findsNothing);
    expect(find.text('Unlock'), findsOneWidget);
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
