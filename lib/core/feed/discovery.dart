import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'exposure_tracking.dart' show ResourceCaps;
import 'feed_composition.dart';
import 'feed_hardening.dart' show capPool;
import 'track_candidate.dart';
import 'taste_profile.dart';

typedef CandidateSource = Future<List<TrackCandidate>> Function();

/// Parallel multi-source discovery: per-source timeout, partial results,
/// one slow/failed source never blocks or crashes the feed.
Future<List<TrackCandidate>> fetchAllSources(
  Map<String, CandidateSource> sources, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final results = await Future.wait(sources.entries.map((e) async {
    try {
      final list = await e.value().timeout(timeout);
      for (final c in list) { c.sourceNames.add(e.key); }
      return list;
    } catch (_) {
      return <TrackCandidate>[]; // failed source = empty, feed continues
    }
  }));
  // Step 6 resource cap (2.8): candidate pool bounded at source.
  return capPool(deduplicate(results.expand((l) => l).toList()));
}

/// Bounded consensus: 1 source 0, 2 sources .5, 3+ sources 1.
double consensusScore(TrackCandidate c) =>
    c.sourceCount <= 1 ? 0 : c.sourceCount == 2 ? 0.5 : 1.0;

/// Score + rank candidates against the taste profile.
///
/// Step 3 Explore independence (plan 2.6): Home and Explore may share
/// the candidate pool but never the ranking. Home keeps the Step 2
/// blended-affinity formula unchanged. Explore caps the taste
/// contribution (affinity x 0.45, language x 0.7), weights freshness
/// and consensus differently, and adds an exploration bonus for
/// artists with no blended affinity yet, so new artists surface at a
/// higher rate than on Home. Explore never copies the Home feed.
List<TrackCandidate> rankCandidates(
    List<TrackCandidate> candidates, TasteProfile profile,
    {FeedSurface surface = FeedSurface.home}) {
  // Three-profile blend (Step 2): long-term + short-term + session,
  // so rapid/session interest ranks now without rewriting long-term.
  final maxAffinity = profile.maxBlendedAffinity;
  for (final c in candidates) {
    final affinity = maxAffinity > 0
        ? profile.blendedArtistAffinity(c.primaryArtist) / maxAffinity
        : 0.0;
    final lang = c.musicLanguage == null
        ? 0.0
        : (profile.musicLanguages[c.musicLanguage] ?? 0);
    final freshness =
        c.chartRank == null ? 0.0 : (1 / c.chartRank!).clamp(0, 1).toDouble();
    if (surface == FeedSurface.explore) {
      final isNewArtist =
          profile.blendedArtistAffinity(c.primaryArtist) <= 0;
      c.finalScore = scoreCandidate(
            artistAffinity: (affinity * 0.45).clamp(0, 1),
            languageMatch: (lang * 0.7).clamp(0, 1),
            consensus: consensusScore(c) * 0.5,
            freshness: freshness,
            negativePenalty:
                profile.suppressed.contains(c.trackId) ? 10 : 0,
            tempArtistPenalty:
                profile.tempArtistPenalty[c.primaryArtist] ?? 0,
          ) +
          0.10 * freshness +
          (isNewArtist ? 0.18 : 0);
    } else {
      c.finalScore = scoreCandidate(
        artistAffinity: affinity.clamp(0, 1),
        languageMatch: lang.clamp(0, 1),
        consensus: consensusScore(c),
        freshness: freshness,
        negativePenalty: profile.suppressed.contains(c.trackId) ? 10 : 0,
        tempArtistPenalty: profile.tempArtistPenalty[c.primaryArtist] ?? 0,
      );
    }
  }
  candidates.sort((a, b) => b.finalScore.compareTo(a.finalScore));
  return candidates.where((c) => !profile.suppressed.contains(c.trackId)).toList();
}

