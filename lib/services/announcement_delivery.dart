import 'dart:async';
import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

/// Delivery timing for server announcements (Nur, 2026-12-26,
/// corrected same day):
///
/// * A brand-new user sees What's New IMMEDIATELY on install — an
///   announcement that already existed at first launch shows the
///   features straight away, no delay barrier.
/// * A regular announcement published after install is delivered
///   when the user has gone offline and come back online, appearing
///   in the notification tab. A bounded fallback keeps it from
///   never arriving if the device simply never goes offline.
/// * Urgent announcements are never delayed.
/// * The reconnect policy is set on the server
///   (`tunes_feature_flags` key `announcement_delivery`, value
///   jsonb), so it can be retuned without a new APK. The legacy
///   `newUserDelayHours` server field is ignored.
class AnnouncementDeliveryPolicy {
  /// Require an observed offline → online transition after a
  /// regular (post-install) announcement is published.
  final bool requireReconnect;

  /// If no reconnect happens, deliver anyway this many hours after
  /// publication (announcements expire server-side; a gate that can
  /// starve forever would silently swallow them).
  final int reconnectFallbackHours;

  const AnnouncementDeliveryPolicy({
    this.requireReconnect = true,
    this.reconnectFallbackHours = 48,
  });

  /// Parse the server value; anything malformed falls back to the
  /// defaults as a whole (never a half-applied policy). Unknown and
  /// legacy fields (e.g. `newUserDelayHours`) are ignored.
  factory AnnouncementDeliveryPolicy.fromServerValue(Object? value) {
    if (value is! Map) return const AnnouncementDeliveryPolicy();
    final fallback = value['reconnectFallbackHours'];
    final reconnect = value['requireReconnect'];
    if (fallback != null &&
        (fallback is! num || fallback < 0 || fallback > 24 * 30)) {
      return const AnnouncementDeliveryPolicy();
    }
    if (reconnect != null && reconnect is! bool) {
      return const AnnouncementDeliveryPolicy();
    }
    return AnnouncementDeliveryPolicy(
      requireReconnect: reconnect ?? true,
      reconnectFallbackHours: (fallback as num?)?.toInt() ?? 48,
    );
  }
}

/// Pure gate (testable): may [announcement] be shown at [now]?
bool isAnnouncementDeliverable({
  required ServerAnnouncement announcement,
  required DateTime firstSeenAt,
  required DateTime now,
  required DateTime? lastReconnectAt,
  AnnouncementDeliveryPolicy policy = const AnnouncementDeliveryPolicy(),
}) {
  if (announcement.urgent) return true;
  final createdAt = announcement.createdAt;
  // What's New: already existed at first launch (or no timestamp)
  // → a new user sees the features immediately on install.
  if (createdAt == null || !createdAt.isAfter(firstSeenAt)) return true;
  // Regular announcement published after install: deliver on the
  // first offline → online transition at/after publication, or
  // after the bounded fallback so it cannot starve.
  if (!policy.requireReconnect) return true;
  if (lastReconnectAt != null && !lastReconnectAt.isBefore(createdAt)) {
    return true;
  }
  return !now.isBefore(
      createdAt.add(Duration(hours: policy.reconnectFallbackHours)));
}

/// Only the latest What's New is shown (Nur, 2026-12-26: old + new
/// together is messy). Urgent announcements always show; among the
/// rest only the newest by publication time is kept.
List<ServerAnnouncement> latestWhatsNewOnly(
    List<ServerAnnouncement> items) {
  final urgent = items.where((a) => a.urgent).toList();
  final regular = items.where((a) => !a.urgent).toList()
    ..sort((a, b) => (b.createdAt ?? DateTime.utc(1970))
        .compareTo(a.createdAt ?? DateTime.utc(1970)));
  return [...urgent, if (regular.isNotEmpty) regular.first];
}

/// Records first launch + connectivity transitions and applies the
/// gate. All state is device-local settings; nothing is uploaded.
class AnnouncementDeliveryService {
  AnnouncementDeliveryService._();
  static final AnnouncementDeliveryService instance =
      AnnouncementDeliveryService._();

  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _started = false;

