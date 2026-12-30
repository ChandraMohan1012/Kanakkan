import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakkan/core/constants/bank_catalog.dart';
import 'package:kanakkan/features/onboarding/widgets/bank_setup_guide_sheet.dart';

void main() {
  group('BankCatalog', () {
    test('matches popular Indian banks by name and alias', () {
      expect(BankCatalog.findByName('Canara Bank')?.id, 'canara');
      expect(BankCatalog.findByName('CANBNK')?.id, 'canara');
      expect(BankCatalog.findByName('hdfc')?.id, 'hdfc');
      expect(BankCatalog.findByName('State Bank of India')?.id, 'sbi');
      expect(BankCatalog.findByName('Jupiter')?.id, 'federal');
      expect(BankCatalog.findByName('Unknown Local Coop'), isNull);
    });

    test('every supported bank provides SMS and email setup steps', () {
      for (final bank in BankCatalog.supportedBanks) {
        expect(bank.shortName, isNotEmpty);
        expect(bank.smsSenders, isNotEmpty);
        expect(bank.emailDomains, isNotEmpty);
        expect(bank.smsSetupSteps, isNotEmpty);
        expect(bank.emailSetupSteps, isNotEmpty);
      }
    });
  });

  testWidgets('BankSetupGuideSheet renders bank-specific SMS and email steps',
      (tester) async {
    final hdfc = BankCatalog.findByName('HDFC')!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showBankSetupGuideSheet(context, hdfc),
              child: const Text('Open Guide'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Guide'));
    await tester.pumpAndSettle();

    expect(find.text('HDFC Bank'), findsOneWidget);
    expect(find.text('1. Enable Instant SMS Alerts'), findsOneWidget);
    expect(find.text('SMS: HDFCBK'), findsOneWidget);
    expect(find.text('hdfcbank.net'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('2. Enable Email Alerts (Gmail Sync)'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2. Enable Email Alerts (Gmail Sync)'), findsOneWidget);
  });
}
