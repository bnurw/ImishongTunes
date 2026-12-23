import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';

/// Ordered record of every song opened: which song, from where, when.
/// Newest first, capped, stored locally.
class VisitEntry {
  final String songId;
  final String title;
  final String artist;
  final String source; // playlist/track/home/search/history...
  final DateTime at;
  const VisitEntry(this.songId, this.title, this.artist, this.source, this.at);
  Map<String, dynamic> toJson() => {
        'id': songId,
        'title': title,
        'artist': artist,
        'source': source,
        'at': at.toIso8601String(),
      };
  static VisitEntry? fromJson(Map<String, dynamic> j) {
    final at = DateTime.tryParse(j['at']?.toString() ?? '');
    if (at == null) return null;
    return VisitEntry(j['id']?.toString() ?? '', j['title']?.toString() ?? '',
        j['artist']?.toString() ?? '', j['source']?.toString() ?? '', at);
  }
}

class VisitHistoryService {
  static const maxEntries = 500;

  static Future<List<VisitEntry>> load() async {
    final dao = SettingsDAO(DBProvider.db);
    final raw = await dao.getSettingStr(SettingKeys.visitHistory) ?? '[]';
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map<String, dynamic>>()
            .map(VisitEntry.fromJson)
            .whereType<VisitEntry>()
            .toList();
      }
    } catch (_) {}
    return [];
  }

  static Future<void> record(VisitEntry entry) async {
    if (entry.songId.isEmpty) return;
    final entries = await load();
    // Consecutive replays/retries of the same song are one visit.
    if (entries.isNotEmpty && entries.first.songId == entry.songId) return;
    entries.insert(0, entry);
    final capped = entries.take(maxEntries).toList();
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingStr(
        SettingKeys.visitHistory, jsonEncode(capped.map((e) => e.toJson()).toList()));
  }
}
