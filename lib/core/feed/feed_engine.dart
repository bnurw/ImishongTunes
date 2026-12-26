import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../country/country_models.dart';
import '../../services/country_sync_service.dart';
import 'track_candidate.dart';
import 'taste_profile.dart';
import 'discovery.dart';
import 'feed_batch_loader.dart';
import 'feed_composition.dart';
import 'feed_hardening.dart';
import 'feed_snapshot.dart';
import 'listener_signals.dart';
import 'ranking_config.dart';
import 'exposure_tracking.dart' hide HealthCounters;
import 'p1_surfaces.dart';
import '../intelligence/health_metrics.dart';
import '../intelligence/not_interested.dart';
import '../intelligence/self_healing.dart';

/// Wiring hub: signals in, ranked infinite feed out. On-device only.
class FeedEngine {
  FeedEngine._();
  static final instance = FeedEngine._();

  final profile = TasteProfile();

  /// Server sector song-selection guidance for the next feed
  /// builds. Null = use CountrySyncService.cachedSector (itself
  /// null for guest/unknown/offline-no-cache, which ranks
  /// exactly as before). Soft capped blend only — taste, NI
  /// and quality govern; sector never filters a song out.
  CountrySectorGuidance? sectorGuidance;

  /// Three-scope Not Interested store, registered by
  /// NotInterestedService (core must not import the DB service).
  /// [hiddenLoader] is the cold-start path: awaited at feed-build
  /// time, when the DB is ready, if the store is not loaded yet.
  NotInterestedStore? hiddenStore;
  Future<NotInterestedStore> Function()? hiddenLoader;

  /// Undo/Settings-restore: lift taste suppression + reverse the
  /// NI delta, persisted immediately. The hidden-item half is
  /// NotInterestedService.restore; both must move together.
  void undoNotInterested(String trackId) {
    if (profile.undoNotInterested(trackId)) profile.save();
  }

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

  /// P1-4 exposure sink (Step 6 history, fed from real UI).
  /// PERSISTED (loophole fix 2026-12-26): loaded in [init] from
  /// [exposureStore] (documents/exposure_history.json by default,
  /// caps + corrupt quarantine in ExposureHistoryStore) and saved
  /// after every recorded event, so fatigue survives restart.
  /// [onExposureChanged] remains as an extra observer hook.
  /// Recording never throws into scroll/play.
  final exposure = ExposureHistory();
  void Function(ExposureHistory)? onExposureChanged;

  /// Assignable for tests. Null = default documents file store,
  /// resolved lazily on first load/save.
  ExposureHistoryStore? exposureStore;
  Future<ExposureHistoryStore> _exposureStore() async =>
      exposureStore ??= ExposureHistoryStore(File(
          '${(await getApplicationDocumentsDirectory()).path}/exposure_history.json'));

  void _persistExposure() {
    unawaited(() async {
      try {
        await (await _exposureStore()).save(exposure);
      } catch (_) {}
    }());
  }

  /// Single exposure sink for all six separate events (P1-4):
  /// impression / visibility / dwell / click / play / completion.
  /// Recording exposure never writes taste; an impression alone
  /// changes nothing downstream except fatigue accounting for
  /// dwell-without-play.
  void recordExposure({
    required ExposureKind kind,
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    Duration visibleFor = Duration.zero,
    double? visibleFraction,
    double? listenedRatio,
    PlayOrigin? origin,

    /// Full origin detail when the caller recorded it; wins over
    /// [origin]. Impression/visibility/dwell pass neither (not
    /// plays -- never labelled programmed by surface alone).
    PlayOriginDetail? originDetail,
  }) {
    final effectiveOrigin = originDetail?.origin ?? origin;
    try {
      switch (kind) {
        case ExposureKind.shown:
          exposure.recordShown(
              trackId: trackId, artist: artist,
              sectionId: sectionId, reasonCode: reasonCode,
              visibleFraction: visibleFraction,
              origin: effectiveOrigin);
        case ExposureKind.visible:
          exposure.recordVisible(
              trackId: trackId, artist: artist, visibleFor: visibleFor,
              sectionId: sectionId, reasonCode: reasonCode,
              visibleFraction: visibleFraction,
              origin: effectiveOrigin);
        case ExposureKind.dwell:
          exposure.recordDwell(
              trackId: trackId, artist: artist, visibleFor: visibleFor,
              sectionId: sectionId, reasonCode: reasonCode,
              visibleFraction: visibleFraction,
              origin: effectiveOrigin);
        case ExposureKind.click:
          exposure.recordClick(
              trackId: trackId, artist: artist,
              sectionId: sectionId, reasonCode: reasonCode,
              origin: effectiveOrigin);
        case ExposureKind.played:
          exposure.recordPlayed(
              trackId: trackId, artist: artist,
              sectionId: sectionId, reasonCode: reasonCode,
              listenedRatio: listenedRatio,
              origin: effectiveOrigin ?? PlayOrigin.unknown);
        case ExposureKind.completion:
          exposure.recordCompletion(
              trackId: trackId, artist: artist,
              sectionId: sectionId, reasonCode: reasonCode,
              listenedRatio: listenedRatio,
              origin: effectiveOrigin ?? PlayOrigin.unknown);
      }
      onExposureChanged?.call(exposure);
      _persistExposure();
    } catch (_) {
      // Tracking error never blocks scroll/play (P1-4 failure rule).
    }
  }

