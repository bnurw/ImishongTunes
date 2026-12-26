import 'feed_composition.dart';
import 'track_candidate.dart';

/// Step 4: feed snapshot management, publish validation and refresh
/// race protection (plan 2.1 + 2.2). Pure logic, no UI, no storage;
/// [FeedBatchLoader] owns the on-disk copy of the last snapshot.
///
/// Rules:
/// - The UI only ever renders a complete, validated [FeedSnapshot].
///   A half-built, invalid or failed refresh never replaces the last
///   published snapshot, so offline / server failure keeps the last
///   good feed and playback is never touched by a refresh.
/// - One refresh logically at a time per surface. Every refresh gets
///   a generation number; a result whose generation is no longer the
///   latest started generation is discarded, even if it arrives last.
/// - Manual refresh policy (Nur correction 2, decided in Step 4):
///   a manual pull-to-refresh starts a NEW generation that supersedes
///   any in-flight refresh, because the user explicitly asked for
///   fresh data and joining a refresh that started before the pull
///   could hand back pre-pull data. Daily / Session / Interest
///   triggers instead join (coalesce into) the in-flight refresh, so
///   background triggers never duplicate work or fight each other.
/// - Feed refresh and library refresh are separate: this coordinator
///   is feed-scoped (one instance per feed surface). Library refresh
///   does not go through it, so a feed generation can never block,
///   join or discard a library refresh, and vice versa.
/// - Scroll rule: publishing a snapshot must not make the scroll
///   position jump unreasonably. Only a manual refresh may scroll to
///   the top (the user pulled for a fresh feed). A Daily / Session /
///   Interest publish keeps the current offset, anchored to the
///   visible section/track when it still exists; if the anchor is
///   gone the offset is kept (clamped by the UI), never forced to
///   the top. See [feedScrollDecision].

/// What started a feed refresh (plan 2.1: exactly these four).
enum FeedRefreshTrigger { daily, session, interest, manual }

/// One complete, validated feed ready to publish. Immutable: the
/// section list and every section's track list are unmodifiable
/// copies, so play/skip signals or a later refresh building in the
/// background can never mutate what the UI is showing.
class FeedSnapshot {
  /// On-disk cache format version. A cache written by another
  /// format version is ignored wholesale on restore (never parsed
  /// best-effort), so an old cache can never become the feed.
  static const cacheVersion = 1;

  final String snapshotId;
  final int generation;
  final DateTime createdAt;
  final FeedRefreshTrigger trigger;
  final FeedSurface surface;
  final int configVersion;
  final int profileVersion;
  final List<FeedSection> sections;

  FeedSnapshot({
    required this.snapshotId,
    required this.generation,
    required this.createdAt,
    required this.trigger,
    required this.surface,
    required this.configVersion,
    required this.profileVersion,
    required List<FeedSection> sections,
  }) : sections = List.unmodifiable(sections);

  /// Flat feed in composed shelf order, deduped by first occurrence
  /// (a justified dedupe-exception repeat shows once in the flat list).
  List<TrackCandidate> get flatTracks {
    final seen = <String>{};
    return [
      for (final section in sections)
        for (final track in section.tracks)
          if (seen.add(track.dedupKey)) track,
    ];
  }

