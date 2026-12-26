// Gateway fix part A (2026-12-26): radio/autoplay governance +
// adapter enrichment. Written, NOT RUN (Nur runs tests).
//
// Pass cases prove governance/enrichment happen; fail cases prove
// the exclusions and the no-guessing rule: Not Interested tracks
// never continue, proven duplicates drop, quality suspects are
// demoted (not dropped), and missing metadata stays null/empty.
import 'package:Bloomee/core/feed/feed_composition.dart'
    show FeedSection, FeedSurface;
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/plugin_source_adapter.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:flutter_test/flutter_test.dart';

Track _track(
  String id,
  String title,
  String artist, {
  int? durationSec = 200,
  String? albumSubtitle,
  String? artistSubtitle,
  bool explicit = false,
}) =>
    Track(
      id: id,
      title: title,
      artists: [
        ArtistSummary(id: 'a-$artist', name: artist, subtitle: artistSubtitle),
      ],
      album: albumSubtitle == null
          ? null
          : AlbumSummary(
              id: 'al-$id',
              title: 'Album $id',
              artists: const [],
              subtitle: albumSubtitle,
            ),
      durationMs:
          durationSec == null ? null : BigInt.from(durationSec * 1000),
      thumbnail: const Artwork(
        url: 'https://example.invalid/art.jpg',
        layout: ImageLayout.square,
      ),
      isExplicit: explicit,
    );

Section _section(String title, List<Track> tracks, {String? subtitle}) =>
    Section(
      id: 's-$title',
      title: title,
      subtitle: subtitle,
      cardType: CardType.vlist,
      items: [for (final t in tracks) MediaItem.track(t)],
    );

Future<List<TrackCandidate>> _adapted(Section section) async {
  final source = adaptPluginHomeSections([section], pluginId: 'ytmusic');
  final lists = await Future.wait(source.sources.values.map((f) => f()));
  return lists.expand((l) => l).toList();
}

List<String> _ids(List<Track> tracks) => [for (final t in tracks) t.id];

