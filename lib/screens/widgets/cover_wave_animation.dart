import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Cover-tap sound-wave animation (Nur, 2026-12-26).
///
/// Third tap state: cover -> character -> this wave -> cover.
/// White vertical rounded bars of varying heights on a black card,
/// pulsing in rhythm (same steady 120 BPM beat as the character
/// animation; the player exposes no BPM/tempo source). Pausing the
/// song freezes the bars. Pure drawing, no asset needed.
class CoverWaveAnimation extends StatefulWidget {
  const CoverWaveAnimation({
    super.key,
    required this.isPlaying,
    this.beatDuration = const Duration(milliseconds: 500),
  });

  final bool isPlaying;
  final Duration beatDuration;

  /// Base height of each bar as a fraction of the card height,
  /// matching Nur's reference (tall, medium, short, tallest, small,
  /// medium).
  static const List<double> baseHeights = [0.55, 0.45, 0.30, 0.65, 0.22, 0.45];

  static int get barCount => baseHeights.length;

  /// Height fraction of [bar] at beat phase [phase] (0..1 within one
  /// beat). Each bar pulses with its own phase offset so the wave
  /// travels across the bars instead of all bars moving together.
  /// Pure, for tests. Always within (0, 1).
  static double heightFor(int bar, double phase) {
    final base = baseHeights[bar % barCount];
    final pulse =
        0.78 + 0.34 * math.sin(2 * math.pi * (phase + bar * 0.16));
    return (base * pulse).clamp(0.08, 0.92);
  }

  @override
  State<CoverWaveAnimation> createState() => _CoverWaveAnimationState();
}

class _CoverWaveAnimationState extends State<CoverWaveAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat;

  @override
  void initState() {
    super.initState();
    _beat = AnimationController(vsync: this, duration: widget.beatDuration);
    if (widget.isPlaying) _beat.repeat();
  }

  @override
  void didUpdateWidget(CoverWaveAnimation old) {
    super.didUpdateWidget(old);
    if (widget.isPlaying && !_beat.isAnimating) _beat.repeat();
    if (!widget.isPlaying && _beat.isAnimating) _beat.stop();
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        color: Colors.black,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            final barWidth = w * 0.055;
            return AnimatedBuilder(
              animation: _beat,
              builder: (context, _) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (var i = 0; i < CoverWaveAnimation.barCount; i++)
                    Container(
                      width: barWidth,
                      height:
                          h * CoverWaveAnimation.heightFor(i, _beat.value),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(barWidth),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
