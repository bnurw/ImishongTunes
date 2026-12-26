import 'package:Bloomee/services/bloomee_updater_tools.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const assets = [
    'https://example.test/imishong_tunes_android_v3.1.3+12_armeabi-v7a.apk',
    'https://example.test/imishong_tunes_android_v3.1.3+12_universal.apk',
    'https://example.test/imishong_tunes_android_v3.1.3+12_x86_64.apk',
    'https://example.test/imishong_tunes_android_v3.1.3+12_arm64-v8a.apk',
  ];

  group('selectAndroidApkUrl', () {
    test('PASS: exact ABI split wins over asset order and universal', () {
      expect(selectAndroidApkUrl(assets, 'arm64-v8a'), contains('arm64-v8a'));
      expect(
          selectAndroidApkUrl(assets, 'armeabi-v7a'), contains('armeabi-v7a'));
      expect(selectAndroidApkUrl(assets, 'x86_64'), contains('x86_64'));
    });

    test('PASS: unknown ABI falls back to universal, never a wrong split',
        () {
      expect(selectAndroidApkUrl(assets, null), contains('universal'));
      expect(selectAndroidApkUrl(assets, 'x86'), contains('universal'));
    });

    test('FAIL: only wrong-ABI splits available returns null', () {
      expect(
        selectAndroidApkUrl(
          const ['https://example.test/app_arm64-v8a.apk'],
          'armeabi-v7a',
        ),
        isNull,
      );
      expect(selectAndroidApkUrl(const [], 'arm64-v8a'), isNull);
    });

    test('PASS: token-less generic APK is the last resort', () {
      expect(
        selectAndroidApkUrl(
          const ['https://example.test/imishong-tunes.apk'],
          'arm64-v8a',
        ),
        contains('imishong-tunes.apk'),
      );
    });
  });

  group('cachedUpdateMatches', () {
    const url = 'https://example.test/app_arm64-v8a.apk';

    test('PASS: exact url/version/build match may be reused', () {
      expect(
        cachedUpdateMatches(
          const {'url': url, 'version': '3.1.3', 'build': '12'},
          url: url,
          version: '3.1.3',
          build: '12',
        ),
        isTrue,
      );
    });

    test('FAIL: stale, partial or foreign cache is never reused', () {
      expect(
        cachedUpdateMatches(null, url: url, version: '3.1.3', build: '12'),
        isFalse,
      );
      expect(
        cachedUpdateMatches(
          const {'url': url, 'version': '3.1.3', 'build': '11'},
          url: url,
          version: '3.1.3',
          build: '12',
        ),
        isFalse,
      );
      expect(
        cachedUpdateMatches(
          const {
            'url': 'https://example.test/app_universal.apk',
            'version': '3.1.3',
            'build': '12',
          },
          url: url,
          version: '3.1.3',
          build: '12',
        ),
        isFalse,
      );
    });
  });

  test('legacy identity is the pre-rebrand application ID', () {
    // Android shows Install (not Update) across this ID change; the app
    // must detect the old package instead of pretending it can update it.
    expect(legacyPackageId, 'ls.bloomee.musicplayer');
    expect(currentPackageId, 'com.imishong.tunes');
    expect(legacyPackageId, isNot(currentPackageId));
  });
}
