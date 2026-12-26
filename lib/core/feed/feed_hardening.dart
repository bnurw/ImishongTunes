import 'dart:convert';
import 'dart:io';
import 'exposure_tracking.dart';
import 'track_candidate.dart';
import 'taste_profile.dart';

/// Phase 4: cooldown, fatigue, session context, atomic persistence.

class CooldownPolicy {
  final Duration afterTwoPlays;
  final Duration afterEarlySkip;
  const CooldownPolicy({
    this.afterTwoPlays = const Duration(hours: 48),
    this.afterEarlySkip = const Duration(hours: 12),
  });

  /// 0 = no penalty, up to 1 = fully cooled down. Step 6: optional
  /// [exposure] adds dwell-without-play fatigue (plan 2.5) — shown /
  /// dwelt-on but not played cools a track down; it never adds taste.
  double penaltyFor(TrackCandidate c, TasteProfile p,
      {ExposureHistory? exposure}) {
    if (p.suppressed.contains(c.trackId)) return 10;
    var penalty = 0.0;
    final last = p.lastPlayed[c.trackId];
    final count = p.playCounts[c.trackId] ?? 0;
    if (last != null && count >= 2) {
      final age = DateTime.now().difference(last);
      if (age < afterTwoPlays) {
        penalty = 1 - age.inMinutes / afterTwoPlays.inMinutes;
      }
    }
    if (exposure != null) {
      penalty += exposure.trackFatigue(c.trackId);
    }
    return penalty > 1 ? 1 : penalty;
  }
}

/// Fatigue: too much of same artist recently -> exploration boost for others.
Map<String, double> fatiguePenalties(List<SignalEvent> recent) {
  final counts = <String, int>{};
  for (final e in recent) { counts[e.artist] = (counts[e.artist] ?? 0) + 1; }
  return counts.map((a, n) => MapEntry(a, n > 10 ? 0.3 : n > 6 ? 0.15 : 0.0));
}

/// Session context kept separate from long-term profile.
class SessionContext {
  final String sessionId;
  final TimeBucket bucket;
  final Set<String> shown = {};
  final Set<String> played = {};
  final Set<String> ignored = {};
  SessionContext()
      : sessionId = DateTime.now().millisecondsSinceEpoch.toString(),
        bucket = bucketOf(DateTime.now());

  void markShown(String id) => shown.add(id);
  void markPlayed(String id) { played.add(id); ignored.remove(id); }
  void close() => ignored.addAll(shown.difference(played));
}

/// Atomic JSON write: temp file + rename, never half-written profile.
Future<void> atomicWriteJson(File file, Object data) async {
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(jsonEncode(data), flush: true);
  await tmp.rename(file.path);
}

/// Corrupt-cache recovery: invalid entries dropped, history untouched.
List<TrackCandidate> recoverCandidates(List<dynamic> raw) {
  final out = <TrackCandidate>[];
  for (final item in raw) {
    try {
      if (item is! Map) continue;
      final c = TrackCandidate(
        trackId: '${item['trackId'] ?? ''}',
        title: '${item['title'] ?? ''}',
        primaryArtist: '${item['primaryArtist'] ?? ''}',
      );
      if (c.isValid) out.add(c);
    } catch (_) {
      continue; // skip corrupt entry, keep the rest
    }
  }
  return deduplicate(out);
}

/// Bounded candidate pool: cap size, drop lowest scores first.
List<TrackCandidate> capPool(List<TrackCandidate> pool,
    {int max = ResourceCaps.candidatePool}) {
  if (pool.length <= max) return pool;
  final sorted = [...pool]..sort((a, b) => b.finalScore.compareTo(a.finalScore));
  return sorted.take(max).toList();
}

/// Step 6: artist fatigue from exposure dwells (plan 2.5), same
/// 0..0.3 scale as [fatiguePenalties]. Probe exposure excluded
/// inside [ExposureHistory.artistFatigue].
Map<String, double> exposureArtistFatigue(
        ExposureHistory history, Iterable<String> artists) =>
    {for (final a in artists) a: history.artistFatigue(a)};
