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
Future<Set<String>> loadHiddenAnnouncementIds({SettingsDAO? settings}) =>
    _loadAnnouncementIds(SettingKeys.hiddenServerAnnouncements,
        settings: settings);

/// Server announcements already opened on this device. Opening the
/// inbox tab does NOT mark these read; only opening the announcement
/// itself does (mail-style, Nur 2026-12-26).
Future<Set<String>> loadSeenAnnouncementIds({SettingsDAO? settings}) =>
    _loadAnnouncementIds(SettingKeys.seenServerAnnouncements,
        settings: settings);

Future<Set<String>> _loadAnnouncementIds(String key,
    {SettingsDAO? settings}) async {
  try {
    // Callers that already hold a SettingsDAO (the notification
    // cubit) pass it in, so announcement read state lives in the
    // same store as the rest of the inbox state instead of silently
    // depending on the global database being ready.
    final raw =
        await (settings ?? SettingsDAO(DBProvider.db)).getSettingStr(key);
    if (raw == null || raw.isEmpty) return {};
    return (jsonDecode(raw) as List).map((e) => '$e').toSet();
  } catch (_) {
    return {};
  }
}

Future<void> saveHiddenAnnouncementIds(Set<String> ids,
        {SettingsDAO? settings}) =>
    _saveAnnouncementIds(SettingKeys.hiddenServerAnnouncements, ids,
        settings: settings);

Future<void> saveSeenAnnouncementIds(Set<String> ids,
        {SettingsDAO? settings}) =>
    _saveAnnouncementIds(SettingKeys.seenServerAnnouncements, ids,
        settings: settings);

Future<void> _saveAnnouncementIds(String key, Set<String> ids,
    {SettingsDAO? settings}) async {
  try {
    // Cap so the record cannot grow without bound; announcements
    // expire server-side long before this matters.
    final kept = ids.length > 200 ? ids.skip(ids.length - 200) : ids;
    await (settings ?? SettingsDAO(DBProvider.db))
        .putSettingStr(key, jsonEncode(kept.toList()));
  } catch (_) {
    // Hiding is best-effort; a failed save must not break the inbox.
  }
}

/// Ids of [announcements] that are unread on this device: neither
/// opened nor swiped away. Pure, so the red-dot rule is testable
/// without the network or the database.
Set<String> unreadAnnouncementIds(
  List<ServerAnnouncement> announcements, {
  required Set<String> seenIds,
  required Set<String> hiddenIds,
}) =>
    {
      for (final a in announcements)
        if (!seenIds.contains(a.id) && !hiddenIds.contains(a.id)) a.id,
    };

/// One headed section of an announcement body: a heading (e.g.
/// "Notification updated") with its text under it. [heading] is null
/// for the preamble, or for a plain body with no headings at all.
class AnnouncementSection {
  final String? heading;
  final String text;
  const AnnouncementSection({this.heading, required this.text});
}

/// Parses an announcement body into headed sections so the detail
/// page can present them one by one (Nur, 2026-12-26).
///
/// Server body format expectation: one section per feature, heading
/// on its own line, text under it, blank line between sections:
///
///     ## Notification updated
///     What changed...
///
///     ## Swipe updated
///     What changed...
///
/// Accepted heading forms: markdown (`## Heading`), a bold-only line
/// (`**Heading**`), a short line ending in `:` (`Heading:`), or —
/// as a fallback for hand-written bodies — a short line (≤48 chars,
/// ≤6 words, no sentence punctuation) at the start or after a blank
/// line, followed by text. A plain body without headings falls back
/// gracefully to a single unheaded section. Inline `**bold**`
/// markers in text are stripped for display. Pure and testable.
List<AnnouncementSection> parseAnnouncementSections(String body) {
  final lines = body.replaceAll('\r\n', '\n').split('\n');
  final sections = <AnnouncementSection>[];
  String? heading;
  var textLines = <String>[];

  void flush() {
    final text = textLines.join('\n').trim();
    if (heading != null || text.isNotEmpty) {
      sections.add(AnnouncementSection(heading: heading, text: text));
    }
    heading = null;
    textLines = <String>[];
  }

  String clean(String s) =>
      s.replaceAll('**', '').replaceAll('__', '').trim();

  String? headingOf(int i) {
    final line = lines[i].trim();
    if (line.isEmpty) return null;
    final markdown = RegExp(r'^#{1,6}\s+(.+?)\s*#*$').firstMatch(line);
    if (markdown != null) return clean(markdown.group(1)!);
    final bold = RegExp(r'^(?:\*\*|__)(.+?)(?:\*\*|__):?$').firstMatch(line);
    if (bold != null) return clean(bold.group(1)!);
    // "Heading:" on its own short line.
    if (line.endsWith(':') && line.length <= 60 && !line.contains('. ')) {
      return clean(line.substring(0, line.length - 1));
    }
    // Fallback heading line: short, no sentence punctuation, at the
    // start or after a blank line, with text following it. Bullets
    // and numbered items are text, never headings.
    final afterBlank = i == 0 || lines[i - 1].trim().isEmpty;
    final hasTextAfter =
        lines.skip(i + 1).any((l) => l.trim().isNotEmpty);
    if (afterBlank &&
        hasTextAfter &&
        line.length <= 48 &&
        line.split(RegExp(r'\s+')).length <= 6 &&
        !RegExp(r'[.!?;,]$').hasMatch(line) &&
        !RegExp(r'^([-*•]|\d+[.)])\s').hasMatch(line)) {
      return clean(line);
    }
    return null;
  }

  for (var i = 0; i < lines.length; i++) {
    final h = headingOf(i);
    if (h != null && h.isNotEmpty) {
      flush();
      heading = h;
    } else {
      textLines.add(clean(lines[i]));
    }
  }
  flush();
  if (sections.isEmpty) {
    return [AnnouncementSection(text: body.trim())];
  }
  return sections;
}

/// One-line preview for the mail row: the first section's text (or
/// its heading when there is no text), markers stripped.
String? announcementSnippet(String? body) {
  if (body == null || body.trim().isEmpty) return null;
  for (final section in parseAnnouncementSections(body)) {
    final source = section.text.isNotEmpty ? section.text : section.heading;
    if (source == null || source.isEmpty) continue;
    return source.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
  return null;
}
