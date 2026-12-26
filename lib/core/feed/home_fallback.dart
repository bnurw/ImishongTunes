import '../intelligence/global_config.dart';
import '../intelligence/not_interested.dart';
import '../models/exported.dart';
import 'plugin_source_adapter.dart' show trackCandidateFromPluginTrack;
import 'quality_gate.dart';
import 'track_candidate.dart';

/// Honest Home fallback (no published snapshot yet).
///
/// Before: raw plugin order under the label 'Songs for you',
/// first 10 tracks duplicated again in the shelves below, no
/// dedupe, no quality gate, no Not Interested / suppression
/// filtering -- permanent if engine init failed.
///
/// Now, pure and testable:
/// - Label is neutral ('From your source'): nothing here is
///   personalised yet, so it must not claim to be "for you".
///   The snapshot path keeps its real personalised titles.
/// - Suppressed track ids and Not Interested video/song hides
///   are removed from BOTH the song list and the shelves.
///   Artist-scope NI stays a soft ranking penalty (existing
///   semantics), never a hard hide here.
/// - The song list is deduplicated (same id, and proven
///   duplicates via the existing quality gate), quality-gated
///   with the same P0-3 gate as the ranked pool (proven
///   duplicates collapse; spam/burst/suspect demote below
///   clean tracks instead of disappearing), and its tracks
///   are removed from the shelves below so nothing shows
///   twice on one screen.
/// - Non-track items (albums/artists/playlists/news) are
///   untouched; sections left empty are dropped. Playback
///   objects are the original plugin tracks, unchanged.
class HomeFallback {
  /// Neutral, non-personalised label for the fallback list.
  static const String label = 'From your source';

  final List<Track> songs;
  final List<Section> sections;

  const HomeFallback({required this.songs, required this.sections});

  bool get isEmpty => songs.isEmpty && sections.isEmpty;
}

HomeFallback buildHomeFallback(
  List<Section> rawSections, {
  required String pluginId,
  Set<String> suppressedTrackIds = const {},
  NotInterestedStore? notInterested,
  int songLimit = 10,
  GlobalConfig config = GlobalConfig.safeDefault,
  bool qualityGateEnabled = true,
}) {
  bool isSuppressed(Track track) {
    if (suppressedTrackIds.contains(track.id)) return true;
    final store = notInterested;
    if (store == null) return false;
    final artist = track.artists.isEmpty ? '' : track.artists.first.name;
    return store.isHidden(
      videoId: track.id,
      cleanTitle: normalizeTitle(track.title),
      primaryArtist: artist,
    );
  }

  // 1) Filter suppressed/NI tracks out of every section.
  final filtered = <Section>[
    for (final section in rawSections)
      if (section.items.any((i) => i is! MediaItem_Track) ||
          section.items.any(
              (i) => i is MediaItem_Track && !isSuppressed(i.field0)))
        Section(
          id: section.id,
          title: section.title,
          subtitle: section.subtitle,
          cardType: section.cardType,
          moreLink: section.moreLink,
          items: [
            for (final item in section.items)
              if (item is! MediaItem_Track || !isSuppressed(item.field0))
                item,
          ],
        ),
  ];

  // 2) Collect candidate songs in plugin order, deduped by id,
  //    then quality-gate exactly like the ranked pool.
  final tracksById = <String, Track>{};
  final candidates = <TrackCandidate>[];
  final seenIds = <String>{};
  for (final section in filtered) {
    for (final item in section.items) {
      if (item is! MediaItem_Track) continue;
      final track = item.field0;
      if (track.id.trim().isEmpty || !seenIds.add(track.id)) continue;
      final candidate =
          trackCandidateFromPluginTrack(track, pluginId: pluginId);
      // Invalid metadata stays in its shelf (playable there),
      // it just does not enter the gated song list -- same
      // rule as the adapter for the ranked feed.
      if (candidate == null || !candidate.isValid) continue;
      tracksById[track.id] = track;
      candidates.add(candidate);
    }
  }

  final gated = applyQualityGate(
    candidates,
    config: config,
    enabled: qualityGateEnabled,
  );
  // Demoted (spam/burst/suspect) tracks sink below clean ones;
  // original plugin order breaks ties. No taste claim is made.
  final indexed = [for (var i = 0; i < gated.length; i++) (i, gated[i])]
    ..sort((a, b) {
      final byPenalty =
          a.$2.qualityPenalty.compareTo(b.$2.qualityPenalty);
      return byPenalty != 0 ? byPenalty : a.$1.compareTo(b.$1);
    });
  final songs = [
    for (final entry in indexed.take(songLimit))
      if (tracksById[entry.$2.trackId] case final track?) track,
  ];

  // 3) Dedupe against shelves: shown songs do not repeat below.
  final shownIds = songs.map((t) => t.id).toSet();
  final sections = <Section>[
    for (final section in filtered)
      if (section.items.any((i) =>
          i is! MediaItem_Track || !shownIds.contains(i.field0.id)))
        Section(
          id: section.id,
          title: section.title,
          subtitle: section.subtitle,
          cardType: section.cardType,
          moreLink: section.moreLink,
          items: [
            for (final item in section.items)
              if (item is! MediaItem_Track ||
                  !shownIds.contains(item.field0.id))
                item,
          ],
        ),
  ];

  return HomeFallback(
    songs: List.unmodifiable(songs),
    sections: List.unmodifiable(sections),
  );
}
