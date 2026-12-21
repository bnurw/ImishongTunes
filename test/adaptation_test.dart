import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/ranking_config.dart';

void main() {
  test('discovery-heavy user gets higher discovery share within bounds', () {
    final explorer = UserAdaptation();
    final repeater = UserAdaptation();
    for (var i = 0; i < 20; i++) {
      explorer.observe(discoveryPlayed: true, replayFavorite: false);
      repeater.observe(discoveryPlayed: false, replayFavorite: true);
    }
    expect(explorer.discoveryShare > repeater.discoveryShare, true);
    expect(explorer.discoveryShare <= 0.35, true);
    expect(repeater.discoveryShare >= 0.10, true);
  });
  test('global config rollback on guardrail breach', () {
    const base = ConfigQuality(1, 0.5, 0.2, 0.2);
    const bad = ConfigQuality(2, 0.6, 0.6, 0.2);
    const good = ConfigQuality(3, 0.6, 0.2, 0.2);
    expect(chooseConfigVersion(base, bad), 1);
    expect(chooseConfigVersion(base, good), 3);
  });
}
