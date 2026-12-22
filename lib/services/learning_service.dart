import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';

/// Local-only learning events (Step 1): queued on device, never sent.
/// Opt-out stops queueing entirely; 90-day + FIFO cap prune in EventQueue.
class LearningService {
  static EventQueue? _queue;

  static Future<bool> isEnabled() async {
    final dao = SettingsDAO(DBProvider.db);
    return await dao.getSettingBool(SettingKeys.helpImproveSearch) ?? true;
  }

  static Future<void> setEnabled(bool value) async {
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingBool(SettingKeys.helpImproveSearch, value);
    if (!value) {
      _queue = EventQueue(enabled: false);
      await dao.putSettingStr(SettingKeys.learningEventQueue, '[]');
    }
  }

  static Future<void> record(LearningEvent event) async {
    if (!await isEnabled()) return;
    final dao = SettingsDAO(DBProvider.db);
    _queue ??= EventQueue.decode(
        await dao.getSettingStr(SettingKeys.learningEventQueue) ?? '[]');
    _queue!.add(event);
    await dao.putSettingStr(
        SettingKeys.learningEventQueue, _queue!.encode());
  }
}