  Map<String, dynamic> toJson() => {
        'cacheVersion': cacheVersion,
        'snapshotId': snapshotId,
        'generation': generation,
        'createdAt': createdAt.toIso8601String(),
        'trigger': trigger.name,
        'surface': surface.name,
        'configVersion': configVersion,
        'profileVersion': profileVersion,
        'sections': [
          for (final s in sections)
            {
              'id': s.id,
              'title': s.title,
              'reasonCode': s.reasonCode,
              'objective': s.objective,
              'highImportance': s.highImportance,
              'subtitle': s.subtitle,
              'preserveOrder': s.preserveOrder,
              'dedupeExempt': s.dedupeExempt,
              'trackReasons': s.trackReasons,
              'tracks': [
                for (final t in s.tracks)
                  {
                    'trackId': t.trackId,
                    'title': t.title,
                    'primaryArtist': t.primaryArtist,
                    'featuredArtists': t.featuredArtists,
                    'album': t.album,
                    'artwork': t.artwork,
                    'genres': t.genres,
                    // Additive keys (gateway fix part A): older
                    // caches simply lack them and restore as
                    // null/empty = unknown, same as before.
                    'tags': t.tags,
                    'musicLanguage': t.musicLanguage,
                    'chartRank': t.chartRank,
                    'playable': t.playable,
                    'playableId': t.playableId,
                    'playableProvider': t.playableProvider,
                    'releaseDate': t.releaseDate?.toIso8601String(),
                    'aiPersona': t.aiPersona,
                  },
              ],
            },
        ],
      };

  /// Parse a cached snapshot. Returns null when the cache format
  /// version does not match [cacheVersion] (old/new cache ignored
  /// wholesale) or when nothing usable remains. One malformed
  /// track or section is skipped, never fatal to the whole
  /// restore: the surviving sections still have to pass
  /// [validateFeedSections] in restore() before publishing.
  static FeedSnapshot? fromJson(Object? raw) {
    try {
      if (raw is! Map<String, dynamic>) return null;
      if ((raw['cacheVersion'] as num?)?.toInt() != cacheVersion) {
        return null;
      }
      FeedRefreshTrigger? trigger;
      for (final t in FeedRefreshTrigger.values) {
        if (t.name == raw['trigger']) trigger = t;
      }
      FeedSurface? surface;
      for (final s in FeedSurface.values) {
        if (s.name == raw['surface']) surface = s;
      }
      final createdAt = DateTime.tryParse('${raw['createdAt'] ?? ''}');
      final rawSections = raw['sections'];
      if (trigger == null || surface == null || createdAt == null) {
        return null;
      }
      if (rawSections is! List) return null;
      String? asString(Object? v) => v is String ? v : null;
      List<String> asStringList(Object? v) =>
          v is List ? [for (final e in v) if (e is String) e] : const [];
      final sections = <FeedSection>[];
      for (final rawSection in rawSections) {
        if (rawSection is! Map<String, dynamic>) continue;
        final rawTracks = rawSection['tracks'];
        if (rawTracks is! List) continue;
        final tracks = <TrackCandidate>[];
        for (final m in rawTracks) {
          if (m is! Map<String, dynamic>) continue;
          final track = TrackCandidate(
            trackId: asString(m['trackId']) ?? '',
            title: asString(m['title']) ?? '',
            primaryArtist: asString(m['primaryArtist']) ?? '',
            featuredArtists: asStringList(m['featuredArtists']),
            album: asString(m['album']),
            artwork: asString(m['artwork']),
            genres: asStringList(m['genres']),
            tags: asStringList(m['tags']),
            musicLanguage: asString(m['musicLanguage']),
            chartRank: (m['chartRank'] as num?)?.toInt(),
            playable: m['playable'] == true,
            playableId: asString(m['playableId']),
            playableProvider: asString(m['playableProvider']),
            releaseDate: DateTime.tryParse('${m['releaseDate'] ?? ''}'),
            aiPersona: m['aiPersona'] is bool ? m['aiPersona'] as bool : null,
          );
          // Skip the malformed track, keep the rest of the feed.
          if (track.isValid) tracks.add(track);
        }
        if (tracks.isEmpty) continue;
        final rawReasons = rawSection['trackReasons'];
        sections.add(FeedSection(
          id: asString(rawSection['id']) ?? '',
          title: asString(rawSection['title']) ?? '',
          reasonCode: asString(rawSection['reasonCode']) ?? '',
          tracks: tracks,
          objective: rawSection['objective'] == true,
          highImportance: rawSection['highImportance'] == true,
          subtitle: asString(rawSection['subtitle']),
          preserveOrder: rawSection['preserveOrder'] == true,
          dedupeExempt: rawSection['dedupeExempt'] == true,
          trackReasons: rawReasons is Map
              ? {
                  for (final e in rawReasons.entries)
                    if (e.key is String && e.value is String)
                      e.key as String: e.value as String,
                }
              : const {},
        ));
      }
      if (sections.isEmpty) return null;
      return FeedSnapshot(
        snapshotId: asString(raw['snapshotId']) ?? '',
        generation: (raw['generation'] as num?)?.toInt() ?? 0,
        createdAt: createdAt,
        trigger: trigger,
        surface: surface,
        configVersion: (raw['configVersion'] as num?)?.toInt() ?? -1,
        profileVersion: (raw['profileVersion'] as num?)?.toInt() ?? -1,
        sections: sections,
      );
    } catch (_) {
      return null;
    }
  }
}

