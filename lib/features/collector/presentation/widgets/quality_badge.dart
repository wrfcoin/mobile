import 'dart:math';

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Circular badge showing the average quality score of a station's readings, 0 to 100%.
class QualityBadge extends StatelessWidget {
  final double quality;
  final double size;

  const QualityBadge({super.key, required this.quality, this.size = 72});

  @override
  Widget build(BuildContext context) {
    final fraction = (quality / 100).clamp(0.0, 1.0);

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _QualityArcPainter(
          fraction: fraction,
          color: AppColors.primary,
          trackColor: Theme.of(context).colorScheme.surface,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${quality.toStringAsFixed(1)}%',
                style: TextStyle(
                  color: AppColors.primary,
                  fontSize: size * 0.2,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                'quality',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: size * 0.12,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QualityArcPainter extends CustomPainter {
  final double fraction;
  final Color color;
  final Color trackColor;

  _QualityArcPainter({
    required this.fraction,
    required this.color,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = size.width * 0.08;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - strokeWidth) / 2;

    // Track
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);

    // Progress arc
    final progressPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -pi / 2,
      2 * pi * fraction,
      false,
      progressPaint,
    );
  }

  @override
  bool shouldRepaint(_QualityArcPainter oldDelegate) =>
      fraction != oldDelegate.fraction || color != oldDelegate.color;
}
