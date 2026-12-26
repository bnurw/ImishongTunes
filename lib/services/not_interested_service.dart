import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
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
    // Register with the feed so Home/Explore ranking actually
    // filters song/video scopes and applies the artist penalty.
    // (Before this, isHidden/artistPenalty had no consumer and the
    // scopes were cosmetic apart from the taste signal.)
    FeedEngine.instance.hiddenStore = _store;
    return _store!;
  }

  /// Cold-start wiring (main): lazy loader, called at feed-build
  /// time when the DB is ready -- FeedEngine.init runs before
  /// bootstrapApp, so an eager DAO read there could fail.
  static void registerWithFeed() {
    FeedEngine.instance.hiddenLoader = load;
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

  /// Restore moves BOTH stores: the hidden item and the taste
  /// suppression/-10 recorded for the same track. Restoring only
  /// the hidden item (old behaviour) left the song filtered from
  /// Home/Explore forever with no way back.
  static Future<void> restore(HiddenItem item) async {
    (await load()).restore(item);
    await _save();
    final trackId = item.trackId ??
        (item.scope == NotInterestedScope.video ? item.key : null);
    if (trackId != null && trackId.isNotEmpty) {
      FeedEngine.instance.undoNotInterested(trackId);
    }
  }

  /// Smart Replace: hidden items follow the identity migration.
  static Future<int> migrateTrackId(String oldId, String newId) async {
    final store = await load();
    final moved = store.migrateTrackId(oldId, newId);
    if (moved > 0) await _save();
    return moved;
  }
}
