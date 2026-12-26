import '../intelligence/global_config.dart';
import '../models/exported.dart';
import 'discovery.dart' show CandidateSource;
import 'quality_gate.dart';
import 'track_candidate.dart';

/// Source adapter: plugin home sections -> feed-engine candidates.
///
/// Real data only. A plugin [Section] contributes candidates only from
/// its [MediaItem_Track] items; album / artist / playlist items are
/// not tracks and are never turned into fake candidates (they stay
/// available to the plugin-shelf UI). Fields the plugin model does
/// not carry (genre, tags, music language, chart rank) are left
/// empty/null instead of being guessed (incl. aiPersona, P2-2: the
/// plugin model carries no AI metadata, so it stays null = unknown,
/// no label and no exclusion), so ranking simply gets no
/// signal from them until a real source provides them.
///
/// Identity: [TrackCandidate.trackId] is the plugin track's own id,
/// un-namespaced, because the taste profile's play history
/// (lastPlayed / playCounts / suppressed) is keyed by the id the
/// player reports, which is this same plugin id. Namespacing here
/// would silently disconnect recently-played / on-repeat matching.
/// The trade-off is that ids are only unique within one plugin;
/// Home adapts exactly one home plugin at a time and the caller
/// resets its track map when that plugin changes.
///
/// Playback/artwork: candidates are metadata, so the original plugin
/// [Track] objects are kept in [PluginHomeFeedSource.tracksById],
/// keyed by track id, for the UI to hand to the existing player and
/// artwork widgets unchanged.
class PluginHomeFeedSource {
  /// Plugin that produced these sections ('' when unknown).
  final String pluginId;

  /// Original plugin tracks by id, first occurrence wins.
  final Map<String, Track> tracksById;

  /// One candidate source per plugin section that contains at least
  /// one usable track, keyed `plugin:<pluginId>:section:<sectionId>`.
  /// Per-section sources are deliberate: fetchAllSources records the
  /// source key in each candidate's sourceNames, so a track the
  /// plugin itself surfaces in several home sections earns real
  /// multi-source consensus instead of a fabricated one.
  final Map<String, CandidateSource> sources;

  const PluginHomeFeedSource({
    required this.pluginId,
    required this.tracksById,
    required this.sources,
  });

  bool get hasCandidates => sources.isNotEmpty;

  /// The original plugin track behind [candidate], or null when this
  /// source never saw it (e.g. a snapshot restored from disk before
  /// the plugin sections have loaded). Null means "not playable
  /// yet", never "invent a track".
  Track? trackFor(TrackCandidate candidate) =>
      tracksById[candidate.trackId] ??
      (candidate.playableId == null
          ? null
          : tracksById[candidate.playableId]);
}

/// Adapt one plugin's home [sections] into feed-engine sources.
///
/// Canonicalisation: the first occurrence of a track id defines the
/// candidate; later sections carrying the same id reuse clones of
/// that canonical candidate. Without this, the same id arriving with
/// slightly different title/artist/album metadata from two sections
/// would trip snapshot validation's conflicting-reference check and
/// reject the whole feed. Clones (not the shared object) go into
/// each section source so fetchAllSources/deduplicate merging source
/// names cannot mutate a candidate another source still holds.
PluginHomeFeedSource adaptPluginHomeSections(
  List<Section> sections, {
  required String pluginId,

  /// P0-3 quality gate, applied per section (burst is a
  /// per-section signal). Defaults are GlobalConfig defaults with
  /// the gate on; FeedEngine/UI pass the SafeConfigStore values
  /// so the 'quality_gate' kill switch reaches here.
  GlobalConfig config = GlobalConfig.safeDefault,
  bool qualityGateEnabled = true,
  Set<String> protectedTrackIds = const {},
}) {
  final tracksById = <String, Track>{};
  final canonical = <String, TrackCandidate?>{};
  final sources = <String, CandidateSource>{};

  for (final section in sections) {
    final sectionCandidates = <TrackCandidate>[];
    final seenInSection = <String>{};
    for (final item in section.items) {
      if (item is! MediaItem_Track) continue;
      final track = item.field0;
      if (track.id.trim().isEmpty) continue;
      tracksById.putIfAbsent(track.id, () => track);
      if (!seenInSection.add(track.id)) continue;
      final candidate = canonical.putIfAbsent(
        track.id,
        () => trackCandidateFromPluginTrack(track, pluginId: pluginId),
      );
      // A track with no usable title/artist cannot be a candidate
      // (TrackCandidate.isValid); it stays in tracksById and in the
      // plugin shelves, it just does not enter the ranked feed.
      if (candidate == null || !candidate.isValid) continue;
      sectionCandidates.add(_clone(candidate, sectionId: section.id));
    }
    if (sectionCandidates.isEmpty) continue;
    // P0-3: only proven duplicates collapse (strong identity:
    // title+artist+version+duration, ISRC, or provider id);
    // suspect duplicates (missing duration), title-spam and
    // burst demote instead of dropping. Own-library tracks are
    // never gated. The original plugin tracks stay in
    // tracksById either way, so search/library playback of a
    // gated track is unaffected.
    final gated = applyQualityGate(
      sectionCandidates,
      config: config,
      enabled: qualityGateEnabled,
      protectedTrackIds: protectedTrackIds,
    );
    if (gated.isEmpty) continue;
    final captured = List<TrackCandidate>.unmodifiable(gated);
    sources['plugin:$pluginId:section:${section.id}'] =
        () async => captured;
  }

  return PluginHomeFeedSource(
    pluginId: pluginId,
    tracksById: Map.unmodifiable(tracksById),
    sources: Map.unmodifiable(sources),
  );
}

