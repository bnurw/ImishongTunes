import 'dart:math' as math;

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
  String? userAction;
  Attribution(this.contentId, this.sectionId, this.rankingPosition,
      this.scoreComponents)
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

  List<TrackTaxonomy> rank(List<TrackTaxonomy> candidates,
      {String sectionId = 'for_you', int limit = 25}) {
    final seen = <String>{};
    final artistCount = <String, int>{};
    final scored = candidates
        .where((t) => seen.add(t.trackId)) // dedup
        .map((t) => (t, score(t)))
        .toList()
      ..sort((a, b) => b.$2.compareTo(a.$2));
    final out = <TrackTaxonomy>[];
    for (final (t, s) in scored) {
      if (out.length >= limit) break;
      if ((artistCount[t.artist] ?? 0) >= 3) continue; // diversity
      artistCount[t.artist] = (artistCount[t.artist] ?? 0) + 1;
      out.add(t);
      attributions.add(Attribution(
          t.trackId, sectionId, out.length, {'score': s}));
    }
    // Retention: keep attributions 45 days.
    final cutoff = DateTime.now()
        .subtract(const Duration(days: 45)).millisecondsSinceEpoch;
    attributions.removeWhere((a) => a.timestamp < cutoff);
    return out;
  }
}
