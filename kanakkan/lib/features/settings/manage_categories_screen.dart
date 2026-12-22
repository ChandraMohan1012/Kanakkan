import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/ledger_providers.dart';
import '../../providers/optimistic.dart';

class ManageCategoriesScreen extends ConsumerWidget {
  const ManageCategoriesScreen({super.key});

  Future<void> _showAddCategoryDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final nameCtrl = TextEditingController();
    String bucket = 'need';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('New Category'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty && context.mounted) {
      final name = nameCtrl.text.trim();
      await previewSave(context, ref, 'category:$bucket:$name', name,
          () => ref.read(ledgerDaoProvider).addCategory(
            name: nameCtrl.text.trim(),
            bucket: bucket,
          ));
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
      appBar: AppBar(
        title: const Text('Manage Categories'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const PendingRows('category:'),
          FilledButton.tonalIcon(
            onPressed: () => _showAddCategoryDialog(context, ref),
            icon: const Icon(Icons.add_rounded),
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
                trailing: cat.isSystem
                    ? const Icon(Icons.lock_outline_rounded, size: 18)
                    : IconButton(
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () => ref
                            .read(ledgerDaoProvider)
                            .deleteCategory(cat.id),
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
                trailing: cat.isSystem
                    ? const Icon(Icons.lock_outline_rounded, size: 18)
                    : IconButton(
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () => ref
                            .read(ledgerDaoProvider)
                            .deleteCategory(cat.id),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
