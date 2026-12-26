import 'package:Bloomee/screens/screen/player_views/lyrics_search.dart';
import 'package:Bloomee/src/rust/api/plugin/models.dart' as pm;
import 'package:flutter_test/flutter_test.dart';

pm.LyricsMatch m(String id, String title,
        {pm.LyricsSyncType sync = pm.LyricsSyncType.line, int? dur}) =>
    pm.LyricsMatch(
        id: id,
        title: title,
        artist: 'Charles Wesley Godwin',
        durationMs: dur == null ? null : BigInt.from(dur),
        syncType: sync);

void main() {
  test('screenshot duplicates collapse, plain and live stay separate', () {
    final out = dedupeLyricsMatches([
      (pluginId: 'a', match: m('1', 'Another Leaf', dur: 305000)),
      (pluginId: 'b', match: m('2', 'Another Leaf', dur: 306000)),
      (pluginId: 'a', match: m('3', 'Another Leaf', sync: pm.LyricsSyncType.none, dur: 305000)),
      (pluginId: 'a', match: m('4', 'Another Leaf (live)', dur: 340000)),
    ]);
    expect(out.length, 3);
  });
  test('live demoted below studio when query has no version', () {
    final out = rankLyricsMatches([
      (pluginId: 'a', match: m('4', 'Another Leaf (live)')),
      (pluginId: 'a', match: m('1', 'Another Leaf')),
    ], 'Another Leaf Charles Wesley Godwin');
    expect(out.first.match.id, '1');
  });
  test('version tags and duration format', () {
    expect(lyricsVersionTags('Song (Remix)'), {'remix'});
    expect(formatLyricsDuration(BigInt.from(305000)), '5:05');
    expect(formatLyricsDuration(null), '');
  });
}
