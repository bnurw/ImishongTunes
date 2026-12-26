import 'package:Bloomee/screens/widgets/cover_character_animation.dart';
import 'package:Bloomee/screens/widgets/cover_wave_animation.dart';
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
  test('split layout: dark left, light right, cover centred', () {
    expect(CoverWaveAnimation.splitDarkFraction, inInclusiveRange(0.2, 0.5));
    expect(CoverWaveAnimation.splitCoverInsetX, greaterThan(0));
    expect(CoverWaveAnimation.splitCoverInsetX, lessThan(0.5));
    expect(CoverWaveAnimation.splitCoverInsetY, greaterThan(0));
    expect(CoverWaveAnimation.splitCoverInsetY, lessThan(0.5));
    expect(CoverWaveAnimation.splitDarkColor,
        isNot(CoverWaveAnimation.splitLightColor));
    // Wave area: same place as cover image, a bit bigger.
    expect(CoverWaveAnimation.splitWaveInsetX,
        lessThan(CoverWaveAnimation.splitCoverInsetX));
    expect(CoverWaveAnimation.splitWaveInsetY,
        lessThan(CoverWaveAnimation.splitCoverInsetY));
    expect(CoverWaveAnimation.splitWaveInsetX, greaterThan(0));
    expect(CoverWaveAnimation.splitWaveInsetY, greaterThan(0));
  });
}
