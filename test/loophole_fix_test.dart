// Loophole fixes 2026-12-26 (Nur review). Written, NOT RUN --
// Nur tests on device; no tests/CI/build in this round.
import 'dart:io';

import 'package:Bloomee/core/feed/exposure_tracking.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/listener_signals.dart';
import 'package:Bloomee/core/feed/p1_surfaces.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:flutter_test/flutter_test.dart';

TrackCandidate t(String id, String artist, {double score = 1}) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      finalScore: score,
    );

void main() {
  group('1 play origin: no contradiction', () {
    test('surface alone is unknown, never programmed', () {
      for (final s in [
        'feed:for_you', 'home', 'section:trending', 'discovery',
        'explore', 'mix', 'daily_mix', 'because_artist', 'chart',
      ]) {
        expect(classifyPlayOrigin(s), PlayOrigin.unknown, reason: s);
      }
      // System-action tokens still classify programmed.
      expect(classifyPlayOrigin('autoplay'), PlayOrigin.programmed);
      expect(classifyPlayOrigin('radio'), PlayOrigin.programmed);
    });

    test('manual feed tap active; feed autoplay programmed', () {
      expect(
          resolvePlayOrigin(
              entrySource: 'feed:for_you',
              initiation: PlayInitiation.user,
              context: PlaybackContext.manual),
          PlayOrigin.active);
      expect(
          resolvePlayOrigin(
              entrySource: 'feed:for_you',
              initiation: PlayInitiation.system,
              context: PlaybackContext.autoplay),
          PlayOrigin.programmed);
      // Same surface, opposite outcomes: initiation decides.
      expect(
          resolvePlayOrigin(
              entrySource: 'own_playlist',
              initiation: PlayInitiation.system,
              context: PlaybackContext.autoplay),
          PlayOrigin.programmed);
    });

    test('exposure defaults: impression null origin, click active', () {
      final h = ExposureHistory();
      h.recordShown(trackId: '1', artist: 'A', sectionId: 'feed:x');
      h.recordVisible(
          trackId: '1',
          artist: 'A',
          visibleFor: const Duration(seconds: 2),
          visibleFraction: 0.9);
      h.recordClick(trackId: '1', artist: 'A', sectionId: 'feed:x');
      expect(h.events[0].origin, isNull);
      expect(h.events[1].origin, isNull);
      expect(h.events[2].origin, PlayOrigin.active);
      // Dwell fatigue still works without labelling it a play.
      expect(h.trackFatigue('1'), greaterThan(0));
    });

    test('signal event detail derives + round-trips origin', () {
      final e = SignalEvent(SignalType.repeat, '1', 'A',
          originDetail: const PlayOriginDetail(
            entrySource: 'feed:for_you',
            initiation: PlayInitiation.user,
            context: PlaybackContext.manual,
          ));
      expect(e.origin, PlayOrigin.active);
      final back = SignalEvent.tryFromJson(e.toJson())!;
      expect(back.origin, PlayOrigin.active);
      expect(back.originDetail!.entrySource, 'feed:for_you');
      expect(back.originDetail!.initiation, PlayInitiation.user);
    });
  });

  group('2 weekly frozen list == final display', () {
    test('cross-section dedupe never shrinks weekly shelf', () {
      final weekly = WeeklyDiscovery(
        weekKey: '2026-W52',
        generatedAt: DateTime(2026, 12, 21),
        seed: 7,
        tracks: [t('1', 'A'), t('2', 'B'), t('3', 'C')],
      );
      final composed = composeFeed([
        FeedSection(
          id: 'for_you',
          title: 'For You',
          reasonCode: FeedReason.personalized,
          // Same tracks, higher scores: composed first, claims them.
          tracks: [t('1', 'A', score: 9), t('2', 'B', score: 9)],
        ),
        weekly.toSection(),
      ]);
      final shelf =
          composed.firstWhere((s) => s.id.startsWith('weekly_discovery:'));
      expect(shelf.trackIdsForTest, ['1', '2', '3']);
      expect(shelf.dedupeExempt, isTrue);
      // Validation accepts the frozen repeat + weekly reason.
      expect(validateFeedSections(composed).isValid, isTrue);
    });

    test('non-exempt duplicate still deduped + rejected', () {
      final composed = composeFeed([
        FeedSection(
            id: 'a',
            title: 'A',
            reasonCode: FeedReason.personalized,
            tracks: [t('1', 'A', score: 9)]),
        FeedSection(
            id: 'b',
            title: 'B',
            reasonCode: FeedReason.discoveryNewArtist,
            tracks: [t('1', 'A'), t('2', 'B')]),
      ]);
      final b = composed.firstWhere((s) => s.id == 'b');
      expect(b.tracks.map((e) => e.trackId), ['2']);
    });
  });

  group('3 exposure persistence', () {
    test('save/load round-trip, caps, corrupt quarantine + bak',
        () async {
      final dir = await Directory.systemTemp.createTemp('exposure');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/exposure_history.json');
      final store = ExposureHistoryStore(file);
      final h = ExposureHistory();
      h.recordShown(trackId: '1', artist: 'A', sectionId: 'feed:x');
      h.recordClick(trackId: '1', artist: 'A');
      await store.save(h);
      final back = await ExposureHistoryStore(file).load();
      expect(back.events.length, 2);
      expect(back.events.last.origin, PlayOrigin.active);
      // Second save creates .bak of the previous good file.
      h.recordPlayed(trackId: '1', artist: 'A', origin: PlayOrigin.active);
      await store.save(h);
      expect(await File('${file.path}.bak').exists(), isTrue);
      // Corrupt main: quarantined, .bak restored, no crash.
      await file.writeAsString('{broken');
      final recovered = await ExposureHistoryStore(file).load();
      expect(recovered.events.length, 2);
      expect(recovered.lastRecoveryNote, contains('quarantined'));
      final quarantined = dir
          .listSync()
          .where((e) => e.path.contains('.corrupt-'))
          .length;
      expect(quarantined, 1);
    });

    test('adopt replaces contents and prunes to caps', () {
      final h = ExposureHistory();
      final other = ExposureHistory();
      for (var i = 0; i < ResourceCaps.exposureHistoryEvents + 5; i++) {
        other.recordShown(trackId: '$i', artist: 'A');
      }
      h.adopt(other);
      expect(h.events.length, ResourceCaps.exposureHistoryEvents);
      expect(h.events.first.trackId, '5'); // oldest dropped
    });
  });
}

extension on FeedSection {
  List<String> get trackIdsForTest =>
      tracks.map((e) => e.trackId).toList();
}
