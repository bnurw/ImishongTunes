import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/remote_config.dart';
import 'package:Bloomee/core/feed/sync_queue.dart';
import 'package:Bloomee/core/feed/taste_merge.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/core/intelligence/health_metrics.dart';
import 'package:Bloomee/services/country_sync_service.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';

/// Step 7 sync orchestration: offline queue persistence/flush,
/// taste download+merge+upload, remote-config refresh.
///
/// Guest rule (plan Step 7): with no signed-in user, nothing here
/// uploads, queues, or downloads — guest taste/votes stay on the
/// device. Server down: ops stay queued, local/cached data keeps
/// serving Home, and the next [syncNow] retries FIFO.
class SyncService {
  static SyncQueue? _queue;

  static Future<SyncQueue> _loadQueue() async {
    if (_queue != null) return _queue!;
    final dao = SettingsDAO(DBProvider.db);
    return _queue =
        SyncQueue.decode(await dao.getSettingStr(SettingKeys.syncQueue));
  }

  static Future<void> _saveQueue() async {
    final dao = SettingsDAO(DBProvider.db);
    await dao.putSettingStr(SettingKeys.syncQueue, _queue!.encode());
  }

  /// Queue an op for the signed-in user. Guest: refused, nothing
  /// stored (see SyncQueue.enqueue).
  static Future<bool> enqueue(SyncOpType type, Map<String, dynamic> payload) async {
    final userId = TunesSync.userId;
    if (userId == null || userId.isEmpty) return false;
    final queue = await _loadQueue();
    final ok = queue.enqueue(SyncOp(
      type: type,
      userId: userId,
      payload: payload,
      queuedAt: DateTime.now(),
    ));
    if (ok) await _saveQueue();
    return ok;
  }

  static Future<bool> _send(SyncOp op) {
    switch (op.type) {
      case SyncOpType.moodVote:
        return TunesSync.uploadMoodVote(
          songId: '${op.payload['song_id']}',
          mood: '${op.payload['mood']}',
          title: op.payload['title']?.toString(),
          artist: op.payload['artist']?.toString(),
        );
      case SyncOpType.tasteUpload:
        final profile = op.payload['profile'];
        return profile is Map
            ? TunesSync.syncTaste(Map<String, dynamic>.from(profile))
            : Future.value(true); // malformed op: drop, don't wedge queue
    }
  }

  /// Flush queued ops FIFO; stops at first failure (server down),
  /// leaving the rest queued in order. Returns ops sent.
  static Future<int> flushQueue() async {
    final userId = TunesSync.userId;
    if (userId == null || userId.isEmpty) return 0;
    final queue = await _loadQueue();
    final sent = await queue.flush(userId, _send);
    if (sent > 0) await _saveQueue();
    return sent;
  }

  /// Taste sync round (Step 7): download server copy, MERGE with
  /// local (never direct overwrite, plan 2.3), apply all-or-nothing
  /// through tryApplyJson + atomic backup-keeping save, then upload
  /// the merged profile. Any failure leaves local exactly as it was
  /// and queues the upload for later. Returns true when the server
  /// now holds the merged profile.
  static Future<bool> syncTasteMerged() async {
    if (TunesSync.userId == null) return false; // guest: device only
    final profile = FeedEngine.instance.profile;
    final server = await TunesSync.downloadTaste();
    if (server != null) {
      final merged =
          mergeTasteProfiles(local: profile.toJson(), server: server);
      if (merged == null) {
        // Unrecognisable server copy: keep local untouched, do not
        // upload over the server copy either (it may be newer data
        // this build cannot read).
        return false;
      }
      if (!profile.tryApplyJson(merged)) return false;
      await profile.save(); // atomic, keeps .bak of previous local
    }
    final uploaded = await TunesSync.syncTaste(profile.toJson());
    if (!uploaded) {
      await enqueue(SyncOpType.tasteUpload, {'profile': profile.toJson()});
    }
    return uploaded;
  }

  /// Full sync round on sign-in / app start (signed-in) and the
  /// remote-config refresh (also allowed signed-out: config is not
  /// user data, and the feed-mix probe flag must be reachable
  /// before login; validation protects it either way).
  /// Fire-and-forget safe: never throws.
  static Future<void> syncNow() async {
    final engine = FeedEngine.instance;
    try {
      // Restore persisted health counters once per process so the
      // sample-size gate can ever be reached across launches, then
      // persist the current counts. Counts only, no user data.
      final dao = SettingsDAO(DBProvider.db);
      final saved = HealthCounters.decode(
          await dao.getSettingStr(SettingKeys.healthCounters));
      if (saved.sessions > engine.health.sessions) {
        engine.health
          ..sessions = saved.sessions
          ..crashes = saved.crashes
          ..exceptions = saved.exceptions
          ..invalidFeeds = saved.invalidFeeds
          ..generationFailures = saved.generationFailures
          ..generationSuccesses = saved.generationSuccesses
          ..playbackInterferences = saved.playbackInterferences
          ..configValidationFailures = saved.configValidationFailures
          ..configApplied = saved.configApplied
          ..plays = saved.plays
          ..skips = saved.skips;
      }
      await dao.putSettingStr(
          SettingKeys.healthCounters, engine.health.encode());
    } catch (_) {}
    try {
      await RemoteConfigService(
        store: engine.configStore,
        health: engine.health,
        monitor: engine.healing,
      ).refresh();
    } catch (_) {
      // Previous good config stays; Home unaffected.
    }
    // Load cached sector guidance for the feed/locale boundary
    // (local read only; guest feed works guidance-free if none).
    try {
      await CountrySyncService().loadCachedSector();
    } catch (_) {}
    if (TunesSync.userId == null) return; // guest: nothing else leaves
    try {
      await flushQueue();
      await syncTasteMerged();
      // Upload any pending country selection (incl. one queued
      // as guest before sign-in) + fetch sector guidance.
      // Fail-open: queue/backoff handled inside.
      await CountrySyncService().syncPending();
    } catch (_) {
      // Queued/local data remains; next round retries.
    }
  }
}
