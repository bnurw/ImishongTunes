import 'dart:developer';

import 'package:Bloomee/core/feed/chart_rank_join.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:Bloomee/services/plugin/plugin_locale_context.dart';
import 'package:Bloomee/services/plugin/plugin_service.dart';
import 'package:Bloomee/src/rust/api/plugin/commands.dart';

/// Fetches objective chart ranks from the first loaded
/// chart-provider plugin (the same provider the Home chart
/// carousel uses) for joining into the Home candidate pool.
///
/// Fail-open and non-blocking by design: any error, timeout,
/// empty chart list or empty details returns no probes, and
/// Home publishes exactly as before (Trending honestly empty).
/// It never fabricates ranks and never touches playback, the
/// chart page, or the carousel's own ChartBloc/cache.
///
/// Chart choice: the provider's first chart, in provider
/// order -- the same objective order the carousel presents
/// first before its taste-based card sorting. No title
/// guessing ('hot'/'album' heuristics stay in the carousel
/// UI only and never decide objective rank data).
class ChartRankSource {
  final PluginService _pluginService;
  final Duration _ttl;
  final Duration _timeout;

  List<ChartRankProbe> _cached = const [];
  String? _cachedPluginId;
  DateTime? _cachedAt;
  Future<List<ChartRankProbe>>? _inFlight;

  ChartRankSource(
    this._pluginService, {
    Duration ttl = const Duration(hours: 8),
    Duration timeout = const Duration(seconds: 4),
  })  : _ttl = ttl,
        _timeout = timeout;

  /// Probes for [chartPluginId], cached for the chart cache
  /// horizon ChartBloc already uses (8h). Concurrent callers
  /// share one in-flight fetch. [localeContext] is carried to
  /// the plugin boundary (see PluginService.execute limits).
  Future<List<ChartRankProbe>> probesFor(
    String? chartPluginId, {
    PluginLocaleContext? localeContext,
  }) async {
    if (chartPluginId == null || chartPluginId.isEmpty) return const [];
    final fresh = _cachedPluginId == chartPluginId &&
        _cachedAt != null &&
        DateTime.now().difference(_cachedAt!) < _ttl;
    if (fresh) return _cached;
    final pending = _inFlight;
    if (pending != null && _cachedPluginId == chartPluginId) return pending;
    _cachedPluginId = chartPluginId;
    final future = _fetch(chartPluginId, localeContext: localeContext)
        .timeout(_timeout, onTimeout: () => const <ChartRankProbe>[])
        .catchError((Object e) {
      log('Chart rank fetch failed, Trending stays empty: $e',
          name: 'ChartRankSource');
      return const <ChartRankProbe>[];
    });
    _inFlight = future;
    try {
      final probes = await future;
      // Only cache a real answer; a failure/timeout must not
      // pin "no chart" for 8 hours.
      if (probes.isNotEmpty) {
        _cached = probes;
        _cachedAt = DateTime.now();
      }
      return probes;
    } finally {
      if (identical(_inFlight, future)) _inFlight = null;
    }
  }

  Future<List<ChartRankProbe>> _fetch(
    String chartPluginId, {
    PluginLocaleContext? localeContext,
  }) async {
    final chartsResponse = await _pluginService.execute(
      pluginId: chartPluginId,
      localeContext: localeContext,
      request: const PluginRequest.chartProvider(
        ChartProviderCommand.getCharts(),
      ),
    );
    List<ChartSummary> charts = const [];
    // Exhaustive when(), same pattern as ChartBloc: no reliance
    // on generated whenOrNull existing.
    chartsResponse.when(
      charts: (value) => charts = value,
      trackDetails: (_) {},
      search: (_) {},
      albumDetails: (_) {},
      artistDetails: (_) {},
      playlistDetails: (_) {},
      streams: (_) {},
      moreTracks: (_) {},
      moreAlbums: (_) {},
      homeSections: (_) {},
      loadMoreItems: (_) {},
      chartDetails: (_) {},
      segments: (_) {},
      lyricsResult: (_) {},
      lyricsSearchResults: (_) {},
      lyricsById: (_, __) {},
      suggestions: (_) {},
      canHandle: (_) {},
      collectionInfo: (_) {},
      importTracks: (_) {},
      ack: () {},
    );
    if (charts.isEmpty) return const [];

    final chart = charts.first;
    final detailsResponse = await _pluginService.execute(
      pluginId: chartPluginId,
      localeContext: localeContext,
      request: PluginRequest.chartProvider(
        ChartProviderCommand.getChartDetails(
          id: localIdOf(chart.id) ?? chart.id,
        ),
      ),
    );
    List<ChartItem> items = const [];
    detailsResponse.when(
      chartDetails: (value) => items = value,
      trackDetails: (_) {},
      search: (_) {},
      albumDetails: (_) {},
      artistDetails: (_) {},
      playlistDetails: (_) {},
      streams: (_) {},
      moreTracks: (_) {},
      moreAlbums: (_) {},
      homeSections: (_) {},
      loadMoreItems: (_) {},
      charts: (_) {},
      segments: (_) {},
      lyricsResult: (_) {},
      lyricsSearchResults: (_) {},
      lyricsById: (_, __) {},
      suggestions: (_) {},
      canHandle: (_) {},
      collectionInfo: (_) {},
      importTracks: (_) {},
      ack: () {},
    );
    return chartRankProbes(items, chartPluginId: chartPluginId);
  }
}
