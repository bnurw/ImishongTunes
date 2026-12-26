import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:http/http.dart' as http;

/// One announcement Nur published on the server.
class ServerAnnouncement {
  final String id;
  final String title;
  final String? body;
  final String? imageUrl;
  final String? linkUrl;
  final String? linkLabel;
  final bool urgent;
  final DateTime? createdAt;

  const ServerAnnouncement({
    required this.id,
    required this.title,
    this.body,
    this.imageUrl,
    this.linkUrl,
    this.linkLabel,
    this.urgent = false,
    this.createdAt,
  });
}

/// All live announcements, newest first — shown in the inbox so users
/// can see more announcements, not only the system message.
Future<List<ServerAnnouncement>> fetchServerAnnouncements() async {
  try {
    final response = await http.get(
      Uri.parse('${TunesSync.supabaseUrl}/rest/v1/tunes_announcements'
          '?select=id,title,body,image_url,link_url,link_label,urgent,created_at'
          '&order=created_at.desc&limit=50'),
      headers: {
        'apikey': TunesSync.publishableKey,
        'Authorization': 'Bearer ${TunesSync.publishableKey}',
      },
    ).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return const [];
    return (jsonDecode(response.body) as List)
        .whereType<Map<String, dynamic>>()
        .map((row) => ServerAnnouncement(
              id: '${row['id']}',
              title: '${row['title']}',
              body: row['body'] as String?,
              imageUrl: row['image_url'] as String?,
              linkUrl: row['link_url'] as String?,
              linkLabel: row['link_label'] as String?,
              urgent: row['urgent'] == true,
              createdAt: DateTime.tryParse('${row['created_at']}'),
            ))
        .toList();
  } catch (_) {
    return const [];
  }
}

/// Server announcements swiped away on this device. Hidden locally
/// only — nothing is deleted on the server, so other devices and a
/// reinstall still see the announcement until it expires.
Future<Set<String>> loadHiddenAnnouncementIds() async {
  try {
    final raw = await SettingsDAO(DBProvider.db)
        .getSettingStr(SettingKeys.hiddenServerAnnouncements);
    if (raw == null || raw.isEmpty) return {};
    return (jsonDecode(raw) as List).map((e) => '$e').toSet();
  } catch (_) {
    return {};
  }
}

Future<void> saveHiddenAnnouncementIds(Set<String> ids) async {
  try {
    // Cap so the record cannot grow without bound; announcements
    // expire server-side long before this matters.
    final kept = ids.length > 200 ? ids.skip(ids.length - 200) : ids;
    await SettingsDAO(DBProvider.db).putSettingStr(
        SettingKeys.hiddenServerAnnouncements, jsonEncode(kept.toList()));
  } catch (_) {
    // Hiding is best-effort; a failed save must not break the inbox.
  }
}
