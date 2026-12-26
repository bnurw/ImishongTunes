import '../country/country_models.dart';
import 'track_candidate.dart';

/// Soft sector blend into the fixed feed algorithm.
///
/// Invariants (owner, 2026-12-26):
/// * Every feed song still comes through the same algorithm and
///   taste ranking. Sector guidance is one bounded input added
///   AFTER the taste score; it never replaces it.
/// * Taste primary: the total sector delta is hard-capped at
///   ±[maxSectorDelta] no matter what weights the server sends
///   (taste score range is ~0..1, artist affinity alone 0.28,
///   language taste 0.20). A strong-taste song cannot be pushed
///   out by sector, and a weak-taste song cannot be pushed in
///   over a strong-taste one by sector alone.
/// * No hard filter, ever: this function only adjusts scores.
///   It removes nothing, so unknown/guest/no-guidance feeds and
///   out-of-sector songs work fully.
/// * NI/suppression is untouched: callers apply this only to the
///   already-governed pool (rankCandidates drops suppressed;
///   radio governance excludes NI before ranking). Nothing here
///   can resurrect an excluded track.
/// * Quality gate is untouched: a quality-demoted/suspect track
///   receives no positive sector boost, so sector can never
///   cancel a quality penalty.
const double maxSectorDelta = 0.08;

/// Sector score delta for one candidate, in [-maxSectorDelta,
/// +maxSectorDelta]. Unknown language/genre/mood (absent data)
/// contributes 0 — never guessed, never penalised for being
/// unknown.
double sectorDeltaFor(
  TrackCandidate candidate,
  CountrySectorGuidance? guidance,
) {
  if (guidance == null || !guidance.hasGuidance) return 0;
  if (guidance.overallWeight <= 0) return 0;

  var delta = 0.0;

  // Language: strongest single component, still small.
  final language = candidate.musicLanguage?.trim().toLowerCase();
  if (language != null && language.isNotEmpty) {
    delta += 0.04 * (guidance.languageWeights[language] ?? 0);
  }

  // Genre / mood: best matching term only (no stacking many
  // weak matches into a big boost). Mood has no dedicated
  // candidate field; it matches explicit tags/genres only.
  double bestMatch(Map<String, double> weights, Iterable<String> terms) {
    var best = 0.0;
    for (final term in terms) {
      final w = weights[term.trim().toLowerCase()] ?? 0;
      if (w > best) best = w;
    }
    return best;
  }

  delta += 0.025 * bestMatch(guidance.genreWeights, candidate.genres);
  delta += 0.02 *
      bestMatch(guidance.moodWeights, [...candidate.tags, ...candidate.genres]);

  // Regional / trending source hints: soft favour only. A
  // trending hint also matches a real chart rank (objective
  // rank itself is never changed or fabricated here).
  bool sourceMatches(SectorSourceHint? hint) {
    if (hint == null) return false;
    if (hint.kind == 'trending' && candidate.chartRank != null) {
      return true;
    }
    final id = hint.sourceId;
    if (id == null) return false;
    return candidate.sourceNames
        .any((name) => name.toLowerCase().contains(id));
  }

  if (sourceMatches(guidance.regionalSource)) {
    delta += 0.02 * guidance.regionalSource!.weight;
  }
  if (sourceMatches(guidance.trendingSource)) {
    delta += 0.02 * guidance.trendingSource!.weight;
  }

  bool ruleMatches(SectorRule rule) => switch (rule.field) {
        'language' => language == rule.value,
        'genre' =>
          candidate.genres.any((g) => g.trim().toLowerCase() == rule.value),
        'mood' || 'tag' =>
          candidate.tags.any((t) => t.trim().toLowerCase() == rule.value) ||
              candidate.genres
                  .any((g) => g.trim().toLowerCase() == rule.value),
        'source' => candidate.sourceNames
            .any((name) => name.toLowerCase().contains(rule.value)),
        'chart' => candidate.chartRank != null,
        _ => false,
      };

  for (final rule in guidance.boostRules) {
    if (ruleMatches(rule)) delta += 0.02 * rule.weight;
  }
  for (final rule in guidance.suppressRules) {
    // Soft demotion only; the song stays in the feed.
    if (ruleMatches(rule)) delta -= 0.03 * rule.weight;
  }

  delta *= guidance.overallWeight.clamp(0.0, 1.0);
  delta = delta.clamp(-maxSectorDelta, maxSectorDelta).toDouble();

  // Quality gate wins: no positive boost over a demotion.
  if (delta > 0 && (candidate.qualityPenalty > 0 || candidate.qualitySuspect)) {
    return 0;
  }
  return delta;
}

/// Add the capped sector delta to each candidate's existing
/// (taste) finalScore, in place. Order is the caller's existing
/// sort; nothing is filtered or re-ranked from scratch here.
void applySectorGuidance(
  Iterable<TrackCandidate> candidates,
  CountrySectorGuidance? guidance,
) {
  if (guidance == null || !guidance.hasGuidance) return;
  for (final candidate in candidates) {
    candidate.finalScore += sectorDeltaFor(candidate, guidance);
  }
}
