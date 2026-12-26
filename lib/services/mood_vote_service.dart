import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/intelligence/mood_vote.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/services/learning_service.dart';
import 'package:Bloomee/core/feed/sync_queue.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/sync_service.dart';

/// Mood votes, offline-safe (Step 7): always stored on device first;
/// signed-in votes upload to tunes_mood_votes, or queue FIFO when the
/// server is unreachable. Guest votes stay on the device only and are
/// never queued for upload under a later account.
class MoodVoteService {
  static Future<Map<String, String>> loadVotes() async {
    final dao = SettingsDAO(DBProvider.db);
    final raw = await dao.getSettingStr(SettingKeys.moodVotes) ?? '{}';
    try {
      final map = jsonDecode(raw);
      if (map is Map) {
        return map.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return {};
  }

  static Future<void> vote({
    required String songId,
    required String title,
    required String artist,
    required SongMood mood,
  }) async {
    final votes = await loadVotes();
    votes[songId] = mood.name;
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingStr(SettingKeys.moodVotes, jsonEncode(votes));
    await LearningService.record(LearningEvent(
      type: 'mood_vote',
      normalizedQuery: title,
      selectedId: songId,
      source: mood.name,
      timestamp: DateTime.now(),
    ));
    await _uploadOrQueue(songId, mood.name, title, artist);
  }

  /// Unmatched custom category: saved as a new category candidate
  /// (`custom:<normalized>`) instead of being dropped. Same storage and
  /// learning-event path as a matched mood vote.
  static Future<void> voteCustom({
    required String songId,
    required String title,
    required String artist,
    required String category,
  }) async {
    final normalized = normalizeCategory(category);
    if (normalized.isEmpty) return;
    final value = 'custom:$normalized';
    final votes = await loadVotes();
    votes[songId] = value;
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingStr(SettingKeys.moodVotes, jsonEncode(votes));
    await LearningService.record(LearningEvent(
      type: 'mood_vote',
      normalizedQuery: title,
      selectedId: songId,
      source: value,
      timestamp: DateTime.now(),
    ));
    await _uploadOrQueue(songId, value, title, artist);
  }

  /// Signed-in: upload now, queue on failure. Guest: device only.
  static Future<void> _uploadOrQueue(
      String songId, String mood, String title, String artist) async {
    if (TunesSync.userId == null) return; // guest stays on device
    final ok = await TunesSync.uploadMoodVote(
        songId: songId, mood: mood, title: title, artist: artist);
    if (!ok) {
      await SyncService.enqueue(SyncOpType.moodVote, {
        'song_id': songId,
        'mood': mood,
        'title': title,
        'artist': artist,
      });
    }
  }

  /// Crowd winner for a song (Step 7): fresh server read when
  /// reachable (>= 5 votes, >= 50%, strict lead), else the last
  /// cached winner, else null (undecided — honest, never faked).
  static Future<SongMood?> winnerFor(String songId) async {
    final dao = SettingsDAO(DBProvider.db);
    final fresh = await TunesSync.fetchMoodWinner(songId);
    if (fresh != null) {
      final raw = await dao.getSettingStr(SettingKeys.moodWinnersCache);
      final cache = <String, String>{};
      try {
        final decoded = raw == null ? null : jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) => cache['$k'] = '$v');
        }
      } catch (_) {}
      cache[songId] = fresh.name;
      await dao.putSettingStr(
          SettingKeys.moodWinnersCache, jsonEncode(cache));
      return fresh;
    }
    try {
      final raw = await dao.getSettingStr(SettingKeys.moodWinnersCache);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map) {
        final name = decoded[songId]?.toString();
        return SongMood.values.where((m) => m.name == name).firstOrNull;
      }
    } catch (_) {}
    return null;
  }
}
