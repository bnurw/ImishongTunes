import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'track_candidate.dart';

/// Batch infinite feed: 25 unique tracks per batch, session dedup,
/// concurrent-request guard, empty-batch stop, local cache for offline.
class FeedBatchLoader {
  static const batchSize = 25;
  final DisplayedTrackIndex displayed = DisplayedTrackIndex();
  bool _loading = false;
  bool _exhausted = false;
  final List<TrackCandidate> _pool = [];

  bool get isLoading => _loading;
  bool get isExhausted => _exhausted;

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
      final list = jsonDecode(await file.readAsString()) as List;
      return list
          .whereType<Map<String, dynamic>>()
          .map((m) => TrackCandidate(
                trackId: '${m['trackId'] ?? ''}',
                title: '${m['title'] ?? ''}',
                primaryArtist: '${m['primaryArtist'] ?? ''}',
                album: m['album'] as String?,
                artwork: m['artwork'] as String?,
                playable: m['playableId'] != null,
                playableId: m['playableId'] as String?,
                playableProvider: m['playableProvider'] as String?,
              ))
          .where((c) => c.isValid)
          .toList();
    } catch (_) {
      return const [];
    }
  }
}
