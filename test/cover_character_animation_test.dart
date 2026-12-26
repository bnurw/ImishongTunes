import 'package:Bloomee/screens/widgets/cover_character_animation.dart';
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
}
