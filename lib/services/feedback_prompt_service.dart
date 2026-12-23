import 'dart:convert';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/core/intelligence/feedback_prompt.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/learning_service.dart';

/// Persists the [FeedbackPromptGate] per-context cooldown and records
/// 👍/👎 answers as local learning events. The gate itself stays the
/// single rule: uncertain only, 2-day per-context cooldown, max 2/session.
class FeedbackPromptService {
  // One gate for the whole session so the per-session cap is real.
  static FeedbackPromptGate? _gate;

  static Future<FeedbackPromptGate> _loadGate() async {
    if (_gate != null) return _gate!;
    final lastByContext = <String, DateTime>{};
    try {
      final dao = SettingsDAO(DBProvider.db);
      final raw = await dao.getSettingStr(SettingKeys.feedbackPromptAt);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final at = DateTime.tryParse(v.toString());
            if (at != null) lastByContext[k.toString()] = at;
          });
        }
      }
    } catch (_) {
      // Corrupt/legacy cooldown data must never break the surface;
      // the session cap still applies.
    }
    return _gate = FeedbackPromptGate(lastByContext: lastByContext);
  }

  /// True only when the gate allows asking about [context] now.
  /// Marks the prompt shown (and persists the cooldown) when it does,
  /// so re-opening the same surface cannot re-ask inside the cooldown.
  static Future<bool> claimPrompt({
    required String context,
    required bool uncertain,
  }) async {
    try {
      final gate = await _loadGate();
      if (!gate.shouldShow(context: context, uncertain: uncertain)) {
        return false;
      }
      gate.markShown(context);
      final dao = SettingsDAO(DBProvider.db);
      await dao.putSettingStr(
        SettingKeys.feedbackPromptAt,
        jsonEncode(gate.lastByContext
            .map((k, v) => MapEntry(k, v.toIso8601String()))),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> recordAnswer({
    required String context,
    required String songId,
    required bool positive,
  }) async {
    try {
      await LearningService.record(LearningEvent(
        type: 'feedback',
        selectedId: songId,
        source: '${positive ? 'positive' : 'negative'}:$context',
        timestamp: DateTime.now(),
      ));
    } catch (_) {
      // Feedback storage failure stays inside the card.
    }
  }
}
