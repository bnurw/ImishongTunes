import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'feed_snapshot.dart';
import 'track_candidate.dart';

/// Batch infinite feed: 25 unique tracks per batch, session dedup,
/// concurrent-request guard, empty-batch stop, local cache for offline.
/// Step 4: the pool is fed only from a published feed snapshot
/// (exactly once per generation), and the last published snapshot is
/// cached on disk so an offline cold start keeps the last good feed.
class FeedBatchLoader {
  static const batchSize = 25;
  final DisplayedTrackIndex displayed = DisplayedTrackIndex();
  bool _loading = false;
  bool _exhausted = false;
  final List<TrackCandidate> _pool = [];

  bool get isLoading => _loading;
  bool get isExhausted => _exhausted;

  /// Generation of the snapshot currently feeding the pool, if any.
  int? appliedSnapshotGeneration;

  /// Replace the pool with a newly published snapshot's tracks.
  /// Returns false (and changes nothing) if this generation was
  /// already applied or is older than the applied one, so joined
  /// callers do not reset the loader and re-show the first batch,
  /// and a stale generation finishing late can never move the
  /// loader (or the UI fed from it) backwards.
  /// [keepDisplayed] for an Interest publish mid-scroll: tracks the
  /// user already saw are not re-batched from the new snapshot.
  /// Manual/Daily/Session publish starts the displayed index fresh.
  bool resetForSnapshot(List<TrackCandidate> candidates,
      {required int generation, bool keepDisplayed = false}) {
    if (appliedSnapshotGeneration != null &&
        generation <= appliedSnapshotGeneration!) {
      return false;
    }
    appliedSnapshotGeneration = generation;
    _pool.clear();
    if (!keepDisplayed) displayed.reset();
    _exhausted = false;
    addCandidates(candidates);
    return true;
  }

  void addCandidates(List<TrackCandidate> candidates) {
    _pool.addAll(deduplicate(candidates));
    if (_pool.isNotEmpty) _exhausted = false;
  }

  /// Next batch of unique, not-yet-displayed tracks. Empty = exhausted.
  Future<List<TrackCandidate>> nextBatch() async {
    if (_loading || _exhausted) return const [];
    _loading = true;
    try {
      final batch = <TrackCandidate>[];
      while (batch.length < batchSize && _pool.isNotEmpty) {
        final c = _pool.removeAt(0);
        if (displayed.claim(c)) batch.add(c);
      }
      if (batch.isEmpty) _exhausted = true;
      if (batch.isNotEmpty) await _cacheBatch(batch);
      return batch;
    } finally {
      _loading = false;
    }
  }

  Future<File> _cacheFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/home_feed_cache.json');
  }

  Future<void> _cacheBatch(List<TrackCandidate> batch) async {
    try {
      final data = batch
          .map((c) => {
                'trackId': c.trackId,
                'title': c.title,
                'primaryArtist': c.primaryArtist,
                'album': c.album,
                'artwork': c.artwork,
                'playableId': c.playableId,
                'playableProvider': c.playableProvider,
              })
          .toList();
      await (await _cacheFile()).writeAsString(jsonEncode(data));
    } catch (_) {
      // Cache is best-effort; feed must never crash on it.
    }
  }

  /// Cached feed for instant/offline display. Empty if none/corrupt.
  Future<List<TrackCandidate>> loadCached() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return const [];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return const [];
      String? asString(Object? v) => v is String ? v : null;
      // One malformed entry is skipped; it must not lose the
      // whole cached feed (wrong-typed fields included).
      final cached = decoded
          .whereType<Map<String, dynamic>>()
          .map((m) => TrackCandidate(
                trackId: asString(m['trackId']) ?? '',
                title: asString(m['title']) ?? '',
                primaryArtist: asString(m['primaryArtist']) ?? '',
                album: asString(m['album']),
                artwork: asString(m['artwork']),
                playable: asString(m['playableId']) != null,
                playableId: asString(m['playableId']),
                playableProvider: asString(m['playableProvider']),
              ))
          .where((c) => c.isValid)
          .toList();
      return deduplicate(cached);
    } catch (_) {
      return const [];
    }
  }

  Future<File> _snapshotCacheFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/feed_snapshot_cache.json');
  }

  int _lastCachedSnapshotGeneration = -1;
  Future<void> _snapshotCacheChain = Future.value();

  /// Persist the last published snapshot for offline cold start.
  /// Best-effort, like the batch cache: never crash the feed.
  /// Writes are serialized and generation-guarded, so a slow
  /// older generation finishing after a newer one can never
  /// overwrite the newer snapshot on disk.
  Future<void> cacheSnapshot(FeedSnapshot snapshot) {
    if (snapshot.generation <= _lastCachedSnapshotGeneration) {
      return Future.value();
    }
    _lastCachedSnapshotGeneration = snapshot.generation;
    _snapshotCacheChain = _snapshotCacheChain.then((_) async {
      try {
        await (await _snapshotCacheFile())
            .writeAsString(jsonEncode(snapshot.toJson()));
      } catch (_) {
        // Cache is best-effort; the in-memory snapshot still stands.
      }
    });
    return _snapshotCacheChain;
  }

  /// Last published snapshot from disk, or null if none/corrupt.
  /// The caller validates it via FeedRefreshCoordinator.restore
  /// before it can become the published feed.
  Future<FeedSnapshot?> loadSnapshotCache() async {
    try {
      final file = await _snapshotCacheFile();
      if (!await file.exists()) return null;
      return FeedSnapshot.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }
}
