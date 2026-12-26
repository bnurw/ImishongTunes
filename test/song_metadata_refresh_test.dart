import 'package:Bloomee/services/song_metadata_refresh_service.dart';
import 'package:Bloomee/src/rust/api/plugin/models.dart';
import 'package:flutter_test/flutter_test.dart';

Track track({
  String id = 'ytmusic:abc',
  String title = 'Jingle Bell Rock',
  int? durationMs = 129000,
  String artist = 'Bobby Helms',
}) {
  return Track(
    id: id,
    title: title,
    artists: [ArtistSummary(id: 'a1', name: artist)],
    thumbnail: const Artwork(url: '', layout: ImageLayout.square),
    isExplicit: false,
    durationMs: durationMs == null ? null : BigInt.from(durationMs),
  );
}

void main() {
  group('metadataIdentityRejection', () {
    test('same id, sane metadata passes', () {
      expect(metadataIdentityRejection(track(), track()), isNull);
    });

    test('different id is rejected (Smart Replace territory)', () {
      expect(
        metadataIdentityRejection(track(), track(id: 'ytmusic:xyz')),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('empty title is rejected', () {
      expect(
        metadataIdentityRejection(track(), track(title: '  ')),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('duration jump means different recording, rejected', () {
      expect(
        metadataIdentityRejection(track(), track(durationMs: 240000)),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('small duration wobble passes', () {
      expect(
        metadataIdentityRejection(track(), track(durationMs: 131000)),
        isNull,
      );
    });

    test('unknown refreshed duration passes (no proof of mismatch)', () {
      expect(
        metadataIdentityRejection(track(), track(durationMs: null)),
        isNull,
      );
    });

    // Duration threshold boundaries (Nur review 2026-12-26):
    // allowed wobble = 10% clamped to [3s, 30s].
    test('short song: +9s on 30s (+30%) rejected, was passing before', () {
      expect(
        metadataIdentityRejection(
          track(durationMs: 30000),
          track(durationMs: 39000),
        ),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('short song: +3s on 30s passes, +3.1s rejected', () {
      expect(
        metadataIdentityRejection(
          track(durationMs: 30000),
          track(durationMs: 33000),
        ),
        isNull,
      );
      expect(
        metadataIdentityRejection(
          track(durationMs: 30000),
          track(durationMs: 33100),
        ),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('normal song: 10% boundary on 129s', () {
      expect(
        metadataIdentityRejection(track(), track(durationMs: 141900)),
        isNull,
      );
      expect(
        metadataIdentityRejection(track(), track(durationMs: 142000)),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('long song: +30s on 600s passes, +31s rejected (cap)', () {
      expect(
        metadataIdentityRejection(
          track(durationMs: 600000),
          track(durationMs: 630000),
        ),
        isNull,
      );
      expect(
        metadataIdentityRejection(
          track(durationMs: 600000),
          track(durationMs: 631000),
        ),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('both title and artist completely different rejected', () {
      expect(
        metadataIdentityRejection(
          track(),
          track(title: 'Completely Other Song', artist: 'Someone Else'),
        ),
        SongMetadataRefreshStatus.identityMismatch,
      );
    });

    test('title fixed, artist same passes', () {
      expect(
        metadataIdentityRejection(track(), track(title: 'Jingle Bell')),
        isNull,
      );
    });

    test('artist fixed, title same passes', () {
      expect(
        metadataIdentityRejection(track(), track(artist: 'B. Helms')),
        isNull,
      );
    });
  });
}
