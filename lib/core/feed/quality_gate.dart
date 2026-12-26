import '../intelligence/global_config.dart';
import 'track_candidate.dart';

/// P0-3 source/artist quality gate -- spam-filter lite
/// (Spotify-algo audit 2026-12-26, mechanic #1/#4).
///
/// Candidate-level, on-device, no accusation UI: nothing here
/// labels an artist or shows the user a warning. Owner decision
/// 2026-12-26: the gate stays, but false drops stay low, so the
/// ONLY hard drop is a proven duplicate. Rules:
/// 1. Proven duplicates collapse to one copy. Proof needs strong
///    identity (see [duplicateMatch]): same ISRC, same provider
///    track id, or same normalised base title + artist + version
///    with durations within tolerance. Same title+artist alone
///    is NOT a duplicate, and remix/live/acoustic/instrumental/
///    other versions are distinct tracks.
/// 2. Suspect duplicates -- same title+artist+version but a
///    duration is missing, so identity is unproven -- are kept,
///    marked [TrackCandidate.qualitySuspect] and demoted. The
///    better copy (own library, playable, known duration) stays
///    undemoted; missing duration alone, with no near-duplicate,
///    is not suspect and is never punished.
/// 3. Title-spam patterns (>=2 distinct configured terms, e.g.
///    "slowed + reverb + 8d", or a word stuffed >=3 times) demote.
/// 4. Upload burst: more than the configured threshold of tracks
///    by one artist in one section demotes the excess.
///
/// Demote = [TrackCandidate.qualityPenalty], subtracted at ranking
/// time, so gated tracks sink below personalised shelves instead
/// of disappearing. The user's own library/downloads/local tracks
/// are NEVER gated: never dropped, never demoted, never marked
/// ([protectedTrackIds], or a library/download/local source
/// name); a non-library copy that is a proven duplicate of an
/// own-library track collapses into it, a merely suspect copy is
/// demoted but kept. Failure is fail-open: any internal error
/// returns the input untouched (demotions are computed first and
/// applied only on success), so playback/feed can never break
/// because of the gate. Kill switch: SafeConfigStore
/// .qualityGateEnabled ('quality_gate' in disabledModules).
bool _isProtected(TrackCandidate c, Set<String> protectedTrackIds) =>
    protectedTrackIds.contains(c.trackId) || isOwnLibraryCandidate(c);

bool _isTitleSpam(String title, List<String> terms) {
  final norm = normalizeText(title);
  if (norm.isEmpty) return false;
  final padded = ' $norm ';
  var hits = 0;
  for (final term in terms) {
    final t = normalizeText(term);
    if (t.isNotEmpty && padded.contains(' $t ')) hits++;
    if (hits >= 2) return true;
  }
  // Keyword stuffing: same meaningful word repeated 3+ times.
  final counts = <String, int>{};
  for (final word in norm.split(' ')) {
    if (word.length < 3) continue;
    counts[word] = (counts[word] ?? 0) + 1;
    if (counts[word]! >= 3) return true;
  }
  return false;
}

List<TrackCandidate> applyQualityGate(
  List<TrackCandidate> input, {
  GlobalConfig config = GlobalConfig.safeDefault,
  bool enabled = true,
  Set<String> protectedTrackIds = const {},
}) {
  if (!enabled || input.length < 2) {
    // A single candidate can still be title-spam, but with nothing
    // to rank against, demoting it only risks an empty shelf.
    return List.of(input);
  }
  try {
    final tolerance = config.qualityGateDuplicateToleranceSec;
    final penalty = config.qualityGateDemotePenalty;

    // 1) Duplicate collapse + suspect marking. Candidates are
    //    considered best-copy-first (own library, playable, known
    //    duration, metadata), so the copy that survives / stays
    //    undemoted is the strongest one; original order is
    //    restored for the result.
    final indexed = [for (var i = 0; i < input.length; i++) (i, input[i])];
    int preference(TrackCandidate c) =>
        (_isProtected(c, protectedTrackIds) ? 16 : 0) +
        candidatePreference(c);
    final byPreference = List.of(indexed)
      ..sort((a, b) {
        final p = preference(b.$2).compareTo(preference(a.$2));
        return p != 0 ? p : a.$1.compareTo(b.$1);
      });

    final kept = <TrackCandidate>[];
    // Only candidates sharing a grouping key, ISRC or provider
    // id can possibly match; index kept copies by all three.
    final keptByKey = <String, List<TrackCandidate>>{};
    void indexKept(TrackCandidate c) {
      keptByKey.putIfAbsent('k:${c.dedupKey}', () => []).add(c);
      if (c.isrc != null) {
        keptByKey.putIfAbsent('i:${c.isrc}', () => []).add(c);
      }
      final provider = c.playableProvider;
      if (provider != null && c.playableId != null) {
        keptByKey
            .putIfAbsent('p:$provider:${c.playableId}', () => [])
            .add(c);
      }
    }

    final dropped = <int>{};
    final suspect = <int>{};
    for (final (i, c) in byPreference) {
      if (_isProtected(c, protectedTrackIds)) {
        // Own library is never dropped or marked; it still
        // anchors duplicate detection for non-library copies.
        kept.add(c);
        indexKept(c);
        continue;
      }
      final probes = <TrackCandidate>{
        ...?keptByKey['k:${c.dedupKey}'],
        if (c.isrc != null) ...?keptByKey['i:${c.isrc}'],
        if (c.playableProvider != null && c.playableId != null)
          ...?keptByKey['p:${c.playableProvider}:${c.playableId}'],
      };
      var provenDuplicate = false;
      var suspectDuplicate = false;
      for (final k in probes) {
        final match = duplicateMatch(k, c, toleranceSec: tolerance);
        if (match == DuplicateMatch.strong) {
          provenDuplicate = true;
          break;
        }
        if (match == DuplicateMatch.suspect) suspectDuplicate = true;
      }
      if (provenDuplicate) {
        dropped.add(i);
      } else {
        // Suspect copies stay in the feed, demoted + marked in
        // step 2; distinct versions pass through untouched.
        if (suspectDuplicate) suspect.add(i);
        kept.add(c);
        indexKept(c);
      }
    }

    // 2) Demotions: suspect duplicate, title-spam, per-artist
    //    burst. Computed first, applied last, so a failure above
    //    cannot leave half-gated candidates behind. Penalty is
    //    assigned (max), not accumulated, so re-running the gate
    //    on the same candidates is idempotent.
    final demote = <int>{...suspect};
    final perArtist = <String, int>{};
    for (final (i, c) in indexed) {
      if (dropped.contains(i) || _isProtected(c, protectedTrackIds)) {
        continue;
      }
      if (_isTitleSpam(c.title, config.qualityGateSpamTerms)) {
        demote.add(i);
      }
      final seen = (perArtist[c.artistKey] ?? 0) + 1;
      perArtist[c.artistKey] = seen;
      if (seen > config.qualityGateBurstThreshold) demote.add(i);
    }
    for (final (i, c) in indexed) {
      if (dropped.contains(i) || _isProtected(c, protectedTrackIds)) {
        continue;
      }
      // Recomputed each run: a stale suspect mark from an
      // earlier pool does not stick when the pair is gone.
      c.qualitySuspect = suspect.contains(i);
      if (demote.contains(i) && penalty > c.qualityPenalty) {
        c.qualityPenalty = penalty;
      }
    }

    return [
      for (final (i, c) in indexed)
        if (!dropped.contains(i)) c,
    ];
  } catch (_) {
    // Fail open for playback/feed: candidates pass through.
    return List.of(input);
  }
}
