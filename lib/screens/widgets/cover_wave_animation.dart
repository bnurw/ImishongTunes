import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

/// Cover-tap sound-wave animation (Nur, 2026-12-26).
///
/// Third tap state: cover -> character -> this wave -> lyrics.
/// ONLY the wave (Nur, 2026-12-27: "image bg sorau sudu wev rako"):
/// no split background and no cover image behind the bars — they
/// sit transparent over the player's dark ambient background, the
/// same treatment as lyrics mode. The wave is BIG: it fills
/// almost the whole cover card instead of the centred image area.
/// The bars are crystal / glass type: translucent, white edge
/// highlight, soft glow, in the secondary colour derived from the
/// cover palette. Heights pulse in
/// rhythm, SLOW and calm (Nur, 2026-12-27: "wev eto frist kno,
/// slow koro") — one gentle cycle every [slowCycle], not the
/// character animation's 120 BPM beat. Pausing freezes the bars.
///
/// No fixed wave colour (Nur, 2026-12-27): the wave adapts to the
/// background behind it — white background -> black wave, dark
/// background -> light crystal wave ([waveColorForBackground]).
class CoverWaveAnimation extends StatefulWidget {
  const CoverWaveAnimation({
    super.key,
    required this.isPlaying,
    this.coverImageUrl,
    this.beatDuration = slowCycle,
  });

  final bool isPlaying;

  /// Cover artwork URL the secondary colour is derived from.
  /// Null/empty/unreadable -> coral fallback, bars still animate.
  final String? coverImageUrl;
  final Duration beatDuration;

  static const Color fallbackColor = Color(0xFFFF3B5C);

  /// One slow wave cycle. Was 500ms (120 BPM) — Nur found that
  /// far too fast; 1.8s reads as a calm breathing wave.
  static const Duration slowCycle = Duration(milliseconds: 1800);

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

  /// Wave area (Nur, 2026-12-27: wave bigger, image background
  /// removed): nearly the whole card — only a 4% margin so the
  /// bars' glow is not clipped at the card edge. (Was the centred
  /// cover area + 5% over the split background.)
  static const double splitWaveInsetX = 0.04;
  static const double splitWaveInsetY = 0.04;

  /// Base height of each bar as a fraction of the card height,
  /// matching Nur's reference (tall, medium, short, tallest, small,
  /// medium).
  static const List<double> baseHeights = [0.70, 0.58, 0.40, 0.82, 0.30, 0.58];

  static int get barCount => baseHeights.length;

  /// Height fraction of [bar] at beat phase [phase] (0..1 within one
  /// beat). Each bar pulses with its own phase offset so the wave
  /// travels across the bars instead of all bars moving together.
  /// Pure, for tests. Always within (0, 1).
  static double heightFor(int bar, double phase) {
    final base = baseHeights[bar % barCount];
    // Gentle amplitude too: slow cycle + small swing, no jumping.
    final pulse =
        0.86 + 0.20 * math.sin(2 * math.pi * (phase + bar * 0.16));
    return (base * pulse).clamp(0.08, 0.92);
  }

  /// Crystal tint from a palette colour: lightened toward white so
  /// the translucent bar reads as glass over the cover, never muddy.
  /// Pure, for tests.
  static Color crystalColor(Color base) =>
      Color.lerp(base, Colors.white, 0.35) ?? base;

  /// Wave colour for the background actually behind the bars
  /// (Nur, 2026-12-27: no fixed colour — "jodi bg sada hoy tyile
  /// wev black erokom hobey"). Light background -> near-black
  /// wave (tint kept only as a whisper so it still belongs to
  /// the cover); dark background -> light crystal tint. Pure,
  /// for tests.
  static Color waveColorForBackground(Color background, Color tint) {
    if (background.computeLuminance() > 0.45) {
      return Color.lerp(tint, Colors.black, 0.88) ?? Colors.black;
    }
    return crystalColor(tint);
  }

  /// Effective background behind the wave: the player's ambient
  /// layer is the blurred cover under a heavy dark overlay
  /// (ArtworkAmbientBackground gradient, ~78% dark at centre),
  /// so a white cover still sits on a dark background and gets
  /// a light wave — the colour follows the real background,
  /// not the cover alone. Pure, for tests.
  static Color effectiveBackground(Color coverDominant) =>
      Color.alphaBlend(const Color(0xC7080A10), coverDominant);

  @override
  State<CoverWaveAnimation> createState() => _CoverWaveAnimationState();
}

class _CoverWaveAnimationState extends State<CoverWaveAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat;
  Color _secondary = CoverWaveAnimation.fallbackColor;
  Color _background = const Color(0xFF0C080E);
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
        setState(() {
          _secondary = picked;
          final dominant = palette.dominantColor?.color ?? picked;
          _background = CoverWaveAnimation.effectiveBackground(dominant);
        });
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
    // Adaptive: black wave on a light background, light crystal
    // wave on a dark one — never a fixed colour.
    final tint =
        CoverWaveAnimation.waveColorForBackground(_background, _secondary);
    final onLight = _background.computeLuminance() > 0.45;
    final highlight = onLight ? Colors.black : Colors.white;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(width),
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            highlight.withValues(alpha: 0.55),
            tint.withValues(alpha: onLight ? 0.85 : 0.38),
            tint.withValues(alpha: onLight ? 0.65 : 0.16),
            highlight.withValues(alpha: 0.34),
          ],
          stops: const [0, 0.35, 0.75, 1],
        ),
        // Tint edge (not white) so bars read over the dark ambient
        // background; white highlight stays inside.
        border: Border.all(
          color: tint.withValues(alpha: 0.9),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: tint.withValues(alpha: 0.55),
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
            color: highlight.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(width),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Transparent: only the wave — the player's dark ambient
    // background shows through the crystal bars, no image card.
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final barWidth = w * 0.08;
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
