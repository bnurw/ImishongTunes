import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/intelligence/mood_vote.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/services/learning_service.dart';

/// Local mood votes, offline-safe: stored on device, queued as learning
/// events so they sync to the server when online.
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
  }
}
