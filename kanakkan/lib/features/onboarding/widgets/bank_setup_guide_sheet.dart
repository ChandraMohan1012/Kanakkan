import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/bank_catalog.dart';

/// Opens a modal bottom sheet displaying bank-specific SMS, Email, and UPI
/// capture instructions for [bank].
Future<void> showBankSetupGuideSheet(BuildContext context, BankProfile bank) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => _BankSetupGuideSheet(bank: bank),
  );
}

class _BankSetupGuideSheet extends StatelessWidget {
  const _BankSetupGuideSheet({required this.bank});

  final BankProfile bank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scrollController) {
        return ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: AppIcon(
                    HugeIcons.strokeRoundedBank,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bank.displayName,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Alert & Auto-Capture Setup',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(
                  alpha: 0.4,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                bank.captureSummary,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (bank.smsSenders.isNotEmpty || bank.emailDomains.isNotEmpty) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final sender in bank.smsSenders)
                    Chip(
                      avatar: const AppIcon(
                        HugeIcons.strokeRoundedBubbleChat,
                        size: 16,
                      ),
                      label: Text('SMS: $sender'),
                      visualDensity: VisualDensity.compact,
                    ),
                  for (final domain in bank.emailDomains)
                    Chip(
                      avatar: const AppIcon(
                        HugeIcons.strokeRoundedMail01,
                        size: 16,
                      ),
                      label: Text(domain),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            _StepSection(
              icon: HugeIcons.strokeRoundedBubbleChat,
              title: '1. Enable Instant SMS Alerts',
              steps: bank.smsSetupSteps,
            ),
            const SizedBox(height: 16),
            _StepSection(
              icon: HugeIcons.strokeRoundedMailCheck,
              title: '2. Enable Email Alerts (Gmail Sync)',
              steps: bank.emailSetupSteps,
            ),
            const SizedBox(height: 16),
            const _StepSection(
              icon: HugeIcons.strokeRoundedNotification02,
              title: '3. UPI Notification Backup',
              steps: [
                'Keep Notification Listener enabled for GPay, PhonePe, Paytm, or CRED in Settings → Auto-Tracking.',
                'If both SMS and UPI/Email alerts arrive for the same payment, Kanakkan deduplicates them automatically.',
              ],
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Got it'),
            ),
          ],
        );
      },
    );
  }
}

class _StepSection extends StatelessWidget {
  const _StepSection({
    required this.icon,
    required this.title,
    required this.steps,
  });

  final List<List<dynamic>> icon;
  final String title;
  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AppIcon(icon, size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${i + 1}. ',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
                Expanded(
                  child: Text(steps[i], style: theme.textTheme.bodyMedium),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
