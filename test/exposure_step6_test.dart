import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/exposure_tracking.dart';
import 'package:Bloomee/core/feed/feed_hardening.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';

// Step 6 criteria (plan 2.5 + 2.8). Written, NOT run: Nur tests on
// device, CI last (Step 8).

void main() {
  group('exposure separation (2.5)', () {
    test('impression never touches taste', () {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.impression, 't1', 'A'));
      expect(p.events, isEmpty);
      expect(p.artistAffinity, isEmpty);
      expect(p.playCounts, isEmpty);
      expect(p.lastPlayed, isEmpty);
    });

    test('shown / visible / played are separate events', () {
      final h = ExposureHistory();
      h.recordShown(trackId: 't1', artist: 'A');
      h.recordVisible(
          trackId: 't1', artist: 'A', visibleFor: const Duration(seconds: 3));
      expect(h.countOf(ExposureKind.shown), 1);
      expect(h.countOf(ExposureKind.visible), 1);
      expect(h.countOf(ExposureKind.played), 0);
      h.recordPlayed(trackId: 't1', artist: 'A');
      expect(h.countOf(ExposureKind.played), 1);
    });

    test('quick scroll is not dwell and adds no fatigue', () {
      final h = ExposureHistory();
      for (var i = 0; i < 10; i++) {
        h.recordVisible(
            trackId: 't1',
            artist: 'A',
            visibleFor: const Duration(milliseconds: 200));
      }
      expect(classifyVisible(const Duration(milliseconds: 200)),
          VisibilityClass.quickScroll);
      expect(h.trackFatigue('t1'), 0);
      for (var i = 0; i < 4; i++) {
        h.recordVisible(
            trackId: 't1', artist: 'A', visibleFor: const Duration(seconds: 3));
      }
      expect(h.trackFatigue('t1'), greaterThan(0));
    });

    test('a play clears track fatigue; probe exposure never fatigues',
        () {
      final h = ExposureHistory();
      final t0 = DateTime(2026, 12, 26, 10);
      for (var i = 0; i < 6; i++) {
        h.recordVisible(
            trackId: 't1',
            artist: 'A',
            visibleFor: const Duration(seconds: 3),
            at: t0.add(Duration(minutes: i)));
        h.recordVisible(
            trackId: 'probe1',
            artist: 'B',
            visibleFor: const Duration(seconds: 3),
            reasonCode: 'taste_probe',
            at: t0.add(Duration(minutes: i)));
      }
      expect(h.trackFatigue('t1'), greaterThan(0));
      expect(h.trackFatigue('probe1'), 0);
      expect(h.countOf(ExposureKind.visible, probe: true), 6);
      h.recordPlayed(
          trackId: 't1', artist: 'A', at: t0.add(const Duration(hours: 1)));
      expect(h.trackFatigue('t1'), 0);
    });

    test('cooldown penalty includes exposure fatigue, capped at 1', () {
      final h = ExposureHistory();
      for (var i = 0; i < 20; i++) {
        h.recordVisible(
            trackId: 't1', artist: 'A', visibleFor: const Duration(seconds: 5));
      }
      final c = TrackCandidate(trackId: 't1', title: 'T', primaryArtist: 'A');
      final penalty =
          const CooldownPolicy().penaltyFor(c, TasteProfile(), exposure: h);
      expect(penalty, greaterThan(0));
      expect(penalty, lessThanOrEqualTo(1));
      // Without exposure history: neutral, as before Step 6.
      expect(const CooldownPolicy().penaltyFor(c, TasteProfile()), 0);
    });
  });

  group('corrupt history quarantine + reset (2.5 failure)', () {
    test('corrupt file quarantined, history reset, no crash', () async {
      final dir = await Directory.systemTemp.createTemp('s6');
      addTearDown(() => dir.delete(recursive: true));
      final f = File('${dir.path}/exposure.json');
      await f.writeAsString('{not json');
      final h = await ExposureHistoryStore(f).load();
      expect(h.events, isEmpty);
      expect(h.lastRecoveryNote, contains('quarantined'));
      final quarantined = dir
          .listSync()
          .where((e) => e.path.contains('.corrupt-'))
          .length;
      expect(quarantined, 1);
    });

    test('valid history round-trips', () async {
      final dir = await Directory.systemTemp.createTemp('s6');
      addTearDown(() => dir.delete(recursive: true));
      final store = ExposureHistoryStore(File('${dir.path}/exposure.json'));
      final h = ExposureHistory()
        ..recordShown(trackId: 't1', artist: 'A', reasonCode: 'taste_probe');
      await store.save(h);
      final loaded = await store.load();
      expect(loaded.events.length, 1);
      expect(loaded.events.single.isProbe, isTrue);
    });
  });

  group('resource caps (2.8)', () {
    test('exposure history bounded by size and age, newest kept', () {
      final h = ExposureHistory();
      final now = DateTime.now();
      h.recordShown(
          trackId: 'old',
          artist: 'A',
          at: now.subtract(const Duration(days: 90)));
      for (var i = 0; i < ResourceCaps.exposureHistoryEvents + 50; i++) {
        h.recordShown(trackId: 't$i', artist: 'A', at: now);
      }
      expect(h.events.length, ResourceCaps.exposureHistoryEvents);
      expect(h.events.any((e) => e.trackId == 'old'), isFalse);
      expect(h.events.last.trackId,
          't${ResourceCaps.exposureHistoryEvents + 49}');
    });

    test('bounded queue drops oldest first and counts drops', () {
      final q = BoundedQueue<int>(capacity: 3);
      for (var i = 0; i < 5; i++) {
        q.add(i);
      }
      expect(q.items, [2, 3, 4]);
      expect(q.droppedCount, 2);
      expect(q.takeFirst(), 2);
    });

    test('candidate pool cap unchanged at 500', () {
      expect(ResourceCaps.candidatePool, 500);
      final pool = [
        for (var i = 0; i < 600; i++)
          TrackCandidate(
              trackId: 't$i', title: 'T$i', primaryArtist: 'A',
              finalScore: i.toDouble()),
      ];
      final capped = capPool(pool);
      expect(capped.length, 500);
      expect(capped.first.trackId, 't599'); // lowest scores dropped
    });
  });

  group('quality metrics, sample-size guard', () {
    List<SignalEvent> plays(int n, {int skips = 0}) => [
          for (var i = 0; i < n; i++)
            SignalEvent(SignalType.playComplete, 't$i', 'A${i % 5}'),
          for (var i = 0; i < skips; i++)
            SignalEvent(SignalType.skip, 's$i', 'A'),
        ];

    test('below min sample: counts real, rates null (no fake numbers)',
        () {
      final m = computeQualityMetrics(signals: plays(3, skips: 1));
      expect(m.plays, 3);
      expect(m.playThroughRate, isNull);
      expect(m.skipRate, isNull);
      expect(m.errorRate, isNull);
    });

    test('enough sample: rates from real events', () {
      final health = HealthCounters()
        ..sessions = 40
        ..generationFailures = 2
        ..generationSuccesses = 38;
      final m = computeQualityMetrics(
          signals: plays(30, skips: 10), health: health);
      expect(m.playThroughRate, closeTo(0.75, 0.001));
      expect(m.skipRate, closeTo(0.25, 0.001));
      expect(m.discoveryRate, 1.0); // every track first play
      expect(m.diversity, closeTo(5 / 30, 0.001));
      expect(m.errorRate, closeTo(2 / 80, 0.001));
    });

    test('impressions are not quality outcomes', () {
      final m = computeQualityMetrics(signals: [
        for (var i = 0; i < 50; i++)
          SignalEvent(SignalType.impression, 't$i', 'A'),
      ]);
      expect(m.plays, 0);
      expect(m.playOutcomes, 0);
    });
  });

  group('health counters feed HealthSample', () {
    test('real events counted, snapshot carries them, reset clears', () {
      final h = HealthCounters()
        ..recordSessionStart()
        ..recordFeedGeneration(success: true)
        ..recordFeedGeneration(success: false)
        ..recordInvalidFeed()
        ..recordException()
        ..recordPlaybackInterference()
        ..recordPlay()
        ..recordSkip();
      final s = h.snapshot();
      expect(s.sessions, 1);
      expect(s.generationFailures, 1);
      expect(s.invalidFeeds, 1);
      expect(s.exceptions, 1);
      expect(s.playbackInterferences, 1);
      expect(s.plays, 1);
      expect(s.skips, 1);
      h.reset();
      expect(h.snapshot().sessions, 0);
      expect(h.generationAttempts, 0);
    });
  });
}
