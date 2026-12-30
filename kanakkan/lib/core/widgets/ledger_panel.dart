import 'package:material_ui/material_ui.dart';

/// Shared balance and savings panel. All text remains live and scalable.
class LedgerPanel extends StatelessWidget {
  const LedgerPanel({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final warm = c.primary.r > c.primary.g;
    final dark = c.brightness == Brightness.dark;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: warm
              ? (dark
                    ? const [Color(0xff503520), Color(0xff2d211b)]
                    : const [Color(0xfffff1e3), Color(0xffffdbad)])
              : (dark
                    ? const [Color(0xff115c56), Color(0xff063933)]
                    : const [Color(0xff00867a), Color(0xff00584f)]),
        ),
      ),
      child: CustomPaint(
        painter: _Contour(warm ? c.onPrimaryContainer : c.secondary),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.titleSmall!.copyWith(
              fontWeight: FontWeight.w700,
              color: warm ? c.onSurface : Colors.white,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _Contour extends CustomPainter {
  const _Contour(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color.withValues(alpha: .54)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85;
    canvas.translate(size.width, 0);
    canvas.scale(size.width / 385, size.height / 190);
    for (var i = 0; i < 6; i++) {
      final n = i * 15.0;
      canvas.drawPath(
        Path()
          ..moveTo(-95 + n, -18)
          ..cubicTo(
            -145 + n,
            92 - n * .5,
            -72 + n,
            53 - n * .75,
            -36 + n,
            90 - n,
          )
          ..quadraticBezierTo(-18 + n, 104 - n, 18, 144 - n),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_Contour old) => color != old.color;
}
