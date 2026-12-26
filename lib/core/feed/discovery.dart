import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../intelligence/global_config.dart';
import 'exposure_tracking.dart' show ResourceCaps;
import 'feed_composition.dart';
import 'feed_hardening.dart' show capPool;
import 'listener_signals.dart';
import '../country/country_models.dart';
import 'quality_gate.dart';
import 'sector_guidance.dart';
import 'taste_profile.dart';
import '../intelligence/not_interested.dart';
import 'track_candidate.dart';

typedef CandidateSource = Future<List<TrackCandidate>> Function();

/// Parallel multi-source discovery: per-source timeout, partial results,
/// one slow/failed source never blocks or crashes the feed.
Future<List<TrackCandidate>> fetchAllSources(
  Map<String, CandidateSource> sources, {
  Duration timeout = const Duration(seconds: 8),

  /// P0-3 quality gate, applied per source list (a source is one
  /// section, which is what burst detection means). The user's
  /// own library/download/local sources are never gated.
  GlobalConfig config = GlobalConfig.safeDefault,
  bool qualityGateEnabled = true,
  Set<String> protectedTrackIds = const {},
}) async {
  final results = await Future.wait(sources.entries.map((e) async {
    try {
      final list = await e.value().timeout(timeout);
      for (final c in list) { c.sourceNames.add(e.key); }
      return applyQualityGate(
        list,
        config: config,
        // Own library/downloads/local sources are never gated.
        enabled: qualityGateEnabled && !isOwnLibrarySourceName(e.key),
        protectedTrackIds: protectedTrackIds,
      );
    } catch (_) {
      return <TrackCandidate>[]; // failed source = empty, feed continues
    }
  }));
  // Cross-source merge is strong-identity only (same rule as
  // the gate): same title+artist with a different version, a
  // clearly different duration, or a missing duration survives
  // as its own candidate instead of being merged away.
  // Step 6 resource cap (2.8): candidate pool bounded at source.
  return capPool(deduplicate(
    results.expand((l) => l).toList(),
    toleranceSec: config.qualityGateDuplicateToleranceSec,
  ));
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
    {FeedSurface surface = FeedSurface.home,
    int moderateListenerMin = 3,
    int superListenerThreshold = 15,

    /// Server sector song-selection guidance: a capped soft
    /// blend added AFTER the taste score (sector_guidance.dart).
    /// Null (guest/unknown/offline) = exact previous ranking.
    /// Never a filter, never overrides taste/NI/quality.
    CountrySectorGuidance? sectorGuidance,

    /// Three-scope Not Interested store. Song/video scopes are
    /// hard-filtered and the artist scope is a soft penalty here --
    /// the one place Home and Explore ranking both pass through.
    /// Null (tests/legacy callers) = taste suppression only.
    NotInterestedStore? hidden}) {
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
    // P0-2: moderate/super artists (chosen listening, 30d) get a
    // small ranking priority on Home; Explore stays discovery-led
    // so light/new artists are not crowded out there.
    final segmentBoost = surface == FeedSurface.home
        ? 0.05 *
            artistSegmentPriority(profile.artistSegment(c.primaryArtist,
                moderateMin: moderateListenerMin,
                superThreshold: superListenerThreshold))
        : 0.0;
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
                (profile.tempArtistPenalty[c.primaryArtist] ?? 0) +
                    (hidden?.artistPenalty(c.primaryArtist) ?? 0),
          ) +
          0.10 * freshness +
          (isNewArtist ? 0.18 : 0) -
          c.qualityPenalty; // P0-3 demotion
    } else {
      c.finalScore = scoreCandidate(
        artistAffinity: affinity.clamp(0, 1),
        languageMatch: lang.clamp(0, 1),
        consensus: consensusScore(c),
        freshness: freshness,
        negativePenalty: profile.suppressed.contains(c.trackId) ? 10 : 0,
        tempArtistPenalty: (profile.tempArtistPenalty[c.primaryArtist] ?? 0) +
            (hidden?.artistPenalty(c.primaryArtist) ?? 0),
      ) +
          segmentBoost -
          c.qualityPenalty; // P0-3 demotion
    }
  }
  // Sector guidance blends in last, capped; suppressed tracks
  // are still dropped below and quality penalties already
  // subtracted above cannot be boosted back (sector_guidance).
  applySectorGuidance(candidates, sectorGuidance);
  candidates.sort((a, b) => b.finalScore.compareTo(a.finalScore));
  // NI hard filter runs last, after the sector blend: sector
  // guidance can never resurrect a hidden song/video.
  return candidates
      .where((c) =>
          !profile.suppressed.contains(c.trackId) &&
          !(hidden?.isHiddenCandidate(
                trackId: c.trackId,
                titles: [c.cleanTitle, c.baseTitle, c.title],
                primaryArtist: c.primaryArtist,
              ) ??
              false))
      .toList();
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
        duration: meta.duration, isrc: meta.isrc,
        playableProvider: cached['provider'] as String?,
        playableId: '${cached['id']}',
      );
    }
    final results = await searchPlayable('${meta.cleanTitle} ${meta.primaryArtist}');
    TrackCandidate? best;
    var bestScore = 0.0;
    for (final r in results) {
      // Identity first: a different ISRC, a different version
      // (remix/live/acoustic/...), or a clearly different
      // duration is a different recording, never a match --
      // same title+artist alone does not prove sameness.
      if (meta.isrc != null && r.isrc != null && meta.isrc != r.isrc) {
        continue;
      }
      if (r.versionSignature != meta.versionSignature) continue;
      final durationKnown = meta.duration != null && r.duration != null;
      final durationDiff = durationKnown
          ? (meta.duration! - r.duration!).inSeconds.abs()
          : null;
      if (durationDiff != null && durationDiff > 5) continue;
      var s = 0.0;
      if (meta.isrc != null && meta.isrc == r.isrc) s += 1.0;
      if (r.baseTitle == meta.baseTitle) s += 0.5;
      if (r.artistKey == meta.artistKey) s += 0.4;
      if (durationDiff != null) s += 0.1;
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