/// What a refresh builder produced, before validation/publish.
/// [tailTracks] is the ranked infinite tail behind the shelves
/// (Home only); it reaches the batch loader only if this candidate
/// actually publishes, so a discarded generation cannot leak tracks
/// into the visible feed.
class FeedCandidate {
  final List<FeedSection> sections;
  final List<TrackCandidate> tailTracks;

  /// Sections that must contain one specific artist (e.g.
  /// because_artist), checked by validation as an artist-reference
  /// guard. Keyed by section id.
  final Map<String, String> expectedArtistBySectionId;

  const FeedCandidate({
    required this.sections,
    this.tailTracks = const [],
    this.expectedArtistBySectionId = const {},
  });
}

class FeedValidationResult {
  final List<String> errors;
  const FeedValidationResult(this.errors);
  bool get isValid => errors.isEmpty;
}

const _knownReasons = {
  FeedReason.recentlyPlayed,
  FeedReason.becauseArtist,
  FeedReason.onRepeat,
  FeedReason.trendingObjective,
  FeedReason.discoveryNewGenre,
  FeedReason.discoveryNewArtist,
  FeedReason.dedupeException,
  FeedReason.personalized,
  FeedReason.neutral,
  FeedReason.releaseRadar,
  FeedReason.weeklyDiscovery,
};

