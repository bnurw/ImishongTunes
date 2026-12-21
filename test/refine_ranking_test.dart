import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/ranking_config.dart';

void main() {
  test('graduated tiers', () {
    expect(playTier(listenedSec: 5, durationSec: 300), PlayTier.earlySkip);
    expect(playTier(listenedSec: 15, durationSec: 300), PlayTier.weakPlay);
    expect(playTier(listenedSec: 30, durationSec: 100), PlayTier.qualifiedPlay);
    expect(playTier(listenedSec: 240, durationSec: 300), PlayTier.completeOrReplay);
    expect(playTier(listenedSec: 20, durationSec: 25), PlayTier.weakPlay);
  });
  test('objective charts pure', () {
    expect(isObjectiveChart('Billboard'), true);
    expect(isObjectiveChart('For You'), false);
  });
  test('artist diversity multiplier', () {
    expect(artistMultiplier(0), 1.0);
    expect(artistMultiplier(1), 0.70);
    expect(artistMultiplier(2), 0.25);
  });
  test('mood coherence', () {
    expect(moodCoherent('romantic', 'Romantic Ballad'), true);
    expect(moodCoherent('romantic', 'Phonk'), false);
  });
}
