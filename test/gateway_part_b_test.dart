// Gateway Part B tests: country/language, chartRank join,
// fallback honesty. Written, NOT RUN (owner instruction:
// staged only, no tests/CI this round).
import 'package:Bloomee/core/feed/chart_rank_join.dart';
import 'package:Bloomee/core/feed/home_fallback.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/services/plugin/plugin_locale_context.dart';
import 'package:Bloomee/utils/country_info.dart';
import 'package:flutter_test/flutter_test.dart';

Track track(
  String id,
  String title,
  String artist, {
  int? durationMs = 200000,
}) =>
    Track(
      id: id,
      title: title,
      artists: [ArtistSummary(id: 'a-$artist', name: artist)],
      durationMs: durationMs == null ? null : BigInt.from(durationMs),
      thumbnail: const Artwork(url: '', layout: ImageLayout.square),
      isExplicit: false,
    );

Section section(String id, List<Track> tracks) => Section(
      id: id,
      title: id,
      cardType: CardType.vlist,
      items: [for (final t in tracks) MediaItem.track(t)],
    );

ChartItem chartItem(int rank, Track t) =>
    ChartItem(item: MediaItem.track(t), rank: rank, trend: Trend.same);

TrackCandidate candidate(String id, String title, String artist,
        {Duration? duration = const Duration(seconds: 200)}) =>
    TrackCandidate(
      trackId: id,
      title: title,
      primaryArtist: artist,
      duration: duration,
      playable: true,
      playableProvider: 'ytmusic',
      playableId: id,
    );

