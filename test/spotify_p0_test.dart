// P0-1/P0-2/P0-3 (Spotify-algo audit 2026-12-26).
// Written, NOT RUN in this round (no tests/CI/build per task).
import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/discovery.dart';
import 'package:Bloomee/core/feed/exposure_tracking.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/listener_signals.dart';
import 'package:Bloomee/core/feed/quality_gate.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/intelligence/global_config.dart';
import 'package:Bloomee/core/intelligence/playback_signal_tracker.dart';
import 'package:Bloomee/core/intelligence/self_healing.dart';
import 'package:Bloomee/services/visit_history_service.dart';

TrackCandidate cand(String id, String title, String artist,
        {int? durationSec, double score = 0.5}) =>
    TrackCandidate(
      trackId: id,
      title: title,
      primaryArtist: artist,
      duration:
          durationSec == null ? null : Duration(seconds: durationSec),
      playable: true,
      finalScore: score,
    );

void main() {
  group('P0-1 active vs programmed', () {
    test('classify sources', () {
      expect(classifyPlayOrigin('search'), PlayOrigin.active);
      expect(classifyPlayOrigin('own_playlist'), PlayOrigin.active);
      expect(classifyPlayOrigin('artist_page'), PlayOrigin.active);
      expect(classifyPlayOrigin('feed:for_you'), PlayOrigin.unknown); // surface alone never programmed
      expect(classifyPlayOrigin('autoplay'), PlayOrigin.programmed);
      expect(classifyPlayOrigin('mystery'), PlayOrigin.unknown);
      expect(classifyPlayOrigin(null), PlayOrigin.unknown);
    });

    // Nur 2026-12-26: origin = entry + initiation + context,
    // never the source name alone.
    test('home feed tap is user-initiated active', () {
      final d = classifyPlayOriginDetail(
        entrySource: 'home',
        initiation: PlayInitiation.user,
        context: PlaybackContext.manual,
      );
      expect(d.origin, PlayOrigin.active);
      // Source alone says unknown, never programmed (loophole fix).
      expect(classifyPlayOrigin('home'), PlayOrigin.unknown);
    });

    test('playlist autoplay is system programmed', () {
      final d = classifyPlayOriginDetail(
        entrySource: 'own_playlist',
        initiation: PlayInitiation.system,
        context: PlaybackContext.autoplay,
      );
      expect(d.origin, PlayOrigin.programmed);
      expect(classifyPlayOrigin('own_playlist'), PlayOrigin.active);
      // Autoplay after a search pick: this track was not chosen.
      expect(
          classifyPlayOriginDetail(
            entrySource: 'search',
            initiation: PlayInitiation.unknown,
            context: PlaybackContext.autoplay,
          ).origin,
          PlayOrigin.programmed);
    });

    test('queue provenance: user queue active, system queue not', () {
      expect(
          classifyPlayOriginDetail(
            entrySource: 'feed:for_you',
            initiation: PlayInitiation.user,
            context: PlaybackContext.queue,
          ).origin,
          PlayOrigin.active);
      expect(
          classifyPlayOriginDetail(
            entrySource: 'own_playlist',
            initiation: PlayInitiation.system,
            context: PlaybackContext.queue,
          ).origin,
          PlayOrigin.programmed);
      // Queue + unknown initiation: own-playlist name still
      // active; a feed surface alone is unknown, not programmed.
      expect(
          classifyPlayOriginDetail(
            entrySource: 'own_playlist',
            context: PlaybackContext.queue,
          ).origin,
          PlayOrigin.active);
      expect(
          classifyPlayOriginDetail(
            entrySource: 'feed:for_you',
            context: PlaybackContext.queue,
          ).origin,
          PlayOrigin.unknown);
    });

    test('unknown initiation/context keeps legacy classification', () {
      expect(classifyPlayOriginDetail(entrySource: 'search').origin,
          PlayOrigin.active);
      expect(classifyPlayOriginDetail(entrySource: 'mystery').origin,
          PlayOrigin.unknown);
      expect(classifyPlayOriginDetail().origin, PlayOrigin.unknown);
      // Manual context alone is a recorded user action.
      expect(
          classifyPlayOriginDetail(
            entrySource: 'home',
            context: PlaybackContext.manual,
          ).origin,
          PlayOrigin.active);
    });

    test('origin detail round-trips; bad fields degrade to unknown',
        () {
      final d = classifyPlayOriginDetail(
        entrySource: 'home',
        initiation: PlayInitiation.user,
        context: PlaybackContext.manual,
      );
      expect(PlayOriginDetail.fromJson(d.toJson()), d);
      final bad = PlayOriginDetail.fromJson(
          {'entrySource': 7, 'initiation': 'nope', 'context': null});
      expect(bad!.entrySource, isNull);
      expect(bad.initiation, PlayInitiation.unknown);
      expect(bad.origin, PlayOrigin.unknown); // never guessed active
      expect(PlayOriginDetail.fromJson('junk'), isNull);
      expect(PlayOriginDetail.fromJson(null), isNull);
    });

    test('tracker detail wins over conflicting summary origin', () {
      final t = PlaybackSignalTracker(
        durationSec: 200,
        origin: PlayOrigin.active, // stale source-name summary
        originDetail: classifyPlayOriginDetail(
          entrySource: 'own_playlist',
          initiation: PlayInitiation.system,
          context: PlaybackContext.autoplay,
        ),
      );
      t.onPlayed(3);
      final r = t.finalize();
      expect(r.origin, PlayOrigin.programmed);
      expect(r.originDetail!.initiation, PlayInitiation.system);
      expect(r.weight, -0.5); // skip weight still unscaled
    });

    test('visit entry stores detail; legacy entry has none', () {
      final e = VisitEntry('x', 'T', 'A', 'home',
          DateTime.utc(2026, 12, 26),
          originDetail: classifyPlayOriginDetail(
            entrySource: 'home',
            initiation: PlayInitiation.user,
            context: PlaybackContext.manual,
          ));
      final back = VisitEntry.fromJson(e.toJson());
      expect(back!.originDetail, e.originDetail);
      // Summary filled from detail on load.
      expect(back.origin, PlayOrigin.active);
      final legacy = VisitEntry.fromJson({
        'id': 'x',
        'title': 'T',
        'artist': 'A',
        'source': 'home',
        'at': '2026-12-01T00:00:00.000',
      });
      expect(legacy!.originDetail, isNull);
      expect(legacy.origin, isNull); // not guessed
    });

    test('search complete moves short-term more than feed complete', () {
      final active = TasteProfile()
        ..record(SignalEvent(SignalType.playComplete, 't1', 'A',
            origin: PlayOrigin.active));
      final feed = TasteProfile()
        ..record(SignalEvent(SignalType.playComplete, 't1', 'A',
            origin: PlayOrigin.programmed));
      expect(active.shortTermArtist['A']!,
          greaterThan(feed.shortTermArtist['A']!));
      // Default ratio 1.0 vs 0.6 on base delta 3 (decay ~1 today).
      expect(feed.shortTermArtist['A']! / active.shortTermArtist['A']!,
          closeTo(0.6, 0.01));
    });

    test('unknown origin weights as programmed; legacy null is neutral',
        () {
      final unknown = TasteProfile()
        ..record(SignalEvent(SignalType.repeat, 't1', 'A',
            origin: PlayOrigin.unknown));
      final legacy = TasteProfile()
        ..record(SignalEvent(SignalType.repeat, 't1', 'A'));
      expect(unknown.shortTermArtist['A']!,
          lessThan(legacy.shortTermArtist['A']!));
    });

    test('skip penalty equal from both origins', () {
      TasteProfile skipped(PlayOrigin o) => TasteProfile()
        ..record(SignalEvent(SignalType.skip, 't1', 'A',
            listenedRatio: 0.1, origin: o));
      expect(skipped(PlayOrigin.active).shortTermArtist['A'],
          skipped(PlayOrigin.programmed).shortTermArtist['A']);
    });

    test('old history fixture loads, origin stays null', () {
      final e = SignalEvent.tryFromJson(
          {'t': 3, 'id': 'x', 'a': 'A', 'at': 1700000000000, 'r': 0.9});
      expect(e, isNotNull);
      expect(e!.origin, isNull);
      final v = VisitEntry.fromJson({
        'id': 'x',
        'title': 'T',
        'artist': 'A',
        'source': 'search',
        'at': '2026-12-01T00:00:00.000',
      });
      expect(v!.origin, isNull); // legacy: not guessed
    });

    test('origin round-trips through json', () {
      final e = SignalEvent(SignalType.playComplete, 'x', 'A',
          origin: PlayOrigin.active);
      expect(SignalEvent.tryFromJson(e.toJson())!.origin,
          PlayOrigin.active);
    });

    test('out-of-range ratio rejects whole config', () {
      final bad = GlobalConfig.tryParse({
        'schemaVersion': 1,
        'version': 2,
        'programmedPlayWeight': 1.5,
      });
      expect(bad, isNull);
      final inverted = GlobalConfig.tryParse({
        'schemaVersion': 1,
        'version': 2,
        'activePlayWeight': 0.5,
        'programmedPlayWeight': 0.9,
      });
      expect(inverted, isNull);
      final store = SafeConfigStore();
      expect(
          store.applyRemote(
            globalJson: {
              'schemaVersion': 1,
              'version': 2,
              'programmedPlayWeight': 9,
            },
            rankingJson: {
              'config_version': 1,
              'immediate': 0.3,
              'evergreen': 0.3,
              'discovery': 0.2,
              'variety': 0.2,
              'max_per_artist': 2,
              'max_per_song_group': 1,
            },
          ),
          isFalse);
      expect(store.programmedPlayWeight, 0.6); // previous kept
    });

    test('tracker carries origin, skip weight unchanged', () {
      final t = PlaybackSignalTracker(
          durationSec: 200, origin: PlayOrigin.active);
      t.onPlayed(3);
      final r = t.finalize();
      expect(r.origin, PlayOrigin.active);
      expect(r.signal, PlaybackSignal.earlySkip);
      expect(r.weight, -0.5);
    });

    test('active dwell does not fatigue; programmed dwell does', () {
      final h = ExposureHistory();
      for (var i = 0; i < 4; i++) {
        h.recordVisible(
            trackId: 'a',
            artist: 'A',
            visibleFor: const Duration(seconds: 2),
            origin: PlayOrigin.active);
        h.recordVisible(
            trackId: 'b',
            artist: 'B',
            visibleFor: const Duration(seconds: 2));
      }
      expect(h.trackFatigue('a'), 0);
      expect(h.trackFatigue('b'), greaterThan(0));
    });
  });

  group('P0-2 artist segments', () {
    TasteProfile plays(int n, PlayOrigin origin,
        {DateTime? at, String artist = 'A'}) {
      final p = TasteProfile();
      final when = at ?? DateTime.now();
      for (var i = 0; i < n; i++) {
        p.events.add(SignalEvent(SignalType.playComplete, 't$i', artist,
            at: when, origin: origin));
      }
      return p;
    }

    test('16 active plays -> super; programmed do not count', () {
      expect(plays(16, PlayOrigin.active).artistSegment('A'),
          ArtistSegment.superListener);
      expect(plays(16, PlayOrigin.programmed).artistSegment('A'),
          ArtistSegment.none);
      expect(plays(2, PlayOrigin.active).artistSegment('A'),
          ArtistSegment.light);
      expect(plays(3, PlayOrigin.active).artistSegment('A'),
          ArtistSegment.moderate);
      expect(plays(15, PlayOrigin.active).artistSegment('A'),
          ArtistSegment.moderate);
    });

    test('segment decays as plays age out of 30 days', () {
      final old = plays(16, PlayOrigin.active,
          at: DateTime.now().subtract(const Duration(days: 31)));
      expect(old.artistSegment('A'), ArtistSegment.none);
      expect(old.activeStreamsPerListener(), isEmpty);
    });

    test('streams per listener counts active only', () {
      final p = plays(5, PlayOrigin.active);
      p.events.addAll(plays(9, PlayOrigin.programmed).events);
      expect(p.activeStreamsPerListener()['A'], 5);
    });

    // Nur 2026-12-26: 3/15 configurable via validated config.
    test('segment thresholds come from validated config', () {
      final cfg = GlobalConfig.tryParse({
        'schemaVersion': 1,
        'version': 2,
        'moderateListenerMin': 5,
        'superListenerThreshold': 10,
        'segmentRecencyHalfLifeDays': 7,
      });
      expect(cfg, isNotNull);
      expect(cfg!.moderateListenerMin, 5);
      expect(cfg.superListenerThreshold, 10);
      expect(cfg.segmentRecencyHalfLifeDays, 7.0);
      // Defaults remain 3/15 when the fields are absent.
      expect(GlobalConfig.safeDefault.moderateListenerMin, 3);
      expect(GlobalConfig.safeDefault.superListenerThreshold, 15);
      // Configured bands actually move the segment.
      expect(
          artistSegmentForActivePlays(4,
              moderateMin: cfg.moderateListenerMin,
              superThreshold: cfg.superListenerThreshold),
          ArtistSegment.light);
      expect(
          artistSegmentForActivePlays(11,
              moderateMin: cfg.moderateListenerMin,
              superThreshold: cfg.superListenerThreshold),
          ArtistSegment.superListener);
    });

    test('bad threshold/half-life rejects whole config, previous kept',
        () {
      for (final bad in [
        {'moderateListenerMin': 1}, // below range
        {'moderateListenerMin': 3.0}, // wrong type, never coerced
        {'superListenerThreshold': 101}, // above range
        {'moderateListenerMin': 20, 'superListenerThreshold': 10},
        {'segmentRecencyHalfLifeDays': 0},
        {'segmentRecencyHalfLifeDays': 'fast'},
      ]) {
        expect(
            GlobalConfig.tryParse(
                {'schemaVersion': 1, 'version': 2, ...bad}),
            isNull,
            reason: '$bad');
      }
      final store = SafeConfigStore();
      expect(
          store.applyRemote(
            globalJson: {
              'schemaVersion': 1,
              'version': 2,
              'moderateListenerMin': 0,
            },
            rankingJson: {
              'config_version': 1,
              'immediate': 0.3,
              'evergreen': 0.3,
              'discovery': 0.2,
              'variety': 0.2,
              'max_per_artist': 2,
              'max_per_song_group': 1,
            },
          ),
          isFalse);
      expect(store.moderateListenerMin, 3); // previous kept
      expect(store.superListenerThreshold, 15);
      expect(store.global.segmentRecencyHalfLifeDays, 14.0);
    });

    // Nur 2026-12-26: recency weighting (decay) in segment /
    // active-streams calc, so old interest does not suppress new.
    test('recency decay: old super burst fades to moderate', () {
      final now = DateTime.utc(2026, 12, 26);
      List<DateTime> at(int n, int daysAgo) =>
          List.filled(n, now.subtract(Duration(days: daysAgo)));
      // Full recency preserves the raw 3/15 bands exactly.
      expect(artistSegmentForActivePlayTimes(at(16, 0), now: now),
          ArtistSegment.superListener);
      expect(artistSegmentForActivePlayTimes(at(15, 0), now: now),
          ArtistSegment.moderate);
      expect(artistSegmentForActivePlayTimes(at(3, 0), now: now),
          ArtistSegment.moderate);
      // 16 plays 29 days ago weigh ~3.8 at 14-day half-life.
      expect(weightedActivePlays(at(16, 29), now: now),
          closeTo(3.81, 0.05));
      expect(artistSegmentForActivePlayTimes(at(16, 29), now: now),
          ArtistSegment.moderate);
      // Outside the 30-day window / in the future: no weight.
      expect(weightedActivePlays(at(16, 31), now: now), 0);
      expect(
          weightedActivePlays([now.add(const Duration(days: 1))],
              now: now),
          0);
      // Shorter configured half-life decays faster.
      expect(
          weightedActivePlays(at(16, 14), now: now, halfLifeDays: 7),
          lessThan(weightedActivePlays(at(16, 14), now: now)));
    });

    test('weighted streams: new interest outranks old burst', () {
      final now = DateTime.utc(2026, 12, 26);
      final streams = weightedActiveStreamsPerListener({
        'Old': List.filled(
            16, now.subtract(const Duration(days: 29))),
        'New': List.filled(5, now),
        'Gone': List.filled(
            20, now.subtract(const Duration(days: 40))),
      }, now: now);
      expect(streams.keys.first, 'New'); // 5 today > ~3.8 decayed
      expect(streams['New'], closeTo(5.0, 0.001));
      expect(streams.containsKey('Gone'), isFalse);
    });

    test('super anchor shelf outranks equal-score light shelf', () {
      FeedSection shelf(String id, String artist) => FeedSection(
            id: id,
            title: id,
            reasonCode: FeedReason.becauseArtist,
            tracks: [cand('$id-1', 'Song $id', artist)],
          );
      final out = composeFeed(
        [shelf('light', 'Light'), shelf('super', 'Super')],
        segmentOf: (c) => c.primaryArtist == 'Super'
            ? ArtistSegment.superListener
            : ArtistSegment.light,
      );
      expect(out.first.id, 'super');
    });

    test('objective shelf ignores segment', () {
      final chart = FeedSection(
        id: 'chart',
        title: 'Chart',
        reasonCode: FeedReason.trendingObjective,
        objective: true,
        tracks: [cand('c1', 'Hit', 'Light', score: 0.9)],
      );
      final anchor = FeedSection(
        id: 'because',
        title: 'Because',
        reasonCode: FeedReason.becauseArtist,
        tracks: [cand('b1', 'Deep Cut', 'Super', score: 0.1)],
      );
      final out = composeFeed([anchor, chart],
          segmentOf: (_) => ArtistSegment.superListener);
      // Segment bonus alone does not bury a far stronger chart.
      expect(out.first.id, 'chart');
      expect(out.first.tracks.single.trackId, 'c1');
    });
  });

  group('P0-3 quality gate', () {
    test('duplicate uploads collapse to one', () {
      final out = applyQualityGate([
        cand('1', 'My Song', 'A', durationSec: 200),
        cand('2', 'My Song', 'A', durationSec: 201),
        cand('3', 'My Song', 'A', durationSec: 260), // other version
      ]);
      expect(out.map((c) => c.trackId), containsAll(['1', '3']));
      expect(out.length, 2);
    });

    test('downloaded copy untouched, duplicate of it collapses', () {
      final mine = cand('mine', 'My Song', 'A', durationSec: 200)
        ..sourceNames.add('downloads');
      final spamTitle = cand('dl2', 'Slowed Reverb 8D Song', 'B',
          durationSec: 180)
        ..sourceNames.add('library');
      final out = applyQualityGate(
        [cand('copy', 'My Song', 'A', durationSec: 200), mine, spamTitle],
        protectedTrackIds: {'mine'},
      );
      expect(out.map((c) => c.trackId), contains('mine'));
      expect(out.map((c) => c.trackId), isNot(contains('copy')));
      expect(spamTitle.qualityPenalty, 0); // own library never gated
    });

    test('title-spam demotes, lone slowed does not', () {
      final farm = cand('1', 'Song Slowed + Reverb 8D', 'A');
      final legit = cand('2', 'Song (Slowed)', 'B');
      final other = cand('3', 'Plain Song', 'C');
      applyQualityGate([farm, legit, other]);
      expect(farm.qualityPenalty, greaterThan(0));
      expect(legit.qualityPenalty, 0);
      expect(other.qualityPenalty, 0);
    });

    test('burst demotes excess only', () {
      final tracks = [
        for (var i = 0; i < 11; i++) cand('$i', 'Track $i', 'Burst'),
        cand('x', 'Other', 'Someone'),
      ];
      final out = applyQualityGate(tracks);
      expect(out.length, tracks.length); // demote, never drop
      expect(tracks.take(8).every((c) => c.qualityPenalty == 0), isTrue);
      expect(
          tracks.skip(8).take(3).every((c) => c.qualityPenalty > 0),
          isTrue);
    });

    test('gate disabled -> Step 3 behaviour identical', () {
      final input = [
        cand('1', 'My Song Slowed Reverb', 'A', durationSec: 200),
        cand('2', 'My Song Slowed Reverb', 'A', durationSec: 200),
      ];
      final out = applyQualityGate(input, enabled: false);
      expect(out.length, 2);
      expect(out.every((c) => c.qualityPenalty == 0), isTrue);
      final store = SafeConfigStore(
          global: const GlobalConfig(
              disabledModules: {'quality_gate'}));
      expect(store.qualityGateEnabled, isFalse);
    });

    test('demotion reaches ranking score', () {
      final gated = cand('1', 'Song', 'A')..qualityPenalty = 0.35;
      final plain = cand('2', 'Other', 'B');
      final ranked = rankCandidates([gated, plain], TasteProfile());
      expect(ranked.first.trackId, '2');
    });

    test('bad gate config rejects whole remote config', () {
      expect(
          GlobalConfig.tryParse({
            'schemaVersion': 1,
            'qualityGateBurstThreshold': 0,
          }),
          isNull);
      expect(
          GlobalConfig.tryParse({
            'schemaVersion': 1,
            'qualityGateSpamTerms': ['ok', ''],
          }),
          isNull);
    });
  });
}
