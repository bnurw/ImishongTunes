import 'track_candidate.dart';
import 'taste_profile.dart';
import 'discovery.dart';
import 'feed_batch_loader.dart';
import 'feed_composition.dart';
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

  /// Last composed shelves per surface (Step 3), for section UI.
  /// Empty means honestly empty: no candidates, no fake sections.
  List<FeedSection> lastHomeSections = const [];
  List<FeedSection> lastExploreSections = const [];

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

  /// Build candidate shelves from real profile/chart signals, then let
  /// [composeFeed] decide selection and order dynamically (Step 3):
  /// dedupe by default, justified high-importance exception, artist
  /// diversity on personalized shelves only, reason code per section.
  /// Explore ranks the same pool independently (plan 2.6) and never
  /// falls back to copying the Home feed.
  Future<List<FeedSection>> buildSections(
    Map<String, CandidateSource> sources, {
    FeedSurface surface = FeedSurface.home,
  }) async {
    final candidates = await fetchAllSources(sources);
    if (candidates.isEmpty) {
      if (surface == FeedSurface.explore) {
        lastExploreSections = const [];
      } else {
        lastHomeSections = const [];
      }
      return const []; // honest empty, no fake recommendations
    }
    final ranked = rankCandidates(capPool(candidates), profile,
        surface: surface);
    const cooldown = CooldownPolicy();
    for (final c in ranked) {
      c.finalScore -= cooldown.penaltyFor(c, profile);
    }
    ranked.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    return _sectionsFromRanked(ranked, surface);
  }

  List<FeedSection> _sectionsFromRanked(
      List<TrackCandidate> ranked, FeedSurface surface) {
    final byId = {for (final c in ranked) c.trackId: c};
    List<TrackCandidate> pick(Iterable<String> ids) =>
        [for (final id in ids) if (byId[id] != null) byId[id]!];

    final recentIds = profile.lastPlayed.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final repeatIds = profile.playCounts.entries
        .where((e) => e.value >= 2)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topArtist =
        profile.topArtists.isEmpty ? null : profile.topArtists.first;
    final chart = ranked.where((c) => c.chartRank != null).toList()
      ..sort((a, b) => a.chartRank!.compareTo(b.chartRank!));
    final newArtists = ranked
        .where((c) => profile.blendedArtistAffinity(c.primaryArtist) <= 0)
        .toList();

    final sections = composeFeed(
      [
        FeedSection(
          id: 'recently_played',
          title: 'Recently Played',
          reasonCode: FeedReason.recentlyPlayed,
          tracks: pick(recentIds.map((e) => e.key)).take(12).toList(),
          highImportance: true,
        ),
        FeedSection(
          id: 'on_repeat',
          title: 'On Repeat',
          reasonCode: FeedReason.onRepeat,
          tracks: pick(repeatIds.map((e) => e.key)).take(12).toList(),
          highImportance: true,
        ),
        if (topArtist != null)
          FeedSection(
            id: 'because_artist',
            title: 'Because You Listened to $topArtist',
            reasonCode: FeedReason.becauseArtist,
            tracks: ranked
                .where((c) => c.primaryArtist == topArtist)
                .take(12)
                .toList(),
          ),
        FeedSection(
          id: 'trending',
          title: profile.trendingTitle,
          reasonCode: FeedReason.trendingObjective,
          tracks: chart.take(20).toList(),
          objective: true,
        ),
        FeedSection(
          id: 'discovery',
          title: surface == FeedSurface.explore
              ? 'Discover New Artists'
              : 'New For You',
          reasonCode: newArtists.any((c) => c.genres.isNotEmpty)
              ? FeedReason.discoveryNewGenre
              : FeedReason.discoveryNewArtist,
          tracks: newArtists.take(12).toList(),
        ),
        FeedSection(
          id: 'for_you',
          title: 'For You',
          reasonCode: FeedReason.personalized,
          tracks: ranked.take(20).toList(),
        ),
      ],
      surface: surface,
      affinityOf: (c) {
        final maxAffinity = profile.maxBlendedAffinity;
        if (maxAffinity <= 0) return 0;
        return (profile.blendedArtistAffinity(c.primaryArtist) /
                maxAffinity)
            .clamp(0, 1)
            .toDouble();
      },
    );
    if (surface == FeedSurface.explore) {
      lastExploreSections = sections;
    } else {
      lastHomeSections = sections;
    }
    return sections;
  }

  /// Rank + compose + cooldown, then hand to batch loader (Home).
  /// The composed shelves lead the flat feed in composed order; the
  /// remaining ranked tracks follow as the infinite tail, deduped
  /// against what the shelves already showed, so shelf caps never
  /// starve the loader. Explore bypasses the Home loader entirely:
  /// its own ranking, its own shelves, honest empty when no pool.
  Future<List<TrackCandidate>> buildFeed(
      Map<String, CandidateSource> sources,
      {FeedSurface surface = FeedSurface.home}) async {
    if (surface == FeedSurface.explore) {
      final sections =
          await buildSections(sources, surface: FeedSurface.explore);
      final seen = <String>{};
      return [
        for (final section in sections)
          for (final track in section.tracks)
            if (seen.add(track.dedupKey)) track,
      ];
    }
    final candidates = await fetchAllSources(sources);
    final ranked = rankCandidates(capPool(candidates), profile);
    const cooldown = CooldownPolicy();
    for (final c in ranked) {
      c.finalScore -= cooldown.penaltyFor(c, profile);
    }
    ranked.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final sections = _sectionsFromRanked(ranked, FeedSurface.home);
    final shown = <String>{};
    final composed = <TrackCandidate>[
      for (final section in sections)
        for (final track in section.tracks)
          if (shown.add(track.dedupKey)) track,
    ];
    final tail = ranked.where((c) => shown.add(c.dedupKey)).toList();
    // Composed shelf order leads as composed; only the tail mixes.
    final mixed = [...composed, ...mixFeed(tail)];
    loader.addCandidates(mixed);
    return loader.nextBatch();
  }

  Future<List<TrackCandidate>> nextBatch() => loader.nextBatch();
  Future<List<TrackCandidate>> cachedFeed() => loader.loadCached();
  String get trendingTitle => profile.trendingTitle;
}
