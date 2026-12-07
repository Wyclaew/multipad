import 'dart:math';
import 'package:flutter/material.dart';

/// Purely visual celebration dialog triggered by 7 taps on `Yapımcı / WycDev`.
/// Contains zero text: renders a sleek vector cat icon (white in dark mode,
/// black in light mode) flanked by small hearts, surrounded by bursting hearts
/// and confetti particles. Tap anywhere to dismiss.
class EasterEggDialog extends StatefulWidget {
  const EasterEggDialog({super.key});

  /// Presents [EasterEggDialog] with a theme-aware barrier so a black cat in
  /// light mode and a white cat in dark mode both render with crisp contrast.
  static Future<void> show(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return showDialog<void>(
      context: context,
      barrierColor: isDark
          ? Colors.black.withValues(alpha: 0.72)
          : Colors.white.withValues(alpha: 0.84),
      builder: (_) => const EasterEggDialog(),
    );
  }

  @override
  State<EasterEggDialog> createState() => _EasterEggDialogState();
}

class _EasterEggDialogState extends State<EasterEggDialog>
    with TickerProviderStateMixin {
  late final AnimationController _burstController;
  late final AnimationController _pulseController;
  late final List<_BurstParticle> _particles;

  @override
  void initState() {
    super.initState();
    _burstController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    )..repeat();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);

    final rnd = Random(42);
    const palette = [
      Color(0xFFFF4D6D),
      Color(0xFFFF758F),
      Color(0xFFFFB703),
      Color(0xFF818CF8),
      Color(0xFF38BDF8),
      Color(0xFF34D399),
      Color(0xFFF472B6),
      Color(0xFFFB923C),
    ];

    _particles = List<_BurstParticle>.generate(72, (i) {
      final angle = (i / 72.0) * 2 * pi + (rnd.nextDouble() - 0.5) * 0.35;
      final isHeart = i % 3 == 0;
      return _BurstParticle(
        angle: angle,
        speed: 0.45 + rnd.nextDouble() * 0.85,
        size: isHeart ? (10 + rnd.nextDouble() * 10) : (6 + rnd.nextDouble() * 7),
        color: isHeart
            ? (i.isEven ? const Color(0xFFFF4D6D) : const Color(0xFFFF758F))
            : palette[rnd.nextInt(palette.length)],
        isHeart: isHeart,
        isCircle: !isHeart && i % 5 == 0,
        rotation: rnd.nextDouble() * 2 * pi,
        rotationSpeed: (rnd.nextDouble() - 0.5) * 6.0,
        phaseOffset: rnd.nextDouble() * 0.25,
      );
    });
  }

  @override
  void dispose() {
    _burstController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final catColor = isDark ? Colors.white : Colors.black;
    final eyeColor = isDark ? const Color(0xFF0F172A) : Colors.white;
    final glowColor = isDark
        ? Colors.white.withValues(alpha: 0.24)
        : Colors.white.withValues(alpha: 0.90);

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.zero,
      child: GestureDetector(
        key: const Key('easter_egg_dismiss_area'),
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).pop(),
        child: SizedBox.expand(
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Bursting hearts & confetti particles across full viewport
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _burstController,
                  builder: (_, __) => CustomPaint(
                    key: const Key('easter_egg_particles_paint'),
                    painter: _BurstParticlesPainter(
                      particles: _particles,
                      progress: _burstController.value,
                    ),
                  ),
                ),
              ),

              // Center vector cat flanked by small pulsing hearts
              AnimatedBuilder(
                animation: _pulseController,
                builder: (_, __) {
                  final heartScale = 0.92 + (_pulseController.value * 0.22);
                  final catScale = 0.97 + (_pulseController.value * 0.06);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Transform.scale(
                        scale: heartScale,
                        child: const Icon(
                          Icons.favorite_rounded,
                          key: Key('easter_egg_left_heart'),
                          color: Color(0xFFFF4D6D),
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Transform.scale(
                        scale: catScale,
                        child: Container(
                          width: 120,
                          height: 120,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: glowColor,
                                blurRadius: isDark ? 28 : 34,
                                spreadRadius: isDark ? 4 : 12,
                              ),
                            ],
                          ),
                          child: CustomPaint(
                            key: const Key('easter_egg_cat_paint'),
                            size: const Size(120, 120),
                            painter: CatVectorPainter(
                              catColor: catColor,
                              eyeColor: eyeColor,
                              isDarkMode: isDark,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Transform.scale(
                        scale: heartScale,
                        child: const Icon(
                          Icons.favorite_rounded,
                          key: Key('easter_egg_right_heart'),
                          color: Color(0xFFFF4D6D),
                          size: 26,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sleek geometric vector cat icon painted directly on [Canvas].
class CatVectorPainter extends CustomPainter {
  final Color catColor;
  final Color eyeColor;
  final bool isDarkMode;

  const CatVectorPainter({
    required this.catColor,
    required this.eyeColor,
    this.isDarkMode = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fillPaint = Paint()
      ..color = catColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // Ears + rounded head silhouette as a unified sleek path
    final headPath = Path()
      // Left ear outer edge starting from left temple
      ..moveTo(w * 0.20, h * 0.44)
      ..lineTo(w * 0.16, h * 0.16)
      ..quadraticBezierTo(w * 0.17, h * 0.10, w * 0.23, h * 0.13)
      ..lineTo(w * 0.40, h * 0.27)
      // Forehead bridge
      ..quadraticBezierTo(w * 0.50, h * 0.24, w * 0.60, h * 0.27)
      // Right ear
      ..lineTo(w * 0.77, h * 0.13)
      ..quadraticBezierTo(w * 0.83, h * 0.10, w * 0.84, h * 0.16)
      ..lineTo(w * 0.80, h * 0.44)
      // Right cheek & chin
      ..cubicTo(w * 0.88, h * 0.60, w * 0.82, h * 0.84, w * 0.50, h * 0.86)
      // Left cheek back to left temple
      ..cubicTo(w * 0.18, h * 0.84, w * 0.12, h * 0.60, w * 0.20, h * 0.44)
      ..close();

    canvas.drawPath(headPath, fillPaint);

    // Subtle pink inner ears
    final innerEarPaint = Paint()
      ..color = const Color(0xFFFF758F).withValues(alpha: 0.72)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final leftInnerEar = Path()
      ..moveTo(w * 0.22, h * 0.36)
      ..lineTo(w * 0.21, h * 0.20)
      ..lineTo(w * 0.34, h * 0.30)
      ..close();
    canvas.drawPath(leftInnerEar, innerEarPaint);

    final rightInnerEar = Path()
      ..moveTo(w * 0.78, h * 0.36)
      ..lineTo(w * 0.79, h * 0.20)
      ..lineTo(w * 0.66, h * 0.30)
      ..close();
    canvas.drawPath(rightInnerEar, innerEarPaint);

    // Expressive eyes
    final eyePaint = Paint()
      ..color = eyeColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(w * 0.37, h * 0.53),
        width: w * 0.11,
        height: h * 0.13,
      ),
      eyePaint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(w * 0.63, h * 0.53),
        width: w * 0.11,
        height: h * 0.13,
      ),
      eyePaint,
    );

    // Pupils & eye catchlight glints adapted cleanly for light vs dark mode
    if (isDarkMode) {
      // Dark eyes on white cat -> crisp white upper-left catchlight glints
      final glintPaint = Paint()
        ..color = catColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawCircle(Offset(w * 0.352, h * 0.505), w * 0.022, glintPaint);
      canvas.drawCircle(Offset(w * 0.612, h * 0.505), w * 0.022, glintPaint);
    } else {
      // White eyes on black cat -> centered dark pupils + tiny white catchlights
      final pupilPaint = Paint()
        ..color = catColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawCircle(Offset(w * 0.37, h * 0.535), w * 0.032, pupilPaint);
      canvas.drawCircle(Offset(w * 0.63, h * 0.535), w * 0.032, pupilPaint);

      final sparkPaint = Paint()
        ..color = eyeColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawCircle(Offset(w * 0.358, h * 0.518), w * 0.011, sparkPaint);
      canvas.drawCircle(Offset(w * 0.618, h * 0.518), w * 0.011, sparkPaint);
    }

    // Cute tiny triangular nose
    final nosePaint = Paint()
      ..color = const Color(0xFFFF758F)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final nosePath = Path()
      ..moveTo(w * 0.465, h * 0.62)
      ..lineTo(w * 0.535, h * 0.62)
      ..lineTo(w * 0.50, h * 0.665)
      ..close();
    canvas.drawPath(nosePath, nosePaint);

    // Delicate smile curve
    final mouthPaint = Paint()
      ..color = eyeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.024
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    final mouthPath = Path()
      ..moveTo(w * 0.43, h * 0.70)
      ..quadraticBezierTo(w * 0.465, h * 0.74, w * 0.50, h * 0.69)
      ..quadraticBezierTo(w * 0.535, h * 0.74, w * 0.57, h * 0.70);
    canvas.drawPath(mouthPath, mouthPaint);

    // Sleek whiskers extending outside cheeks
    final whiskerPaint = Paint()
      ..color = catColor.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.020
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    // Left whiskers
    canvas.drawLine(Offset(w * 0.19, h * 0.60), Offset(w * 0.05, h * 0.57), whiskerPaint);
    canvas.drawLine(Offset(w * 0.18, h * 0.66), Offset(w * 0.04, h * 0.67), whiskerPaint);
    // Right whiskers
    canvas.drawLine(Offset(w * 0.81, h * 0.60), Offset(w * 0.95, h * 0.57), whiskerPaint);
    canvas.drawLine(Offset(w * 0.82, h * 0.66), Offset(w * 0.96, h * 0.67), whiskerPaint);
  }

  @override
  bool shouldRepaint(covariant CatVectorPainter oldDelegate) =>
      oldDelegate.catColor != catColor ||
      oldDelegate.eyeColor != eyeColor ||
      oldDelegate.isDarkMode != isDarkMode;
}

class _BurstParticle {
  final double angle;
  final double speed;
  final double size;
  final Color color;
  final bool isHeart;
  final bool isCircle;
  final double rotation;
  final double rotationSpeed;
  final double phaseOffset;

  const _BurstParticle({
    required this.angle,
    required this.speed,
    required this.size,
    required this.color,
    required this.isHeart,
    required this.isCircle,
    required this.rotation,
    required this.rotationSpeed,
    required this.phaseOffset,
  });
}

class _BurstParticlesPainter extends CustomPainter {
  final List<_BurstParticle> particles;
  final double progress;

  const _BurstParticlesPainter({
    required this.particles,
    required this.progress,
  });

  void _drawHeart(Canvas canvas, double size, Paint paint) {
    final s = size * 0.5;
    final path = Path()
      ..moveTo(0, s * 0.35)
      ..cubicTo(-s * 1.1, -s * 0.45, -s * 0.65, -s * 1.2, 0, -s * 0.45)
      ..cubicTo(s * 0.65, -s * 1.2, s * 1.1, -s * 0.45, 0, s * 0.35)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = min(min(size.width, size.height) * 0.44, 240.0);

    for (final p in particles) {
      final t = (progress + p.phaseOffset) % 1.0;
      // Fast radial pop-out with smooth ease-out deceleration
      final eased = 1.0 - pow(1.0 - t, 2.4).toDouble();
      final distance = 36.0 + maxRadius * p.speed * eased;
      final gravityY = 32.0 * t * t;

      final x = center.dx + cos(p.angle) * distance;
      final y = center.dy + sin(p.angle) * distance + gravityY;

      final alpha = t < 0.12
          ? (t / 0.12)
          : (t > 0.72 ? (1.0 - (t - 0.72) / 0.28) : 1.0);
      final clampedAlpha = alpha.clamp(0.0, 1.0);

      final paint = Paint()
        ..color = p.color.withValues(alpha: clampedAlpha)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;

      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.rotation + p.rotationSpeed * t);

      if (p.isHeart) {
        _drawHeart(canvas, p.size, paint);
      } else if (p.isCircle) {
        canvas.drawCircle(Offset.zero, p.size * 0.42, paint);
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: p.size,
              height: p.size * 0.55,
            ),
            const Radius.circular(2),
          ),
          paint,
        );
      }

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _BurstParticlesPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