  /// P1 inputs, all optional/defensive (merged with P0):
  /// trailing-30d ACTIVE plays per artist (P0-2 segments) and
  /// favorite artists -- the two separate loved sources (Nur P1-1).
  /// Absent the callback, P0-2 counts come from
  /// TasteProfile.activeStreamsPerListener. The profile's Top-10
  /// is only a popularity fallback: it fills Radar solely when no
  /// loved artist exists and is never labelled loved.
  /// [includeAiPersona] is the P2-2 user
  /// toggle (default exclude labeled AI from programming).
  Map<String, int> Function()? activePlaysByArtist;
  Iterable<String> Function()? favoriteArtists;
  bool includeAiPersona = false;
  int weeklyWeekStartWeekday = DateTime.monday;
  WeeklyDiscovery? _weekly;

  /// Sources used by the last Radar build (favorites vs active
  /// listening vs popularity fallback), for inspection/tracking.
  LovedArtistSources? lastLovedArtistSources;

  /// Frozen weekly mix persistence (P1-2): complete file store in
  /// the documents directory (seed + week key + ordered track ids
  /// + metadata), so the same week restores exactly after restart
  /// and cache-clear. Assignable for tests / a settings-JSON store.
  /// Honest limit: clear app data, uninstall or a documents wipe
  /// loses it; there is no server sync.
  WeeklyDiscoveryStore weeklyStore = _WeeklyDiscoveryFileStore();

