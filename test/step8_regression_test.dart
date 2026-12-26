import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';

// Step 8 regression coverage: ONLY the gaps not already covered by
// intelligence_step1 / taste_profile_step2 / feed_composition_step3 /
// feed_snapshot_step4 / self_healing_step5 tests (see part8 NOTE.md
// coverage map). Written, NOT run: Nur tests on device, CI last.

TrackCandidate track(String id, String artist, [double score = 0]) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      finalScore: score,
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

FeedCandidate candidate(String marker) => FeedCandidate(sections: [
      section('for_you', FeedReason.personalized,
          [track(marker, 'Artist $marker'), track('b$marker', 'Other')]),
    ]);

FeedRefreshCoordinator coordinator() =>
    FeedRefreshCoordinator(surface: FeedSurface.home);

void main() {
  group('cold start', () {
    test('empty profile has no affinity anywhere', () {
      final p = TasteProfile();
      expect(p.blendedArtistAffinity('Anyone'), 0);
      expect(p.maxBlendedAffinity, 0);
      expect(p.topArtists, isEmpty);
      expect(p.playCounts, isEmpty);
    });

    test('first-load server failure and empty feed publish nothing, '
        'then a good refresh publishes (honest empty, no fakes)',
        () async {
      final c = coordinator();
      final failed = await c.refresh(FeedRefreshTrigger.daily,
          () async => throw StateError('server 500'));
      expect(failed.published, isFalse);
      expect(c.current, isNull);

      final empty = await c.refresh(FeedRefreshTrigger.session,
          () async => const FeedCandidate(sections: []));
      expect(empty.published, isFalse);
      expect(empty.errors, contains('empty_feed'));
      expect(c.current, isNull);

      final ok = await c.refresh(
          FeedRefreshTrigger.manual, () async => candidate('a'));
      expect(ok.published, isTrue);
      expect(c.current!.flatTracks.first.trackId, 'a');
    });
  });

  group('exposure: impression is not a play', () {
    test('many impressions move nothing; a real play does', () {
      final p = TasteProfile();
      for (var i = 0; i < 10; i++) {
        p.record(SignalEvent(SignalType.impression, 's1', 'Artist A'));
      }
      expect(p.sessionArtist['Artist A'] ?? 0, 0);
      expect(p.shortTermArtist['Artist A'] ?? 0, 0);
      expect(p.artistAffinity['Artist A'] ?? 0, 0);
      expect(p.artistEvidence['Artist A'] ?? 0, 0);
      expect(p.playCounts, isEmpty);
      expect(p.lastPlayed, isEmpty);

      p.record(SignalEvent(SignalType.playComplete, 's1', 'Artist A'));
      expect(p.playCounts['s1'], 1);
      expect(p.lastPlayed.keys, contains('s1'));
      expect(p.sessionArtist['Artist A'], greaterThan(0));
    });
  });

  group('skip / replay', () {
    test('early skip is negative at once and is not a play', () {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.skip, 's1', 'Artist A',
          listenedRatio: 0.05));
      expect(p.sessionArtist['Artist A'], lessThan(0));
      // Negative signals may move long-term immediately (Step 2 rule).
      expect(p.artistAffinity['Artist A'], lessThan(0));
      expect(p.playCounts, isEmpty);
      expect(p.lastPlayed, isEmpty);
    });

    test('late skip (nearly finished) is positive but evidence-gated',
        () {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.skip, 's1', 'Artist A',
          listenedRatio: 0.9));
      expect(p.sessionArtist['Artist A'], greaterThan(0));
      expect(p.artistAffinity['Artist A'] ?? 0, 0);
      expect(p.playCounts, isEmpty);
    });

    test('repeat counts as a play and outweighs one completion', () {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.repeat, 's1', 'Artist A'));
      expect(p.playCounts['s1'], 1);
      expect(p.lastPlayed.keys, contains('s1'));
      final q = TasteProfile();
      q.record(SignalEvent(SignalType.playComplete, 's1', 'Artist A'));
      expect(p.sessionArtist['Artist A'],
          greaterThan(q.sessionArtist['Artist A']!));
      // Still one signal: long-term stays evidence-gated.
      expect(p.artistAffinity['Artist A'] ?? 0, 0);
    });
  });

  group('rapid interest window', () {
    test('search then play after the window gets no rapid boost', () {
      final p = TasteProfile();
      final now = DateTime.now();
      p.record(SignalEvent(SignalType.search, '', 'Artist A',
          at: now.subtract(const Duration(minutes: 40))));
      final afterSearch = p.sessionArtist['Artist A']!;
      p.record(
          SignalEvent(SignalType.playComplete, 's1', 'Artist A', at: now));
      // playComplete only (+3, decay ~1): no +2 rapid boost.
      expect(p.sessionArtist['Artist A']! - afterSearch,
          closeTo(3, 0.1));
      expect(p.artistAffinity['Artist A'] ?? 0, 0);
    });
  });

  group('daily / session / manual refresh sequence', () {
    test('each trigger publishes in turn, generation increments, '
        'only manual scrolls to top', () async {
      final c = coordinator();
      final daily = (await c.refresh(
              FeedRefreshTrigger.daily, () async => candidate('a')))
          .snapshot!;
      final session = (await c.refresh(
              FeedRefreshTrigger.session, () async => candidate('b')))
          .snapshot!;
      final manual = (await c.refresh(
              FeedRefreshTrigger.manual, () async => candidate('c')))
          .snapshot!;

      expect([daily.trigger, session.trigger, manual.trigger], [
        FeedRefreshTrigger.daily,
        FeedRefreshTrigger.session,
        FeedRefreshTrigger.manual,
      ]);
      expect(session.generation, daily.generation + 1);
      expect(manual.generation, session.generation + 1);
      expect(c.current!.flatTracks.first.trackId, 'c');

      expect(feedScrollDecision(previous: daily, next: session),
          FeedScrollDecision.keepOffset);
      expect(feedScrollDecision(previous: session, next: manual),
          FeedScrollDecision.scrollToTop);
    });
  });

  group('fallback snapshot', () {
    test('restored cache survives a failing refresh (offline start)',
        () async {
      final online = coordinator();
      final published = (await online.refresh(
              FeedRefreshTrigger.session, () async => candidate('a')))
          .snapshot!;

      // Cold start offline: restore cache, refresh fails, cache stays.
      final cold = coordinator();
      expect(
          cold.restore(FeedSnapshot.fromJson(published.toJson())!), isTrue);
      final failed = await cold.refresh(FeedRefreshTrigger.daily,
          () async => throw StateError('offline'));
      expect(failed.published, isFalse);
      expect(cold.current!.flatTracks.map((t) => t.trackId), ['a', 'ba']);
    });
  });

  group('playback isolation', () {
    test('real signals recorded during a refresh neither mutate the '
        'published snapshot nor get cleared by publishing', () async {
      final c = coordinator();
      await c.refresh(FeedRefreshTrigger.session, () async => candidate('a'));
      final before =
          c.current!.flatTracks.map((t) => t.trackId).toList();

      final gate = Completer<FeedCandidate>();
      final pending =
          c.refresh(FeedRefreshTrigger.interest, () => gate.future);

      final p = TasteProfile();
      p.record(SignalEvent(SignalType.playComplete, 'a', 'Artist a'));
      p.record(SignalEvent(SignalType.skip, 'ba', 'Other',
          listenedRatio: 0.1));
      p.record(SignalEvent(SignalType.impression, 'ba', 'Other'));
      expect(c.current!.flatTracks.map((t) => t.trackId), before);

      gate.complete(candidate('c'));
      final outcome = await pending;
      expect(outcome.published, isTrue);
      // Publishing a feed never touches playback/taste state.
      expect(p.playCounts['a'], 1);
      expect(p.sessionArtist['Artist a'], greaterThan(0));
    });
  });

  group('corrupt / old profile recovery (extra shapes)', () {
    test('future schema and empty map apply nothing, profile preserved',
        () {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.like, 's1', 'Artist A'));
      p.record(SignalEvent(SignalType.like, 's2', 'Artist A'));
      p.record(SignalEvent(SignalType.like, 's3', 'Artist A'));
      final before = p.artistAffinity['Artist A'];
      expect(before, greaterThan(0));

      expect(p.tryApplyJson({'schemaVersion': 99}), isFalse);
      expect(p.tryApplyJson({}), isFalse);
      expect(
          p.tryApplyJson({
            'schemaVersion': 2,
            'longTerm': {'artists': 'junk'},
            'shortTerm': {},
            'session': {},
          }),
          isFalse);
      expect(p.artistAffinity['Artist A'], before);
    });
  });

  group('feed-mix probe (extra guards)', () {
    List<TrackCandidate> shelfTracks() => [
          track('s1', 'A1', 10),
          track('s2', 'A2', 9),
          track('s3', 'A3', 8),
          track('w1', 'A4', 3),
          track('w2', 'A5', 2),
          track('w3', 'A6', 1),
        ];

    test('objective section is never probed or reordered', () {
      final composed = composeFeed([
        section('trending', FeedReason.trendingObjective, shelfTracks(),
            objective: true),
      ], mixProbe: true);
      expect(composed.single.tracks.map((t) => t.trackId),
          ['s1', 's2', 's3', 'w1', 'w2', 'w3']);
      expect(composed.single.trackReasons.values,
          isNot(contains(FeedReason.tasteProbe)));
    });

    test('probe duplicate in a later section is deduped, first kept',
        () {
      final composed = composeFeed([
        section('for_you', FeedReason.personalized, shelfTracks()),
        section('discovery', FeedReason.discoveryNewArtist,
            [track('w1', 'A4', 0.1), track('x1', 'A7', 0.1)]),
      ], mixProbe: true);
      final ids = [
        for (final s in composed) ...s.tracks.map((t) => t.trackId)
      ];
      expect(ids.where((id) => id == 'w1').length, 1);
      expect(ids, contains('x1'));
      final forYou = composed.firstWhere((s) => s.id == 'for_you');
      final w1 = forYou.tracks.firstWhere((t) => t.trackId == 'w1');
      expect(forYou.reasonFor(w1), FeedReason.tasteProbe);
    });
  });
}
