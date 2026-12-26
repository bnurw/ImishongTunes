import 'package:Bloomee/screens/widgets/cover_character_animation.dart';
import 'package:Bloomee/screens/widgets/cover_wave_animation.dart';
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
}
