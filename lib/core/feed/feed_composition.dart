import 'dart:math' as math;

import 'listener_signals.dart';
import 'track_candidate.dart';

/// Step 3: dynamic feed composition, dedupe, artist diversity and
/// explainability reason codes. Pure logic, no UI, no storage.
///
/// Precise artist-diversity meaning (Nur correction 4, verified here):
/// - Applies ONLY to personalized shelves. Objective sections
///   (Billboard / Trending Now / Top Searches, [FeedSection.objective])
///   keep pure objective rank: no weight, no cap, no spacing.
/// - Inside one personalized shelf, tracks are first ordered by score.
///   The 1st track by an artist keeps weight 1.00, the 2nd track by the
///   same artist is weighted 0.70 and the 3rd and later 0.25; the shelf
///   is then re-ranked by score x weight. Counting is per shelf, by
///   primary artist, in score order (not per feed, not per artist total).
/// - Hard cap on top of the weights: at most 2 tracks per artist in one
///   personalized shelf, so the 0.25 weight only decides which tracks
///   survive re-ranking before the cap is applied.
/// - Spacing: where the shelf is large enough, two tracks by the same
///   artist sit at least 3 other cards apart (index distance >= 4).
///   If the shelf cannot satisfy that (too small / one artist dominates
///   what is left), spacing relaxes instead of dropping tracks.

enum FeedSurface { home, explore }

/// Machine-readable reason codes (plan 2.4). Shown to the user only as
/// natural section titles; internal scores are never exposed.
abstract final class FeedReason {
  static const recentlyPlayed = 'recently_played';
  static const becauseArtist = 'because_artist';
  static const onRepeat = 'on_repeat';
  static const trendingObjective = 'trending_objective';
  static const discoveryNewGenre = 'discovery_new_genre';
  static const discoveryNewArtist = 'discovery_new_artist';
  static const dedupeException = 'dedupe_exception';
  static const personalized = 'personalized';
  static const releaseRadar = 'release_radar';
  static const weeklyDiscovery = 'weekly_discovery';

  /// Nur 2026-12-26 feed-mix probe: a deliberately lower-match track
  /// interleaved so tap/skip behaviour reveals taste. Internal only;
  /// never shown to the user as 'bad song'.
  static const tasteProbe = 'taste_probe';

  /// Fallback when a section arrives without a reason: the track is
  /// kept, never dropped just for a missing reason (plan 2.4).
  static const neutral = 'neutral';

  /// Reasons that are taste-based and must never label an objective
  /// section.
  static const tasteReasons = {
    recentlyPlayed,
    becauseArtist,
    onRepeat,
    discoveryNewGenre,
    discoveryNewArtist,
    personalized,
    releaseRadar,
    weeklyDiscovery,
  };
}

/// One shelf of a composed feed. [tracks] is the final, deduped,
/// diversity-applied order. No score is carried on the section.
class FeedSection {
  final String id;
  final String title;
  final String reasonCode;
  final List<TrackCandidate> tracks;

  /// Pure objective rank (Billboard / Trending Now / Top Searches):
  /// no taste rerank, no artist cap, no taste reason.
  final bool objective;

  /// High-importance shelves (Recently Played / On Repeat) may repeat
  /// a track already shown in another section, but only with the
  /// mandatory [FeedReason.dedupeException] code recorded per track.
  final bool highImportance;

  /// Per-track reason overrides, keyed by dedupKey. Currently used for
  /// dedupe exceptions; empty for ordinary sections.
  final Map<String, String> trackReasons;

  /// Optional muted line under the title (why-this-song / weekly
  /// date label). Null = no subtitle, section still shown.
  final String? subtitle;

  /// Keep caller order inside the shelf (Release Radar date order,
  /// frozen weekly mix): composition skips diversity + mix-probe
  /// reordering.
  final bool preserveOrder;

  /// Frozen-list exemption (loophole fix 2026-12-26): this section
  /// displays EXACTLY its stored tracks (Weekly Discovery), even
  /// when another section already shows the same track. Cross-
  /// section dedupe must never silently shrink a frozen list --
  /// frozen list == final display, in stored order. Within-section
  /// duplicates still collapse. Snapshot validation accepts the
  /// repeat only for sections carrying this flag.
  final bool dedupeExempt;

