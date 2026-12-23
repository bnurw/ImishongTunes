import 'dart:math' as math;

import 'feed_composition.dart';

/// Part 2: Taxonomy, Taste dimensions, Co-occurrence graph,
/// Recommendation engine, Attribution. 100% on-device.
/// No multi-user collaborative filtering (single-user local DB).

class TrackTaxonomy {
  final String trackId, artist, album, language, genre, category;
  final String? country, era, mood, subgenre; // Tier-2, Unknown if null
  final double popularity;
  const TrackTaxonomy({
    required this.trackId, required this.artist, this.album = 'Unknown',
    this.language = 'Unknown', this.genre = 'Unknown',
    this.category = 'Unknown', this.country, this.era, this.mood,
    this.subgenre, this.popularity = 0,
  });
}

class TasteDimensions {
  final Map<String, double> language = {}, genre = {}, category = {};
  final Map<String, double> artist = {}, album = {}, mood = {};
  final Map<String, double> searchInterest = {}, negative = {};
  double discovery = 0.25; // exploration balance

  /// 14-day half-life decay (audited, preserved).
  static double decay(double v, int ageDays) =>
      v * math.pow(0.5, ageDays / 14);

  void apply(String dim, String key, double delta) {
    final map = switch (dim) {
      'language' => language, 'genre' => genre, 'category' => category,
      'artist' => artist, 'album' => album, 'mood' => mood,
      'search' => searchInterest, _ => negative,
    };
    map[key] = (map[key] ?? 0) + delta;
  }
}

/// Session co-occurrence graph: aggregated edge weights.
class CooccurrenceGraph {
  final Map<String, Map<String, double>> _edges = {};
  void recordSession(List<String> trackIds) {
    if (trackIds.length < 2) return;
    for (final a in trackIds) {
      for (final b in trackIds) {
        if (a == b) continue;
        final m = _edges.putIfAbsent(a, () => {});
        m[b] = (m[b] ?? 0) + 1;
      }
    }
  }
  Map<String, double> related(String trackId, {double min = 2}) =>
      Map.fromEntries((_edges[trackId] ?? {}).entries
          .where((e) => e.value >= min));
}

class Attribution {
  final String recommendationId, contentId, sectionId;
  final String algorithmVersion = '2.0';
  final int timestamp, rankingPosition;
  final Map<String, double> scoreComponents;

  /// Machine-readable reason code (plan 2.4); scores stay internal.
  final String reasonCode;
  String? userAction;
  Attribution(this.contentId, this.sectionId, this.rankingPosition,
      this.scoreComponents,
      {this.reasonCode = FeedReason.neutral})
      : recommendationId =
            '${DateTime.now().microsecondsSinceEpoch}-$contentId',
        timestamp = DateTime.now().millisecondsSinceEpoch;
}

class RecommendationEngine {
  final TasteDimensions taste;
  final CooccurrenceGraph graph;
  final List<Attribution> attributions = [];
  RecommendationEngine(this.taste, this.graph);

  double score(TrackTaxonomy t) {
    final parts = <String, double>{};
    void add(String k, double? v, double w) {
      if (v != null && v.isFinite) parts[k] = v * w;
    }
    add('artist', taste.artist[t.artist], 0.28);
    add('language',
        t.language == 'Unknown' ? null : taste.language[t.language], 0.20);
    add('genre', t.genre == 'Unknown' ? null : taste.genre[t.genre], 0.15);
    add('category',
        t.category == 'Unknown' ? null : taste.category[t.category], 0.10);
    add('popularity', t.popularity, 0.07);
    add('negative', -(taste.negative[t.trackId] ?? 0), 0.20);
    if (parts.isEmpty) return 0;
    final total = parts.values.reduce((a, b) => a + b);
    return total.isFinite ? total : 0; // NaN/Infinity guard
  }

  /// Personalized shelf ranking with Step 3 artist diversity:
  /// 1.00/0.70/0.25 weights, hard max 2 per artist, >= 3-card
  /// spacing (see feed_composition.dart for the precise rule).
  List<TrackTaxonomy> rank(List<TrackTaxonomy> candidates,
      {String sectionId = 'for_you',
      int limit = 25,
      String reasonCode = FeedReason.personalized}) {
    final seen = <String>{};
    final scores = <String, double>{};
    final unique = candidates.where((t) => seen.add(t.trackId)).toList();
    for (final t in unique) {
      scores[t.trackId] = score(t);
    }
    final diversified = applyArtistDiversity<TrackTaxonomy>(
      unique,
      artistOf: (t) => t.artist,
      scoreOf: (t) => scores[t.trackId] ?? 0,
    );
    final out = diversified.take(limit).toList();
    for (var i = 0; i < out.length; i++) {
      attributions.add(Attribution(
          out[i].trackId, sectionId, i + 1,
          {'score': scores[out[i].trackId] ?? 0},
          reasonCode: reasonCode));
    }
    _pruneAttributions();
    return out;
  }

  /// Objective sections (Billboard / Trending Now / Top Searches):
  /// pure popularity rank, no taste score, no artist cap or spacing,
  /// reason always trending_objective. Input order breaks ties, so a
  /// chart supplied in chart order keeps that exact order.
  List<TrackTaxonomy> rankObjective(List<TrackTaxonomy> candidates,
      {String sectionId = 'trending', int limit = 25}) {
    final seen = <String>{};
    final indexed = <(int, TrackTaxonomy)>[];
    for (var i = 0; i < candidates.length; i++) {
      if (seen.add(candidates[i].trackId)) indexed.add((i, candidates[i]));
    }
    indexed.sort((a, b) {
      final byPopularity = b.$2.popularity.compareTo(a.$2.popularity);
      return byPopularity != 0 ? byPopularity : a.$1.compareTo(b.$1);
    });
    final out = indexed.take(limit).map((e) => e.$2).toList();
    for (var i = 0; i < out.length; i++) {
      attributions.add(Attribution(
          out[i].trackId, sectionId, i + 1, const {},
          reasonCode: FeedReason.trendingObjective));
    }
    _pruneAttributions();
    return out;
  }

  void _pruneAttributions() {
    // Retention: keep attributions 45 days.
    final cutoff = DateTime.now()
        .subtract(const Duration(days: 45)).millisecondsSinceEpoch;
    attributions.removeWhere((a) => a.timestamp < cutoff);
  }
}
