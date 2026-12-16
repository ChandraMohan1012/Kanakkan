import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

class KanakkanSplashScreen extends StatefulWidget {
  final VoidCallback onAnimationComplete;

  const KanakkanSplashScreen({
    super.key,
    required this.onAnimationComplete,
  });

  @override
  State<KanakkanSplashScreen> createState() => _KanakkanSplashScreenState();
}

class _KanakkanSplashScreenState extends State<KanakkanSplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  static const Color _deepEmerald = Color(0xFF0A4F49);
  static const Color _darkerTeal = Color(0xFF062E2B);
  static const Color _darkCharcoal = Color(0xFF0F1413);

  late final Animation<double> _flyThroughAnim;
  late final Animation<double> _bgDimAnim;
  late final Animation<double> _iconScaleAnim;
  late final Animation<double> _lockupRevealAnim;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );

    // 1. 3D Daily Rupee & UPI Calculation Fly-Through (0% -> 58%)
    _flyThroughAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.58, curve: Curves.easeInOutSine),
    );

    // 2. Calculations softly settle into subtle ambient watermark (40% -> 65%)
    _bgDimAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.40, 0.65, curve: Curves.easeOut),
    );

    // 3. Flat 2D dark charcoal 'K' container pops into the center (42% -> 62%)
    _iconScaleAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.42, 0.62, curve: Curves.easeOutBack),
    );

    // 4. 'K' slides left & 'kanakkan' emerges cleanly beside it (64% -> 92%)
    _lockupRevealAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.64, 0.92, curve: Curves.easeInOutCubic),
    );

    _controller.forward().then((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (mounted) widget.onAnimationComplete();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _darkerTeal,
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final revealProgress = _lockupRevealAnim.value;
          final textReveal = ((revealProgress - 0.1) / 0.9).clamp(0.0, 1.0);

          return Container(
            width: double.infinity,
            height: double.infinity,
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.center,
                radius: 1.15,
                colors: [_deepEmerald, _darkerTeal],
              ),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Layer 1: 3D Camera Fly-Through Rupee & UPI Calculations
                Positioned.fill(
                  child: CustomPaint(
                    painter: _LedgerFlyThroughPainter(
                      flyProgress: _flyThroughAnim.value,
                      dimProgress: _bgDimAnim.value,
                    ),
                  ),
                ),

                // Layer 2: Auto-centered Flat 2D [K] + kanakkan Lockup
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Transform.scale(
                      scale: _iconScaleAnim.value.clamp(0.0, 1.12),
                      child: Opacity(
                        opacity: _iconScaleAnim.value.clamp(0.0, 1.0),
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: _darkCharcoal,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          padding: const EdgeInsets.all(15),
                          child: CustomPaint(
                            painter: _GeometricKPainter(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                    if (revealProgress > 0.01) ...[
                      SizedBox(width: 14 * revealProgress),
                      ClipRect(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: revealProgress,
                          child: Transform.translate(
                            offset: Offset(
                              lerpDouble(-24.0, 0.0, textReveal)!,
                              0,
                            ),
                            child: Opacity(
                              opacity: textReveal,
                              child: Text(
                                'kanakkan',
                                style: GoogleFonts.plusJakartaSans(
                                  color: Colors.white,
                                  fontSize: 32,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.8,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Simulates a 3D fly-through of everyday Kanakkan Rupee & UPI ledger calculations
class _LedgerFlyThroughPainter extends CustomPainter {
  final double flyProgress;
  final double dimProgress;

  _LedgerFlyThroughPainter({
    required this.flyProgress,
    required this.dimProgress,
  });

  static const List<_LedgerNode> _nodes = [
    _LedgerNode('x + y = ₹', -0.66, -0.60, 0.08, -0.05),
    _LedgerNode('₹ / day', 0.62, -0.56, 0.14, 0.04),
    _LedgerNode('UPI • ₹', -0.70, 0.40, 0.20, 0.04),
    _LedgerNode('∑ = 100%', 0.60, 0.52, 0.26, -0.04),
    _LedgerNode('√(x² + y²)', -0.38, -0.30, 0.32, 0.03),
    _LedgerNode('A = ½ bh', 0.42, -0.26, 0.38, -0.03),
    _LedgerNode('GPay -₹80', -0.44, 0.28, 0.44, -0.03),
    _LedgerNode('Lent +₹500', 0.46, 0.26, 0.50, 0.04),
    _LedgerNode('12 + 48', -0.24, -0.52, 0.56, 0.02),
    _LedgerNode('Saving ₹15,000', 0.28, 0.48, 0.62, -0.03),
    _LedgerNode('PhonePe -₹140', -0.76, -0.06, 0.68, -0.02),
    _LedgerNode('Balance ₹24,850', 0.74, 0.04, 0.74, 0.03),
    _LedgerNode('₹50,000 - ₹15,000', -0.18, 0.22, 0.18, -0.04),
    _LedgerNode('50 / 30 / 20', 0.20, -0.16, 0.24, 0.03),
    _LedgerNode('₹15,000 - ₹930', -0.52, 0.62, 0.30, 0.05),
    _LedgerNode('Safe/Day: ₹1,166', 0.50, -0.66, 0.36, -0.04),
    _LedgerNode('100 - 40 - 35', -0.80, 0.18, 0.42, -0.05),
    _LedgerNode('Salary ₹50,000', 0.78, -0.24, 0.48, 0.05),
    _LedgerNode('Need + Want', -0.14, -0.72, 0.54, 0.02),
    _LedgerNode('₹510 × 22d', 0.16, 0.68, 0.60, -0.03),
    _LedgerNode('₹ 2,450', -0.60, -0.34, 0.66, 0.04),
    _LedgerNode('Net = In - Out', 0.58, 0.36, 0.72, -0.02),
    _LedgerNode('₹120 + ₹45', -0.30, 0.64, 0.78, -0.05),
    _LedgerNode('1/12 + 1/48', 0.32, -0.44, 0.84, 0.03),
    _LedgerNode('₹300 + ₹13,409', -0.82, -0.40, 0.90, 0.04),
    _LedgerNode('UPI -₹250', 0.80, 0.24, 0.96, -0.04),
    _LedgerNode('₹60 ÷ 4 = ₹15', -0.48, -0.04, 0.46, 0.02),
    _LedgerNode('x = 100%', 0.48, 0.02, 0.58, -0.03),
    _LedgerNode('₹1,250 Cr.', 0.68, -0.42, 0.92, 0.05),
    _LedgerNode('y² = √y / (x+2)', -0.22, -0.16, 0.70, -0.05),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final double baseOpacity = lerpDouble(0.78, 0.10, dimProgress)!;

    for (final node in _nodes) {
      double z = (node.initialZ - flyProgress * 1.45) % 1.0;
      if (z < 0) z += 1.0;

      final double perspective = 0.28 / (z + 0.14);
      final double x = center.dx + node.nx * (size.width * 0.44) * perspective;
      final double y = center.dy + node.ny * (size.height * 0.44) * perspective;

      final double depthFade =
          (math.sin(z * math.pi)).clamp(0.0, 1.0) * baseOpacity;
      if (depthFade <= 0.01) continue;

      final textPainter = TextPainter(
        text: TextSpan(
          text: node.text,
          style: TextStyle(
            color: Colors.white.withValues(alpha: depthFade),
            fontSize: (14 * perspective).clamp(8.0, 44.0),
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(node.angle);
      textPainter.paint(
        canvas,
        Offset(-textPainter.width / 2, -textPainter.height / 2),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _LedgerFlyThroughPainter oldDelegate) =>
      oldDelegate.flyProgress != flyProgress ||
      oldDelegate.dimProgress != dimProgress;
}

class _LedgerNode {
  final String text;
  final double nx;
  final double ny;
  final double initialZ;
  final double angle;

  const _LedgerNode(this.text, this.nx, this.ny, this.initialZ, this.angle);
}

class _GeometricKPainter extends CustomPainter {
  final Color color;

  const _GeometricKPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final w = size.width;
    final h = size.height;
    final stroke = w * 0.24;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.08, 0, stroke, h),
        Radius.circular(stroke * 0.18),
      ),
      paint,
    );

    final upperArm = Path()
      ..moveTo(w * 0.36, h * 0.52)
      ..lineTo(w * 0.72, 0)
      ..lineTo(w * 0.96, 0)
      ..lineTo(w * 0.56, h * 0.54)
      ..close();
    canvas.drawPath(upperArm, paint);

    final lowerLeg = Path()
      ..moveTo(w * 0.44, h * 0.46)
      ..lineTo(w * 0.96, h)
      ..lineTo(w * 0.70, h)
      ..lineTo(w * 0.34, h * 0.58)
      ..close();
    canvas.drawPath(lowerLeg, paint);
  }

  @override
  bool shouldRepaint(covariant _GeometricKPainter oldDelegate) => false;
}