  SettingsDAO get _settings => SettingsDAO(DBProvider.db);

  /// Call once after the database is ready (main, after bootstrap).
  /// Non-blocking and fail-open: any error leaves announcements
  /// behaving as before rather than breaking startup.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      await _ensureFirstSeen();
      await _observeConnectivity();
    } catch (_) {
      // Best-effort; the gate defaults to deliverable on missing state.
    }
  }

  /// Cancels the connectivity subscription and allows [start] to run
  /// again. The singleton normally lives for the app's lifetime, so
  /// this is for teardown/tests rather than routine use.
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    _started = false;
  }

  Future<DateTime> _ensureFirstSeen() async {
    final raw = await _settings.getSettingStr(SettingKeys.firstSeenAt);
    final parsed = raw == null ? null : DateTime.tryParse(raw);
    if (parsed != null) return parsed;
    final now = DateTime.now().toUtc();
    await _settings.putSettingStr(
        SettingKeys.firstSeenAt, now.toIso8601String());
    return now;
  }

  Future<void> _observeConnectivity() async {
    final connectivity = Connectivity();
    final current = await connectivity.checkConnectivity();
    await _recordConnectivity(_isOnline(current));
    await _subscription?.cancel();
    _subscription =
        connectivity.onConnectivityChanged.listen((results) async {
      try {
        await _recordConnectivity(_isOnline(results));
      } catch (_) {}
    });
  }

  bool _isOnline(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  /// Persist last known state so an offline → online transition that
  /// happens while the app is closed still counts on next launch.
  Future<void> _recordConnectivity(bool online) async {
    final raw =
        await _settings.getSettingStr(SettingKeys.lastConnectivityOnline);
    final wasOnline = raw == null ? null : raw == 'true';
    if (online && wasOnline == false) {
      await _settings.putSettingStr(SettingKeys.lastReconnectAt,
          DateTime.now().toUtc().toIso8601String());
    }
    await _settings.putSettingStr(
        SettingKeys.lastConnectivityOnline, '$online');
  }

  Future<AnnouncementDeliveryPolicy> _fetchPolicy() async {
    try {
      final response = await http.get(
        Uri.parse('${TunesSync.supabaseUrl}/rest/v1/tunes_feature_flags'
            '?select=value&key=eq.announcement_delivery&enabled=eq.true'
            '&limit=1'),
        headers: {
          'apikey': TunesSync.publishableKey,
          'Authorization': 'Bearer ${TunesSync.publishableKey}',
        },
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        return const AnnouncementDeliveryPolicy();
      }
      final rows = jsonDecode(response.body) as List;
      if (rows.isEmpty) return const AnnouncementDeliveryPolicy();
      return AnnouncementDeliveryPolicy.fromServerValue(
          (rows.first as Map)['value']);
    } catch (_) {
      return const AnnouncementDeliveryPolicy();
    }
  }

  /// Announcements whose delivery time has arrived for this device.
  /// Fail-open: missing/corrupt local state never hides everything.
  Future<List<ServerAnnouncement>> fetchDeliverable() async {
    final all = await fetchServerAnnouncements();
    if (all.isEmpty) return all;
    try {
      final firstSeenAt = await _ensureFirstSeen();
      final rawReconnect =
          await _settings.getSettingStr(SettingKeys.lastReconnectAt);
      final lastReconnectAt =
          rawReconnect == null ? null : DateTime.tryParse(rawReconnect);
      final policy = await _fetchPolicy();
      final now = DateTime.now().toUtc();
      return latestWhatsNewOnly(all
          .where((a) => isAnnouncementDeliverable(
                announcement: a,
                firstSeenAt: firstSeenAt,
                now: now,
                lastReconnectAt: lastReconnectAt,
                policy: policy,
              ))
          .toList());
    } catch (_) {
      return latestWhatsNewOnly(all);
    }
  }
}
