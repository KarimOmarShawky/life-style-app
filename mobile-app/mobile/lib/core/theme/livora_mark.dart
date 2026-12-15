import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Livora signature mark: an open ring with a check rising out of it.
///
/// Drawn, not an image asset, so it recolors with the theme and stays
/// sharp at any size. The ring is the protected day; the check is the
/// finished task. In Data Ink colors the ring is primary blue and the
/// check is the burnt-orange accent.
class LivoraMark extends StatelessWidget {
  const LivoraMark({
    super.key,
    this.size = 72,
    this.ringColor,
    this.checkColor,
  });

  final double size;
  final Color? ringColor;
  final Color? checkColor;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size.square(size),
        painter: _LivoraMarkPainter(
          ringColor: ringColor ??
              (isDark ? const Color(0xFF8FC1E3) : AppTheme.primary),
          checkColor: checkColor ??
              (isDark ? const Color(0xFFE8853D) : AppTheme.accent),
        ),
      ),
    );
  }
}

class _LivoraMarkPainter extends CustomPainter {
  const _LivoraMarkPainter({required this.ringColor, required this.checkColor});

  final Color ringColor;
  final Color checkColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double stroke = size.shortestSide * 0.09;
    final Rect ringRect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: (size.shortestSide - stroke) / 2,
    );
    final Paint ringPaint = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    // Open ring: gap at the top-right where the check escapes.
    canvas.drawArc(ringRect, -math.pi * 0.15, math.pi * 1.72, false, ringPaint);

    final Paint checkPaint = Paint()
      ..color = checkColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke * 1.15
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final Path check = Path()
      ..moveTo(size.width * 0.30, size.height * 0.54)
      ..lineTo(size.width * 0.46, size.height * 0.70)
      ..lineTo(size.width * 0.78, size.height * 0.28);
    canvas.drawPath(check, checkPaint);
  }

  @override
  bool shouldRepaint(_LivoraMarkPainter oldDelegate) =>
      oldDelegate.ringColor != ringColor ||
      oldDelegate.checkColor != checkColor;
}