  WeeklyDiscovery? get weeklyDiscovery => _weekly;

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
    // Exposure history restore (caps/quarantine in the store);
    // failure = neutral fatigue, never blocks init.
    try {
      exposure.adopt(await (await _exposureStore()).load());
    } catch (_) {}
    // P1-2: restore the frozen weekly mix from its file store
    // first; it is authoritative over any snapshot copy.
    try {
      _weekly = await weeklyStore.load();
    } catch (_) {
      _weekly = null;
    }
    // Offline cold start: restore the last published Home snapshot
    // from disk. Invalid/corrupt cache is ignored by restore().
    final cached = await loader.loadSnapshotCache();
    if (cached != null && homeSnapshots.restore(cached)) {
      // Same generation into the loader, so offline cold start can
      // serve batches from the restored snapshot, not an empty pool.
      loader.resetForSnapshot(cached.flatTracks,
          generation: cached.generation);
      // Migration path only: a snapshot from before the weekly
      // file store existed can seed the mix, which is then
      // persisted to the store. An existing stored mix wins.
      if (_weekly == null) {
        _seedWeeklyFrom(cached.sections);
        if (_weekly != null) _persistWeekly();
      }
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
      {String? language,
      double listenedRatio = 0,

      /// P0-1: how the play was reached. Real callers pass
      /// [originDetail] (entry + initiation + context -- manual
      /// feed tap active, autoplay programmed); it wins over the
      /// summary [origin]. Omitted both = unknown, weighted
      /// conservatively, never silently active and never labelled
      /// programmed from a surface name alone.
      PlayOrigin origin = PlayOrigin.unknown,
      PlayOriginDetail? originDetail}) {
    final effectiveOrigin = originDetail?.origin ?? origin;
    // Origin weights come from the validated remote config.
    profile.activePlayWeight = configStore.activePlayWeight;
    profile.programmedPlayWeight = configStore.programmedPlayWeight;
    profile.record(SignalEvent(type, trackId, artist,
        language: language,
        listenedRatio: listenedRatio,
        origin: effectiveOrigin,
        originDetail: originDetail));
    if (type == SignalType.playComplete || type == SignalType.repeat) {
      session.markPlayed(trackId);
      health.recordPlay();
    }
    // P1-4: real play/completion exposure, separate from the feed
    // UI's impression/visibility/click. A tap is only a click; it
    // becomes played/completion here, when playback actually
    // happens. Exposure recording never writes taste (above).
    if (type == SignalType.playStart) {
      recordExposure(
          kind: ExposureKind.played,
          trackId: trackId,
          artist: artist,
          origin: effectiveOrigin, originDetail: originDetail);
    } else if (type == SignalType.playComplete ||
        type == SignalType.repeat) {
      recordExposure(
          kind: ExposureKind.completion,
          trackId: trackId,
          artist: artist,
          listenedRatio: listenedRatio > 0 ? listenedRatio : null,
          origin: effectiveOrigin, originDetail: originDetail);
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
    final candidates = await fetchAllSources(
      sources,
      config: configStore.global,
      qualityGateEnabled: configStore.qualityGateEnabled,
    );
    if (candidates.isEmpty) {
      // Honest empty candidate: validation rejects it, so an
      // offline/empty refresh keeps the last snapshot instead of
      // blanking the feed. No fake recommendations.
      return const FeedCandidate(sections: []);
    }
    if (hiddenStore == null && hiddenLoader != null) {
      try {
        hiddenStore = await hiddenLoader!();
      } catch (_) {
        // Hidden-store load failure = taste suppression only;
        // never block the feed on it.
      }
    }
    final ranked = rankCandidates(capPool(candidates), profile,
        hidden: hiddenStore,
        surface: surface,
        moderateListenerMin: configStore.moderateListenerMin,
        superListenerThreshold: configStore.superListenerThreshold,
        sectorGuidance: sectorGuidance ?? CountrySyncService.cachedSector);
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
    // Must match the Because anchor chosen in _sectionsFromRanked.
    String? anchorArtist;
    var anchorPriority = 0.0;
    for (final c in ranked) {
      final priority = artistSegmentPriority(profile.artistSegment(
        c.primaryArtist,
        moderateMin: configStore.moderateListenerMin,
        superThreshold: configStore.superListenerThreshold,
      ));
      if (priority > anchorPriority) {
        anchorPriority = priority;
        anchorArtist = c.primaryArtist;
      }
    }
    final topArtist = anchorArtist ??
        (profile.topArtists.isEmpty ? null : profile.topArtists.first);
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

  /// Migration fallback: re-seed the frozen weekly mix from a
  /// restored snapshot section (id 'weekly_discovery:<weekKey>')
  /// when the weekly file store has nothing (snapshot written
  /// before the store existed). The stored file, when present, is
  /// authoritative and this is not called.
  void _seedWeeklyFrom(List<FeedSection> sections) {
    for (final s in sections) {
      if (s.id.startsWith('weekly_discovery:') && s.tracks.isNotEmpty) {
        final weekKey = s.id.substring('weekly_discovery:'.length);
        _weekly = WeeklyDiscovery(
          weekKey: weekKey,
          generatedAt: DateTime.now(),
          seed: stableSeedHash('weekly:$weekKey'),
          tracks: s.tracks,
          trackReasons: s.trackReasons,
        );
      }
    }
  }

  /// Persist the current weekly mix without blocking feed
  /// generation. Store failures are swallowed by the store; the
  /// in-memory mix still serves this session.
  void _persistWeekly() {
    final weekly = _weekly;
    if (weekly == null) return;
    unawaited(weeklyStore.save(weekly).catchError((_) {}));
  }

  /// P1-1 + P1-2 sections, built defensively: any failure yields no
  /// P1 section and the Step 3 feed is unchanged.
  List<FeedSection> _p1Sections(List<TrackCandidate> ranked) {
    try {
      final played = profile.lastPlayed.keys.toSet();
      // Nur P1-1: favorites and active listening are separate
      // loved sources; the Top-10 is popularity fallback only,
      // filling Radar solely when no loved artist exists.
      final sources = lovedArtistSources(
        // P0-2 merged: real active-play counts unless caller overrides.
        activePlaysByArtist:
            activePlaysByArtist?.call() ?? profile.activeStreamsPerListener(),
        moderateMin: configStore.moderateListenerMin,
        superThreshold: configStore.superListenerThreshold,
        favoriteArtists: favoriteArtists?.call() ?? const [],
        fallbackTopArtists: profile.topArtists.take(10),
      );
      lastLovedArtistSources = sources;
      final radar = releaseRadarSection(
        ranked,
        loved: sources.eligible,
        sources: sources,
        playedTrackIds: played,
        includeAiPersona: includeAiPersona,
      );
      final previousWeekly = _weekly;
      _weekly = resolveWeeklyDiscovery(
        stored: _weekly,
        pool: ranked,
        playedTrackIds: played,
        weekStartWeekday: weeklyWeekStartWeekday,
        includeAiPersona: includeAiPersona,
      );
      // Persist a newly generated (or first) mix whole: seed +
      // week key + ordered track ids. Same-week restores return
      // the stored object identical, so no rewrite is needed.
      if (_weekly != null && !identical(_weekly, previousWeekly)) {
        _persistWeekly();
      }
      return [
        if (radar != null) radar,
        if (_weekly != null) _weekly!.toSection(),
      ];
    } catch (_) {
      return const [];
    }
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
    // P0-2: the Because anchor is a moderate/super artist when
    // one is actually in the pool (chosen listening beats raw
    // affinity); otherwise the previous top-affinity behaviour.
    String? anchorArtist;
    var anchorPriority = 0.0;
    for (final c in ranked) {
      final priority = artistSegmentPriority(profile.artistSegment(
        c.primaryArtist,
        moderateMin: configStore.moderateListenerMin,
        superThreshold: configStore.superListenerThreshold,
      ));
      if (priority > anchorPriority) {
        anchorPriority = priority;
        anchorArtist = c.primaryArtist;
      }
    }
    final topArtist = anchorArtist ??
        (profile.topArtists.isEmpty ? null : profile.topArtists.first);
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
        ..._p1Sections(ranked),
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
      // P0-2 segment priority for anchor/discovery shelves.
      segmentOf: (c) => profile.artistSegment(
        c.primaryArtist,
        moderateMin: configStore.moderateListenerMin,
        superThreshold: configStore.superListenerThreshold,
      ),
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

/// Complete weekly-mix file store (P1-2), following the
/// taste_profile.dart pattern: documents directory (not cache, so
/// cache-clear keeps it; restart keeps it), atomic save
/// (temp -> validate by re-decoding -> previous as `.bak` ->
/// rename), corrupt main quarantined and backup tried. Schema
/// migration is tolerant: legacy JSON without seed/trackIds loads
/// (see WeeklyDiscovery.fromJson). Honest limit: clear app data /
/// uninstall / documents wipe loses the mix; no server sync.
class _WeeklyDiscoveryFileStore implements WeeklyDiscoveryStore {
  Future<File> _file() async => File(
      '${(await getApplicationDocumentsDirectory()).path}/weekly_discovery.json');

  @override
  Future<WeeklyDiscovery?> load() async {
    try {
      final main = await _file();
      final fromMain = await _tryLoad(main);
      if (fromMain != null) return fromMain;
      if (await main.exists()) {
        // Corrupt main: quarantine a copy, never delete outright,
        // then try the last good backup / interrupted-save temp.
        final stamp = DateTime.now().millisecondsSinceEpoch;
        await main
            .copy('${main.path}.corrupt-$stamp')
            .catchError((_) => main);
      }
      return await _tryLoad(File('${main.path}.bak')) ??
          await _tryLoad(File('${main.path}.tmp'));
    } catch (_) {
      return null;
    }
  }

  Future<WeeklyDiscovery?> _tryLoad(File f) async {
    try {
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      return decoded is Map<String, dynamic>
          ? WeeklyDiscovery.fromJson(decoded)
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(WeeklyDiscovery weekly) async {
    try {
      final main = await _file();
      final tmp = File('${main.path}.tmp');
      await tmp.writeAsString(jsonEncode(weekly.toJson()), flush: true);
      // Validate before activating: must decode back to the same
      // week and track ids, or the old mix stays active.
      final check = await _tryLoad(tmp);
      if (check == null ||
          check.weekKey != weekly.weekKey ||
          check.seed != weekly.seed ||
          check.trackIds.join(',') != weekly.trackIds.join(',')) {
        await tmp.delete().catchError((_) => tmp);
        return;
      }
      if (await main.exists()) {
        await main.copy('${main.path}.bak');
      }
      await tmp.rename(main.path);
    } catch (_) {
      // Persistence failure never blocks the feed.
    }
  }
}
