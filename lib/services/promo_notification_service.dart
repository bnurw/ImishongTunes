import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/feed/feed_service.dart';
import 'package:Bloomee/services/occasion_messages.dart';
import 'package:Bloomee/services/song_card_image.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:Bloomee/routes/app_router.dart';
import 'package:Bloomee/screens/screen/home_views/notification_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Beautifully arranged system messages, in English, only when they matter:
///
/// 1. Special event / special update — a new announcement in feed.json
///    (urgent or home card) is shown once as a system notification.
/// 2. Win-back — if the user has not come back when the algorithm expects
///    them, a gentle message arrives. Every app open reschedules it
///    3 days ahead at 7 PM, so it only fires after real absence.
///
/// No daily spam. Quiet hours 10 PM–8 AM for non-urgent messages.
/// User can turn it off in Settings → Notifications.
class PromoNotificationService {
  PromoNotificationService._();

  static const _channelId = 'imishong_tunes_messages';
  static const _channelName = 'Imishong Tunes messages';
  static const _winBackId = 9001;
  static const _specialBaseId = 9100;

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  static const _winBackMessages = <(String, String)>[
    (
      '🎧 Your For You missed you',
      'New songs picked for your taste are waiting in Imishong Tunes. '
          'Tap to start listening.'
    ),
    (
      '🔥 Trending now, just for you',
      'See what everyone is listening to today — matched with your taste.'
    ),
    (
      '✨ Something special is waiting',
      'Your personal mix has been refreshed. Come back and press play.'
    ),
  ];