  FeedSection({
    required this.id,
    required this.title,
    required this.reasonCode,
    required List<TrackCandidate> tracks,
    this.objective = false,
    this.highImportance = false,
    Map<String, String>? trackReasons,
    this.subtitle,
    this.preserveOrder = false,
    this.dedupeExempt = false,
  })  : tracks = List.unmodifiable(tracks),
        trackReasons = Map.unmodifiable(trackReasons ?? const {});

  String reasonFor(TrackCandidate track) =>
      trackReasons[track.dedupKey] ?? reasonCode;
}

/// Diversity weight for the [occurrence]-th track by one artist inside
/// a personalized shelf (0-based): 1.00 / 0.70 / 0.25.
double artistDiversityWeight(int occurrence) =>
    occurrence <= 0 ? 1.0 : occurrence == 1 ? 0.70 : 0.25;

const maxTracksPerArtistPerShelf = 2;
const minArtistSpacing = 4; // index distance; >= 3 other cards between

/// Re-rank one personalized shelf by score x diversity weight, apply
/// the max-2-per-artist cap, then space same-artist tracks apart.
/// Generic so the taxonomy ranker shares the exact same rule.
List<T> applyArtistDiversity<T>(
  List<T> items, {
  required String Function(T) artistOf,
  required double Function(T) scoreOf,
}) {
  if (items.length < 2) return List.of(items);
  final byScore = List.of(items)
    ..sort((a, b) => scoreOf(b).compareTo(scoreOf(a)));
  final seen = <String, int>{};
  final weighted = <(T, double)>[];
  for (final item in byScore) {
    final artist = artistOf(item).toLowerCase();
    final occurrence = seen[artist] ?? 0;
    seen[artist] = occurrence + 1;
    final score = scoreOf(item);
    final weight = artistDiversityWeight(occurrence);
    // Negative scores get worse, not better, under a smaller weight.
    weighted.add((item, score >= 0 ? score * weight : score / weight));
  }
  weighted.sort((a, b) => b.$2.compareTo(a.$2));

  final kept = <T>[];
  final keptPerArtist = <String, int>{};
  for (final (item, _) in weighted) {
    final artist = artistOf(item).toLowerCase();
    if ((keptPerArtist[artist] ?? 0) >= maxTracksPerArtistPerShelf) {
      continue;
    }
    keptPerArtist[artist] = (keptPerArtist[artist] ?? 0) + 1;
    kept.add(item);
  }

  // Greedy spacing: best remaining track whose artist is not within
  // the last (minArtistSpacing - 1) cards; relax when none qualifies.
  final out = <T>[];
  final remaining = List.of(kept);
  while (remaining.isNotEmpty) {
    final recent = out
        .skip(math.max(0, out.length - (minArtistSpacing - 1)))
        .map((t) => artistOf(t).toLowerCase())
        .toSet();
    final pick = remaining.firstWhere(
      (t) => !recent.contains(artistOf(t).toLowerCase()),
      orElse: () => remaining.first,
    );
    remaining.remove(pick);
    out.add(pick);
  }
  return out;
}

