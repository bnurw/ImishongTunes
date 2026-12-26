import 'track_candidate.dart';
import 'taste_profile.dart';
import 'discovery.dart';
import 'feed_batch_loader.dart';
import 'feed_composition.dart';
import 'feed_hardening.dart';
import 'feed_snapshot.dart';
import 'ranking_config.dart';
import '../intelligence/health_metrics.dart';
import '../intelligence/self_healing.dart';

/// Wiring hub: signals in, ranked infinite feed out. On-device only.
class FeedEngine {
  FeedEngine._();
  static final instance = FeedEngine._();

  final profile = TasteProfile();

  /// Step 5/7: validated remote config + real health counters.
  /// RemoteConfigService (remote_config.dart) fetches into
  /// [configStore]; feed generation and play/skip signals feed
  /// [health]; [healing] periodically evaluates and rolls back a
  /// bad config. Defaults are safe: feed-mix probe OFF until a
  /// validated remote config enables it (Nur device approval).
  final configStore = SafeConfigStore();
  final health = HealthCounters();
  late final healing = HealingMonitor(store: configStore, counters: health);
  final loader = FeedBatchLoader();
  final resolver = PlaybackResolver();
  final session = SessionContext();
  bool _ready = false;

  /// Step 4 snapshot stores, one per surface: the UI renders only
  /// the published snapshot; a building/invalid/failed refresh never
  /// replaces it. Feed refresh is separate from library refresh,
  /// which never goes through these coordinators.
  final homeSnapshots = FeedRefreshCoordinator(
    surface: FeedSurface.home,
    configVersion: RankingConfig.defaults.configVersion,
    profileVersion: TasteProfile.schemaVersion,
  );
  final exploreSnapshots = FeedRefreshCoordinator(
    surface: FeedSurface.explore,
    configVersion: RankingConfig.defaults.configVersion,
    profileVersion: TasteProfile.schemaVersion,
  );

  FeedSnapshot? get homeSnapshot => homeSnapshots.current;
  FeedSnapshot? get exploreSnapshot => exploreSnapshots.current;

  /// Last published shelves per surface, for section UI. Empty means
  /// honestly empty: nothing published yet, no fake sections.
  List<FeedSection> get lastHomeSections =>
      homeSnapshot?.sections ?? const [];
  List<FeedSection> get lastExploreSections =>
      exploreSnapshot?.sections ?? const [];

  FeedRefreshCoordinator _snapshotsFor(FeedSurface surface) =>
      surface == FeedSurface.explore ? exploreSnapshots : homeSnapshots;

  Future<void> init({String? countryCode}) async {
    if (_ready) return;
    await profile.load();
    await resolver.load();
    // Offline cold start: restore the last published Home snapshot
    // from disk. Invalid/corrupt cache is ignored by restore().
    final cached = await loader.loadSnapshotCache();
    if (cached != null && homeSnapshots.restore(cached)) {
      // Same generation into the loader, so offline cold start can
      // serve batches from the restored snapshot, not an empty pool.
      loader.resetForSnapshot(cached.flatTracks,
          generation: cached.generation);
    }
    profile.countryCode ??= countryCode;
    health.recordSession();
    healing.start();
    _ready = true;
  }

  /// Playback signals only update the taste profile. They never
  /// mutate a published snapshot, so play/skip during a refresh
  /// cannot corrupt the order the UI is showing (plan 2.2).
  void signal(SignalType type, String trackId, String artist,
      {String? language, double listenedRatio = 0}) {
    profile.record(SignalEvent(type, trackId, artist,
        language: language, listenedRatio: listenedRatio));
    if (type == SignalType.playComplete || type == SignalType.repeat) {
      session.markPlayed(trackId);
      health.recordPlay();
    }
    if (type == SignalType.skip || type == SignalType.artistSkip) {
      health.recordSkip();
    }
    profile.save();
  }

  /// Refresh one surface through its snapshot coordinator (Step 4):
  /// the candidate is built detached, validated, and published only
  /// if it is complete and still the latest generation. On failure,
  /// invalid data or a superseded generation the last snapshot is
  /// kept. Manual starts a new generation; Daily/Session/Interest
  /// join an in-flight refresh (see feed_snapshot.dart).
  Future<FeedRefreshOutcome> refreshFeed(
    Map<String, CandidateSource> sources, {
    FeedSurface surface = FeedSurface.home,
    FeedRefreshTrigger trigger = FeedRefreshTrigger.session,
  }) async {
    final outcome = await _snapshotsFor(surface)
        .refresh(trigger, () => _buildCandidate(sources, surface));
    // Real health events from this generation (Step 7 wiring 3):
    // published = success; refresh_failed = generation failure +
    // exception; other validation errors = invalid feed. Joined
    // callers do not double-count the generation they joined.
    if (!outcome.joined) {
      if (outcome.published) {
        health.recordGenerationSuccess();
      } else if (outcome.errors.contains('refresh_failed')) {
        health.recordGenerationFailure();
        health.recordException();
      } else if (outcome.errors.isNotEmpty) {
        health.recordInvalidFeed();
      }
      healing.maybeEvaluate();
    }
    if (outcome.published && surface == FeedSurface.home) {
      final snapshot = outcome.snapshot!;
      // Atomic publication: the loader reset for this generation
      // happens here, in the same synchronous step that first
      // observes the publish, whichever entry point refreshed
      // (buildFeed / buildSections / refreshFeed). No path can
      // publish a snapshot while the loader still serves the
      // previous generation, and the once-per-generation guard
      // makes joined callers no-ops. keepDisplayed follows the
      // snapshot's own trigger, not a joined caller's trigger.
      loader.resetForSnapshot(
        [...snapshot.flatTracks, ...outcome.tailTracks],
        generation: snapshot.generation,
        keepDisplayed: snapshot.trigger == FeedRefreshTrigger.interest,
      );
      // Persist the last good snapshot for offline cold start.
      // Best-effort and generation-ordered in the loader, so a
      // slow older write can never overwrite a newer snapshot.
      loader.cacheSnapshot(snapshot);
    }
    return outcome;
  }