void main() {
  group('country/language context', () {
    test('PASS: BD stays BD, language carried', () {
      final ctx = PluginLocaleContext.resolve(
        storedCountryCode: 'BD',
        storedLanguageCode: 'bn',
      );
      expect(ctx.countryCode, 'BD');
      expect(ctx.languageCode, 'bn');
      // Cache key is country:sector:language since the server
      // sector landed (country_server_client_test): no sector yet
      // is its own bucket, never merged with a sectored BD.
      expect(ctx.cacheKeyPart, 'BD:no-sector:bn');
      expect(
        PluginLocaleContext.resolve(
          storedCountryCode: 'BD',
          storedLanguageCode: 'bn',
          sectorCountryCode: 'BD',
        ).cacheKeyPart,
        'BD:BD:bn',
      );
    });

    test('PASS: stored BD wins over device country', () {
      final ctx = PluginLocaleContext.resolve(
        storedCountryCode: 'bd',
        deviceCountryCode: 'IN',
      );
      expect(ctx.countryCode, 'BD');
    });

    test('FAIL case: unknown country is null, never IN/US', () {
      final ctx = PluginLocaleContext.resolve(
        storedCountryCode: '',
        storedLanguageCode: '',
      );
      expect(ctx.countryCode, isNull);
      expect(ctx.countryCode, isNot('IN'));
      expect(ctx.languageCode, isNull);
      expect(ctx.cacheKeyPart, contains('unknown-country'));
      expect(CountryInfoService.unknownCountryCode, '');
    });

    test('FAIL case: garbage country/language stay unknown', () {
      expect(PluginLocaleContext.normalizeCountryCode('Bangladesh'), isNull);
      expect(PluginLocaleContext.normalizeCountryCode('B1'), isNull);
      expect(PluginLocaleContext.normalizeLanguageCode('!!'), isNull);
    });

    test('unknown and BD cache buckets never collide', () {
      expect(
        PluginLocaleContext.unknown.cacheKeyPart,
        isNot(const PluginLocaleContext(countryCode: 'BD').cacheKeyPart),
      );
    });
  });

  group('chartRank join', () {
    test('PASS: proven match stamps exact objective rank', () {
      final probes = chartRankProbes(
        [
          chartItem(2, track('bb2', 'Second Song', 'Artist B')),
          chartItem(1, track('bb1', 'First Song', 'Artist A')),
        ],
        chartPluginId: 'billboard',
      );
      final joined = joinChartRanks(
        [
          candidate('yt2', 'Second Song', 'Artist B'),
          candidate('yt1', 'First Song', 'Artist A'),
          candidate('yt9', 'Uncharted', 'Artist C'),
        ],
        probes,
      );
      expect(joined[0].chartRank, 2);
      expect(joined[1].chartRank, 1);
      expect(joined[2].chartRank, isNull);
      // Playback identity preserved: home id/provider untouched.
      expect(joined[1].trackId, 'yt1');
      expect(joined[1].playableProvider, 'ytmusic');
      // Objective order is rank order only.
      expect(
        objectiveChartOrder(joined).map((c) => c.chartRank),
        [1, 2],
      );
    });

    test('FAIL case: no chart data -> no chartRank, no fake trending', () {
      final joined = joinChartRanks(
        [candidate('yt1', 'First Song', 'Artist A')],
        const [],
      );
      expect(joined.single.chartRank, isNull);
      expect(objectiveChartOrder(joined), isEmpty);
    });

    test('FAIL case: suspect match (missing duration) gets no rank', () {
      final probes = chartRankProbes(
        [chartItem(1, track('bb1', 'First Song', 'Artist A', durationMs: null))],
        chartPluginId: 'billboard',
      );
      final joined = joinChartRanks(
        [candidate('yt1', 'First Song', 'Artist A')],
        probes,
      );
      expect(joined.single.chartRank, isNull);
    });

    test('FAIL case: different version / bad rank never stamps', () {
      final probes = chartRankProbes(
        [
          chartItem(1, track('bb1', 'First Song (Remix)', 'Artist A')),
          chartItem(0, track('bb0', 'First Song', 'Artist A')),
        ],
        chartPluginId: 'billboard',
      );
      final joined = joinChartRanks(
        [candidate('yt1', 'First Song', 'Artist A')],
        probes,
      );
      expect(joined.single.chartRank, isNull);
    });

    test('sources wrapper stamps every copy; empty probes = identity',
        () async {
      final probes = chartRankProbes(
        [chartItem(3, track('bb3', 'Third Song', 'Artist C'))],
        chartPluginId: 'billboard',
      );
      final sources = <String, Future<List<TrackCandidate>> Function()>{
        's1': () async => [candidate('yt3', 'Third Song', 'Artist C')],
        's2': () async => [candidate('yt3', 'Third Song', 'Artist C')],
      };
      final wrapped = joinChartRanksIntoSources(sources, probes);
      expect((await wrapped['s1']!()).single.chartRank, 3);
      expect((await wrapped['s2']!()).single.chartRank, 3);
      expect(identical(joinChartRanksIntoSources(sources, const []), sources),
          isTrue);
    });
  });

  group('home fallback honesty', () {
    test('PASS: dedupe, neutral label, no repeat in shelves', () {
      final a = track('1', 'Song One', 'Artist A');
      final b = track('2', 'Song Two', 'Artist B');
      final fallback = buildHomeFallback(
        [section('s1', [a, b, a]), section('s2', [b, track('3', 'Song Three', 'Artist C')])],
        pluginId: 'ytmusic',
      );
      expect(HomeFallback.label, isNot('Songs for you'));
      expect(fallback.songs.map((t) => t.id), ['1', '2', '3']);
      final shelfIds = [
        for (final s in fallback.sections)
          for (final i in s.items)
            if (i is MediaItem_Track) i.field0.id,
      ];
      expect(shelfIds, isEmpty);
    });

    test('FAIL case: suppressed + NI tracks never show', () {
      final store = NotInterestedStore()
        ..add(const HiddenItem(NotInterestedScope.video, '2', 'Song Two'));
      final fallback = buildHomeFallback(
        [
          section('s1', [
            track('1', 'Song One', 'Artist A'),
            track('2', 'Song Two', 'Artist B'),
            track('3', 'Song Three', 'Artist C'),
          ]),
        ],
        pluginId: 'ytmusic',
        suppressedTrackIds: {'3'},
        notInterested: store,
      );
      expect(fallback.songs.map((t) => t.id), ['1']);
      final shelfIds = [
        for (final s in fallback.sections)
          for (final i in s.items)
            if (i is MediaItem_Track) i.field0.id,
      ];
      expect(shelfIds, isNot(contains('2')));
      expect(shelfIds, isNot(contains('3')));
    });

    test('FAIL case: NI song-scope hide by signature', () {
      final store = NotInterestedStore()
        ..add(HiddenItem(
          NotInterestedScope.song,
          NotInterestedStore.signature('Song One', 'Artist A'),
          'Song One',
        ));
      final fallback = buildHomeFallback(
        [section('s1', [track('x', 'Song One', 'Artist A')])],
        pluginId: 'ytmusic',
        notInterested: store,
      );
      expect(fallback.songs, isEmpty);
      expect(fallback.isEmpty, isTrue);
    });

    test('quality gate: proven duplicate collapses, spam demotes', () {
      final fallback = buildHomeFallback(
        [
          section('s1', [
            track('spam', 'Slowed Reverb 8D Song', 'Artist A'),
            track('clean', 'Clean Song', 'Artist B'),
            track('dup1', 'Same Song', 'Artist C'),
            track('dup2', 'Same Song', 'Artist C'),
          ]),
        ],
        pluginId: 'ytmusic',
      );
      final ids = fallback.songs.map((t) => t.id).toList();
      // Exactly one copy of the proven duplicate survives.
      expect(ids.where((id) => id.startsWith('dup')).length, 1);
      // Clean track ranks above the demoted spam track.
      expect(ids.indexOf('clean'), lessThan(ids.indexOf('spam')));
    });

    test('artist-scope NI is soft: track still shows in fallback', () {
      final store = NotInterestedStore()
        ..add(const HiddenItem(NotInterestedScope.artist, 'artist a', 'Artist A'));
      final fallback = buildHomeFallback(
        [section('s1', [track('1', 'Song One', 'Artist A')])],
        pluginId: 'ytmusic',
        notInterested: store,
      );
      expect(fallback.songs.map((t) => t.id), ['1']);
    });
  });
}