/// Dynamic composition: section selection and order are decided by
/// scoring each candidate section, never by a fixed order.
///
/// Section score (internal only, never exposed): relevance (mean track
/// score), freshness (chart position / release recency), profile signal
/// (mean blended affinity, supplied by the caller), a small size factor
/// so a 1-track shelf does not outrank a full one on one strong track,
/// and a modest high-importance bonus. Explore weights freshness and
/// discovery higher and profile signal lower than Home.
///
/// Invalid or empty sections are dropped and the feed survives; no
/// candidates at all means an honest empty list, never fake sections.
/// Dedupe is the default across the whole composed feed; the only
/// exception is a high-importance section repeating a track, recorded
/// with [FeedReason.dedupeException].
List<FeedSection> composeFeed(
  List<FeedSection> candidates, {
  FeedSurface surface = FeedSurface.home,
  double Function(TrackCandidate)? affinityOf,
  DateTime? now,

  /// Opt-in feed-mix probe (Nur 2026-12-26). Default off so Step 3
  /// behaviour is unchanged until the caller enables it after device
  /// testing. Objective sections are never mixed.
  bool mixProbe = false,

  /// P0-2 per-artist listener segment, supplied by the caller
  /// (computed from taste history). Null = no segment signal,
  /// composition is exactly Step 3. Objective sections never
  /// read it: pure objective rank stays pure.
  ArtistSegment Function(TrackCandidate)? segmentOf,
}) {
  final at = now ?? DateTime.now();
  final valid = <FeedSection>[];
  for (final section in candidates) {
    if (section.id.trim().isEmpty || section.title.trim().isEmpty) continue;
    final tracks = section.tracks.where((t) => t.isValid).toList();
    if (tracks.isEmpty) continue;
    // Objective sections never carry a taste reason; a missing reason
    // on any section becomes neutral instead of dropping the section.
    var reason = section.reasonCode.trim();
    if (section.objective) {
      reason = FeedReason.trendingObjective;
    } else if (reason.isEmpty) {
      reason = FeedReason.neutral;
    }
    valid.add(FeedSection(
      id: section.id,
      title: section.title,
      reasonCode: reason,
      tracks: tracks,
      objective: section.objective,
      highImportance: section.highImportance,
      trackReasons: section.trackReasons,
      subtitle: section.subtitle,
      preserveOrder: section.preserveOrder,
      dedupeExempt: section.dedupeExempt,
    ));
  }
  if (valid.isEmpty) return const [];

  double freshnessOf(TrackCandidate t) {
    if (t.chartRank != null && t.chartRank! > 0) {
      return (1 / t.chartRank!).clamp(0, 1).toDouble();
    }
    final released = t.releaseDate;
    if (released == null) return 0;
    final ageDays = at.difference(released).inDays;
    if (ageDays < 0) return 1;
    return math.pow(0.5, ageDays / 30).toDouble(); // 30-day half-life
  }

  double sectionScore(FeedSection s) {
    final n = s.tracks.length;
    final relevance =
        s.tracks.map((t) => t.finalScore).reduce((a, b) => a + b) / n;
    final freshness =
        s.tracks.map(freshnessOf).reduce((a, b) => a + b) / n;
    final profile = affinityOf == null
        ? 0.0
        : s.tracks.map(affinityOf).reduce((a, b) => a + b) / n;
    final sizeFactor = math.min(1.0, n / 8); // full shelf at 8+ tracks
    final discoveryBonus =
        (s.reasonCode == FeedReason.discoveryNewGenre ||
                s.reasonCode == FeedReason.discoveryNewArtist)
            ? 1.0
            : 0.0;
    final importance = s.highImportance ? 1.0 : 0.0;
    // P0-2: anchor shelves (Because / On Repeat / For You-Daily
    // Mix) earn priority from moderate/super artists; discovery
    // shelves earn a smaller bonus from light/none artists, who
    // are discovery candidates rather than anchors.
    var segmentBonus = 0.0;
    if (segmentOf != null && !s.objective) {
      final isAnchor = s.reasonCode == FeedReason.becauseArtist ||
          s.reasonCode == FeedReason.onRepeat ||
          s.reasonCode == FeedReason.personalized;
      final isDiscovery =
          s.reasonCode == FeedReason.discoveryNewGenre ||
              s.reasonCode == FeedReason.discoveryNewArtist;
      if (isAnchor || isDiscovery) {
        final mean = s.tracks
                .map((t) => isAnchor
                    ? artistSegmentPriority(segmentOf(t))
                    : (segmentOf(t) == ArtistSegment.light ||
                            segmentOf(t) == ArtistSegment.none
                        ? 1.0
                        : 0.0))
                .reduce((a, b) => a + b) /
            n;
        segmentBonus = (isAnchor ? 0.10 : 0.05) * mean;
      }
    }
    return switch (surface) {
      FeedSurface.home => 0.45 * relevance +
          0.20 * freshness +
          0.25 * profile +
          0.10 * sizeFactor +
          0.15 * importance +
          segmentBonus,
      FeedSurface.explore => 0.30 * relevance +
          0.35 * freshness +
          0.10 * profile +
          0.10 * sizeFactor +
          0.25 * discoveryBonus +
          0.05 * importance +
          segmentBonus,
    };
  }

  final scored = valid.map((s) => (s, sectionScore(s))).toList()
    ..sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore != 0 ? byScore : a.$1.id.compareTo(b.$1.id);
    });

  final shown = <String>{};
  final out = <FeedSection>[];
  for (final (section, _) in scored) {
    final kept = <TrackCandidate>[];
    final reasons = Map<String, String>.of(section.trackReasons);
    final inSection = <String>{};
    for (final track in section.tracks) {
      if (!inSection.add(track.dedupKey)) continue; // never within shelf
      if (shown.contains(track.dedupKey)) {
        final justified = section.highImportance &&
            (section.reasonCode == FeedReason.recentlyPlayed ||
                section.reasonCode == FeedReason.onRepeat);
        if (section.dedupeExempt) {
          // Frozen weekly list: keep the track, keep its own
          // reason (weekly/probe) -- display == stored list.
        } else if (!justified) {
          continue; // dedupe default
        } else {
          reasons[track.dedupKey] = FeedReason.dedupeException;
        }
      }
      kept.add(track);
    }
    if (kept.isEmpty) continue;
    // Personalized shelves get diversity; objective rank is untouched.
    var ordered = (section.objective || section.preserveOrder)
        ? kept
        : applyArtistDiversity<TrackCandidate>(
            kept,
            artistOf: (t) => t.primaryArtist,
            scoreOf: (t) => t.finalScore,
          );
    if (mixProbe && !section.objective && !section.preserveOrder) {
      final mixed = interleaveMatchBands(ordered);
      ordered = mixed.tracks;
      for (final t in mixed.probes) {
        reasons[t.dedupKey] = FeedReason.tasteProbe;
      }
    }
    // Claim only what actually survived, so a capped-out track can
    // still appear in a later section instead of vanishing everywhere.
    shown.addAll(ordered.map((t) => t.dedupKey));
    out.add(FeedSection(
      id: section.id,
      title: section.title,
      reasonCode: section.reasonCode,
      tracks: ordered,
      objective: section.objective,
      highImportance: section.highImportance,
      trackReasons: reasons,
      subtitle: section.subtitle,
      preserveOrder: section.preserveOrder,
      dedupeExempt: section.dedupeExempt,
    ));
  }
  return out;
}