/// Home 60-25-15 mix; Explore 30-30-40 (more fresh tail). Both keep
/// the no-3-same-artist-in-a-row guard. Shelf-level diversity
/// (1.00/0.70/0.25, max 2/artist, spacing) lives in feed_composition.
List<TrackCandidate> mixFeed(List<TrackCandidate> ranked,
    {FeedSurface surface = FeedSurface.home}) {
  final familiarShare = surface == FeedSurface.explore ? 0.3 : 0.6;
  final adjacentShare = surface == FeedSurface.explore ? 0.3 : 0.25;
  final familiar =
      ranked.take((ranked.length * familiarShare).ceil()).toList();
  final rest = ranked.skip(familiar.length).toList();
  final adjacent =
      rest.take((ranked.length * adjacentShare).ceil()).toList();
  final fresh = rest.skip(adjacent.length).toList();
  final mixed = <TrackCandidate>[];
  final pools = [familiar, adjacent, fresh];
  var i = 0;
  while (pools.any((p) => p.isNotEmpty)) {
    final pool = pools[i % 3];
    if (pool.isNotEmpty) {
      var pick = pool.first;
      final lastThree = mixed.reversed.take(3).map((c) => c.primaryArtist);
      if (lastThree.length == 3 && lastThree.every((a) => a == pick.primaryArtist)) {
        final alt = pool.firstWhere((c) => c.primaryArtist != pick.primaryArtist, orElse: () => pick);
        pick = alt;
      }
      pool.remove(pick);
      mixed.add(pick);
    }
    i++;
  }
  return mixed;
}

/// Lazy playback resolver for metadata-only tracks, with local cache.
class PlaybackResolver {
  final Map<String, Map<String, dynamic>> _cache = {};
  static const _ttlDays = ResourceCaps.resolverCacheDays;

  Future<File> _file() async =>
      File('${(await getApplicationDocumentsDirectory()).path}/resolver_cache.json');

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      (jsonDecode(await f.readAsString()) as Map).forEach((k, v) {
        final m = Map<String, dynamic>.from(v as Map);
        final at = DateTime.fromMillisecondsSinceEpoch(m['at'] as int);
        if (DateTime.now().difference(at).inDays < _ttlDays) _cache['$k'] = m;
      });
      _pruneCache();
    } catch (_) {}
  }

  /// Step 6 resource cap (2.8): TTL already existed; count was
  /// unbounded. Evict oldest entries beyond the cap.
  void _pruneCache() {
    final cutoff = DateTime.now()
        .subtract(const Duration(days: ResourceCaps.resolverCacheDays));
    _cache.removeWhere((_, m) {
      final at = m['at'];
      return at is! int ||
          DateTime.fromMillisecondsSinceEpoch(at).isBefore(cutoff);
    });
    if (_cache.length > ResourceCaps.resolverCacheEntries) {
      final keys = _cache.keys.toList()
        ..sort((a, b) => ((_cache[a]!['at'] as int?) ?? 0)
            .compareTo((_cache[b]!['at'] as int?) ?? 0));
      for (final k
          in keys.take(_cache.length - ResourceCaps.resolverCacheEntries)) {
        _cache.remove(k);
      }
    }
  }

  Future<void> _save() async {
    try {
      _pruneCache();
      await (await _file()).writeAsString(jsonEncode(_cache));
    } catch (_) {}
  }

  /// Resolve via playable search. Returns null = graceful unavailable.
  Future<TrackCandidate?> resolve(
    TrackCandidate meta,
    Future<List<TrackCandidate>> Function(String query) searchPlayable,
  ) async {
    if (meta.playable) return meta;
    final cached = _cache[meta.dedupKey];
    if (cached != null) {
      return TrackCandidate(
        trackId: '${cached['id']}', title: meta.title,
        primaryArtist: meta.primaryArtist, playable: true,
        playableProvider: cached['provider'] as String?,
        playableId: '${cached['id']}',
      );
    }
    final results = await searchPlayable('${meta.cleanTitle} ${meta.primaryArtist}');
    TrackCandidate? best;
    var bestScore = 0.0;
    for (final r in results) {
      var s = 0.0;
      if (normalizeText(r.cleanTitle) == normalizeText(meta.cleanTitle)) s += 0.5;
      if (normalizeText(r.primaryArtist) == normalizeText(meta.primaryArtist)) s += 0.4;
      if (meta.duration != null && r.duration != null &&
          (meta.duration! - r.duration!).inSeconds.abs() <= 5) s += 0.1;
      if (s > bestScore) { bestScore = s; best = r; }
    }
    if (best == null || bestScore < 0.8) return null; // never wrong track
    _cache[meta.dedupKey] = {
      'id': best.playableId ?? best.trackId,
      'provider': best.playableProvider,
      'confidence': bestScore,
      'at': DateTime.now().millisecondsSinceEpoch,
    };
    await _save();
    return best;
  }
}