void main() {
  group('adapter enrichment: present data only', () {
    test('section language word + genre word + section tag enrich',
        () async {
      final candidates = await _adapted(_section(
        'Bangla Rock Hits',
        [_track('t1', 'Moner Manush', 'Artist One')],
      ));
      expect(candidates, hasLength(1));
      expect(candidates.single.musicLanguage, 'bn');
      expect(candidates.single.genres, contains('rock'));
      expect(candidates.single.tags, contains('section:bangla rock hits'));
      // No chart data in a home section: rank stays unknown.
      expect(candidates.single.chartRank, isNull);
    });

    test('Bengali script in track title proves language without section',
        () {
      final candidate = trackCandidateFromPluginTrack(
        _track('t1', 'আমার সোনার বাংলা', 'Artist One'),
        pluginId: 'ytmusic',
      );
      expect(candidate!.musicLanguage, 'bn');
    });

    test('genre word in artist subtitle enriches; explicit tag set', () {
      final candidate = trackCandidateFromPluginTrack(
        _track('t1', 'Song', 'Artist One',
            artistSubtitle: 'Jazz • 1M subscribers', explicit: true),
        pluginId: 'ytmusic',
      );
      expect(candidate!.genres, contains('jazz'));
      expect(candidate.tags, contains('explicit'));
    });

    test('FAIL: missing metadata stays null/empty, never guessed',
        () async {
      // Latin title + generic section: no language evidence (Latin
      // is not proof of English), no genre word, no chart rank.
      final candidates = await _adapted(_section(
        'Top Songs',
        [_track('t1', 'Tum Hi Ho', 'Artist One')],
      ));
      expect(candidates.single.musicLanguage, isNull);
      expect(candidates.single.genres, isEmpty);
      expect(candidates.single.chartRank, isNull);
    });

    test('deduplicate merge unions enrichment from proven duplicates',
        () {
      final plain = TrackCandidate(
        trackId: 't1',
        title: 'Song',
        primaryArtist: 'Artist One',
        duration: const Duration(seconds: 200),
        playable: true,
        playableProvider: 'ytmusic',
        playableId: 't1',
      );
      final enriched = TrackCandidate(
        trackId: 't1',
        title: 'Song',
        primaryArtist: 'Artist One',
        duration: const Duration(seconds: 200),
        playable: true,
        playableProvider: 'ytmusic',
        playableId: 't1',
        musicLanguage: 'bn',
        genres: ['rock'],
        tags: ['section:bangla rock hits'],
        chartRank: 5,
      );
      final merged = deduplicate([plain, enriched]);
      expect(merged, hasLength(1));
      expect(merged.single.musicLanguage, 'bn');
      expect(merged.single.genres, contains('rock'));
      expect(merged.single.tags, contains('section:bangla rock hits'));
      expect(merged.single.chartRank, 5);
    });

    test('snapshot round-trip keeps language/tags; old cache restores',
        () {
      final candidate = TrackCandidate(
        trackId: 't1',
        title: 'Song',
        primaryArtist: 'Artist One',
        musicLanguage: 'bn',
        genres: ['rock'],
        tags: ['section:bangla rock hits'],
        playable: true,
        playableId: 't1',
        playableProvider: 'ytmusic',
      );
      final snapshot = FeedSnapshot(
        snapshotId: 'snap1',
        generation: 1,
        createdAt: DateTime.utc(2026, 12, 26),
        trigger: FeedRefreshTrigger.session,
        surface: FeedSurface.home,
        configVersion: 1,
        profileVersion: 2,
        sections: [
          FeedSection(
            id: 'for_you',
            title: 'For You',
            reasonCode: 'personalized',
            tracks: [candidate],
          ),
        ],
      );
      final restored = FeedSnapshot.fromJson(snapshot.toJson());
      expect(restored!.flatTracks.single.musicLanguage, 'bn');
      expect(restored.flatTracks.single.tags,
          contains('section:bangla rock hits'));

      // Cache written before part A lacks the additive keys.
      final oldJson = snapshot.toJson();
      final sections = oldJson['sections'] as List;
      final tracks = (sections.single as Map)['tracks'] as List;
      (tracks.single as Map).remove('musicLanguage');
      (tracks.single as Map).remove('tags');
      final oldRestored = FeedSnapshot.fromJson(oldJson);
      expect(oldRestored!.flatTracks.single.musicLanguage, isNull);
      expect(oldRestored.flatTracks.single.tags, isEmpty);
    });
  });

  group('radio governance', () {
    test('taste ranking reorders raw plugin order', () {
      final profile = TasteProfile()..artistAffinity['Loved Artist'] = 50;
      final governed = governPluginRadioTracks(
        [
          _track('raw1', 'First Raw', 'Unknown Artist'),
          _track('loved', 'Loved Song', 'Loved Artist'),
        ],
        pluginId: 'ytmusic',
        profile: profile,
      );
      expect(_ids(governed).first, 'loved');
    });

    test('seed artist continuity boosts same-artist continuation', () {
      final governed = governPluginRadioTracks(
        [
          _track('other', 'Other Song', 'Other Artist'),
          _track('same', 'Same Artist Song', 'Seed Artist'),
        ],
        pluginId: 'ytmusic',
        profile: TasteProfile(),
        seedTrack: _track('seed', 'Seed Song', 'Seed Artist'),
      );
      expect(_ids(governed).first, 'same');
    });

    test('FAIL: Not Interested video/song and suppressed never continue',
        () {
      final hidden = NotInterestedStore()
        ..add(const HiddenItem(NotInterestedScope.video, 'ni-video', 'x'))
        ..add(HiddenItem(
          NotInterestedScope.song,
          NotInterestedStore.signature('ni song', 'Artist One'),
          'x',
        ));
      final profile = TasteProfile()..suppressed.add('suppressed');
      final governed = governPluginRadioTracks(
        [
          _track('ni-video', 'Hidden Video', 'Artist One'),
          _track('ni-song-copy', 'NI Song', 'Artist One'),
          _track('suppressed', 'Suppressed Song', 'Artist Two'),
          _track('ok', 'Fine Song', 'Artist Three'),
        ],
        pluginId: 'ytmusic',
        profile: profile,
        hidden: hidden,
      );
      expect(_ids(governed), ['ok']);
    });

    test('FAIL: proven duplicate in page and queue duplicate drop', () {
      final governed = governPluginRadioTracks(
        [
          _track('dup-a', 'Same Song', 'Artist One'),
          // Same title+artist+version+duration, different id:
          // proven duplicate, collapses to one copy.
          _track('dup-b', 'Same Song', 'Artist One'),
          // Proven duplicate of a track already in the queue.
          _track('queued-copy', 'Queued Song', 'Artist Two'),
          _track('fresh', 'Fresh Song', 'Artist Three'),
        ],
        pluginId: 'ytmusic',
        profile: TasteProfile(),
        queueTracks: [_track('queued', 'Queued Song', 'Artist Two')],
      );
      final ids = _ids(governed);
      expect(ids.where((id) => id.startsWith('dup-')), hasLength(1));
      expect(ids, isNot(contains('queued-copy')));
      expect(ids, contains('fresh'));
    });

    test('FAIL: quality suspect is demoted below clean tracks, kept',
        () {
      final governed = governPluginRadioTracks(
        [
          // Same title+artist, duration missing: identity
          // unproven -> suspect, demoted, never hard-dropped.
          _track('suspect', 'Twin Song', 'Artist One', durationSec: null),
          _track('clean', 'Twin Song', 'Artist One'),
          _track('other', 'Other Song', 'Artist Two'),
        ],
        pluginId: 'ytmusic',
        profile: TasteProfile(),
      );
      final ids = _ids(governed);
      expect(ids, containsAll(['suspect', 'clean', 'other']));
      expect(ids.last, 'suspect');
    });

    test('recently played excluded when fresh exists; relaxed to '
        'avoid starvation', () {
      final now = DateTime.utc(2026, 12, 26, 12);
      final profile = TasteProfile()
        ..lastPlayed['recent'] = now.subtract(const Duration(hours: 2));
      final withFresh = governPluginRadioTracks(
        [
          _track('recent', 'Recent Song', 'Artist One'),
          _track('fresh', 'Fresh Song', 'Artist Two'),
        ],
        pluginId: 'ytmusic',
        profile: profile,
        now: now,
      );
      expect(_ids(withFresh), ['fresh']);

      final onlyRecent = governPluginRadioTracks(
        [_track('recent', 'Recent Song', 'Artist One')],
        pluginId: 'ytmusic',
        profile: profile,
        now: now,
      );
      expect(_ids(onlyRecent), ['recent']);
    });

    test('FAIL: invalid-metadata track cannot enter continuation', () {
      final governed = governPluginRadioTracks(
        [
          _track('bad', 'No Artist Song', ''),
          _track('ok', 'Fine Song', 'Artist One'),
        ],
        pluginId: 'ytmusic',
        profile: TasteProfile(),
      );
      expect(_ids(governed), ['ok']);
    });

    test('artist diversity defers third same-artist track, drops none',
        () {
      final governed = governPluginRadioTracks(
        [
          _track('a1', 'Song One', 'Artist One'),
          _track('a2', 'Song Two', 'Artist One'),
          _track('a3', 'Song Three', 'Artist One'),
          _track('b1', 'Other Song', 'Artist Two'),
        ],
        pluginId: 'ytmusic',
        profile: TasteProfile(),
      );
      final ids = _ids(governed);
      expect(ids, hasLength(4));
      expect(ids.indexOf('b1'), lessThan(ids.indexOf('a3')));
    });
  });
}
