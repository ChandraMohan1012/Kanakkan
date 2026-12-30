import 'package:hugeicons/hugeicons.dart';
import 'package:kanakkan/core/widgets/app_icon.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/local/app_database.dart' show Category;

class CategoryGridSelector extends StatelessWidget {
  final List<Category> categories;
  final String? selectedCategoryId;
  final ValueChanged<String?> onSelected;

  const CategoryGridSelector({
    super.key,
    required this.categories,
    required this.selectedCategoryId,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) {
      return const SizedBox.shrink();
    }

    const columns = 3;
    const spacing = 8.0;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final cellWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        final rows = <Widget>[];

        for (var i = 0; i < categories.length; i += columns) {
          final rowItems = categories.skip(i).take(columns).toList();
          if (rows.isNotEmpty) {
            rows.add(const SizedBox(height: spacing));
          }
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < rowItems.length; j++) ...[
                    if (j > 0) const SizedBox(width: spacing),
                    SizedBox(
                      width: cellWidth,
                      child: _CategoryGridTile(
                        category: rowItems[j],
                        selected: rowItems[j].id == selectedCategoryId,
                        colors: colors,
                        textTheme: theme.textTheme,
                        onTap: () {
                          final cat = rowItems[j];
                          onSelected(
                            cat.id == selectedCategoryId ? null : cat.id,
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        );
      },
    );
  }
}

class _CategoryGridTile extends StatelessWidget {
  final Category category;
  final bool selected;
  final ColorScheme colors;
  final TextTheme textTheme;
  final VoidCallback onTap;

  const _CategoryGridTile({
    required this.category,
    required this.selected,
    required this.colors,
    required this.textTheme,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bgColor = selected
        ? colors.secondaryContainer
        : colors.surfaceContainerLow;
    final borderColor = selected ? colors.primary : colors.outlineVariant;
    final fgColor = selected
        ? colors.onSecondaryContainer
        : colors.onSurface;

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 16,
                child: selected
                    ? AppIcon(
                        HugeIcons.strokeRoundedTick02,
                        size: 14,
                        color: colors.primary,
                      )
                    : null,
              ),
              Expanded(
                child: Text(
                  category.name,
                  textAlign: TextAlign.center,
                  softWrap: true,
                  style: textTheme.labelMedium?.copyWith(
                    color: fgColor,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    height: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}
