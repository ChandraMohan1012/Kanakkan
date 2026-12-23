import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';

import '../../data/local/app_database.dart' show Category;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';

class ManageCategoriesScreen extends ConsumerWidget {
  const ManageCategoriesScreen({super.key});

  Future<void> _showAddCategoryDialog(
    BuildContext context,
    WidgetRef ref, [
    Category? original,
  ]) async {
    final nameCtrl = TextEditingController(text: original?.name);
    String bucket = original?.bucket ?? 'need';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(original == null ? 'New Category' : 'Edit Category'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (original != null)
                const Text(
                  "Changing type affects future entries only. Existing transaction amounts and types stay unchanged.",
                ),
              TextField(
                controller: nameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Category Name',
                  hintText: 'e.g., Bus Pass, Bonus, Pet Care',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: bucket,
                decoration: const InputDecoration(labelText: 'Type / Bucket'),
                items: const [
                  DropdownMenuItem(value: 'need', child: Text('Spend • Need')),
                  DropdownMenuItem(value: 'want', child: Text('Spend • Want')),
                  DropdownMenuItem(
                    value: 'saving',
                    child: Text('Spend • Saving'),
                  ),
                  DropdownMenuItem(value: 'income', child: Text('Income')),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => bucket = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(original == null ? 'Add' : 'Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty && context.mounted) {
      final name = nameCtrl.text.trim();
      await previewSave(
        context,
        ref,
        'category:$bucket:$name',
        name,
        () => original != null
            ? ref
                  .read(ledgerDaoProvider)
                  .changeCategory(original, name: name, bucket: bucket)
            : ref
                  .read(ledgerDaoProvider)
                  .addCategory(name: name, bucket: bucket),
      );
    }
    nameCtrl.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final categories = ref.watch(categoriesProvider).asData?.value ?? const [];

    final spendCats = categories.where((c) => c.bucket != 'income').toList();
    final incomeCats = categories.where((c) => c.bucket == 'income').toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Manage Categories')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const PendingRows('category:'),
          FilledButton.tonalIcon(
            onPressed: () => _showAddCategoryDialog(context, ref),
            icon: const AppIcon(HugeIcons.strokeRoundedAdd01),
            label: const Text('Add Custom Spend or Income Category'),
          ),
          const SizedBox(height: 20),
          Text(
            'Spend Categories (${spendCats.length})',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          ...spendCats.map(
            (cat) => Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                title: Text(cat.name),
                subtitle: Text(cat.bucket.toUpperCase()),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit',
                      icon: const AppIcon(HugeIcons.strokeRoundedPencilEdit01),
                      onPressed: () =>
                          _showAddCategoryDialog(context, ref, cat),
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      icon: const AppIcon(HugeIcons.strokeRoundedDelete02),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text('Delete ${cat.name}?'),
                            content: const Text(
                              'Existing transactions will be kept. Linked payee rules will lose this category.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Delete'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed == true && context.mounted) {
                          await previewSave(
                            context,
                            ref,
                            'category:${cat.id}',
                            cat.name,
                            () => ref
                                .read(ledgerDaoProvider)
                                .changeCategory(
                                  cat,
                                  name: cat.name,
                                  bucket: cat.bucket,
                                  remove: true,
                                ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Income Categories (${incomeCats.length})',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          ...incomeCats.map(
            (cat) => Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                title: Text(cat.name),
                subtitle: const Text('INCOME'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit',
                      icon: const AppIcon(HugeIcons.strokeRoundedPencilEdit01),
                      onPressed: () =>
                          _showAddCategoryDialog(context, ref, cat),
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      icon: const AppIcon(HugeIcons.strokeRoundedDelete02),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text('Delete ${cat.name}?'),
                            content: const Text(
                              'Existing transactions will be kept. Linked payee rules will lose this category.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Delete'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed == true && context.mounted) {
                          await previewSave(
                            context,
                            ref,
                            'category:${cat.id}',
                            cat.name,
                            () => ref
                                .read(ledgerDaoProvider)
                                .changeCategory(
                                  cat,
                                  name: cat.name,
                                  bucket: cat.bucket,
                                  remove: true,
                                ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
