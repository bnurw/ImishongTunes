import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Cover-tap character animation (Nur, 2026-12-26).
///
/// Tap the player cover -> animated character overlay; tap again -> cover.
/// Frames cycle one per beat (mouth + strum in the sprite), a musical note
/// spawns each beat from alternating positions, rises beyond the card bounds
/// and fades over two beats. Pausing the song stops the animation.
///
/// Beat source: the player exposes no BPM, so a steady 120 BPM beat is used
/// (frame per beat, downbeat = frame 0). If a real tempo source appears,
/// only [beatDuration] needs to change.
///
/// Asset: [assetPath] is a binary sprite sheet (4 horizontal panels). It is
/// deliberately NOT declared in pubspec yet: declaring a missing asset
/// breaks the build, and the text push route cannot carry binaries. Until
/// the binary is uploaded and the pubspec line added, [errorBuilder] shows
/// the normal cover, so the feature degrades gracefully.
class CoverCharacterAnimation extends StatefulWidget {
  const CoverCharacterAnimation({
    super.key,
    required this.isPlaying,
    required this.fallback,
    this.beatDuration = const Duration(milliseconds: 500),
  });

  final bool isPlaying;

  /// Shown when the sprite asset is missing/unreadable (normal cover).
  final Widget fallback;
  final Duration beatDuration;

  static const String assetPath =
      'assets/animations/cover_character_sheet.webp';
  static const int frameCount = 4;

  /// Frame shown on a given beat. Pure, for tests.
  static int frameForBeat(int beat) => beat % frameCount;

  /// Note spawn x-fraction for a beat: alternating positions. Pure.
  static double noteXForBeat(int beat) =>
      const [0.18, 0.82, 0.38, 0.62][beat % 4];

  @override
  State<CoverCharacterAnimation> createState() =>
      _CoverCharacterAnimationState();
}

class _Note {
  _Note(this.beat, this.x);
  final int beat;
  final double x;
}

class _CoverCharacterAnimationState extends State<CoverCharacterAnimation>
    with SingleTickerProviderStateMixin {
  Timer? _timer;
  int _beat = 0;
  final List<_Note> _notes = [];
  late final AnimationController _rise;

  @override
  void initState() {
    super.initState();
    _rise = AnimationController(
      vsync: this,
      duration: widget.beatDuration * 2,
    );
    if (widget.isPlaying) _start();
  }

  @override
  void didUpdateWidget(CoverCharacterAnimation old) {
    super.didUpdateWidget(old);
    if (widget.isPlaying && !old.isPlaying) _start();
    if (!widget.isPlaying && old.isPlaying) _stop();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(widget.beatDuration, (_) {
      if (!mounted) return;
      setState(() {
        _beat++;
        _notes
          ..add(_Note(_beat, CoverCharacterAnimation.noteXForBeat(_beat)))
          ..removeWhere((n) => _beat - n.beat >= 2);
      });
      _rise.forward(from: 0);
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _rise.stop();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _rise.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = CoverCharacterAnimation.frameForBeat(_beat);
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        return Stack(
          clipBehavior: Clip.none, // notes rise beyond the card
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Stack(
                  children: [
                    Positioned(
                      left: -frame * w,
                      top: 0,
                      width: w * CoverCharacterAnimation.frameCount,
                      height: h,
                      child: Image.asset(
                        CoverCharacterAnimation.assetPath,
                        fit: BoxFit.fill,
                        errorBuilder: (_, __, ___) => widget.fallback,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            for (final note in _notes)
              AnimatedBuilder(
                animation: _rise,
                builder: (context, _) {
                  final age =
                      ((_beat - note.beat) + _rise.value) / 2; // 0..1
                  final t = age.clamp(0.0, 1.0);
                  return Positioned(
                    left: note.x * w,
                    bottom: h * 0.25 + t * h * 0.95, // beyond top edge
                    child: Opacity(
                      opacity: math.max(0, 1 - t),
                      child: Text(
                        note.beat.isEven ? '♪' : '♫',
                        style: TextStyle(
                          fontSize: 22 + t * 10,
                          color: const Color(0xFFFF3B5C)
                              .withValues(alpha: 0.9),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}
