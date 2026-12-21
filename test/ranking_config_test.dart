import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/ranking_config.dart';

void main() {
  test('zero-wait short-term update', () {
    final t = DualMemoryTaste();
    t.record('Arijit', 3);
    expect(t.score('Arijit') > 0, true);
  });
  test('no flooding artist cap and group diversity', () {
    final pool = List.generate(10, (i) =>
        ShelfCandidate('s$i', 'SameArtist', 'g$i', 10 - i.toDouble()));
    final shelf = applySlotBudget(pool, RankingConfig.defaults);
    expect(shelf.length, 2);
    final pool2 = [
      const ShelfCandidate('a', 'X', 'g1', 10),
      const ShelfCandidate('b', 'Y', 'g1', 9),
    ];
    expect(applySlotBudget(pool2, RankingConfig.defaults).length, 1);
  });
  test('negative feedback demotes, evergreen stays', () {
    final t = DualMemoryTaste();
    t.record('OldFav', 6, favorite: true);
    t.record('Bad', -10);
    expect(t.score('OldFav') > 0, true);
    expect(t.score('Bad') < 0, true);
  });
  test('config fallback', () {
    expect(RankingConfig.fromRemote(null).configVersion, 1);
    expect(RankingConfig.fromRemote({'immediate': 5}).immediate,
        RankingConfig.defaults.immediate);
  });
  test('cooldown rotation on refresh', () {
    final pool = [
      const ShelfCandidate('a', 'X', 'g1', 10),
      const ShelfCandidate('b', 'Y', 'g2', 9),
    ];
    final shelf = applySlotBudget(pool, RankingConfig.defaults, cooldown: {'a'});
    expect(shelf.first.songId, 'b');
  });
}
// adaptation tests appended below in main via separate file