  /// Build candidate shelves from real profile/chart signals, then let
  /// [composeFeed] decide selection and order dynamically (Step 3):
  /// dedupe by default, justified high-importance exception, artist
  /// diversity on personalized shelves only, reason code per section.
  /// Explore ranks the same pool independently (plan 2.6) and never
  /// falls back to copying the Home feed. Returns the published
  /// snapshot's sections; a failed refresh returns the kept ones.
  Future<List<FeedSection>> buildSections(
    Map<String, CandidateSource> sources, {
    FeedSurface surface = FeedSurface.home,
    FeedRefreshTrigger trigger = FeedRefreshTrigger.session,
  }) async {
    final outcome =
        await refreshFeed(sources, surface: surface, trigger: trigger);
    return outcome.snapshot?.sections ?? const [];
  }

  /// Detached candidate build: nothing here touches the published
  /// snapshot, the loader or playback state.
  Future<FeedCandidate> _buildCandidate(
    Map<String, CandidateSource> sources,
    FeedSurface surface,
  ) async {
    final candidates = await fetchAllSources(sources);
    if (candidates.isEmpty) {
      // Honest empty candidate: validation rejects it, so an
      // offline/empty refresh keeps the last snapshot instead of
      // blanking the feed. No fake recommendations.
      return const FeedCandidate(sections: []);
    }
    final ranked = rankCandidates(capPool(candidates), profile,
        surface: surface);
    const cooldown = CooldownPolicy();
    for (final c in ranked) {
      c.finalScore -= cooldown.penaltyFor(c, profile);
    }
    ranked.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final sections = _sectionsFromRanked(ranked, surface);
    final shown = <String>{
      for (final section in sections)
        for (final track in section.tracks) track.dedupKey,
    };
    final topArtist =
        profile.topArtists.isEmpty ? null : profile.topArtists.first;
    return FeedCandidate(
      sections: sections,
      // Infinite tail behind the shelves (Home only), deduped
      // against what the shelves already showed so shelf caps never
      // starve the loader. Only reaches the loader on publish.
      tailTracks: surface == FeedSurface.home
          ? mixFeed(ranked.where((c) => shown.add(c.dedupKey)).toList())
          : const [],
      expectedArtistBySectionId: {
        if (topArtist != null) 'because_artist': topArtist,
      },
    );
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
      // Feed-mix probe flag from validated remote config (default
      // OFF; visible UX change needs Nur's device approval). This is
      // the live composeFeed call site, so the flag takes effect on
      // the next published snapshot when enabled. Objective
      // sections are never mixed (feed_composition.dart).
      mixProbe: configStore.feedMixProbe,
      affinityOf: (c) {
        final maxAffinity = profile.maxBlendedAffinity;
        if (maxAffinity <= 0) return 0;
        return (profile.blendedArtistAffinity(c.primaryArtist) /
                maxAffinity)
            .clamp(0, 1)
            .toDouble();
      },
    );
    // Detached: publishing is the coordinator's job, after
    // validation. Nothing is shown from here directly.
    return sections;
  }

  /// Flat feed from the published snapshot (Step 4). The composed
  /// shelves lead in composed order, then the ranked tail through
  /// the batch loader. Explore bypasses the Home loader entirely:
  /// its own ranking, its own snapshot, honest empty when no pool.
  /// A failed/invalid/superseded refresh returns the kept snapshot's
  /// tracks instead of a half-built or blank feed.
  Future<List<TrackCandidate>> buildFeed(
      Map<String, CandidateSource> sources,
      {FeedSurface surface = FeedSurface.home,
      FeedRefreshTrigger trigger = FeedRefreshTrigger.session}) async {
    final outcome =
        await refreshFeed(sources, surface: surface, trigger: trigger);
    final snapshot = outcome.snapshot;
    if (snapshot == null) return const []; // honest empty
    if (surface == FeedSurface.explore) return snapshot.flatTracks;
    if (outcome.published && !outcome.joined) {
      // The loader was already reset for this generation inside
      // refreshFeed (atomic publish); claim the first batch.
      return loader.nextBatch();
    }
    // Joined, kept or discarded: show the published snapshot's
    // first batch without consuming the loader, so a joined or
    // stale caller can neither eat the next batch nor move the
    // loader/UI to its own generation.
    return snapshot.flatTracks.take(FeedBatchLoader.batchSize).toList();
  }

  Future<List<TrackCandidate>> nextBatch() => loader.nextBatch();
  Future<List<TrackCandidate>> cachedFeed() => loader.loadCached();
  String get trendingTitle => profile.trendingTitle;
}
