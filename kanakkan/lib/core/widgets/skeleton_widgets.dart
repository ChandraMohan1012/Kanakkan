import 'package:material_ui/material_ui.dart';

/// Animated pulsing placeholder block for skeleton loading screens.
class SkeletonBox extends StatefulWidget {
  final double? width;
  final double height;
  final double borderRadius;

  const SkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = 12,
  });

  @override
  State<SkeletonBox> createState() => _SkeletonBoxState();
}

class _SkeletonBoxState extends State<SkeletonBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final baseColor = scheme.surfaceContainerHighest;
    final highlightColor = scheme.surfaceContainerHigh;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: Color.lerp(baseColor, highlightColor, _controller.value),
            borderRadius: BorderRadius.circular(widget.borderRadius),
          ),
        );
      },
    );
  }
}

/// Skeleton placeholder matching the Home dashboard layout.
class HomeSkeletonScreen extends StatelessWidget {
  const HomeSkeletonScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SkeletonBox(width: 120, height: 20, borderRadius: 8),
            SizedBox(height: 6),
            SkeletonBox(width: 90, height: 12, borderRadius: 6),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: const [
          SkeletonBox(height: 120, borderRadius: 20),
          SizedBox(height: 12),
          SkeletonBox(height: 92, borderRadius: 16),
          SizedBox(height: 18),
          SkeletonBox(width: 110, height: 18, borderRadius: 6),
          SizedBox(height: 10),
          SkeletonBox(height: 68, borderRadius: 16),
          SizedBox(height: 8),
          SkeletonBox(height: 68, borderRadius: 16),
          SizedBox(height: 18),
          SkeletonBox(width: 130, height: 18, borderRadius: 6),
          SizedBox(height: 10),
          SkeletonBox(height: 68, borderRadius: 16),
          SizedBox(height: 8),
          SkeletonBox(height: 68, borderRadius: 16),
          SizedBox(height: 8),
          SkeletonBox(height: 68, borderRadius: 16),
        ],
      ),
    );
  }
}

/// Reusable skeleton list placeholder for transaction and ledger lists.
class ListSkeletonScreen extends StatelessWidget {
  final int itemCount;

  const ListSkeletonScreen({super.key, this.itemCount = 6});

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: itemCount,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, _) => const SkeletonBox(height: 70, borderRadius: 16),
    );
  }
}
