import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:Bloomee/services/download/download_reconcile.dart';
import 'package:Bloomee/services/local_music_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';

void main() {
  group('isAppDownloadFileName', () {
    test('matches the Rust downloader naming pattern', () {
      expect(
        isAppDownloadFileName(
            'Never Be Lonely - America [1a2b3c4d].m4a'),
        isTrue,
      );
      expect(isAppDownloadFileName('Song - Artist [deadbeef].mp3'), isTrue);
      expect(
        isAppDownloadFileName(
            '/storage/emulated/0/Download/Song - Artist [0123abcd].opus'),
        isTrue,
      );
    });

    test('does not claim the user\'s own music', () {
      expect(isAppDownloadFileName('Never Be Lonely.mp3'), isFalse);
      expect(isAppDownloadFileName('Song [live].mp3'), isFalse);
      expect(isAppDownloadFileName('Song [1234567].mp3'), isFalse);
      expect(isAppDownloadFileName('Song [123456789].mp3'), isFalse);
      expect(isAppDownloadFileName('Song [ABCDEF12].mp3'), isFalse);
      expect(isAppDownloadFileName('Song [1a2b3c4d] extra.mp3'), isFalse);
    });
  });

  group('adoptedDownloadMediaId', () {
    test('is stable, unique per path, and never a local:: id', () {
      const path = '/storage/emulated/0/Download/Song - Artist [1a2b3c4d].m4a';
      expect(adoptedDownloadMediaId(path), adoptedDownloadMediaId(path));
      expect(
        adoptedDownloadMediaId(path),
        isNot(adoptedDownloadMediaId('/other/Song - Artist [1a2b3c4d].m4a')),
      );
      // local:: ids are excluded from the Offline list; adopted downloads
      // must not use one or they would vanish from Offline again.
      expect(isLocalMediaId(adoptedDownloadMediaId(path)), isFalse);
    });
  });

  group('isRecordedDownloadFile', () {
    const assetPath =
        '/storage/emulated/0/Download/Never Be Lonely - America [1a2b3c4d].m4a';

    test('matches by exact path', () {
      expect(
        isRecordedDownloadFile(
          assetPath,
          downloadedPaths: {assetPath},
          downloadedFileNames: const {},
        ),
        isTrue,
      );
    });

    test('matches SAF downloads by recorded file name', () {
      // SAF records store a content:// document URI, so the joined record
      // path never equals the MediaStore asset path; the file name (with
      // only an 8-hex hash of the track id) is the link.
      expect(
        isRecordedDownloadFile(
          assetPath,
          downloadedPaths: const {},
          downloadedFileNames: {
            'Never Be Lonely - America [1a2b3c4d].m4a'
          },
        ),
        isTrue,
      );
    });

    test('does not match a different song with the same title', () {
      expect(
        isRecordedDownloadFile(
          assetPath,
          downloadedPaths: const {},
          downloadedFileNames: {'Never Be Lonely - Housenick [9f8e7d6c].m4a'},
        ),
        isFalse,
      );
    });
  });

  group('cover art fallback', () {
    test('audio assets may use the MediaStore album-art thumbnail', () {
      expect(
        LocalMusicService.supportsPhotoManagerThumbnail(AssetType.audio),
        isTrue,
      );
      expect(
        LocalMusicService.supportsPhotoManagerThumbnail(AssetType.image),
        isTrue,
      );
      expect(
        LocalMusicService.supportsPhotoManagerThumbnail(AssetType.other),
        isFalse,
      );
    });
  });
}
