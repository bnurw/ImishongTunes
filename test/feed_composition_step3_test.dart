import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/discovery.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/recommendation_engine.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';

// Step 3 criteria. Written with the implementation; run in Step 8 CI
// (Nur: implement first, he tests on device, CI last).

TrackCandidate track(String id, String artist, double score,
        {int? chartRank, List<String> genres = const []}) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      finalScore: score,
      chartRank: chartRank,
      genres: genres,
    );

FeedSection section(String id, String reason, List<TrackCandidate> tracks,
        {bool objective = false, bool highImportance = false}) =>
    FeedSection(
      id: id,
      title: id,
      reasonCode: reason,
      tracks: tracks,
      objective: objective,
      highImportance: highImportance,
    );

void main() {
  test('dedupe is the default across sections in one feed', () {
    final shared = track('x', 'A', 1);
    final composed = composeFeed([
      section('for_you', FeedReason.personalized,
          [shared, track('a', 'B', 0.9)]),
      section('discovery', FeedReason.discoveryNewArtist,
          [track('x', 'A', 0.1), track('b', 'C', 0.1)]),
    ]);
    final ids = [
      for (final s in composed) ...s.tracks.map((t) => t.trackId)
    ];
    expect(ids.where((id) => id == 'x').length, 1);
    expect(ids, containsAll(['a', 'b']));
  });

  test('high-importance exception keeps duplicate only with reason code',
      () {
    final composed = composeFeed([
      section('for_you', FeedReason.personalized,
          [track('x', 'A', 1), track('a', 'B', 1)]),
      section(
          'recently_played',
          FeedReason.recentlyPlayed,
          [track('x', 'A', 0), track('y', 'C', 0)],
          highImportance: true),
    ]);
    final recent =
        composed.firstWhere((s) => s.id == 'recently_played');
    final kept = recent.tracks.firstWhere((t) => t.trackId == 'x');
    expect(recent.reasonFor(kept), FeedReason.dedupeException);
    // A non-justified section repeating a track gets no exception.
    final unjustified = composeFeed([
      section('for_you', FeedReason.personalized, [track('x', 'A', 1)]),
      section('on_repeat', FeedReason.personalized, [track('x', 'A', 0)],
          highImportance: true),
    ]);
    expect(unjustified.length, 1);
  });

  test('section order is dynamic, not fixed', () {
    List<FeedSection> build(double first, double second) => [
          section('alpha', FeedReason.personalized,
              [track('a1', 'A', first), track('a2', 'B', first)]),
          section('beta', FeedReason.personalized,
              [track('b1', 'C', second), track('b2', 'D', second)]),
        ];
    expect(composeFeed(build(1, 0)).first.id, 'alpha');
    expect(composeFeed(build(0, 1)).first.id, 'beta');
  });

  test('invalid or empty sections are dropped, feed survives', () {
    final composed = composeFeed([
      section('empty', FeedReason.personalized, const []),
      FeedSection(
          id: 'blank',
          title: ' ',
          reasonCode: FeedReason.personalized,
          tracks: [track('z', 'A', 1)]),
      section('broken', FeedReason.personalized, [track('bad', '', 1)]),
      section('ok', '', [track('good', 'A', 0.5)]),
    ]);
    expect(composed.map((s) => s.id), ['ok']);
    // Missing reason becomes neutral; the track is not dropped.
    expect(composed.single.reasonCode, FeedReason.neutral);
    expect(composeFeed(const []), isEmpty); // honest empty, no fakes
  });

  test('objective rank is untouched: no cap, spacing or taste reason',
      () {
    final chart = [
      track('c1', 'Same', 0.1, chartRank: 1),
      track('c2', 'Same', 0.2, chartRank: 2),
      track('c3', 'Same', 0.3, chartRank: 3),
      track('c4', 'Same', 0.4, chartRank: 4),
    ];
    final composed = composeFeed([
      section('trending', FeedReason.becauseArtist, chart,
          objective: true),
    ]);
    expect(composed.single.tracks.map((t) => t.trackId),
        ['c1', 'c2', 'c3', 'c4']);
    expect(composed.single.reasonCode, FeedReason.trendingObjective);
  });

  test('artist diversity weights, max 2 per shelf and spacing', () {
    expect(artistDiversityWeight(0), 1.00);
    expect(artistDiversityWeight(1), 0.70);
    expect(artistDiversityWeight(2), 0.25);
    expect(artistDiversityWeight(5), 0.25);

    final shelf = applyArtistDiversity<TrackCandidate>(
      [
        track('a1', 'A', 10),
        track('a2', 'A', 9), // weighted 6.3, below B's 7
        track('a3', 'A', 8), // capped out by max 2/artist
        track('b1', 'B', 7),
        track('c1', 'C', 6),
        track('d1', 'D', 5),
        track('e1', 'E', 4),
        track('f1', 'F', 3),
      ],
      artistOf: (t) => t.primaryArtist,
      scoreOf: (t) => t.finalScore,
    );
    final ids = shelf.map((t) => t.trackId).toList();
    expect(ids.where((id) => id.startsWith('a')).length, 2);
    expect(ids, isNot(contains('a3')));
    expect(ids.indexOf('b1'), lessThan(ids.indexOf('a2')));
    // At least 3 other cards between the two A tracks.
    expect(ids.indexOf('a2') - ids.indexOf('a1'),
        greaterThanOrEqualTo(4));
  });

  test('Home and Explore rank the same pool differently', () {
    List<TrackCandidate> pool() => [
          for (var i = 0; i < 5; i++) track('known$i', 'Known', 0),
          for (var i = 0; i < 5; i++) track('new$i', 'New$i', 0),
        ];
    final profile = TasteProfile()..artistAffinity['Known'] = 10;

    final home = rankCandidates(pool(), profile);
    final explore =
        rankCandidates(pool(), profile, surface: FeedSurface.explore);

    expect(home.first.primaryArtist, 'Known');
    expect(explore.first.primaryArtist, isNot('Known'));
    int newInTop5(List<TrackCandidate> ranked) => ranked
        .take(5)
        .where((t) => t.primaryArtist != 'Known')
        .length;
    expect(newInTop5(explore), greaterThan(newInTop5(home)));
    expect(
        explore.map((t) => t.trackId).toList(),
        isNot(home.map((t) => t.trackId).toList()));
  });

  test('recommendation engine: diversity personalized, pure objective',
      () {
    final engine =
        RecommendationEngine(TasteDimensions(), CooccurrenceGraph());
    TrackTaxonomy tax(String id, String artist, double popularity) =>
        TrackTaxonomy(
            trackId: id, artist: artist, popularity: popularity);

    final objective = engine.rankObjective([
      tax('o1', 'Same', 0.9),
      tax('o2', 'Same', 0.8),
      tax('o3', 'Same', 0.7),
    ]);
    expect(objective.map((t) => t.trackId), ['o1', 'o2', 'o3']);
    expect(engine.attributions.last.reasonCode,
        FeedReason.trendingObjective);

    engine.taste.artist['A'] = 10;
    final personalized = engine.rank([
      tax('p1', 'A', 0),
      tax('p2', 'A', 0),
      tax('p3', 'A', 0),
      tax('p4', 'B', 0),
    ]);
    expect(personalized.where((t) => t.artist == 'A').length, 2);
    expect(engine.attributions.last.reasonCode, FeedReason.personalized);
  });

  test('every composed section carries a reason code', () {
    final composed = composeFeed([
      section('for_you', FeedReason.personalized, [track('a', 'A', 1)]),
      section('trending', FeedReason.trendingObjective,
          [track('b', 'B', 0, chartRank: 1)],
          objective: true),
      section('discovery', FeedReason.discoveryNewGenre,
          [track('c', 'C', 0, genres: ['jazz'])]),
    ]);
    for (final s in composed) {
      expect(s.reasonCode, isNotEmpty);
      if (s.objective) {
        expect(FeedReason.tasteReasons, isNot(contains(s.reasonCode)));
      }
    }
  });
}
