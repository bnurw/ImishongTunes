import 'dart:convert';
import 'dart:developer';
import 'dart:io';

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

  // v2: the v1 channel was created at default importance and Android
  // never raises a channel's importance afterwards — occasion
  // greetings need heads-up, like other music apps' New Year card.
  static const _channelId = 'imishong_tunes_messages_v2';
  static const _channelName = 'Imishong Tunes messages';
  static const _winBackId = 9001;
  static const _specialBaseId = 9100;
  static const _occasionBaseId = 9200;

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
          _openForPayload(response.payload),
    );
    _initialized = true;
    // App was opened by tapping a message: go where it points.
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      _openForPayload(launch?.notificationResponse?.payload);
    }
  }

  static NotificationDetails _details(String body,
          {String? cardPath, String? cardTitle}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'Special events, updates and gentle reminders',
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.message,
          visibility: NotificationVisibility.public,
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

  /// Occasion greetings open Home (the occasion mix is there);
  /// announcements open the full Announcements page.
  static void _openForPayload(String? payload) {
    if (payload != null && payload.startsWith('occasion:')) {
      void tryGo(int attempt) {
        try {
          AppRouter.globalRouter.go('/Explore');
        } catch (_) {
          if (attempt < 20) {
            Future.delayed(
                const Duration(milliseconds: 500), () => tryGo(attempt + 1));
          }
        }
      }

      tryGo(0);
      return;
    }
    _openAnnouncements();
  }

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
      final permitted = await _ensurePermission();

      await _scheduleWinBack();
      // Schedule occasion greetings ahead (eve 10 AM, day 9 AM) so
      // they arrive even if the app is not opened that day — the
      // New Year card other music apps send on Dec 31 morning.
      await _scheduleOccasions();
      if (!permitted) return; // Never mark anything seen undelivered.
      // Date-bound occasion first; an announcement can wait an open,
      // New Year's Eve cannot.
      if (!await _checkOccasionMessage() &&
          !await _checkServerAnnouncements()) {
        await _checkSpecialMessages();
      }
    } catch (e) {
      log('Promo notification skipped: $e', name: 'PromoNotification');
    }
  }

  static DateTime? _lastResumeCheck;

  /// Back from background: a greeting/announcement that became due
  /// while away still reaches the shade (30-min throttle).
  static Future<void> onAppResumed() async {
    if (!Platform.isAndroid) return;
    final now = DateTime.now();
    if (_lastResumeCheck != null &&
        now.difference(_lastResumeCheck!) < const Duration(minutes: 30)) {
      return;
    }
    _lastResumeCheck = now;
    try {
      if (!await isEnabled()) return;
      await _ensureInit();
      if (!await _ensurePermission()) return;
      if (!await _checkOccasionMessage()) {
        await _checkServerAnnouncements();
      }
    } catch (e) {
      log('Promo resume check skipped: $e', name: 'PromoNotification');
    }
  }

  /// True only when notifications will actually be delivered.
  /// Requesting needs a running activity — callers run after the
  /// first frame (see main.dart), never pre-runApp.
  static Future<bool> _ensurePermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    if (await android.areNotificationsEnabled() ?? false) return true;
    return await android.requestNotificationsPermission() ?? false;
  }

  static int _occasionNotificationId(String id) =>
      _occasionBaseId + (id.hashCode.abs() % 400);

  /// Eve greeting (day before, 10 AM) + occasion day (9 AM) for the
  /// next few occasions. Same stable ids every open, so rescheduling
  /// replaces instead of duplicating; already-seen ones are skipped.
  static Future<void> _scheduleOccasions() async {
    try {
      final now = DateTime.now();
      final dao = SettingsDAO(DBProvider.db);
      final seenRaw =
          await dao.getSettingStr(SettingKeys.promoNotificationSeenIds);
      final seen = <String>{
        if (seenRaw != null && seenRaw.isNotEmpty)
          ...(jsonDecode(seenRaw) as List).cast<String>(),
      };
      for (final (occasion, date) in upcomingOccasions(now)) {
        final eve = DateTime(date.year, date.month, date.day - 1, 10);
        final day = DateTime(date.year, date.month, date.day, 9);
        final slots = <(DateTime, bool)>[
          if (occasion.eveTitle != null) (eve, true),
          (day, false),
        ];
        for (final (when, isEve) in slots) {
          final id =
              'occasion:${occasion.id}${isEve ? '-eve' : ''}:${date.year}';
          if (seen.contains(id) || !when.isAfter(now)) continue;
          final (title, body, _) =
              occasionMessageFor(occasion, date, when);
          await _plugin.cancel(_occasionNotificationId(id));
          await _plugin.zonedSchedule(
            _occasionNotificationId(id),
            title,
            body,
            tz.TZDateTime.from(when.toUtc(), tz.UTC),
            _details(body, cardTitle: title),
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            uiLocalNotificationDateInterpretation:
                UILocalNotificationDateInterpretation.absoluteTime,
            payload: id,
          );
        }
      }
    } catch (e) {
      log('Occasion scheduling skipped: $e', name: 'PromoNotification');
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
      tz.TZDateTime.from(when.toUtc(), tz.UTC),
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
      if (occasionMessageTooEarly(occasion, date, now)) return false;
      final (title, messageBody, isEve) =
          occasionMessageFor(occasion, date, now);
      final id =
          'occasion:${occasion.id}${isEve ? '-eve' : ''}:${date.year}';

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
      var body = messageBody;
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
            body = '$messageBody '
                'Now playing for you: ${song.title} — ${song.primaryArtist}.';
          }
        }
      } catch (_) {
        cardPath = null;
      }

      // Cancel the scheduled copy first: shown now, not twice.
      await _plugin.cancel(_occasionNotificationId(id));
      await _plugin.show(
        _occasionNotificationId(id),
        title,
        body,
        _details(body, cardPath: cardPath, cardTitle: title),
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

