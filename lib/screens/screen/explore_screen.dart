import 'dart:async';
import 'dart:developer';

import 'package:Bloomee/blocs/internet_connectivity/cubit/connectivity_cubit.dart';
import 'package:Bloomee/blocs/lastdotfm/lastdotfm_cubit.dart';
import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/blocs/settings_cubit/cubit/settings_cubit.dart';
import 'package:Bloomee/core/di/service_locator.dart';
import 'package:Bloomee/core/feed/chart_rank_join.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/home_fallback.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/services/chart_rank_source.dart';
import 'package:Bloomee/services/country_sync_service.dart';
import 'package:Bloomee/services/not_interested_service.dart';
import 'package:Bloomee/services/plugin/plugin_locale_context.dart';
import 'package:Bloomee/core/feed/plugin_source_adapter.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/plugins/blocs/content/content_bloc.dart';
import 'package:Bloomee/plugins/blocs/content/content_event.dart';
import 'package:Bloomee/plugins/blocs/content/content_state.dart';
import 'package:Bloomee/plugins/blocs/plugin/plugin_bloc.dart';
import 'package:Bloomee/plugins/blocs/plugin/plugin_state.dart';
import 'package:Bloomee/screens/screen/home/chart_carousel.dart';
import 'package:Bloomee/screens/screen/home/feed_sections.dart';
import 'package:Bloomee/screens/screen/home/home_layout.dart';
import 'package:Bloomee/screens/screen/home/media_shelf.dart';
import 'package:Bloomee/screens/screen/home/track_shelf.dart';
import 'package:Bloomee/screens/screen/home_views/notification_view.dart';
import 'package:Bloomee/screens/screen/home_views/setting_view.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/about.dart';
import 'package:Bloomee/screens/screen/home_views/timer_view.dart';
import 'package:Bloomee/screens/widgets/feed_card.dart';
import 'package:Bloomee/screens/widgets/sign_board_widget.dart';
import 'package:flutter/material.dart';
import 'package:Bloomee/core/friendly_error.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:icons_plus/icons_plus.dart';

