import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/core/feed/listener_signals.dart';

export 'package:Bloomee/core/feed/listener_signals.dart'
    show
        PlayInitiation,
        PlayOrigin,
        PlayOriginDetail,
        PlaybackContext,
        classifyPlayOrigin,
        classifyPlayOriginDetail;

/// Ordered record of every song opened: which song, from where, when.
/// Newest first, capped, stored locally.
class VisitEntry {
  final String songId;
  final String title;
  final String artist;
  final String source; // playlist/track/home/search/history...
  final DateTime at;

  /// P0-1 active/programmed classification. Null in entries stored
  /// before P0-1 (neutral, never guessed); [record] fills it for
  /// new entries -- from [originDetail] when present, else from
  /// [source] alone (legacy fallback).
  final PlayOrigin? origin;

  /// Full P0-1 detail (entry source + initiation + context, Nur
  /// 2026-12-26) when the caller recorded it. [origin] is derived
  /// from it; the detail is stored so the classification can be
  /// re-derived, not just trusted. Null in older entries.
  final PlayOriginDetail? originDetail;
  const VisitEntry(this.songId, this.title, this.artist, this.source, this.at,
      {this.origin, this.originDetail});

  VisitEntry withOrigin(PlayOrigin value) => VisitEntry(
      songId, title, artist, source, at,
      origin: value, originDetail: originDetail);

  VisitEntry withOriginDetail(PlayOriginDetail value) => VisitEntry(
      songId, title, artist, source, at,
      origin: value.origin, originDetail: value);

  Map<String, dynamic> toJson() => {
        'id': songId,
        'title': title,
        'artist': artist,
        'source': source,
        'at': at.toIso8601String(),
        if (origin != null) 'origin': origin!.name,
        if (originDetail != null) 'originDetail': originDetail!.toJson(),
      };
  static VisitEntry? fromJson(Map<String, dynamic> j) {
    final at = DateTime.tryParse(j['at']?.toString() ?? '');
    if (at == null) return null;
    final detail = PlayOriginDetail.fromJson(j['originDetail']);
    return VisitEntry(j['id']?.toString() ?? '', j['title']?.toString() ?? '',
        j['artist']?.toString() ?? '', j['source']?.toString() ?? '', at,
        // Stored summary wins; detail only fills a missing summary.
        // Both missing (legacy entry) stays null -- never guessed.
        origin: playOriginFromName(j['origin']) ?? detail?.origin,
        originDetail: detail);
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
    // New visits always carry an origin. A recorded detail
    // (entry + initiation + context) decides -- home-feed tap is
    // active, playlist autoplay programmed -- and wins over any
    // summary the caller derived from the source name alone.
    // Without a detail, the legacy source-only classification
    // applies; unknown source is unknown (programmed weight
    // downstream), never active.
    if (entry.originDetail != null) {
      entry = entry.withOriginDetail(entry.originDetail!);
    } else if (entry.origin == null) {
      entry = entry.withOrigin(classifyPlayOrigin(entry.source));
    }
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
