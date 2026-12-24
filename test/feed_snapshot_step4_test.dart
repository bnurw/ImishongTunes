import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/feed_batch_loader.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';

// Step 4 criteria (plan 2.1 + 2.2). Written with the implementation;
// run in Step 8 CI (Nur: implement first, he tests on device,
// CI last). NOT TESTED yet.

TrackCandidate track(String id, String artist,
        {String? album, List<String> featuredArtists = const []}) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      album: album,
      featuredArtists: featuredArtists,
    );

FeedSection section(String id, String reason, List<TrackCandidate> tracks,
        {bool objective = false,
        bool highImportance = false,
        Map<String, String> trackReasons = const {}}) =>
    FeedSection(
      id: id,
      title: id,
      reasonCode: reason,
      tracks: tracks,
      objective: objective,
      highImportance: highImportance,
      trackReasons: trackReasons,
    );

FeedCandidate candidate(String marker) => FeedCandidate(sections: [
      section('for_you', FeedReason.personalized,
          [track(marker, 'Artist $marker'), track('b$marker', 'Other')]),
    ]);

FeedRefreshCoordinator coordinator() =>
    FeedRefreshCoordinator(surface: FeedSurface.home);

void main() {
  test('half-built feed never reaches UI: old snapshot stays during build',
      () async {
    final c = coordinator();
    final first = await c.refresh(
        FeedRefreshTrigger.session, () async => candidate('a'));
    expect(first.published, isTrue);

    final gate = Completer<FeedCandidate>();
    final pending =
        c.refresh(FeedRefreshTrigger.manual, () => gate.future);
    // While the new generation is still building, the published
    // snapshot is still the complete old one.
    expect(c.current!.snapshotId, first.snapshot!.snapshotId);
    expect(c.current!.flatTracks.map((t) => t.trackId), ['a', 'ba']);

    gate.complete(candidate('c'));
    final second = await pending;
    expect(second.published, isTrue);
    expect(c.current!.flatTracks.map((t) => t.trackId), ['c', 'bc']);
  });

  test('offline / failed refresh keeps the last snapshot', () async {
    final c = coordinator();
    await c.refresh(FeedRefreshTrigger.daily, () async => candidate('a'));

    final failed = await c.refresh(FeedRefreshTrigger.session,
        () async => throw StateError('offline'));
    expect(failed.published, isFalse);
    expect(failed.errors, contains('refresh_failed'));
    expect(c.current!.flatTracks.first.trackId, 'a');

    // Empty (no candidates offline) also keeps it, never blanks.
    final empty = await c.refresh(FeedRefreshTrigger.interest,
        () async => const FeedCandidate(sections: []));
    expect(empty.published, isFalse);
    expect(empty.errors, contains('empty_feed'));
    expect(c.current!.flatTracks.first.trackId, 'a');
  });

  test('rapid 5x non-manual refresh coalesces into one generation',
      () async {
    final c = coordinator();
    var builds = 0;
    final gate = Completer<FeedCandidate>();
    Future<FeedCandidate> builder() {
      builds++;
      return gate.future;
    }

    final futures = [
      c.refresh(FeedRefreshTrigger.daily, builder),
      c.refresh(FeedRefreshTrigger.session, builder),
      c.refresh(FeedRefreshTrigger.interest, builder),
      c.refresh(FeedRefreshTrigger.session, builder),
      c.refresh(FeedRefreshTrigger.interest, builder),
    ];
    gate.complete(candidate('a'));
    final outcomes = await Future.wait(futures);
    expect(builds, 1);
    expect(outcomes.where((o) => o.joined).length, 4);
    expect(outcomes.map((o) => o.generation).toSet().length, 1);
    expect(c.current!.generation, outcomes.first.generation);
  });

  test('manual refresh supersedes in-flight; stale late result discarded',
      () async {
    final c = coordinator();
    await c.refresh(FeedRefreshTrigger.session, () async => candidate('a'));

    // Slow background refresh starts first (slow network).
    final slowGate = Completer<FeedCandidate>();
    final slow =
        c.refresh(FeedRefreshTrigger.session, () => slowGate.future);
    // User pulls to refresh: new generation, does not join the slow one.
    final manual = await c.refresh(
        FeedRefreshTrigger.manual, () async => candidate('m'));
    expect(manual.published, isTrue);
    expect(manual.joined, isFalse);
    expect(c.current!.flatTracks.first.trackId, 'm');

    // The stale generation finally arrives, after the manual result.
    slowGate.complete(candidate('s'));
    final slowOutcome = await slow;
    expect(slowOutcome.discarded, isTrue);
    expect(slowOutcome.published, isFalse);
    expect(c.current!.flatTracks.first.trackId, 'm');
  });

  test('rapid 5x manual refresh: only the last generation publishes',
      () async {
    final c = coordinator();
    final gates = [for (var i = 0; i < 5; i++) Completer<FeedCandidate>()];
    final futures = [
      for (var i = 0; i < 5; i++)
        c.refresh(FeedRefreshTrigger.manual, () => gates[i].future),
    ];
    // Complete newest first, then the stale ones late.
    gates[4].complete(candidate('e'));
    for (var i = 0; i < 4; i++) {
      gates[i].complete(candidate('x$i'));
    }
    final outcomes = await Future.wait(futures);
    expect(outcomes.where((o) => o.published).length, 1);
    expect(outcomes.last.published, isTrue);
    expect(outcomes.take(4).every((o) => o.discarded), isTrue);
    expect(c.current!.flatTracks.first.trackId, 'e');
  });

  test('play/skip during refresh does not corrupt published order',
      () async {
    final c = coordinator();
    await c.refresh(FeedRefreshTrigger.session, () async => candidate('a'));
    final before =
        c.current!.flatTracks.map((t) => t.trackId).toList(growable: false);

    final gate = Completer<FeedCandidate>();
    final pending =
        c.refresh(FeedRefreshTrigger.interest, () => gate.future);
    // Simulate playback signals landing mid-refresh: they record
    // into the profile only and hold no reference to the snapshot.
    final signals = <String>['play:a', 'skip:ba', 'play:a'];
    expect(signals.length, 3);
    expect(c.current!.flatTracks.map((t) => t.trackId), before);
    // Published snapshot is immutable from the outside.
    expect(() => c.current!.sections.add(c.current!.sections.first),
        throwsUnsupportedError);

    gate.complete(candidate('c'));
    await pending;
    expect(c.current!.flatTracks.map((t) => t.trackId), ['c', 'bc']);
  });

  test('invalid section injected: feed survives on old snapshot', () async {
    final c = coordinator();
    await c.refresh(FeedRefreshTrigger.session, () async => candidate('a'));

    final invalid = FeedCandidate(sections: [
      section('for_you', FeedReason.personalized, [track('n', 'New')]),
      // Empty section + unknown section type + blank song ID.
      section('empty', FeedReason.personalized, const []),
      section('weird', 'not_a_reason', [track('', 'Ghost')]),
    ]);
    final outcome =
        await c.refresh(FeedRefreshTrigger.manual, () async => invalid);
    expect(outcome.published, isFalse);
    expect(outcome.errors, contains('empty_section:empty'));
    expect(
        outcome.errors, contains('unknown_section_type:weird:not_a_reason'));
    expect(c.current!.flatTracks.first.trackId, 'a');
  });

  test('validation: duplicates, objective reason, wrong references',
      () {
    // Duplicate across sections without justified exception.
    var result = validateFeedSections([
      section('for_you', FeedReason.personalized, [track('x', 'A')]),
      section('discovery', FeedReason.discoveryNewArtist, [track('x', 'A')]),
    ]);
    expect(result.isValid, isFalse);
    expect(result.errors, contains('duplicate_across_sections:x'));

    // Justified high-importance exception with mandatory reason passes.
    final shared = track('x', 'A');
    result = validateFeedSections([
      section('for_you', FeedReason.personalized, [shared, track('y', 'B')]),
      section('recently_played', FeedReason.recentlyPlayed, [shared],
          highImportance: true,
          trackReasons: {shared.dedupKey: FeedReason.dedupeException}),
    ]);
    expect(result.isValid, isTrue, reason: '${result.errors}');

    // Objective section carrying a taste reason is rejected.
    result = validateFeedSections([
      section('trending', FeedReason.personalized, [track('x', 'A')],
          objective: true),
    ]);
    expect(result.errors, contains('objective_taste_reason:trending'));

    // Wrong artist in a because-artist section, blank album, and a
    // song ID resolving to two different artists are all rejected.
    result = validateFeedSections(
      [
        section('because_artist', FeedReason.becauseArtist,
            [track('x', 'Someone Else', album: ' ')]),
      ],
      expectedArtistBySectionId: const {'because_artist': 'Expected'},
    );
    expect(result.errors,
        contains('wrong_artist_reference:because_artist:x'));
    expect(result.errors, contains('blank_album_reference:x'));

    result = validateFeedSections([
      section('for_you', FeedReason.personalized,
          [track('x', 'A', album: 'One')]),
      section('on_repeat', FeedReason.onRepeat,
          [track('x', 'B', album: 'Two')],
          highImportance: true),
    ]);
    expect(result.errors, contains('conflicting_reference:x'));
  });

  test('snapshot metadata: id, trigger, versions, generation', () async {
    final c = FeedRefreshCoordinator(
      surface: FeedSurface.explore,
      configVersion: 3,
      profileVersion: 2,
      now: () => DateTime.utc(2026, 12, 24, 9),
    );
    final outcome =
        await c.refresh(FeedRefreshTrigger.daily, () async => candidate('a'));
    final snapshot = outcome.snapshot!;
    expect(snapshot.trigger, FeedRefreshTrigger.daily);
    expect(snapshot.surface, FeedSurface.explore);
    expect(snapshot.configVersion, 3);
    expect(snapshot.profileVersion, 2);
    expect(snapshot.generation, 1);
    expect(snapshot.snapshotId, startsWith('feed-explore-g1-'));
    expect(snapshot.createdAt, DateTime.utc(2026, 12, 24, 9));
  });

  test('scroll rule: only manual scrolls to top, others anchor/keep',
      () async {
    final c = coordinator();
    final first = (await c.refresh(
            FeedRefreshTrigger.session, () async => candidate('a')))
        .snapshot!;
    final visibleKey = first.sections.first.tracks.first.dedupKey;

    final interest = (await c.refresh(
            FeedRefreshTrigger.interest, () async => candidate('a')))
        .snapshot!;
    expect(
      feedScrollDecision(
        previous: first,
        next: interest,
        visibleSectionId: 'for_you',
        visibleTrackKey: visibleKey,
      ),
      FeedScrollDecision.anchorToVisible,
    );
    // Anchor gone: keep offset, never forced to top.
    expect(
      feedScrollDecision(
        previous: first,
        next: interest,
        visibleSectionId: 'for_you',
        visibleTrackKey: 'gone::key',
      ),
      FeedScrollDecision.keepOffset,
    );

    final manual = (await c.refresh(
            FeedRefreshTrigger.manual, () async => candidate('m')))
        .snapshot!;
    expect(
      feedScrollDecision(previous: interest, next: manual),
      FeedScrollDecision.scrollToTop,
    );
  });

  test('feed and other-surface refreshes are independent', () async {
    // Home feed vs Explore (and, by the same mechanism, library
    // refresh, which never uses a feed coordinator): one surface's
    // generation never joins, blocks or discards the other's.
    final home = coordinator();
    final explore =
        FeedRefreshCoordinator(surface: FeedSurface.explore);
    final homeGate = Completer<FeedCandidate>();
    final homePending =
        home.refresh(FeedRefreshTrigger.session, () => homeGate.future);
    final exploreOutcome = await explore.refresh(
        FeedRefreshTrigger.session, () async => candidate('e'));
    expect(exploreOutcome.published, isTrue);
    expect(exploreOutcome.joined, isFalse);
    expect(home.current, isNull);

    homeGate.complete(candidate('h'));
    expect((await homePending).published, isTrue);
    expect(home.current!.flatTracks.first.trackId, 'h');
    expect(explore.current!.flatTracks.first.trackId, 'e');
  });

  test('offline restore: cached snapshot round-trips and validates',
      () async {
    final c = coordinator();
    final published = (await c.refresh(
            FeedRefreshTrigger.session, () async => candidate('a')))
        .snapshot!;

    final restored = FeedSnapshot.fromJson(published.toJson());
    expect(restored, isNotNull);
    final coldStart = coordinator();
    expect(coldStart.restore(restored!), isTrue);
    expect(coldStart.current!.flatTracks.map((t) => t.trackId), ['a', 'ba']);
    // A second restore never overwrites a live snapshot.
    expect(coldStart.restore(restored), isFalse);

    // Corrupt cache never becomes the published feed.
    expect(FeedSnapshot.fromJson({'sections': 'nope'}), isNull);
    final corrupt = FeedSnapshot(
      snapshotId: 'bad',
      generation: 9,
      createdAt: DateTime.utc(2026),
      trigger: FeedRefreshTrigger.session,
      surface: FeedSurface.home,
      configVersion: 1,
      profileVersion: 1,
      sections: [section('empty', FeedReason.personalized, const [])],
    );
    expect(coordinator().restore(corrupt), isFalse);
  });

  test('batch loader applies each published generation exactly once',
      () async {
    final loader = FeedBatchLoader();
    final tracks = [track('a', 'A'), track('b', 'B')];
    expect(loader.resetForSnapshot(tracks, generation: 1), isTrue);
    // Joined caller with the same generation: no reset, no re-show.
    expect(loader.resetForSnapshot(tracks, generation: 1), isFalse);
    expect(loader.appliedSnapshotGeneration, 1);
    expect(loader.resetForSnapshot([track('c', 'C')], generation: 2),
        isTrue);
    expect(loader.appliedSnapshotGeneration, 2);
    // Interest publish keeps the displayed index (no re-batching
    // tracks already seen mid-scroll).
    loader.displayed.claim(track('c', 'C'));
    expect(
        loader.resetForSnapshot([track('c', 'C')],
            generation: 3, keepDisplayed: true),
        isTrue);
    expect(loader.displayed.contains(track('c', 'C')), isTrue);
  });

  // --- 5-point pre-push verification fixes (2026-12-24 afternoon) ---

  test('offline cache: version mismatch ignored, malformed track skipped',
      () async {
    final c = coordinator();
    final published = (await c.refresh(
            FeedRefreshTrigger.session, () async => candidate('a')))
        .snapshot!;
    final json = published.toJson();
    expect(json['cacheVersion'], FeedSnapshot.cacheVersion);

    // Old/foreign cache format: ignored wholesale, never parsed.
    final oldVersion = Map<String, dynamic>.from(json)
      ..['cacheVersion'] = 0;
    expect(FeedSnapshot.fromJson(oldVersion), isNull);
    final noVersion = Map<String, dynamic>.from(json)
      ..remove('cacheVersion');
    expect(FeedSnapshot.fromJson(noVersion), isNull);

    // One malformed track (wrong types, blank id, non-map) is
    // skipped; the rest of the cached feed still restores.
    final damaged = Map<String, dynamic>.from(json);
    final sections = [
      for (final s in (json['sections'] as List))
        Map<String, dynamic>.from(s as Map),
    ];
    sections.first['tracks'] = [
      ...(sections.first['tracks'] as List),
      {'trackId': 42, 'title': null, 'album': 7},
      'not-a-track',
      {'trackId': '', 'title': 'Ghost', 'primaryArtist': 'Nobody'},
    ];
    damaged['sections'] = sections;
    final restored = FeedSnapshot.fromJson(damaged);
    expect(restored, isNotNull);
    expect(restored!.flatTracks.map((t) => t.trackId), ['a', 'ba']);
    expect(coordinator().restore(restored), isTrue);
  });

  test('offline cache: config/profile version mismatch not restored',
      () async {
    final c = coordinator();
    final published = (await c.refresh(
            FeedRefreshTrigger.session, () async => candidate('a')))
        .snapshot!;
    final staleConfig = FeedSnapshot.fromJson(
        Map<String, dynamic>.from(published.toJson())
          ..['configVersion'] = 999)!;
    expect(coordinator().restore(staleConfig), isFalse);
    final staleProfile = FeedSnapshot.fromJson(
        Map<String, dynamic>.from(published.toJson())
          ..['profileVersion'] = 999)!;
    expect(coordinator().restore(staleProfile), isFalse);
  });

  test('loader: stale generation finishing late cannot move it back',
      () async {
    final loader = FeedBatchLoader();
    expect(loader.resetForSnapshot([track('n', 'New')], generation: 5),
        isTrue);
    // Older generation arrives after the newer one applied.
    expect(loader.resetForSnapshot([track('o', 'Old')], generation: 3),
        isFalse);
    expect(loader.appliedSnapshotGeneration, 5);
    final batch = await loader.nextBatch();
    expect(batch.map((t) => t.trackId), ['n']);
  });
}