/// Home: news card, chart carousel, Last.fm picks, then the published
/// feed-engine snapshot sections (single songs first, then horizontal
/// shelves in composed order) built from the chosen content plugin's
/// home sections. Until a snapshot publishes, the plugin's own home
/// sections render as the fallback, with the existing empty / loading
/// / error states; a failed or offline refresh keeps the last
/// published snapshot on screen (the engine guarantees it, this
/// screen only ever renders the published snapshot).
///
/// Everything is a sliver, so only what is on screen is built and only the
/// artwork on screen is loaded.
class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key});
  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  /// Step 4 scroll rule at the UI surface: this controller owns the
  /// Home scroll offset. Non-manual section updates keep the offset
  /// (nothing here ever jumps it); only the manual pull-to-refresh
  /// in [_refresh] may return to the top, mirroring
  /// feedScrollDecision for the snapshot feed.
  final ScrollController _scrollController = ScrollController();

  late final ContentBloc _home =
      ContentBloc(pluginService: ServiceLocator.pluginService);

  /// Feed engine + the last published Home snapshot it handed us.
  /// The UI renders only this published snapshot, never a building
  /// candidate, so a failed/offline refresh keeps the last good
  /// feed exactly as it was.
  final FeedEngine _feed = FeedEngine.instance;
  FeedSnapshot? _snapshot;

  /// Original plugin tracks by id, for playback/artwork behind the
  /// snapshot's candidates. Merged across refreshes so a kept
  /// snapshot stays playable when a later refresh fails or the
  /// plugin's sections churn; reset when the home plugin changes,
  /// because track ids are only unique within one plugin.
  Map<String, Track> _tracksById = const {};
  String? _feedPluginId;

  /// One init future, so concurrent triggers share a single
  /// FeedEngine.init instead of racing its profile/snapshot load.
  Future<void>? _feedReady;

  /// A pull-to-refresh asked for a manual feed refresh; the fresh
  /// plugin sections it also reloads should publish as manual when
  /// they land, not as a background session refresh.
  bool _pendingManualFeedRefresh = false;

  /// Last home plugin id seen, to tell a real plugin switch (clear
  /// the old plugin's snapshot) from the initial settings-ready
  /// transition (keep a restored offline snapshot).
  String? _lastHomePluginId;
  bool _settingsReadySeen = false;

  /// Last.fm picks, fetched once and kept until the setting changes.
  Future<List<Track>>? _lastFm;

  /// Objective chart ranks (Billboard) joined into the candidate
  /// pool; failure = no probes, Home publishes as before.
  late final ChartRankSource _chartRanks =
      ChartRankSource(ServiceLocator.pluginService);

  /// Not Interested hides for the honest fallback. Loaded once;
  /// until it lands, profile suppression still applies.
  NotInterestedStore? _notInterested;

  @override
  void initState() {
    super.initState();
    final settings = context.read<SettingsCubit>().state;
    _lastHomePluginId = settings.homePluginId;
    _settingsReadySeen = settings.settingsReady;
    _loadHomeSections();
    _loadLastFm();
    unawaited(_loadNotInterested());
    unawaited(_initFeed());
  }

  /// Engine init restores the last published snapshot from disk, so
  /// an offline cold start shows the last good feed instead of a
  /// blank Home. Sections that already loaded before init finished
  /// are fed through immediately after.
  Future<void> _loadNotInterested() async {
    try {
      final store = await NotInterestedService.load();
      if (mounted) setState(() => _notInterested = store);
    } catch (e) {
      log('Not Interested load failed: $e', name: 'ExploreScreen');
    }
  }

  /// Country/language from settings; unknown stays null (never
  /// a guessed IN/en). Language is UI language for the plugin
  /// boundary only, never a taste/trending signal.
  PluginLocaleContext _localeContext() {
    final settings = context.read<SettingsCubit>().state;
    // Server sector country governs when present; the stored
    // selection is only the fallback input. Guest/unknown with
    // no sector: exactly the previous context, feed unaffected.
    return PluginLocaleContext.resolve(
      storedCountryCode: settings.countryCode,
      storedLanguageCode: settings.languageCode,
      sectorCountryCode: CountrySyncService.cachedSector?.sectorCountry,
    );
  }

  Future<void> _initFeed() async {
    try {
      await (_feedReady ??=
          _feed.init(countryCode: _localeContext().countryCode));
      // A known stored country (e.g. BD) wins over any stale
      // profile country; unknown leaves the profile untouched
      // rather than guessing. (A pre-fix persisted fallback
      // country cannot be told apart from a real choice.)
      final knownCountry = _localeContext().countryCode;
      if (knownCountry != null) _feed.profile.countryCode = knownCountry;
      // Sector guidance (cached, or fetched in the sync round)
      // blends softly into ranking; null = taste-only ranking.
      _feed.sectorGuidance = CountrySyncService.cachedSector;
    } catch (e) {
      // Engine init failure must not take Home down: the plugin
      // shelves fallback below still renders.
      log('Feed engine init failed: $e', name: 'ExploreScreen');
      return;
    }
    if (!mounted) return;
    final restored = _feed.homeSnapshot;
    if (restored != null && !identical(restored, _snapshot)) {
      setState(() => _snapshot = restored);
    }
    unawaited(
        _refreshFeedFromState(_home.state, FeedRefreshTrigger.session));
  }

  /// New plugin home sections arrived: adapt them into candidate
  /// sources and let the engine rank/compose/publish. A manual
  /// pull-to-refresh pending on fresh sections publishes as manual;
  /// everything else is a session refresh, which joins an in-flight
  /// refresh instead of fighting it and never moves the scroll
  /// offset when it publishes.
  void _onHomeSections(ContentState state) {
    final trigger = _pendingManualFeedRefresh
        ? FeedRefreshTrigger.manual
        : FeedRefreshTrigger.session;
    _pendingManualFeedRefresh = false;
    unawaited(_refreshFeedFromState(state, trigger));
  }

  Future<void> _refreshFeedFromState(
    ContentState state,
    FeedRefreshTrigger trigger,
  ) async {
    final sections = state.homeSections;
    if (sections == null || sections.isEmpty) return;
    final pluginId = state.activePluginId ?? '';
    final adapted = adaptPluginHomeSections(sections, pluginId: pluginId);
    if (!adapted.hasCandidates) {
      // No usable tracks in these sections: keep whatever snapshot
      // (or fallback) is already showing, never publish emptiness.
      return;
    }
    if (_feedPluginId != pluginId) {
      _feedPluginId = pluginId;
      _tracksById = adapted.tracksById;
    } else {
      _tracksById = {..._tracksById, ...adapted.tracksById};
    }
    // A restored snapshot may have been waiting for its original
    // tracks; rebuild so its rows become tappable even before the
    // new snapshot publishes.
    if (mounted && _snapshot != null) setState(() {});
    try {
      await (_feedReady ??=
          _feed.init(countryCode: _localeContext().countryCode));
      // Join objective Billboard ranks onto matching pool
      // candidates (proven identity only, playback unchanged).
      // No chart provider / fetch failure = no probes = the
      // exact previous behaviour, Trending honestly empty.
      final chartProviders =
          context.read<PluginBloc>().state.loadedChartProviders;
      final probes = await _chartRanks.probesFor(
        chartProviders.isEmpty ? null : chartProviders.first.manifest.id,
        localeContext: _localeContext(),
      );
      if (!mounted || _feedPluginId != pluginId) return;
      final outcome = await _feed.refreshFeed(
        joinChartRanksIntoSources(adapted.sources, probes),
        trigger: trigger,
      );
      if (!mounted) return;
      // Home plugin switched while this refresh was in flight: its
      // snapshot describes the old plugin, do not resurrect it.
      if (_feedPluginId != pluginId) return;
      final published = outcome.snapshot;
      if (published != null && !identical(published, _snapshot)) {
        // Non-manual publish: scroll offset is left exactly where
        // the user put it (no jump, no animate). Only the manual
        // pull-to-refresh in _refresh returns to the top.
        setState(() => _snapshot = published);
      }
      // Failed / invalid / superseded refresh: outcome.snapshot is
      // the kept last snapshot, already on screen. Nothing to do,
      // and playback is never touched by a refresh.
    } catch (e) {
      log('Feed refresh failed, keeping last snapshot: $e',
          name: 'ExploreScreen');
    }
  }

  /// The user switched the home plugin: the old plugin's snapshot
  /// and track map no longer describe this Home. Clear both and let
  /// the new plugin's sections publish a fresh snapshot, with the
  /// plugin shelves / skeleton as the honest interim state.
  void _clearFeedForPluginSwitch() {
    _pendingManualFeedRefresh = false;
    _feedPluginId = null;
    _tracksById = const {};
    if (_snapshot != null) setState(() => _snapshot = null);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _home.close();
    super.dispose();
  }

  /// Loads home sections once settings and the preferred plugin are ready.
  void _loadHomeSections() {
    final settings = context.read<SettingsCubit>().state;
    if (!settings.settingsReady) return;
    final plugins = context.read<PluginBloc>().state;
    final resolvers = plugins.loadedContentResolvers;
    if (resolvers.isEmpty) return;

    // Wait for an installed preferred plugin to finish loading, rather than
    // flashing another plugin's home page first.
    final preferred = settings.homePluginId;
    if (preferred.isNotEmpty &&
        !resolvers.any((p) => p.manifest.id == preferred) &&
        plugins.availablePlugins.any((p) => p.manifest.id == preferred)) {
      return;
    }

    final pluginId = _homePluginId(resolvers);
    if (_home.state.activePluginId == pluginId &&
        _home.state.homeSections != null) {
      return;
    }
    _home.add(GetHomeSections(
        pluginId: pluginId, localeContext: _localeContext()));
  }

  String _homePluginId(List<dynamic> resolvers) {
    final preferred = context.read<SettingsCubit>().state.homePluginId;
    return preferred.isNotEmpty &&
            resolvers.any((p) => p.manifest.id == preferred)
        ? preferred
        : resolvers.first.manifest.id;
  }

  void _loadLastFm({bool force = false}) {
    final enabled = context.read<SettingsCubit>().state.lFMPicks;
    if (!enabled) {
      if (_lastFm != null) setState(() => _lastFm = null);
      return;
    }
    if (_lastFm != null && !force) return;
    final plugins = context.read<PluginBloc>().state;
    final priority = context.read<SettingsCubit>().state.resolverPriority;
    final ids =
        plugins.loadedContentResolvers.map((p) => p.manifest.id).toList();
    if (ids.isEmpty) return;
    final future = context.read<LastdotfmCubit>().getRecommendedTracks(
      resolverPluginIds: [
        ...priority.where(ids.contains),
        ...ids.where((id) => !priority.contains(id)),
      ],
    ).catchError((Object e) {
      log('Last.fm picks failed: $e', name: 'ExploreScreen');
      return const <Track>[];
    });
    setState(() => _lastFm = future);
  }

  Future<void> _refresh() async {
    // Manual feed refresh: publish fresh from the sections already
    // held right away (superseding any in-flight background
    // refresh), and mark the reloaded plugin sections below to
    // publish as manual too when they land. If the reload fails,
    // the engine keeps the last snapshot on screen.
    _pendingManualFeedRefresh = true;
    unawaited(
        _refreshFeedFromState(_home.state, FeedRefreshTrigger.manual));
    final resolvers = context.read<PluginBloc>().state.loadedContentResolvers;
    if (resolvers.isNotEmpty) {
      _home.add(GetHomeSections(
          pluginId: _homePluginId(resolvers),
          bypassCache: true,
          localeContext: _localeContext()));
    }
    _loadLastFm(force: true);
    await context.read<NotificationCubit>().refresh(force: true);
    // Manual refresh is the only publish allowed to scroll to top
    // (Step 4 scroll rule); background updates keep the offset.
    if (mounted && _scrollController.hasClients) {
      await _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<SettingsCubit, SettingsState>(
          listenWhen: (a, b) =>
              a.homePluginId != b.homePluginId ||
              (!a.settingsReady && b.settingsReady),
          listener: (context, settings) {
            // Only a switch after settings were already loaded
            // clears the feed; the initial settings-ready load
            // must not wipe a restored offline snapshot.
            if (_settingsReadySeen &&
                _lastHomePluginId != settings.homePluginId) {
              _clearFeedForPluginSwitch();
            }
            _settingsReadySeen = settings.settingsReady;
            _lastHomePluginId = settings.homePluginId;
            _home.add(const ClearHomeSections());
            _loadHomeSections();
            _loadLastFm();
          },
        ),
        BlocListener<SettingsCubit, SettingsState>(
          listenWhen: (a, b) => a.lFMPicks != b.lFMPicks,
          listener: (context, _) => _loadLastFm(force: true),
        ),
        BlocListener<PluginBloc, PluginState>(
          listenWhen: (a, b) =>
              a.loadedContentResolvers != b.loadedContentResolvers ||
              a.loadedPluginIds != b.loadedPluginIds,
          listener: (context, plugins) {
            if (plugins.loadedContentResolvers.isEmpty) {
              _home.add(const ClearHomeSections());
              return;
            }
            final active = _home.state.activePluginId;
            if (active != null && !plugins.loadedPluginIds.contains(active)) {
              _home.add(const ClearHomeSections());
            }
            _loadHomeSections();
            _loadLastFm();
          },
        ),
        // Plugin home sections are the feed engine's candidate
        // source: every fresh set (first load, cache then network,
        // load-more, manual reload) is adapted and published
        // through the snapshot coordinator.
        BlocListener<ContentBloc, ContentState>(
          bloc: _home,
          listenWhen: (a, b) =>
              !identical(a.homeSections, b.homeSections) &&
              b.homeSections != null &&
              b.homeSections!.isNotEmpty,
          listener: (context, state) => _onHomeSections(state),
        ),
      ],
      child: Scaffold(
        backgroundColor: Default_Theme.themeColor,
        body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final m = HomeMetrics(
                width: constraints.maxWidth,
                screenHeight: MediaQuery.sizeOf(context).height,
              );
              return RefreshIndicator(
                color: Default_Theme.accentColor2,
                backgroundColor: Default_Theme.themeColor,
                onRefresh: _refresh,
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics()),
                  slivers: [
                    const CustomDiscoverBar(),
                    const SliverToBoxAdapter(child: HomeFeedCard()),
                    SliverToBoxAdapter(child: ChartCarousel(metrics: m)),
                    SliverToBoxAdapter(
                      child: _LastFmShelf(future: _lastFm, metrics: m),
                    ),
                    _HomeSections(
                      bloc: _home,
                      metrics: m,
                      snapshot: _snapshot,
                      tracksById: _tracksById,
                      suppressedTrackIds: _feed.profile.suppressed,
                      notInterested: _notInterested,
                    ),
                    const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

// Spacing of the original design.
const _trackShelfSpacing = EdgeInsets.only(top: 15);
const _sectionSpacing = EdgeInsets.only(top: 20);

class _LastFmShelf extends StatelessWidget {
  final Future<List<Track>>? future;
  final HomeMetrics metrics;
  const _LastFmShelf({required this.future, required this.metrics});

  @override
  Widget build(BuildContext context) {
    if (future == null) return const SizedBox.shrink();
    return FutureBuilder<List<Track>>(
      future: future,
      builder: (context, snapshot) {
        final tracks = snapshot.data ?? const <Track>[];
        if (tracks.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: _trackShelfSpacing,
          child: HomeTrackShelf(
            label: AppLocalizations.of(context)!.exploreLastFmPicks,
            queueTitle: 'Last.Fm Picks',
            tracks: tracks,
            metrics: metrics,
          ),
        );
      },
    );
  }
}

/// Home sections below chart/news/Last.fm: the published feed
/// snapshot when one exists, otherwise the content plugin's own
/// home sections (fallback), otherwise the existing empty /
/// loading / error states. Built lazily as they scroll in.
class _HomeSections extends StatelessWidget {
  final ContentBloc bloc;
  final HomeMetrics metrics;
  final FeedSnapshot? snapshot;
  final Map<String, Track> tracksById;
  final Set<String> suppressedTrackIds;
  final NotInterestedStore? notInterested;
  const _HomeSections({
    required this.bloc,
    required this.metrics,
    required this.snapshot,
    required this.tracksById,
    this.suppressedTrackIds = const {},
    this.notInterested,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ContentBloc, ContentState>(
      bloc: bloc,
      builder: (context, state) {
        final plugins = context.read<PluginBloc>().state;
        final published = snapshot;
        if (published != null && published.sections.isNotEmpty) {
          // Snapshot sections lead (single songs, then horizontal
          // shelves in composed order). Plugin sections holding no
          // tracks at all (albums / artists / playlists / news)
          // cannot be candidates, so they keep their existing
          // shelves below instead of vanishing; track-bearing
          // plugin sections are represented by the snapshot and
          // are not duplicated.
          final pluginId = state.activePluginId ?? '';
          final nonTrackSections = (state.homeSections ?? const <Section>[])
              .where((s) => !s.items.any((i) => i is MediaItem_Track))
              .toList();
          return SliverMainAxisGroup(
            slivers: [
              HomeFeedSnapshotSections(
                snapshot: published,
                tracksById: tracksById,
                metrics: metrics,
              ),
              if (nonTrackSections.isNotEmpty)
                SliverList.builder(
                  itemCount: nonTrackSections.length,
                  itemBuilder: (context, i) => Padding(
                    padding: _sectionSpacing,
                    child: _shelf(nonTrackSections[i], pluginId, state),
                  ),
                ),
            ],
          );
        }
        // No snapshot yet: existing plugin shelves / empty /
        // loading / error states below, unchanged.
        // Feed order: single-song (vlist) sections first, then playlist/
        // artist shelves interleaved — Instagram-style stream.
        final rawSections = state.homeSections ?? const <Section>[];
        final songSections =
            rawSections.where((s) => s.cardType == CardType.vlist).toList();
        final shelfSections =
            rawSections.where((s) => s.cardType != CardType.vlist).toList();
        final sections = <Section>[];
        var si = 0, hi = 0;
        while (si < songSections.length || hi < shelfSections.length) {
          if (si < songSections.length) sections.add(songSections[si++]);
          if (si < songSections.length) sections.add(songSections[si++]);
          if (hi < shelfSections.length) sections.add(shelfSections[hi++]);
        }

        if (sections.isNotEmpty) {
          final pluginId = state.activePluginId ?? '';
          // Honest fallback: deduped, quality-gated,
          // NI/suppression-filtered, neutral label. Nothing
          // here is personalised yet, so it is never labelled
          // 'Songs for you', and shown songs do not repeat in
          // the shelves below.
          final fallback = buildHomeFallback(
            sections,
            pluginId: pluginId,
            suppressedTrackIds: suppressedTrackIds,
            notInterested: notInterested,
          );
          final songs = fallback.songs;
          final shelfSections = fallback.sections;
          if (songs.isEmpty && shelfSections.isEmpty) {
            return const SliverToBoxAdapter(child: SizedBox.shrink());
          }
          return SliverList.builder(
            itemCount: shelfSections.length + (songs.isEmpty ? 0 : 1),
            itemBuilder: (context, i) {
              if (songs.isNotEmpty && i == 0) {
                return Padding(
                  padding: _sectionSpacing,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 20, bottom: 8),
                        child: Text(HomeFallback.label,
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                      ),
                      for (final song in songs)
                        ListTile(
                          leading: const Icon(Icons.music_note),
                          title: Text(song.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              song.artists.map((a) => a.name).join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                  ),
                );
              }
              final idx = songs.isEmpty ? i : i - 1;
              return Padding(
                padding: _sectionSpacing,
                child: _shelf(shelfSections[idx], pluginId, state),
              );
            },
          );
        }

        if (plugins.loadedContentResolvers.isEmpty) {
          return _message(l10n.emptyNoContentPlugin, MingCute.plugin_2_line);
        }
        final active = state.activePluginId;
        if (active != null && !plugins.loadedPluginIds.contains(active)) {
          return _message(l10n.emptyRefreshingSource, MingCute.warning_line);
        }
        if (state.homeSectionsStatus == DetailStatus.error) {
          return _message(
              friendlyError(state.error, l10n), MingCute.sweats_line);
        }
        if (state.homeSectionsStatus == DetailStatus.loading) {
          return BlocBuilder<ConnectivityCubit, ConnectivityState>(
            builder: (context, connection) =>
                connection == ConnectivityState.disconnected
                    ? _message(l10n.emptyNoInternet, MingCute.wifi_off_line)
                    : SliverToBoxAdapter(
                        child: _SectionsSkeleton(metrics: metrics)),
          );
        }
        return const SliverToBoxAdapter(child: SizedBox.shrink());
      },
    );
  }

  Widget _shelf(Section section, String pluginId, ContentState state) {
    final moreLink = section.moreLink;
    return HomeMediaShelf(
      key: ValueKey(section.id),
      section: section,
      pluginId: pluginId,
      canLoadMore: moreLink != null,
      isLoadingMore: state.isHomeSectionLoading(section.id),
      onLoadMore: moreLink == null
          ? null
          : () => bloc.add(LoadMoreHomeSectionItems(
                pluginId: pluginId,
                sectionId: section.id,
                moreLink: moreLink,
              )),
    );
  }

  Widget _message(String text, IconData icon) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
          child: SignBoardWidget(message: text, icon: icon),
        ),
      );
}

class _SectionsSkeleton extends StatelessWidget {
  final HomeMetrics metrics;
  const _SectionsSkeleton({required this.metrics});

  @override
  Widget build(BuildContext context) {
    Widget shelf() => Padding(
          padding: _sectionSpacing,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 20, top: 8, bottom: 6),
                child: HomeSkeleton(width: 150, height: 18, radius: 6),
              ),
              SizedBox(
                height: HomeMediaShelf.rowHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  itemExtent: HomeMetrics.cardSize + 16,
                  itemCount: 8,
                  itemBuilder: (_, __) => const Padding(
                    padding: EdgeInsets.all(8),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: HomeSkeleton(
                          width: HomeMetrics.cardSize,
                          height: HomeMetrics.cardSize),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
    return Column(children: [shelf(), shelf()]);
  }
}

class CustomDiscoverBar extends StatelessWidget {
  const CustomDiscoverBar({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SliverAppBar(
      floating: true,
      surfaceTintColor: Default_Theme.themeColor,
      backgroundColor: Default_Theme.themeColor,
      title: Row(
        children: [
          Text(
            l10n.exploreDiscover,
            style: Default_Theme.primaryTextStyle.merge(
              const TextStyle(fontSize: 34, color: Default_Theme.primaryColor1),
            ),
          ),
          const Spacer(),
          const NotificationIcon(),
          _BarIcon(
            icon: MingCute.flower_4_fill,
            size: 28,
            tooltip: l10n.settingsAbout,
            page: const About(),
          ),
          _BarIcon(
            icon: MingCute.stopwatch_line,
            tooltip: l10n.timerTitle,
            page: const TimerView(),
          ),
          _BarIcon(
            icon: MingCute.settings_3_line,
            tooltip: l10n.settingsTitle,
            page: const SettingsView(),
          ),
        ],
      ),
    );
  }
}

class _BarIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Widget page;
  final double size;
  const _BarIcon({
    required this.icon,
    required this.tooltip,
    required this.page,
    this.size = 30,
  });

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        padding: const EdgeInsets.all(5),
        constraints: const BoxConstraints(),
        onPressed: () =>
            Navigator.push(context, MaterialPageRoute(builder: (_) => page)),
        icon: Icon(icon, color: Default_Theme.primaryColor1, size: size),
      );
}

class NotificationIcon extends StatelessWidget {
  const NotificationIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocSelector<NotificationCubit, NotificationState, bool>(
      selector: (state) => state.hasUnread,
      builder: (context, hasUnread) => IconButton(
        tooltip: AppLocalizations.of(context)!.notificationsTitle,
        padding: const EdgeInsets.all(5),
        constraints: const BoxConstraints(),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const NotificationView()),
        ),
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            const Icon(
              MingCute.notification_line,
              color: Default_Theme.primaryColor1,
              size: 30,
            ),
            // Unread red dot (Nur, 2026-12-26): shown while any
            // notification/announcement is unread (state.unread
            // includes server announcements); clears as unread
            // entries are opened, not merely by opening the inbox.
            Positioned(
              top: -1,
              right: -1,
              child: AnimatedScale(
                scale: hasUnread ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutBack,
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE53935),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Default_Theme.themeColor,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