/// One plugin [Track] -> [TrackCandidate], or null when the track
/// lacks the minimum real metadata (id, title, primary artist) a
/// candidate requires.
TrackCandidate? trackCandidateFromPluginTrack(
  Track track, {
  required String pluginId,
}) {
  final title = track.title.trim();
  final artistNames = [
    for (final artist in track.artists)
      if (artist.name.trim().isNotEmpty) artist.name.trim(),
  ];
  if (track.id.trim().isEmpty || title.isEmpty || artistNames.isEmpty) {
    return null;
  }

  final durationMs = track.durationMs?.toInt();
  final albumTitle = track.album?.title.trim();
  final artwork = track.thumbnail.url.trim();
  final year = track.album?.year;

  return TrackCandidate(
    trackId: track.id,
    title: title,
    primaryArtist: artistNames.first,
    featuredArtists: artistNames.skip(1).toList(),
    // Blank-but-present album would fail snapshot validation.
    album: (albumTitle == null || albumTitle.isEmpty) ? null : albumTitle,
    duration: (durationMs == null || durationMs <= 0)
        ? null
        : Duration(milliseconds: durationMs),
    // Album year is real plugin data; month/day are not, so the
    // date is the start of that year and freshness treats it as
    // year-precision only. Implausible years are dropped.
    releaseDate: (year == null || year < 1900 || year > 2100)
        ? null
        : DateTime(year),
    artwork: artwork.isEmpty ? null : artwork,
    // The plugin track is playable through the existing player,
    // which resolves streams by this id via the home plugin.
    playable: true,
    playableProvider: pluginId.isEmpty ? null : pluginId,
    playableId: track.id,
    sourceIds: {if (pluginId.isNotEmpty) pluginId},
    // isrc stays null: the plugin model carries no ISRC, and
    // identity is never guessed. Provider identity above
    // (pluginId + track.id) is the strong identity available
    // here; a missing duration therefore makes a same
    // title+artist+version copy suspect, never dropped.
  );
}

/// Resolve snapshot [candidates] back to original plugin tracks for
/// playback, in candidate order, skipping any the map does not hold
/// and any repeated id. Skipping is honest: a restored snapshot can
/// be displayed from candidate metadata before its tracks are
/// playable again, but it must never play a fabricated track.
List<Track> resolvedPluginTracks(
  Iterable<TrackCandidate> candidates,
  Map<String, Track> tracksById,
) {
  final seen = <String>{};
  final tracks = <Track>[];
  for (final candidate in candidates) {
    final track = tracksById[candidate.trackId] ??
        (candidate.playableId == null
            ? null
            : tracksById[candidate.playableId]);
    if (track != null && seen.add(track.id)) tracks.add(track);
  }
  return tracks;
}

TrackCandidate _clone(TrackCandidate c, {required String sectionId}) =>
    TrackCandidate(
      trackId: c.trackId,
      title: c.title,
      primaryArtist: c.primaryArtist,
      featuredArtists: List.of(c.featuredArtists),
      album: c.album,
      duration: c.duration,
      releaseDate: c.releaseDate,
      musicLanguage: c.musicLanguage,
      genres: List.of(c.genres),
      tags: List.of(c.tags),
      chartRank: c.chartRank,
      sourceIds: {...c.sourceIds, sectionId},
      sourceNames: {...c.sourceNames},
      playable: c.playable,
      playableProvider: c.playableProvider,
      playableId: c.playableId,
      artwork: c.artwork,
      metadataConfidence: c.metadataConfidence,
      isrc: c.isrc,
      qualityPenalty: c.qualityPenalty,
      qualitySuspect: c.qualitySuspect,
      aiPersona: c.aiPersona,
    );
