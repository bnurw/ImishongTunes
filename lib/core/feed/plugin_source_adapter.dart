import '../intelligence/global_config.dart';
import '../intelligence/not_interested.dart' show NotInterestedStore;
import '../intelligence/title_cleaner.dart' show TitleCleaner;
import '../models/exported.dart';
import 'discovery.dart' show CandidateSource, rankCandidates;
import 'feed_hardening.dart' show CooldownPolicy;
import '../country/country_models.dart';
import '../../services/country_sync_service.dart';
import 'quality_gate.dart';
import 'sector_guidance.dart';
import 'taste_profile.dart' show TasteProfile;
import 'track_candidate.dart';

/// Source adapter: plugin home sections -> feed-engine candidates.
///
/// Real data only. A plugin [Section] contributes candidates only from
/// its [MediaItem_Track] items; album / artist / playlist items are
/// not tracks and are never turned into fake candidates (they stay
/// available to the plugin-shelf UI). The plugin [Track] model
/// carries no genre/language/chart fields, so those signals are
/// enriched ONLY from data actually present at this boundary
/// (gateway fix part A, 2026-12-26):
///  * musicLanguage: a non-Latin script actually present in the
///    track's own title/artist/album (existing
///    [TitleCleaner.detectLanguage]), else an explicit language
///    word in the section title/subtitle the plugin itself
///    categorised the track under ("Bangla Hits" -> bn), else the
///    section title's script. Latin script alone is NOT evidence
///    of English (romanised Bangla/Hindi is common), so it stays
///    null = unknown rather than guessed.
///  * genres: exact known-genre words present in the section
///    title/subtitle or the album/artist subtitle. A section
///    title with no genre word contributes no genre.
///  * tags: the plugin's own section title (`section:<title>`)
///    and `explicit` when the track's isExplicit flag is set.
///  * chartRank: home/radio tracks carry none and stay null;
///    a real rank is joined from chart items by the chart-rank
///    join (gateway fix part B) and preserved through
///    deduplicate()/snapshot here. Never invented.
/// aiPersona likewise stays null = unknown (P2-2): the plugin
/// model carries no AI metadata, so no label and no exclusion.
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
      sectionCandidates.add(_clone(candidate, section: section));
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
    // Enrichment from data actually present (see header): script
    // in the track's own metadata, exact genre words in the
    // album/artist subtitles the plugin sent, explicit flag.
    // Absent evidence stays null/empty, never guessed.
    musicLanguage: _scriptLanguage(
        [title, ...artistNames, if (albumTitle != null) albumTitle]),
    genres: _genreWords([
      track.album?.subtitle,
      for (final artist in track.artists) artist.subtitle,
    ]),
    tags: [if (track.isExplicit) 'explicit'],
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

