import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

/// Cover-tap sound-wave animation (Nur, 2026-12-26).
///
/// Third tap state: cover -> character -> this wave -> cover.
/// Background is Nur's reference split layout (Modern Art Gallery):
/// dark panel left, light panel right, cover image centred over the
/// split (built by the player screen, page blurred aura unchanged).
/// The bars are crystal / glass type: translucent, white edge
/// highlight, soft glow, in the secondary colour derived from the
/// cover palette, jumping in the centred cover's area, a bit bigger
/// than the image. Heights pulse in
/// rhythm (same steady 120 BPM beat as the character animation; the
/// player exposes no BPM/tempo source). Pausing freezes the bars.
class CoverWaveAnimation extends StatefulWidget {
  const CoverWaveAnimation({
    super.key,
    required this.isPlaying,
    this.coverImageUrl,
    this.beatDuration = const Duration(milliseconds: 500),
  });

  final bool isPlaying;

  /// Cover artwork URL the secondary colour is derived from.
  /// Null/empty/unreadable -> coral fallback, bars still animate.
  final String? coverImageUrl;
  final Duration beatDuration;

  static const Color fallbackColor = Color(0xFFFF3B5C);

  /// Reference split layout (Nur, 2026-12-26): dark panel takes the
  /// left [splitDarkFraction] of the card, light panel the rest,
  /// cover image centred over the join. Pure constants, for tests.
  static const double splitDarkFraction = 0.38;
  static const Color splitDarkColor = Color(0xFF0A0A0A);
  static const Color splitLightColor = Color(0xFFF5F5F5);

  /// Cover inset as a fraction of card width/height in split modes,
  /// so dark and light panels both stay visible around it.
  static const double splitCoverInsetX = 0.24;
  static const double splitCoverInsetY = 0.12;

  /// Wave area (Nur, 2026-12-26): same place as the centred cover
  /// image, a bit bigger than the image area — insets smaller than
  /// the cover's by 5% of the card on every side, so bars jump over
  /// the cover and spill slightly past its edges, never across the
  /// whole split card.
  static const double splitWaveInsetX = splitCoverInsetX - 0.05;
  static const double splitWaveInsetY = splitCoverInsetY - 0.05;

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

  /// Crystal tint from a palette colour: lightened toward white so
  /// the translucent bar reads as glass over the cover, never muddy.
  /// Pure, for tests.
  static Color crystalColor(Color base) =>
      Color.lerp(base, Colors.white, 0.35) ?? base;

  @override
  State<CoverWaveAnimation> createState() => _CoverWaveAnimationState();
}

class _CoverWaveAnimationState extends State<CoverWaveAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat;
  Color _secondary = CoverWaveAnimation.fallbackColor;
  String? _paletteUrl;

  @override
  void initState() {
    super.initState();
    _beat = AnimationController(vsync: this, duration: widget.beatDuration);
    if (widget.isPlaying) _beat.repeat();
    _resolvePalette();
  }

  @override
  void didUpdateWidget(CoverWaveAnimation old) {
    super.didUpdateWidget(old);
    if (widget.isPlaying && !_beat.isAnimating) _beat.repeat();
    if (!widget.isPlaying && _beat.isAnimating) _beat.stop();
    if (widget.coverImageUrl != old.coverImageUrl) _resolvePalette();
  }

  /// Secondary colour from the cover palette: vibrant first (the
  /// accent, not the dominant background colour), then light vibrant,
  /// muted, dominant. Failure keeps the coral fallback.
  Future<void> _resolvePalette() async {
    final url = widget.coverImageUrl;
    _paletteUrl = url;
    if (url == null || url.isEmpty) return;
    try {
      final palette = await PaletteGenerator.fromImageProvider(
        CachedNetworkImageProvider(url),
        maximumColorCount: 12,
        size: const Size(120, 120),
      ).timeout(const Duration(seconds: 4));
      if (!mounted || _paletteUrl != url) return;
      final picked = palette.vibrantColor?.color ??
          palette.lightVibrantColor?.color ??
          palette.mutedColor?.color ??
          palette.dominantColor?.color;
      if (picked != null) {
        setState(() => _secondary = CoverWaveAnimation.crystalColor(picked));
      }
    } catch (_) {
      // Offline / bad image: coral fallback stays, no crash.
    }
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  Widget _crystalBar(double width, double height) {
    final tint = _secondary;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(width),
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            Colors.white.withValues(alpha: 0.55),
            tint.withValues(alpha: 0.38),
            tint.withValues(alpha: 0.16),
            Colors.white.withValues(alpha: 0.34),
          ],
          stops: const [0, 0.35, 0.75, 1],
        ),
        // Tint edge (not white) so bars still read over the light
        // panel of the split background; white highlight stays inside.
        border: Border.all(
          color: tint.withValues(alpha: 0.75),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: tint.withValues(alpha: 0.45),
            blurRadius: 14,
            spreadRadius: 1,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          width: width * 0.22,
          margin: EdgeInsets.symmetric(
            horizontal: width * 0.14,
            vertical: height * 0.06,
          ),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(width),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Transparent: the split background + centred cover behind
    // (stacked by the player screen) shows through the crystal bars.
    return LayoutBuilder(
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
                _crystalBar(
                  barWidth,
                  h * CoverWaveAnimation.heightFor(i, _beat.value),
                ),
            ],
          ),
        );
      },
    );
  }
}