  static Future<bool> isEnabled() async {
    try {
      final dao = SettingsDAO(DBProvider.db);
      return await dao.getSettingBool(SettingKeys.promoNotifications) ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> setEnabled(bool value) async {
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingBool(SettingKeys.promoNotifications, value);
    if (!value) {
      await _ensureInit();
      await _plugin.cancel(_winBackId);
    } else {
      await onAppOpen();
    }
  }

  static Future<void> _ensureInit() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: (response) =>
          _openAnnouncements(),
    );
    _initialized = true;
    // App was opened by tapping a message: go straight to Announcements.
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      _openAnnouncements();
    }
  }

  static NotificationDetails _details(String body,
          {String? cardPath, String? cardTitle}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'Special events, updates and gentle reminders',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          largeIcon:
              cardPath == null ? null : FilePathAndroidBitmap(cardPath),
          styleInformation: cardPath == null
              ? BigTextStyleInformation(body)
              : BigPictureStyleInformation(
                  FilePathAndroidBitmap(cardPath),
                  contentTitle: cardTitle,
                  summaryText: body,
                  hideExpandedLargeIcon: true,
                ),
        ),
      );

  /// Tap on a system message opens the full Announcements page,
  /// where every announcement that arrived is kept in full.
  static void _openAnnouncements() {
    void tryOpen(int attempt) {
      final navigator = AppRouter.globalRouterKey.currentState;
      if (navigator != null) {
        navigator.push(
          MaterialPageRoute(builder: (_) => const NotificationView()),
        );
      } else if (attempt < 20) {
        Future.delayed(
            const Duration(milliseconds: 500), () => tryOpen(attempt + 1));
      }
    }

    tryOpen(0);
  }

  /// Call once on every app open (fire-and-forget).
  static Future<void> onAppOpen() async {
    if (!Platform.isAndroid) return;
    try {
      if (!await isEnabled()) return;
      await _ensureInit();
      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();

      await _scheduleWinBack();
      if (!await _checkServerAnnouncements() &&
          !await _checkOccasionMessage()) {
        await _checkSpecialMessages();
      }
    } catch (e) {
      log('Promo notification skipped: $e', name: 'PromoNotification');
    }
  }

  static Future<void> _scheduleWinBack() async {
    await _plugin.cancel(_winBackId);
    final now = DateTime.now();
    var when = DateTime(now.year, now.month, now.day + 3, 19);
    if (when.isBefore(now)) when = when.add(const Duration(days: 1));
    var (title, body) =
        _winBackMessages[now.day % _winBackMessages.length];
    String? cardPath;
    // A song card, suddenly: top taste pick, name written over the card.
    try {
      final cached = await FeedEngine.instance.cachedFeed();
      final song = cached.where((c) => c.artwork != null).firstOrNull;
      if (song != null) {
        cardPath = await SongCardImage.build(
          imageUrl: song.artwork!,
          title: song.title,
          subtitle: song.primaryArtist,
          fileName: 'winback_song_card.png',
        );
        if (cardPath != null) {
          title = '🎁 A song picked for you';
          body = '${song.title} — ${song.primaryArtist}. '
              'Tap to listen in Imishong Tunes.';
        }
      }
    } catch (_) {
      cardPath = null;
    }
    await _plugin.zonedSchedule(
      _winBackId,
      title,
      body,
      tz.TZDateTime.from(when, tz.local),
      _details(body, cardPath: cardPath, cardTitle: title),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: 'winback',
    );
  }

  /// Nur's announcements from the server (Supabase tunes_announcements).
  /// Insert a row there and, next time the net is on and the app opens,
  /// it arrives as a system message — with an image card if image_url set.
  /// Returns true if a message was shown.
  static Future<bool> _checkServerAnnouncements() async {
    try {
      final connectivity = await Connectivity().checkConnectivity();
      if (connectivity.contains(ConnectivityResult.none)) return false;
      final response = await http.get(
        Uri.parse(
            '${TunesSync.supabaseUrl}/rest/v1/tunes_announcements'
            '?select=id,title,body,image_url,urgent'
            '&order=created_at.desc&limit=5'),
        headers: {
          'apikey': TunesSync.publishableKey,
          'Authorization': 'Bearer ${TunesSync.publishableKey}',
        },
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return false;
      final rows = (jsonDecode(response.body) as List)
          .whereType<Map<String, dynamic>>()
          .toList();
      if (rows.isEmpty) return false;

      final dao = SettingsDAO(DBProvider.db);
      final seenRaw =
          await dao.getSettingStr(SettingKeys.promoNotificationSeenIds);
      final seen = <String>{
        if (seenRaw != null && seenRaw.isNotEmpty)
          ...(jsonDecode(seenRaw) as List).cast<String>(),
      };
      final hour = DateTime.now().hour;
      final quiet = hour >= 22 || hour < 8;

      for (final row in rows) {
        final id = 'server:${row['id']}';
        if (seen.contains(id)) continue;
        final urgent = row['urgent'] == true;
        if (quiet && !urgent) continue;
        final title = '✨ ${row['title']}';
        final body = (row['body'] as String?) ??
            'Open Imishong Tunes to see what is new.';
        String? cardPath;
        final imageUrl = row['image_url'] as String?;
        if (imageUrl != null && imageUrl.isNotEmpty) {
          cardPath = await SongCardImage.build(
            imageUrl: imageUrl,
            title: '${row['title']}',
            subtitle: 'Imishong Tunes',
            fileName: 'announcement_card.png',
          );
        }
        await _plugin.show(
          _specialBaseId + (id.hashCode.abs() % 800),
          title,
          body,
          _details(body, cardPath: cardPath, cardTitle: title),
          payload: id,
        );
        seen.add(id);
        await dao.putSettingStr(
            SettingKeys.promoNotificationSeenIds, jsonEncode(seen.toList()));
        return true;
      }
      return false;
    } catch (e) {
      log('Server announcement skipped: $e', name: 'PromoNotification');
      return false;
    }
  }

  /// Special occasions, all around: Christmas, Eid, Durga Puja, Diwali,
  /// New Year, Father's Day (songs for Baba), Mother's Day, Valentine's,
  /// Pohela Boishakh and more. The song card is matched to what the user
  /// listens to; once per occasion per year.
  static Future<bool> _checkOccasionMessage() async {
    try {
      final now = DateTime.now();
      final active = activeOccasion(now);
      if (active == null) return false;
      final (occasion, date) = active;
      final id = 'occasion:${occasion.id}:${date.year}';

      final dao = SettingsDAO(DBProvider.db);
      final seenRaw =
          await dao.getSettingStr(SettingKeys.promoNotificationSeenIds);
      final seen = <String>{
        if (seenRaw != null && seenRaw.isNotEmpty)
          ...(jsonDecode(seenRaw) as List).cast<String>(),
      };
      if (seen.contains(id)) return false;
      if (now.hour >= 22 || now.hour < 8) return false;

      // Song matched to the occasion + the user's taste feed.
      String? cardPath;
      var body = occasion.body;
      try {
        final cached = await FeedEngine.instance.cachedFeed();
        final withArt = cached.where((c) => c.artwork != null).toList();
        final matched = withArt.where((c) {
          final text = '${c.title} ${c.primaryArtist}'.toLowerCase();
          return occasion.songKeywords.any(text.contains);
        }).firstOrNull;
        final song = matched ?? withArt.firstOrNull;
        if (song != null) {
          cardPath = await SongCardImage.build(
            imageUrl: song.artwork!,
            title: song.title,
            subtitle: song.primaryArtist,
            fileName: 'occasion_card.png',
          );
          if (cardPath != null) {
            body = '${occasion.body} '
                'Now playing for you: ${song.title} — ${song.primaryArtist}.';
          }
        }
      } catch (_) {
        cardPath = null;
      }

      await _plugin.show(
        _specialBaseId + (id.hashCode.abs() % 800),
        occasion.title,
        body,
        _details(body, cardPath: cardPath, cardTitle: occasion.title),
        payload: id,
      );
      seen.add(id);
      await dao.putSettingStr(
          SettingKeys.promoNotificationSeenIds, jsonEncode(seen.toList()));
      return true;
    } catch (e) {
      log('Occasion message skipped: $e', name: 'PromoNotification');
      return false;
    }
  }

  static Future<void> _checkSpecialMessages() async {
    // Only when the net is on, like the messages Nur saw.
    final connectivity = await Connectivity().checkConnectivity();
    if (connectivity.contains(ConnectivityResult.none)) return;

    final items = await FeedService().refresh() ??
        await FeedService().cached();
    final special = items.where((i) => !i.draft && (i.urgent || i.home));
    if (special.isEmpty) return;

    final dao = SettingsDAO(DBProvider.db);
    final seenRaw =
        await dao.getSettingStr(SettingKeys.promoNotificationSeenIds);
    final seen = <String>{
      if (seenRaw != null && seenRaw.isNotEmpty)
        ...(jsonDecode(seenRaw) as List).cast<String>(),
    };

    final hour = DateTime.now().hour;
    final quiet = hour >= 22 || hour < 8;

    for (final item in special) {
      if (seen.contains(item.id)) continue;
      if (quiet && !item.urgent) continue;
      final title = '✨ ${item.title.resolve(const Locale('en'))}';
      final body = item.body?.resolve(const Locale('en')) ??
          'Open Imishong Tunes to see what is new.';
      String? cardPath;
      if (item.image != null) {
        cardPath = await SongCardImage.build(
          imageUrl: item.image!,
          title: item.title.resolve(const Locale('en')),
          subtitle: 'Imishong Tunes',
          fileName: 'special_card.png',
        );
      }
      await _plugin.show(
        _specialBaseId + (item.id.hashCode.abs() % 800),
        title,
        body,
        _details(body, cardPath: cardPath, cardTitle: title),
        payload: 'special:${item.id}',
      );
      seen.add(item.id);
      break; // One special message at a time.
    }
    await dao.putSettingStr(
        SettingKeys.promoNotificationSeenIds, jsonEncode(seen.toList()));
  }
}

