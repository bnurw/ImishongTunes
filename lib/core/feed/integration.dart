import 'dart:async';

/// Part 3: dirty-flag version counters, debounce, hot/cold path,
/// recovery. Flutter equivalent of WorkManager = deferred timer
/// on foreground entry (no exact-time reliance).
class DirtyVersions {
  int homeFeed = 0, searchRanking = 0, artistRanking = 0;
  int albumRanking = 0, playlistRanking = 0, downloadShelf = 0;
  int discoveryShelf = 0, tasteProfile = 0, relatedContent = 0;

  void likeDelta() { tasteProfile++; homeFeed++; searchRanking++; }
  void downloadDelta() { downloadShelf++; tasteProfile++; homeFeed++; }
}

/// Concurrency-safe lazy recalculation.
class LazySection<T> {
  int _cleanVersion = -1;
  T? _cache;
  Timer? _debounce;
  Future<T?> get(int currentVersion, Future<T> Function() rebuild) async {
    if (_cache != null && _cleanVersion == currentVersion) return _cache;
    final start = currentVersion;
    final result = await rebuild();
    _cache = result;
    if (currentVersion == start) _cleanVersion = start;
    return result;
  }
  void schedule(void Function() fn) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), fn);
  }
}

/// Hot path: immediate lightweight. Cold path: deferred cleanup/decay.
class HotColdPath {
  static void hot(void Function() fn) => fn();
  static void cold(void Function() fn) {
    // Deferred: run after foreground settles, idempotent.
    Timer(const Duration(seconds: 30), fn);
  }
}

/// User data reset: clears personalization only.
class PrivacyReset {
  static const tables = [
    'events.jsonl', 'taste_profile.json', 'home_feed_cache.json',
    'resolver_cache.json',
  ];
}
