import 'dart:convert';

import 'package:Bloomee/core/feed/exposure_tracking.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/p1_surfaces.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:flutter_test/flutter_test.dart';

// P1 (Spotify-algo audit) tests. Written, NOT RUN in the staging
// round (no tests/CI/build per task); Nur device-tests after push.

TrackCandidate t(String id, String artist,
        {DateTime? released, double score = 1, bool? ai}) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      releaseDate: released,
      finalScore: score,
      aiPersona: ai,
    );

void main() {
  final now = DateTime(2026, 12, 26);

  group('P1-1 release radar', () {
    test('super/moderate artist new track appears, date order kept', () {
      final loved = lovedArtists(activePlaysByArtist: {'A': 16, 'B': 2});
      final s = releaseRadarSection(
        [
          t('1', 'A', released: DateTime(2026, 12, 20)),
          t('2', 'A', released: DateTime(2026, 12, 25)),
          t('3', 'B', released: DateTime(2026, 12, 25)), // light: out
        ],
        loved: loved,
        playedTrackIds: const {},
        now: now,
      );
      expect(s!.tracks.map((e) => e.trackId), ['2', '1']);
      expect(s.preserveOrder, isTrue);
    });

    test('played leaves; dateless and old excluded; empty = no section',
        () {
      final s = releaseRadarSection(
        [
          t('1', 'A', released: DateTime(2026, 12, 25)),
          t('2', 'A'), // dateless: never guessed
          t('3', 'A', released: DateTime(2026, 10, 1)), // >30d
        ],
        loved: {'a'},
        playedTrackIds: {'1'},
        now: now,
      );
      expect(s, isNull);
    });

    test('no P0 counts: favorite/fallback loved still works', () {
      expect(lovedArtists(favoriteArtists: ['X']), {'x'});
      expect(lovedArtists(fallbackTopArtists: ['Y']), {'y'});
      expect(segmentForActivePlays(16), ArtistSegment.superListener);
      expect(segmentForActivePlays(15), ArtistSegment.moderate);
      expect(segmentForActivePlays(2), ArtistSegment.light);
    });

    test('favorites and active listening are separate sources', () {
      final sources = lovedArtistSources(
        favoriteArtists: ['Fav'],
        activePlaysByArtist: {'Active': 16, 'Both': 4, 'Light': 2},
        fallbackTopArtists: ['Popular'],
      );
      // 'both' is active-only here; add it as favorite separately.
      expect(sources.favorites, {'fav'});
      expect(sources.activeListening, {'active', 'both'});
      expect(sources.popularityFallback, isEmpty,
          reason: 'fallback never tops up a loved list');
      expect(sources.isLoved('Popular'), isFalse);
      expect(sources.sourceTagFor('Fav'), 'loved_source:favorite');
      expect(
          sources.sourceTagFor('Active'), 'loved_source:active_listening');
      final both = lovedArtistSources(
        favoriteArtists: ['Both'],
        activePlaysByArtist: {'Both': 20},
      );
      expect(both.sourceTagFor('Both'),
          'loved_source:favorite+active_listening');
    });

    test('top-10 popularity fallback fills only with no loved, '
        'capped at 10, never labelled loved', () {
      final sources = lovedArtistSources(
        fallbackTopArtists: [for (var i = 0; i < 15; i++) 'P$i'],
      );
      expect(sources.usingPopularityFallback, isTrue);
      expect(sources.popularityFallback.length, 10);
      expect(sources.loved, isEmpty);
      final s = releaseRadarSection(
        [t('1', 'P0', released: DateTime(2026, 12, 25))],
        loved: sources.eligible,
        sources: sources,
        playedTrackIds: const {},
        now: now,
      )!;
      expect(s.title, 'New From Popular Artists');
      expect(s.subtitle, 'New from popular artists');
      expect(feedWhyText(s), 'New from popular artists');
      expect(s.trackReasons.values.single,
          'loved_source:popularity_fallback');
    });

    test('radar why line follows the admitting source', () {
      final fav = lovedArtistSources(favoriteArtists: ['A']);
      final sFav = releaseRadarSection(
        [t('1', 'A', released: DateTime(2026, 12, 25))],
        loved: fav.eligible,
        sources: fav,
        playedTrackIds: const {},
        now: now,
      )!;
      expect(sFav.title, 'New From Artists You Love');
      expect(feedWhyText(sFav), 'New from a favorite artist');
      final active =
          lovedArtistSources(activePlaysByArtist: {'A': 16});
      final sActive = releaseRadarSection(
        [t('1', 'A', released: DateTime(2026, 12, 25))],
        loved: active.eligible,
        sources: active,
        playedTrackIds: const {},
        now: now,
      )!;
      expect(feedWhyText(sActive),
          'New from an artist you listen to often');
    });

    test('unreliable release date = do not show', () {
      // Year-precision sentinel (adapter album-year as Jan 1 00:00)
      // inside the window is still not a release day.
      final jan = DateTime(2026, 1, 10);
      expect(isReliableReleaseDate(DateTime(2026), now: jan), isFalse);
      expect(isReliableReleaseDate(DateTime(2026, 1, 1, 12), now: jan),
          isTrue);
      expect(isReliableReleaseDate(null, now: jan), isFalse);
      expect(isReliableReleaseDate(DateTime(2027, 1, 2), now: jan),
          isFalse);
      final s = releaseRadarSection(
        [t('1', 'A', released: DateTime(2026))],
        loved: {'a'},
        playedTrackIds: const {},
        now: jan,
      );
      expect(s, isNull);
    });

    test('dateless duplicate does not block the dated copy', () {
      final s = releaseRadarSection(
        [
          t('1', 'A'), // same dedupKey as below, no date
          TrackCandidate(
            trackId: '2',
            title: 'Song 1',
            primaryArtist: 'A',
            releaseDate: DateTime(2026, 12, 25),
          ),
        ],
        loved: {'a'},
        playedTrackIds: const {},
        now: now,
      )!;
      expect(s.tracks.single.trackId, '2');
    });
  });

  group('P1-2 weekly discovery', () {
    test('same week refresh identical; new week regenerates', () {
      final pool = [for (var i = 0; i < 25; i++) t('$i', 'A$i', score: i / 25)];
      final w1 = resolveWeeklyDiscovery(
          stored: null, pool: pool, playedTrackIds: const {}, now: now)!;
      final again = resolveWeeklyDiscovery(
          stored: w1,
          pool: pool.reversed.toList(),
          playedTrackIds: const {},
          now: now.add(const Duration(days: 1)))!;
      expect(again.tracks.map((e) => e.trackId),
          w1.tracks.map((e) => e.trackId));
      final next = resolveWeeklyDiscovery(
          stored: w1,
          pool: pool,
          playedTrackIds: const {},
          now: now.add(const Duration(days: 7)))!;
      expect(next.weekKey, isNot(w1.weekKey));
    });

    test('generation fail keeps dated last week; offline empty = null',
        () {
      final w1 = resolveWeeklyDiscovery(
          stored: null,
          pool: [t('1', 'A')],
          playedTrackIds: const {},
          now: now)!;
      final kept = resolveWeeklyDiscovery(
          stored: w1,
          pool: const [],
          playedTrackIds: const {},
          now: now.add(const Duration(days: 7)))!;
      expect(kept.weekKey, w1.weekKey);
      expect(kept.toSection().subtitle, contains('Week of'));
      expect(
          resolveWeeklyDiscovery(
              stored: null, pool: const [], playedTrackIds: const {}, now: now),
          isNull);
    });

    test('mostly unheard first; json round-trip', () {
      final w = resolveWeeklyDiscovery(
        stored: null,
        pool: [t('heard', 'A', score: 9), t('new', 'B', score: 1)],
        playedTrackIds: {'heard'},
        now: now,
      )!;
      expect(w.tracks.first.trackId, 'new');
      final back = WeeklyDiscovery.fromJson(w.toJson())!;
      expect(back.weekKey, w.weekKey);
      expect(back.tracks.length, w.tracks.length);
    });

    test('seed + week key + track ids persist; restore is exact',
        () async {
      final pool = [for (var i = 0; i < 25; i++) t('$i', 'A$i')];
      final w = resolveWeeklyDiscovery(
          stored: null,
          pool: pool,
          playedTrackIds: const {},
          now: now,
          seed: 4242)!;
      expect(w.seed, 4242);
      expect(w.toJson()['trackIds'], w.trackIds);
      // Shuffled tracks array still restores the frozen order.
      final shuffled = w.toJson();
      shuffled['tracks'] =
          (shuffled['tracks'] as List).reversed.toList();
      final back = WeeklyDiscovery.fromJson(shuffled)!;
      expect(back.trackIds, w.trackIds);
      expect(back.seed, 4242);
      // A listed id with no track data = corrupt, not partial.
      final corrupt = w.toJson();
      corrupt['trackIds'] = [...w.trackIds, 'missing'];
      expect(WeeklyDiscovery.fromJson(corrupt), isNull);
      // Legacy JSON (no seed/trackIds) still loads for migration.
      final legacy = w.toJson()
        ..remove('seed')
        ..remove('trackIds')
        ..remove('schemaVersion');
      expect(WeeklyDiscovery.fromJson(legacy)!.trackIds, w.trackIds);
      // Settings-JSON store: new instance over the same backing
      // string restores the same week exactly (restart), and the
      // next week generates a new mix.
      String? backing;
      final store = JsonStringWeeklyDiscoveryStore(
        read: () async => backing,
        write: (json) async => backing = json,
      );
      await store.save(w);
      final restored = await JsonStringWeeklyDiscoveryStore(
        read: () async => backing,
        write: (json) async => backing = json,
      ).load();
      expect(restored!.trackIds, w.trackIds);
      expect(restored.seed, w.seed);
      final sameWeek = resolveWeeklyDiscovery(
          stored: restored,
          pool: pool.reversed.toList(),
          playedTrackIds: const {},
          // now is Sat 2026-12-26: +1d (Sun) is the same Mon-start
          // week; +2d (Mon) would already be the next week.
          now: now.add(const Duration(days: 1)))!;
      expect(sameWeek.trackIds, w.trackIds);
      final nextWeek = resolveWeeklyDiscovery(
          stored: restored,
          pool: pool,
          playedTrackIds: const {},
          now: now.add(const Duration(days: 7)))!;
      expect(nextWeek.weekKey, isNot(w.weekKey));
      expect(jsonDecode(backing!)['seed'], w.seed);
    });
  });

  group('P1-3 why line', () {
    FeedSection sec(String reason, {bool objective = false}) => FeedSection(
        id: 'x',
        title: 'X',
        reasonCode: reason,
        tracks: [t('1', 'A')],
        objective: objective);

    test('each reason maps; objective never taste; internal = none', () {
      expect(feedWhyText(sec(FeedReason.releaseRadar)),
          'New from an artist you love');
      expect(
          feedWhyText(sec(FeedReason.becauseArtist), artist: 'A'),
          'Because you played A');
      expect(feedWhyText(sec(FeedReason.becauseArtist)), isNull);
      expect(
          feedWhyText(sec(FeedReason.personalized, objective: true)),
          'Trending now');
      expect(feedWhyText(sec(FeedReason.tasteProbe)), isNull);
      expect(feedWhyText(sec(FeedReason.neutral)), isNull);
      expect(feedWhyText(sec('unknown_code')), isNull);
    });

    test('no score ever: defaults plain, score lookup rejected', () {
      for (final line in feedWhyEnglish.values) {
        expect(line, isNot(contains('%')));
        expect(line.toLowerCase(), isNot(contains('score')));
      }
      final s = sec(FeedReason.personalized);
      expect(feedWhyText(s, lookup: (k) => '92% match, score 0.92'),
          'Picked for your taste');
      expect(feedWhyText(s, lookup: (k) => k), 'Picked for your taste');
      expect(feedWhyText(s, lookup: (k) => ''), 'Picked for your taste');
    });
  });

  group('P1-4 exposure semantics (UI wiring feeds these)', () {
    test('quick scroll is not dwell; dwell+play records; probe exempt',
        () {
      final h = ExposureHistory();
      h.recordShown(trackId: '1', artist: 'A', sectionId: 's');
      h.recordVisible(
          trackId: '1',
          artist: 'A',
          visibleFor: const Duration(milliseconds: 200));
      expect(h.trackFatigue('1'), 0);
      h.recordVisible(
          trackId: '1',
          artist: 'A',
          visibleFor: const Duration(milliseconds: 1500));
      expect(h.trackFatigue('1'), greaterThan(0));
      h.recordPlayed(trackId: '1', artist: 'A');
      expect(h.countOf(ExposureKind.played), 1);
      final p = ExposureHistory();
      p.recordVisible(
          trackId: '2',
          artist: 'B',
          visibleFor: const Duration(seconds: 5),
          reasonCode: FeedReason.tasteProbe);
      expect(p.trackFatigue('2'), 0);
    });

    test('impression/visibility/dwell/click/play/completion separate',
        () {
      final h = ExposureHistory();
      // Impression alone: no fatigue, not a play.
      h.recordImpression(trackId: '1', artist: 'A', visibleFraction: 0.2);
      expect(h.countOf(ExposureKind.shown), 1);
      expect(h.trackFatigue('1'), 0);
      // Long but mostly off screen = not dwell.
      h.recordVisible(
          trackId: '1',
          artist: 'A',
          visibleFor: const Duration(seconds: 5),
          visibleFraction: 0.3);
      expect(h.trackFatigue('1'), 0);
      // Half-visible long enough = dwell fatigue.
      h.recordVisible(
          trackId: '1',
          artist: 'A',
          visibleFor: const Duration(seconds: 2),
          visibleFraction: 0.8);
      expect(h.trackFatigue('1'), greaterThan(0));
      // Click is not a play and does not clear fatigue.
      h.recordClick(trackId: '1', artist: 'A');
      expect(h.countOf(ExposureKind.click), 1);
      expect(h.countOf(ExposureKind.played), 0);
      expect(h.trackFatigue('1'), greaterThan(0));
      // Completion is separate from play-start and clears fatigue.
      h.recordCompletion(trackId: '1', artist: 'A', listenedRatio: 0.97);
      expect(h.countOf(ExposureKind.completion), 1);
      expect(h.trackFatigue('1'), 0);
      // Explicit dwell below the bar downgrades to visibility.
      h.recordDwell(
          trackId: '2',
          artist: 'B',
          visibleFor: const Duration(milliseconds: 200),
          visibleFraction: 1);
      expect(h.countOf(ExposureKind.dwell), 0);
      h.recordDwell(
          trackId: '2',
          artist: 'B',
          visibleFor: const Duration(seconds: 2),
          visibleFraction: 0.9);
      expect(h.countOf(ExposureKind.dwell), 1);
      // JSON round-trip keeps kinds, fraction and ratio; legacy
      // indices (shown=0, visible=1, played=2) unchanged.
      final back = ExposureHistory();
      expect(back.tryApplyJson(h.toJson()), isTrue);
      expect(back.countOf(ExposureKind.completion), 1);
      expect(
          back.events
              .firstWhere((e) => e.kind == ExposureKind.completion)
              .listenedRatio,
          closeTo(0.97, 0.001));
      expect(ExposureKind.shown.index, 0);
      expect(ExposureKind.visible.index, 1);
      expect(ExposureKind.played.index, 2);
    });
  });

  group('P2 guards', () {
    test('collaborative below 5 / opt-out serves nothing', () {
      expect(collaborativeAllowed(uniqueUsers: 4, optedIn: true), isFalse);
      expect(collaborativeAllowed(uniqueUsers: 5, optedIn: true), isTrue);
      expect(collaborativeAllowed(uniqueUsers: 9, optedIn: false), isFalse);
      expect(
          filterCoSavePairs(
              [const CoSavePair('a', 'b', 4), const CoSavePair('a', 'c', 5)],
              optedIn: true)
              .length,
          1);
      expect(
          filterCoSavePairs([const CoSavePair('a', 'c', 50)], optedIn: false),
          isEmpty);
    });

    test('AI: unknown never labeled/excluded; labeled excluded unless '
        'toggle or explicit search', () {
      final unknown = t('1', 'A');
      final labeled = t('2', 'B', ai: true);
      expect(aiPersonaLabelKey(unknown), isNull);
      expect(programmingAllowed(unknown), isTrue);
      expect(aiPersonaLabelKey(labeled), 'feedAiPersonaLabel');
      expect(programmingAllowed(labeled), isFalse);
      expect(programmingAllowed(labeled, includeAiPersona: true), isTrue);
      expect(
          programmingAllowed(labeled, explicitSearchOrFollow: true), isTrue);
    });
  });

  test('preserveOrder survives composeFeed without diversity reorder', () {
    final s = FeedSection(
      id: 'release_radar',
      title: 'New',
      reasonCode: FeedReason.releaseRadar,
      preserveOrder: true,
      tracks: [t('1', 'A', score: 0.1), t('2', 'A', score: 9)],
    );
    final out = composeFeed([s], mixProbe: true);
    expect(out.single.tracks.map((e) => e.trackId), ['1', '2']);
  });
}