/// Validate a candidate feed before publish (Step 4): section type,
/// song ID, duplicate, empty section, wrong artist/album reference.
/// Any error rejects the whole candidate; the caller keeps the old
/// snapshot, so one invalid section can never take the feed down.
///
/// Note on artist/album references: [TrackCandidate] carries names,
/// not artist/album IDs, so the checkable reference errors are a
/// blank artist, a blank-but-present album, the primary artist also
/// listed as featured, the same song ID resolving to a different
/// artist/album inside one feed, and a section that must be about
/// one artist containing another artist's track.
FeedValidationResult validateFeedSections(
  List<FeedSection> sections, {
  Map<String, String> expectedArtistBySectionId = const {},
}) {
  final errors = <String>[];
  if (sections.isEmpty) {
    // An empty candidate never replaces a published snapshot; with
    // no snapshot yet the honest state stays "no snapshot".
    return const FeedValidationResult(['empty_feed']);
  }
  final sectionIds = <String>{};
  final shownKeys = <String>{};
  final byTrackId = <String, TrackCandidate>{};
  for (final section in sections) {
    if (section.id.trim().isEmpty) errors.add('blank_section_id');
    if (!sectionIds.add(section.id)) {
      errors.add('duplicate_section:${section.id}');
    }
    if (section.title.trim().isEmpty) {
      errors.add('blank_section_title:${section.id}');
    }
    if (!_knownReasons.contains(section.reasonCode)) {
      errors.add('unknown_section_type:${section.id}:${section.reasonCode}');
    }
    if (section.objective &&
        section.reasonCode != FeedReason.trendingObjective) {
      errors.add('objective_taste_reason:${section.id}');
    }
    if (!section.objective &&
        section.reasonCode == FeedReason.trendingObjective) {
      errors.add('personalized_objective_reason:${section.id}');
    }
    if (section.tracks.isEmpty) {
      errors.add('empty_section:${section.id}');
      continue;
    }
    final expectedArtist = expectedArtistBySectionId[section.id];
    final inSectionKeys = <String>{};
    final inSectionIds = <String>{};
    for (final track in section.tracks) {
      if (!track.isValid) {
        errors.add('invalid_track:${section.id}:${track.trackId}');
        continue;
      }
      if (!inSectionKeys.add(track.dedupKey) ||
          !inSectionIds.add(track.trackId)) {
        errors.add('duplicate_in_section:${section.id}:${track.trackId}');
      }
      if (shownKeys.contains(track.dedupKey)) {
        final justified = section.dedupeExempt ||
            (section.highImportance &&
                (section.reasonCode == FeedReason.recentlyPlayed ||
                    section.reasonCode == FeedReason.onRepeat) &&
                section.trackReasons[track.dedupKey] ==
                    FeedReason.dedupeException);
        if (!justified) {
          errors.add('duplicate_across_sections:${track.trackId}');
        }
      }
      final prior = byTrackId[track.trackId];
      if (prior != null &&
          (normalizeText(prior.primaryArtist) !=
                  normalizeText(track.primaryArtist) ||
              (prior.album ?? '') != (track.album ?? ''))) {
        errors.add('conflicting_reference:${track.trackId}');
      }
      byTrackId[track.trackId] = track;
      if (track.album != null && track.album!.trim().isEmpty) {
        errors.add('blank_album_reference:${track.trackId}');
      }
      if (track.featuredArtists.any((a) =>
          normalizeText(a) == normalizeText(track.primaryArtist))) {
        errors.add('featured_is_primary_artist:${track.trackId}');
      }
      if (expectedArtist != null &&
          normalizeText(track.primaryArtist) !=
              normalizeText(expectedArtist)) {
        errors.add('wrong_artist_reference:${section.id}:${track.trackId}');
      }
    }
    shownKeys.addAll(inSectionKeys);
  }
  return FeedValidationResult(errors);
}

/// Outcome of one refresh call. [snapshot] is the published snapshot
/// after the call (the new one if [published], otherwise the kept
/// old one, possibly null if nothing ever published).
class FeedRefreshOutcome {
  final FeedSnapshot? snapshot;
  final bool published;
  final bool discarded;
  final bool joined;
  final int generation;
  final List<String> errors;
  final List<TrackCandidate> tailTracks;

  const FeedRefreshOutcome({
    required this.snapshot,
    required this.published,
    required this.discarded,
    required this.joined,
    required this.generation,
    this.errors = const [],
    this.tailTracks = const [],
  });

  FeedRefreshOutcome asJoined() => FeedRefreshOutcome(
        snapshot: snapshot,
        published: published,
        discarded: discarded,
        joined: true,
        generation: generation,
        errors: errors,
        tailTracks: tailTracks,
      );
}

/// Snapshot store + race protection for one feed surface.
class FeedRefreshCoordinator {
  final FeedSurface surface;
  final int configVersion;
  final int profileVersion;
  final DateTime Function() _now;

