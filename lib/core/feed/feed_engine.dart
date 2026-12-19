import 'track_candidate.dart';
import 'taste_profile.dart';
import 'discovery.dart';
import 'feed_batch_loader.dart';
import 'feed_hardening.dart';

/// Wiring hub: signals in, ranked infinite feed out. On-device only.
class FeedEngine {
  FeedEngine._();
  static final instance = FeedEngine._();

  final profile = TasteProfile();
  final loader = FeedBatchLoader();
  final resolver = PlaybackResolver();
  final session = SessionContext();
  bool _ready = false;

  Future<void> init({String? countryCode}) async {
    if (_ready) return;
    await profile.load();
    await resolver.load();
    profile.countryCode ??= countryCode;
    _ready = true;
  }

  void signal(SignalType type, String trackId, String artist,
      {String? language, double listenedRatio = 0}) {
    profile.record(SignalEvent(type, trackId, artist,
        language: language, listenedRatio: listenedRatio));
    if (type == SignalType.playComplete || type == SignalType.repeat) {
      session.markPlayed(trackId);
    }
    profile.save();
  }

  /// Rank + mix + cooldown, then hand to batch loader.
  Future<List<TrackCandidate>> buildFeed(
      Map<String, CandidateSource> sources) async {
    final candidates = await fetchAllSources(sources);
    final ranked = rankCandidates(capPool(candidates), profile);
    const cooldown = CooldownPolicy();
    for (final c in ranked) {
      c.finalScore -= cooldown.penaltyFor(c, profile);
    }
    ranked.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final mixed = mixFeed(ranked);
    loader.addCandidates(mixed);
    return loader.nextBatch();
  }

  Future<List<TrackCandidate>> nextBatch() => loader.nextBatch();
  Future<List<TrackCandidate>> cachedFeed() => loader.loadCached();
  String get trendingTitle => profile.trendingTitle;
}
