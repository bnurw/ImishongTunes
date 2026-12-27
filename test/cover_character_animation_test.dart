import 'package:Bloomee/screens/widgets/cover_character_animation.dart';
import 'package:Bloomee/screens/widgets/cover_wave_animation.dart';
import 'package:Bloomee/screens/widgets/cover_lyrics_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('frames cycle one per beat', () {
    expect([0, 1, 2, 3, 4, 5].map(CoverCharacterAnimation.frameForBeat),
        [0, 1, 2, 3, 0, 1]);
  });
  test('notes spawn from alternating positions', () {
    final xs = [0, 1, 2, 3].map(CoverCharacterAnimation.noteXForBeat).toSet();
    expect(xs.length, 4);
  });
  test('wave bars vary in height and pulse over the beat', () {
    final atStart = [
      for (var i = 0; i < CoverWaveAnimation.barCount; i++)
        CoverWaveAnimation.heightFor(i, 0)
    ];
    expect(atStart.toSet().length, greaterThan(1));
    final later = [
      for (var i = 0; i < CoverWaveAnimation.barCount; i++)
        CoverWaveAnimation.heightFor(i, 0.5)
    ];
    expect(later, isNot(atStart));
    for (final h in [...atStart, ...later]) {
      expect(h, inInclusiveRange(0.08, 0.92));
    }
  });
  test('crystal tint lightens palette colour toward white', () {
    const base = Color(0xFF204060);
    final tint = CoverWaveAnimation.crystalColor(base);
    expect(tint.r, greaterThan(base.r));
    expect(tint.g, greaterThan(base.g));
    expect(tint.b, greaterThan(base.b));
    expect(CoverWaveAnimation.crystalColor(Colors.white), Colors.white);
  });
  test('wave is slow: one calm cycle, gentle swing', () {
    // Nur 2026-12-27: 500ms was far too fast.
    expect(CoverWaveAnimation.slowCycle.inMilliseconds,
        greaterThanOrEqualTo(1500));
    const w = CoverWaveAnimation(isPlaying: true);
    expect(w.beatDuration, CoverWaveAnimation.slowCycle);
    // Gentle amplitude: no bar jumps more than ~40% of its base
    // height across the cycle.
    for (var i = 0; i < CoverWaveAnimation.barCount; i++) {
      var lo = 1.0, hi = 0.0;
      for (var k = 0; k < 20; k++) {
        final h = CoverWaveAnimation.heightFor(i, k / 20);
        if (h < lo) lo = h;
        if (h > hi) hi = h;
      }
      expect(hi - lo, lessThan(0.35));
    }
  });
  test('wave colour adapts: white bg black wave, dark bg light', () {
    const tint = Color(0xFFFF3B5C);
    final onWhite =
        CoverWaveAnimation.waveColorForBackground(Colors.white, tint);
    expect(onWhite.computeLuminance(), lessThan(0.05));
    final onBlack =
        CoverWaveAnimation.waveColorForBackground(Colors.black, tint);
    expect(onBlack.computeLuminance(),
        greaterThan(tint.computeLuminance()));
    // Real ambient: even a white cover sits under the dark
    // overlay, so its effective background stays dark and the
    // wave stays light — colour follows the actual background.
    final eff = CoverWaveAnimation.effectiveBackground(Colors.white);
    expect(eff.computeLuminance(), lessThan(0.45));
    expect(
        CoverWaveAnimation.waveColorForBackground(eff, tint)
            .computeLuminance(),
        greaterThan(0.05));
  });
  test('split layout: dark left, light right, cover centred', () {
    expect(CoverWaveAnimation.splitDarkFraction, inInclusiveRange(0.2, 0.5));
    expect(CoverWaveAnimation.splitCoverInsetX, greaterThan(0));
    expect(CoverWaveAnimation.splitCoverInsetX, lessThan(0.5));
    expect(CoverWaveAnimation.splitCoverInsetY, greaterThan(0));
    expect(CoverWaveAnimation.splitCoverInsetY, lessThan(0.5));
    expect(CoverWaveAnimation.splitDarkColor,
        isNot(CoverWaveAnimation.splitLightColor));
    // Wave area: nearly the whole card (wave-only, bigger —
    // Nur, 2026-12-27), far inside the old cover insets.
    expect(CoverWaveAnimation.splitWaveInsetX,
        lessThan(CoverWaveAnimation.splitCoverInsetX));
    expect(CoverWaveAnimation.splitWaveInsetY,
        lessThan(CoverWaveAnimation.splitCoverInsetY));
    expect(CoverWaveAnimation.splitWaveInsetX, greaterThan(0));
    expect(CoverWaveAnimation.splitWaveInsetY, greaterThan(0));
    expect(CoverWaveAnimation.splitWaveInsetX, lessThanOrEqualTo(0.05));
    expect(CoverWaveAnimation.splitWaveInsetY, lessThanOrEqualTo(0.05));
    // Bars themselves taller than the old over-cover wave.
    expect(CoverWaveAnimation.baseHeights.reduce((a, b) => a > b ? a : b),
        greaterThan(0.65));
  });
  test('tap cycle: cover -> character -> wave -> lyrics -> cover', () {
    expect(CoverLyricsPanel.tapModeCount, 4);
    expect([0, 1, 2, 3].map(CoverLyricsPanel.nextMode), [1, 2, 3, 0]);
  });
  test('lyrics font tuned to cover width, capped', () {
    expect(CoverLyricsPanel.activeFontForWidth(340), closeTo(20.06, 0.01));
    expect(CoverLyricsPanel.activeFontForWidth(200), 18);
    expect(CoverLyricsPanel.activeFontForWidth(600), 22);
  });
  test('target button visible during scrolling and when away', () {
    expect(
        CoverLyricsPanel.targetVisible(following: true, scrolling: true),
        isTrue);
    expect(
        CoverLyricsPanel.targetVisible(following: false, scrolling: false),
        isTrue);
    expect(
        CoverLyricsPanel.targetVisible(following: false, scrolling: true),
        isTrue);
    expect(
        CoverLyricsPanel.targetVisible(following: true, scrolling: false),
        isFalse);
  });
  test('lyrics alpha: middle full, neighbours readable grey', () {
    expect(CoverLyricsPanel.alphaForDistance(0), 1);
    expect(CoverLyricsPanel.alphaForDistance(1), closeTo(0.69, 0.001));
    expect(CoverLyricsPanel.alphaForDistance(1),
        lessThan(CoverLyricsPanel.alphaForDistance(0)));
    expect(CoverLyricsPanel.alphaForDistance(2), closeTo(0.60, 0.001));
    expect(CoverLyricsPanel.alphaForDistance(4), closeTo(0.42, 0.001));
    expect(CoverLyricsPanel.alphaForDistance(9), 0.38);
  });
}
