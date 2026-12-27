import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the media-notification contract (Pixel-style shade card):
/// SystemUI renders it from the MediaSession, so the session must carry
/// transport + heart controls and the app must hold POST_NOTIFICATIONS.
void main() {
  final player = File('lib/services/bloomee_player.dart').readAsStringSync();
  final manifest =
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  test('manifest declares media playback service + notification permission',
      () {
    expect(manifest, contains('android.permission.POST_NOTIFICATIONS'));
    expect(manifest, contains('FOREGROUND_SERVICE_MEDIA_PLAYBACK'));
    expect(manifest, contains('com.ryanheise.audioservice.AudioService'));
    expect(manifest, contains('android.media.browse.MediaBrowserService'));
  });

  test('playback state carries transport, seek and heart controls', () {
    expect(player, contains('MediaControl.skipToPrevious'));
    expect(player, contains('MediaControl.skipToNext'));
    expect(player, contains('MediaAction.seek'));
    expect(player, contains("name: 'imishong.favorite'"));
    expect(player, contains('drawable/ic_stat_favorite'));
    expect(player, contains('androidCompactActionIndices: const [0, 1, 2]'));
  });

  test('notification permission is requested on first play, not bootstrap',
      () {
    expect(player, contains('_requestNotificationPermissionOnce()'));
    expect(player, contains('Permission.notification.request()'));
  });

  test('heart drawables exist', () {
    expect(
        File('android/app/src/main/res/drawable/ic_stat_favorite.xml')
            .existsSync(),
        isTrue);
    expect(
        File('android/app/src/main/res/drawable/ic_stat_favorite_border.xml')
            .existsSync(),
        isTrue);
  });
}
