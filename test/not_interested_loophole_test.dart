// NOT TESTED -- written 2026-12-26, not run (owner runs tests/CI).
import 'package:Bloomee/core/feed/discovery.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:flutter_test/flutter_test.dart';

TrackCandidate cand(String id, String title, String artist) =>
    TrackCandidate(trackId: id, title: title, primaryArtist: artist);

void main() {
  group('hidden store wiring (rankCandidates)', () {
    test('song scope hides same song under a different video id', () {
      final hidden = NotInterestedStore()
        ..add(HiddenItem(NotInterestedScope.song,
            NotInterestedStore.signature('Tum Hi Ho!', 'Arijit Singh'),
            'Tum Hi Ho',
            trackId: 'v1'));
      final ranked = rankCandidates(
        [cand('v2', 'Tum Hi Ho', 'Arijit Singh'), cand('v3', 'Other', 'X')],
        TasteProfile(),
        hidden: hidden,
      );
      expect(ranked.map((c) => c.trackId), ['v3']);
    });

    test('video scope hides only that id; artist scope only penalises', () {
      final hidden = NotInterestedStore()
        ..add(const HiddenItem(NotInterestedScope.video, 'v1', 'Song',
            trackId: 'v1'))
        ..add(HiddenItem(NotInterestedScope.artist,
            NotInterestedStore.artistKey('Arijit Singh'), 'Arijit Singh'));
      final ranked = rankCandidates(
        [cand('v1', 'Song', 'Arijit Singh'), cand('v2', 'Song', 'Arijit Singh')],
        TasteProfile(),
        surface: FeedSurface.explore,
        hidden: hidden,
      );
      expect(ranked.map((c) => c.trackId), ['v2']);
      expect(hidden.artistPenalty('arijit singh'), 0.25);
    });

    test('decode dedupes and drops empty keys; legacy items load', () {
      final store = NotInterestedStore.decode(
          '[{"scope":"video","key":"v1","label":"A"},'
          '{"scope":"video","key":"v1","label":"A"},'
          '{"scope":"song","key":"","label":"bad"}]');
      expect(store.items.length, 1);
      expect(store.items.single.trackId, isNull);
    });

    test('migrateTrackId moves video key and stored trackId', () {
      final store = NotInterestedStore()
        ..add(const HiddenItem(NotInterestedScope.video, 'old', 'Song',
            trackId: 'old'))
        ..add(HiddenItem(NotInterestedScope.song,
            NotInterestedStore.signature('Song', 'A'), 'Song',
            trackId: 'old'));
      expect(store.migrateTrackId('old', 'new'), 2);
      expect(store.isHidden(
          videoId: 'new', cleanTitle: 'x', primaryArtist: 'y'), isTrue);
      expect(store.items.last.trackId, 'new');
    });
  });

  group('taste suppression lifecycle', () {
    TasteProfile niProfile() {
      final p = TasteProfile();
      p.record(SignalEvent(SignalType.notInterested, 'v1', 'Arijit Singh'));
      return p;
    }

    test('repeat NI does not stack -10', () {
      final p = niProfile();
      final afterFirst = p.artistAffinity['Arijit Singh'];
      p.record(SignalEvent(SignalType.notInterested, 'v1', 'Arijit Singh'));
      expect(p.artistAffinity['Arijit Singh'], afterFirst);
      expect(p.suppressed, contains('v1'));
    });

    test('undo lifts suppression and reverses the delta', () {
      final p = niProfile();
      expect(p.undoNotInterested('v1'), isTrue);
      expect(p.suppressed, isNot(contains('v1')));
      expect(p.artistAffinity['Arijit Singh'], closeTo(0, 0.001));
      expect(p.undoNotInterested('v1'), isFalse);
    });

    test('like resurrects; programmed completion does not', () {
      final p = niProfile();
      p.record(SignalEvent(SignalType.playComplete, 'v1', 'Arijit Singh',
          origin: PlayOrigin.programmed));
      expect(p.suppressed, contains('v1'));
      p.record(SignalEvent(SignalType.like, 'v1', 'Arijit Singh'));
      expect(p.suppressed, isNot(contains('v1')));
    });

    test('active chosen completion resurrects', () {
      final p = niProfile();
      p.record(SignalEvent(SignalType.playComplete, 'v1', 'Arijit Singh',
          origin: PlayOrigin.active));
      expect(p.suppressed, isNot(contains('v1')));
    });
  });
}
