import 'package:hugeicons/hugeicons.dart';
import 'package:material_ui/material_ui.dart';

class AppIcon extends StatelessWidget {
  const AppIcon(this.data, {super.key, this.size = 22, this.color});
  final List<List<dynamic>> data;
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) => HugeIcon(
    icon: data,
    size: size,
    color:
        color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface,
  );
}