/// Feed-mix probe interleave (Nur 2026-12-26, audit in Step 5 NOTE).
///
/// Current composition ranks a personalized shelf purely by score, so
/// every strong match clusters at the top and a tap tells us little:
/// the user had no real choice. This interleaves lower-match ("probe")
/// tracks with strong ones in a W,W,S,W,S,W,S... pattern (first two
/// weaker, one strong, then alternating) so which card the user taps,
/// skips or ignores is a meaningful taste signal.
///
/// Rules: split by median finalScore (strong = top half). No track is
/// added or dropped, objective sections must not call this, and probe
/// tracks keep their identity via [FeedReason.tasteProbe] so exposure
/// (Step 6) can separate probe impressions from ordinary ones. If all
/// scores are equal there is no weaker band and order is unchanged.
({List<TrackCandidate> tracks, List<TrackCandidate> probes})
    interleaveMatchBands(List<TrackCandidate> tracks) {
  if (tracks.length < 4) return (tracks: tracks, probes: const []);
  final byScore = List.of(tracks)
    ..sort((a, b) => b.finalScore.compareTo(a.finalScore));
  if (byScore.first.finalScore == byScore.last.finalScore) {
    return (tracks: tracks, probes: const []);
  }
  final half = (byScore.length / 2).ceil();
  final strong = byScore.take(half).toList();
  final weak = byScore.skip(half).toList();
  final out = <TrackCandidate>[];
  var si = 0, wi = 0;
  // W, W, S, then W, S alternating until a band runs out.
  while (wi < weak.length && out.length < 2) {
    out.add(weak[wi++]);
  }
  while (si < strong.length || wi < weak.length) {
    if (si < strong.length) out.add(strong[si++]);
    if (wi < weak.length) out.add(weak[wi++]);
  }
  return (tracks: out, probes: weak);
}
