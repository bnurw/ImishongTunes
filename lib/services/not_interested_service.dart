import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/learning_service.dart';

class NotInterestedService {
  static NotInterestedStore? _store;

  static Future<NotInterestedStore> load() async {
    if (_store != null) return _store!;
    final dao = SettingsDAO(DBProvider.db);
    _store = NotInterestedStore.decode(
        await dao.getSettingStr(SettingKeys.hiddenItems) ?? '[]');
    return _store!;
  }

  static Future<void> _save() async {
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingStr(SettingKeys.hiddenItems, _store!.encode());
  }

  static Future<void> add(HiddenItem item) async {
    (await load()).add(item);
    await _save();
    await LearningService.record(LearningEvent(
      type: 'not_interested',
      selectedId: '${item.scope.name}:${item.key}',
    ));
  }

  static Future<void> restore(HiddenItem item) async {
    (await load()).restore(item);
    await _save();
  }
}