TrackCandidate _clone(TrackCandidate c, {required Section section}) {
  // Section-level enrichment: the plugin categorised this track
  // under this section, so its title/subtitle are real signals.
  // Track-level evidence (script in its own metadata) wins over
  // the section's language word/script on conflict.
  final sectionLanguage = _languageWord([section.title, section.subtitle]) ??
      _scriptLanguage([section.title, if (section.subtitle != null) section.subtitle!]);
  final genres = <String>{
    ...c.genres,
    ..._genreWords([section.title, section.subtitle]),
  }.toList();
  final sectionTag = 'section:${normalizeText(section.title)}';
  final tags = <String>{
    ...c.tags,
    if (sectionTag.length > 'section:'.length) sectionTag,
  }.toList();
  return TrackCandidate(
    trackId: c.trackId,
    title: c.title,
    primaryArtist: c.primaryArtist,
    featuredArtists: List.of(c.featuredArtists),
    album: c.album,
    duration: c.duration,
    releaseDate: c.releaseDate,
    musicLanguage: c.musicLanguage ?? sectionLanguage,
    genres: genres,
    tags: tags,
    chartRank: c.chartRank,
    sourceIds: {...c.sourceIds, section.id},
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
}

/// Language codes [TitleCleaner.detectLanguage] can prove from
/// script alone. Its 'en' (any Latin letter) and 'other' results
/// are not proof and are dropped to null here.
const _scriptLanguages = {'bn', 'hi', 'ta', 'te'};

String? _scriptLanguage(Iterable<String> texts) {
  for (final text in texts) {
    final code = TitleCleaner.detectLanguage(text);
    if (_scriptLanguages.contains(code)) return code;
  }
  return null;
}

/// Explicit language words a plugin may put in a section
/// title/subtitle. Exact whole-word match only; absence = null.
const _languageWords = {
  'bangla': 'bn',
  'bengali': 'bn',
  'hindi': 'hi',
  'tamil': 'ta',
  'telugu': 'te',
  'punjabi': 'pa',
  'urdu': 'ur',
  'english': 'en',
};

String? _languageWord(Iterable<String?> texts) {
  for (final text in texts) {
    if (text == null) continue;
    for (final word in normalizeText(text).split(' ')) {
      final code = _languageWords[word];
      if (code != null) return code;
    }
  }
  return null;
}

/// Known genre words. Only an exact word actually present in
/// plugin text becomes a genre; nothing is inferred from artist,
/// title mood, or section position.
const _genreVocabulary = {
  'rock', 'pop', 'jazz', 'blues', 'classical', 'folk', 'metal',
  'punk', 'rap', 'hiphop', 'electronic', 'edm', 'dance',
  'acoustic', 'instrumental', 'sufi', 'qawwali', 'ghazal',
  'bhajan', 'kirtan', 'rabindra', 'nazrul', 'baul', 'bhatiali',
  'country', 'reggae', 'soul', 'funk', 'disco', 'lofi',
  'devotional',
};

List<String> _genreWords(Iterable<String?> texts) {
  final found = <String>{};
  for (final text in texts) {
    if (text == null) continue;
    // "hip-hop" normalises to two words; check the joined form too.
    final norm = normalizeText(text);
    if (norm.replaceAll(' ', '').contains('hiphop')) found.add('hiphop');
    for (final word in norm.split(' ')) {
      if (_genreVocabulary.contains(word)) found.add(word);
    }
  }
  return found.toList();
}

/// Govern one page of plugin radio/autoplay tracks with the same
/// pipeline that governs Home (gateway fix part A): adapt ->
/// quality gate (proven duplicates dropped, suspect/spam/burst
/// demoted) -> Not Interested / suppressed exclusion -> dedupe
/// against the live queue and recently-played history ->
/// [rankCandidates] taste ranking + cooldown + seed continuity
/// (same artist / same known language) + NI artist penalty ->
/// artist-diversity pass. Returns the ORIGINAL plugin [Track]
/// objects in governed order, so playback/artwork/resolution are
/// unchanged; only selection and order are governed.
///
/// Absolute exclusions (never relaxed): Not Interested
/// video/song scope, taste-profile suppressed ids, tracks already
/// in [queueTracks] (proven-duplicate identity, not just id),
/// and proven duplicates within the page. Recently-played
/// history (last 48h) is excluded too, but relaxed if that alone
/// would starve the queue -- a repeat beats silence, an NI track
/// never plays. Invalid-metadata tracks (no usable
/// title/artist) cannot be ranked and are dropped from
/// continuation; they remain playable from search/library.
///
/// Pure and synchronous apart from its inputs, so it is unit
/// testable without the plugin service or DB. The caller owns
/// fetching, buffering and fail-open behaviour.
List<Track> governPluginRadioTracks(
  List<Track> radioTracks, {
  required String pluginId,
  required TasteProfile profile,
  List<Track> queueTracks = const [],
  Track? seedTrack,
  NotInterestedStore? hidden,
  GlobalConfig config = GlobalConfig.safeDefault,
  bool qualityGateEnabled = true,
  DateTime? now,

  /// Server sector guidance, soft-capped blend after taste
  /// ranking. Defaults to the last fetched/cached guidance;
  /// null there (guest/unknown) = exact previous order. NI /
  /// suppressed / quality exclusions above are unaffected.
  CountrySectorGuidance? sectorGuidance,
}) {
  final byId = <String, Track>{};
  final originalIndex = <String, int>{};
  final candidates = <TrackCandidate>[];
  for (var i = 0; i < radioTracks.length; i++) {
    final track = radioTracks[i];
    if (track.id.trim().isEmpty || byId.containsKey(track.id)) continue;
    final candidate =
        trackCandidateFromPluginTrack(track, pluginId: pluginId);
    if (candidate == null || !candidate.isValid) continue;
    byId[track.id] = track;
    originalIndex[track.id] = i;
    candidates.add(candidate);
  }
  if (candidates.isEmpty) return const [];

  // Same gate as Home, same config/kill switch.
  final gated = applyQualityGate(
    candidates,
    config: config,
    enabled: qualityGateEnabled,
  );

  // Queue identity anchors: proven duplicate of anything already
  // queued (including the seed/current track) never re-queues.
  final queueCandidates = <TrackCandidate>[
    for (final track in queueTracks)
      if (trackCandidateFromPluginTrack(track, pluginId: pluginId)
          case final c?)
        c,
    if (seedTrack != null &&
        trackCandidateFromPluginTrack(seedTrack, pluginId: pluginId)
            case final c?)
      c,
  ];
  final queueIds = {for (final t in queueTracks) t.id, if (seedTrack != null) seedTrack.id};
  final tolerance = config.qualityGateDuplicateToleranceSec;
  bool inQueue(TrackCandidate c) =>
      queueIds.contains(c.trackId) ||
      queueCandidates
          .any((q) => duplicateMatch(q, c, toleranceSec: tolerance) ==
              DuplicateMatch.strong);

  final at = now ?? DateTime.now();
  bool recentlyPlayed(TrackCandidate c) {
    final last = profile.lastPlayed[c.trackId];
    return last != null && at.difference(last) < const Duration(hours: 48);
  }

  bool isHidden(TrackCandidate c) =>
      profile.suppressed.contains(c.trackId) ||
      (hidden?.isHidden(
            videoId: c.trackId,
            cleanTitle: c.cleanTitle,
            primaryArtist: c.primaryArtist,
          ) ??
          false);

  var pool = gated.where((c) => !isHidden(c) && !inQueue(c)).toList();
  final fresh = pool.where((c) => !recentlyPlayed(c)).toList();
  // Starvation guard: relax ONLY the history exclusion.
  if (fresh.isNotEmpty) pool = fresh;
  if (pool.isEmpty) return const [];

  // Taste ranking (artist affinity blend, language match,
  // freshness, segment, quality penalty, suppressed removal),
  // then the same cooldown Home applies, seed continuity, and
  // the soft NI artist penalty (artist scope is never a ban).
  final ranked = rankCandidates(pool, profile,
      sectorGuidance: sectorGuidance ?? CountrySyncService.cachedSector);
  const cooldown = CooldownPolicy();
  final seedCandidate = seedTrack == null
      ? null
      : trackCandidateFromPluginTrack(seedTrack, pluginId: pluginId);
  for (final c in ranked) {
    c.finalScore -= cooldown.penaltyFor(c, profile);
    c.finalScore -= hidden?.artistPenalty(c.primaryArtist) ?? 0;
    if (seedCandidate != null) {
      if (c.artistKey == seedCandidate.artistKey) c.finalScore += 0.15;
      if (c.musicLanguage != null &&
          c.musicLanguage == seedCandidate.musicLanguage) {
        c.finalScore += 0.10;
      }
    }
  }
  // Deterministic order: score desc, plugin order as tiebreak
  // (Dart sort is not stable; cold-start ties keep radio order).
  ranked.sort((a, b) {
    final byScore = b.finalScore.compareTo(a.finalScore);
    return byScore != 0
        ? byScore
        : (originalIndex[a.trackId] ?? 0)
            .compareTo(originalIndex[b.trackId] ?? 0);
  });

  // Artist diversity: at most 2 per artist before the rest;
  // deferred tracks keep ranked order at the tail, none dropped.
  final perArtist = <String, int>{};
  final head = <TrackCandidate>[];
  final deferred = <TrackCandidate>[];
  for (final c in ranked) {
    final seen = (perArtist[c.artistKey] ?? 0) + 1;
    perArtist[c.artistKey] = seen;
    (seen <= 2 ? head : deferred).add(c);
  }
  return [
    for (final c in [...head, ...deferred])
      if (byId[c.trackId] case final track?) track,
  ];
}
