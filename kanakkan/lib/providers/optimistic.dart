import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// UI-only drafts. A pending amount never reaches the sync or analytics providers.
final draftsProvider = NotifierProvider<Drafts, Map<String, String>>(
  Drafts.new,
);

class Drafts extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  Future<bool> save(
    String key,
    String value,
    Future<void> Function() persist,
    void Function() failed,
  ) async {
    if (state.containsKey(key)) {
      failed();
      return false;
    }
    state = {...state, key: value};
    try {
      await persist();
      return true;
    } catch (_) {
      if (ref.mounted) failed();
      return false;
    } finally {
      if (ref.mounted) state = {...state}..remove(key);
    }
  }
}

Future<bool> previewSave(
  BuildContext context,
  WidgetRef ref,
  String key,
  String value,
  Future<void> Function() persist,
) {
  final messenger = ScaffoldMessenger.of(context);
  return ref.read(draftsProvider.notifier).save(key, value, persist, () {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Could not save changes. Previous values restored. Please retry.',
          ),
        ),
      );
    }
  });
}

class PendingRows extends ConsumerWidget {
  const PendingRows(this.prefix, {super.key});
  final String prefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref
        .watch(draftsProvider)
        .entries
        .where((e) => e.key.startsWith(prefix));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in rows)
          ListTile(
            leading: const AppIcon(HugeIcons.strokeRoundedClock01),
            title: Text(row.value),
            subtitle: const Text('Saving…'),
          ),
      ],
    );
  }
}
