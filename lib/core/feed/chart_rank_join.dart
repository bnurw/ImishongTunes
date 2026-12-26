import '../models/exported.dart';
import 'discovery.dart' show CandidateSource;
import 'plugin_source_adapter.dart' show trackCandidateFromPluginTrack;
import 'track_candidate.dart';

/// Join Billboard (chart-provider) ranks into the Home candidate
/// pool so the feed engine's objective Trending section can
/// publish with real ranks instead of staying permanently empty.
///
/// Safety rules (no regression):
/// - Objective rank is preserved exactly: a candidate matched to
///   chart rank N carries chartRank N, and
///   [objectiveChartOrder] sorts by that rank only. No taste,
///   affinity, diversity or quality reordering is applied here;
///   composition already exempts objective sections.
/// - Playback is preserved: chart items are NOT added as new
///   candidates. A Billboard track id belongs to the chart
///   plugin and is not directly playable through the home
///   resolver (the chart page resolves it cross-plugin first).
///   Inventing a playable candidate from it would break taps.
///   Instead the rank is stamped onto the matching home-pool
///   candidate, which keeps its original plugin track/id.
/// - Identity is proven, never guessed: a stamp needs
///   [DuplicateMatch.strong] (same base title+artist+version
///   with durations in tolerance, or ISRC/provider identity).
///   Same title+artist with a missing duration is suspect only
///   and gets NO rank. No match / no chart / rank <= 0 means no
///   chartRank at all -- Trending stays honestly empty rather
///   than publishing a fake chart.
/// - Every source copy of a matched candidate is stamped, so
///   cross-source deduplicate() cannot keep an unranked winner
///   and lose the rank (chartRank is final on TrackCandidate).

/// One chart entry reduced to a match probe + objective rank.
class ChartRankProbe {
  final TrackCandidate probe;
  final int rank;
  const ChartRankProbe(this.probe, this.rank);
}

/// Build probes from chart-provider [items]. Non-track items,
/// invalid tracks and non-positive ranks are skipped. Duplicate
/// ranks/ids keep the best (lowest) rank. Result is in
/// objective rank order.
List<ChartRankProbe> chartRankProbes(
  List<ChartItem> items, {
  required String chartPluginId,
}) {
  final byKey = <String, ChartRankProbe>{};
  for (final item in items) {
    if (item.rank <= 0) continue;
    final media = item.item;
    if (media is! MediaItem_Track) continue;
    final candidate =
        trackCandidateFromPluginTrack(media.field0, pluginId: chartPluginId);
    if (candidate == null || !candidate.isValid) continue;
    // A chart probe must never claim playability through the
    // home resolver; it is match metadata only.
    final probe = _cloneWithRank(candidate, item.rank, playable: false);
    final key = '${probe.dedupKey}::${probe.trackId}';
    final existing = byKey[key];
    if (existing == null || item.rank < existing.rank) {
      byKey[key] = ChartRankProbe(probe, item.rank);
    }
  }
  final probes = byKey.values.toList()
    ..sort((a, b) => a.rank.compareTo(b.rank));
  return List.unmodifiable(probes);
}

/// Best (lowest) proven chart rank for [candidate], or null.
/// Suspect matches deliberately return null.
int? provenChartRankFor(
  TrackCandidate candidate,
  List<ChartRankProbe> probes, {
  int toleranceSec = 2,
}) {
  int? best;
  for (final p in probes) {
    if (best != null && p.rank >= best) continue;
    if (duplicateMatch(candidate, p.probe, toleranceSec: toleranceSec) ==
        DuplicateMatch.strong) {
      best = p.rank;
    }
  }
  return best;
}

/// Stamp proven ranks onto [candidates] (clones; inputs are not
/// mutated except that unmatched candidates pass through as-is).
/// Order is unchanged: ranking/composition decide shelf order,
/// objective order is by chartRank via [objectiveChartOrder].
List<TrackCandidate> joinChartRanks(
  List<TrackCandidate> candidates,
  List<ChartRankProbe> probes, {
  int toleranceSec = 2,
}) {
  if (probes.isEmpty || candidates.isEmpty) return List.of(candidates);
  return [
    for (final c in candidates)
      if (provenChartRankFor(c, probes, toleranceSec: toleranceSec)
          case final rank?)
        _cloneWithRank(c, rank)
      else
        c,
  ];
}

/// Wrap candidate [sources] so every source's copies are stamped.
/// Source keys (consensus identity) are unchanged. With no
/// probes the original map is returned untouched, so the
/// no-chart path is byte-for-byte the old behaviour.
Map<String, CandidateSource> joinChartRanksIntoSources(
  Map<String, CandidateSource> sources,
  List<ChartRankProbe> probes, {
  int toleranceSec = 2,
}) {
  if (probes.isEmpty) return sources;
  return {
    for (final entry in sources.entries)
      entry.key: () async => joinChartRanks(
            await entry.value(),
            probes,
            toleranceSec: toleranceSec,
          ),
  };
}

/// Objective Trending order: chartRank ascending, nothing else.
/// Candidates without a rank are excluded, never interleaved.
List<TrackCandidate> objectiveChartOrder(
    Iterable<TrackCandidate> candidates) {
  final ranked = candidates
      .where((c) => c.chartRank != null && c.chartRank! > 0)
      .toList()
    ..sort((a, b) => a.chartRank!.compareTo(b.chartRank!));
  return ranked;
}

TrackCandidate _cloneWithRank(
  TrackCandidate c,
  int rank, {
  bool? playable,
}) {
  final clone = TrackCandidate(
    trackId: c.trackId,
    title: c.title,
    primaryArtist: c.primaryArtist,
    featuredArtists: List.of(c.featuredArtists),
    album: c.album,
    duration: c.duration,
    releaseDate: c.releaseDate,
    musicLanguage: c.musicLanguage,
    genres: List.of(c.genres),
    tags: List.of(c.tags),
    chartRank: rank,
    sourceIds: {...c.sourceIds},
    sourceNames: {...c.sourceNames},
    playable: playable ?? c.playable,
    playableProvider: c.playableProvider,
    playableId: c.playableId,
    artwork: c.artwork,
    metadataConfidence: c.metadataConfidence,
    isrc: c.isrc,
    qualityPenalty: c.qualityPenalty,
    qualitySuspect: c.qualitySuspect,
    aiPersona: c.aiPersona,
  );
  clone.finalScore = c.finalScore;
  return clone;
}