  FeedRefreshCoordinator({
    required this.surface,
    this.configVersion = 1,
    this.profileVersion = 1,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  FeedSnapshot? _current;
  int _latestGeneration = 0;
  Future<FeedRefreshOutcome>? _inFlight;
  int? _inFlightGeneration;

  FeedSnapshot? get current => _current;
  int get latestGeneration => _latestGeneration;
  bool get isRefreshing => _inFlight != null;

  /// Restore the last snapshot from disk (offline cold start). Only
  /// into an empty store, only for this surface, and only if it
  /// still validates; anything else is ignored, never published.
  bool restore(FeedSnapshot snapshot) {
    if (_current != null || snapshot.surface != surface) return false;
    if (snapshot.snapshotId.trim().isEmpty) return false;
    // Cached under another ranking config / profile schema: ignore
    // it instead of showing a feed ranked by rules that no longer
    // exist. The next successful refresh republishes fresh.
    if (snapshot.configVersion != configVersion ||
        snapshot.profileVersion != profileVersion) {
      return false;
    }
    if (!validateFeedSections(snapshot.sections).isValid) return false;
    _current = snapshot;
    if (snapshot.generation > _latestGeneration) {
      _latestGeneration = snapshot.generation;
    }
    return true;
  }

  /// Run one refresh under the Step 4 race policy (see file header):
  /// non-manual triggers join an in-flight refresh; manual starts a
  /// new generation that supersedes it. The builder runs detached
  /// from the published snapshot: until it completes, validates and
  /// is still the latest generation, the UI keeps the old snapshot.
  Future<FeedRefreshOutcome> refresh(
    FeedRefreshTrigger trigger,
    Future<FeedCandidate> Function() builder,
  ) {
    final inFlight = _inFlight;
    if (inFlight != null && trigger != FeedRefreshTrigger.manual) {
      return inFlight.then((outcome) => outcome.asJoined());
    }
    final generation = ++_latestGeneration;
    final future = _run(generation, trigger, builder);
    _inFlight = future;
    _inFlightGeneration = generation;
    return future;
  }

  Future<FeedRefreshOutcome> _run(
    int generation,
    FeedRefreshTrigger trigger,
    Future<FeedCandidate> Function() builder,
  ) async {
    try {
      final candidate = await builder();
      if (generation != _latestGeneration) {
        // Superseded while building (a manual refresh started a
        // newer generation). Discard even though it arrived, and
        // even if it arrives after the newer result published.
        return FeedRefreshOutcome(
          snapshot: _current,
          published: false,
          discarded: true,
          joined: false,
          generation: generation,
        );
      }
      final validation = validateFeedSections(
        candidate.sections,
        expectedArtistBySectionId: candidate.expectedArtistBySectionId,
      );
      if (!validation.isValid) {
        return FeedRefreshOutcome(
          snapshot: _current,
          published: false,
          discarded: false,
          joined: false,
          generation: generation,
          errors: validation.errors,
        );
      }
      final createdAt = _now();
      final snapshot = FeedSnapshot(
        snapshotId:
            'feed-${surface.name}-g$generation-${createdAt.millisecondsSinceEpoch}',
        generation: generation,
        createdAt: createdAt,
        trigger: trigger,
        surface: surface,
        configVersion: configVersion,
        profileVersion: profileVersion,
        sections: candidate.sections,
      );
      _current = snapshot;
      return FeedRefreshOutcome(
        snapshot: snapshot,
        published: true,
        discarded: false,
        joined: false,
        generation: generation,
        tailTracks: candidate.tailTracks,
      );
    } catch (_) {
      // Offline / source failure mid-generation: keep the last
      // snapshot exactly as it was. Playback is not involved here.
      return FeedRefreshOutcome(
        snapshot: _current,
        published: false,
        discarded: generation != _latestGeneration,
        joined: false,
        generation: generation,
        errors: const ['refresh_failed'],
      );
    } finally {
      if (_inFlightGeneration == generation) {
        _inFlight = null;
        _inFlightGeneration = null;
      }
    }
  }
}

enum FeedScrollDecision { keepOffset, anchorToVisible, scrollToTop }

/// The scroll rule from the file header, as a pure decision the UI
/// applies when a new snapshot publishes.
FeedScrollDecision feedScrollDecision({
  required FeedSnapshot? previous,
  required FeedSnapshot next,
  String? visibleSectionId,
  String? visibleTrackKey,
}) {
  if (previous == null) return FeedScrollDecision.keepOffset;
  if (next.trigger == FeedRefreshTrigger.manual) {
    return FeedScrollDecision.scrollToTop;
  }
  if (visibleSectionId != null && visibleTrackKey != null) {
    final stillThere = next.sections.any((s) =>
        s.id == visibleSectionId &&
        s.tracks.any((t) => t.dedupKey == visibleTrackKey));
    if (stillThere) return FeedScrollDecision.anchorToVisible;
  }
  return FeedScrollDecision.keepOffset;
}
