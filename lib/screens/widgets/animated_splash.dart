import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Coral Arcs splash: thin white arcs rotate, alternating directions.
class AnimatedSplash extends StatefulWidget {
  final Widget child;
  const AnimatedSplash({super.key, required this.child});
  @override
  State<AnimatedSplash> createState() => _AnimatedSplashState();
}

class _AnimatedSplashState extends State<AnimatedSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat();
  bool _show = true;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _show = false);
    });
  }

  @override
  void dispose() { _c.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    if (!_show) return widget.child;
    return Material(
      color: const Color(0xFFFF3B5C),
      child: Center(
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, __) => CustomPaint(
            size: const Size(180, 180),
            painter: _ArcsPainter(_c.value),
          ),
        ),
      ),
    );
  }
}

class _ArcsPainter extends CustomPainter {
  final double t;
  _ArcsPainter(this.t);
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final bg = Paint()..color = const Color(0xFFFF3B5C);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Offset.zero & size, const Radius.circular(40)), bg);
    final radii = [0.16, 0.28, 0.40];
    for (var i = 0; i < radii.length; i++) {
      final direction = i.isEven ? 1 : -1; // alternate rotation
      final start = direction * t * 2 * math.pi + i * 0.9;
      final paint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * 0.075
        ..strokeCap = StrokeCap.butt;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: size.width * radii[i]),
        start, math.pi * 1.25, false, paint);
    }
  }
  @override
  bool shouldRepaint(_ArcsPainter old) => old.t != t;
}
