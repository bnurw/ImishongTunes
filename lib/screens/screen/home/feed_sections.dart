import 'package:Bloomee/blocs/media_player/bloomee_player_cubit.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/feed_snapshot.dart';
import 'package:Bloomee/core/feed/plugin_source_adapter.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/core/models/media_playlist_model.dart';
import 'package:Bloomee/screens/screen/home/home_layout.dart';
import 'package:Bloomee/screens/screen/home/track_shelf.dart';
import 'package:Bloomee/screens/widgets/more_bottom_sheet.dart';
import 'package:Bloomee/screens/widgets/song_tile.dart';
import 'package:Bloomee/utils/load_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Published feed-engine snapshot sections on Home.
///
/// Order: the single-songs lead section first, then every other
/// section in the snapshot's dynamic composed order (composition
/// decides that order; this widget never re-sorts it). The lead is
/// the `for_you` section, or the first personalized section when
/// composition did not publish a `for_you`; it renders as vertical
/// song rows, one song after another. Every other section renders
/// as a horizontal shelf through the existing [HomeTrackShelf]
/// (its horizontal ListView, columns of rows, scroll buttons and
/// tap-to-play queue are preserved unchanged).
///
/// Titles come from [FeedSection.title] exactly as published; no
/// title text is hardcoded here (localising section titles is a
/// separate task).
///
/// Playback uses the original plugin [Track] objects in
/// [tracksById], handed to the existing player exactly like
/// [HomeTrackShelf] does. A candidate whose original track is not
/// in the map yet (snapshot restored from disk before the plugin
/// sections loaded) is shown from its real candidate metadata in
/// the lead rows but is not tappable, and is omitted from the
/// horizontal shelves, rather than fabricating a plugin track for
/// it. Once the plugin sections arrive the caller rebuilds with a
/// filled map and the same snapshot becomes fully playable.
class HomeFeedSnapshotSections extends StatelessWidget {
  final FeedSnapshot snapshot;
  final Map<String, Track> tracksById;
  final HomeMetrics metrics;

  const HomeFeedSnapshotSections({
    super.key,
    required this.snapshot,
    required this.tracksById,
    required this.metrics,
  });

  /// Vertical lead rows shown before the horizontal shelves. The
  /// playback queue still contains the whole lead section.
  static const leadRowLimit = 10;

  @override
  Widget build(BuildContext context) {
    final sections = _displayOrder(snapshot.sections);
    if (sections.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final lead = _leadSection(sections);
    return SliverList.builder(
      itemCount: sections.length,
      itemBuilder: (context, i) {
        final section = sections[i];
        if (identical(section, lead)) {
          return Padding(
            padding: const EdgeInsets.only(top: 20),
            child: _LeadSection(section: section, tracksById: tracksById),
          );
        }
        final tracks = resolvedPluginTracks(section.tracks, tracksById);
        if (tracks.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 15),
          child: HomeTrackShelf(
            key: ValueKey('feed-shelf:${section.id}'),
            label: section.title,
            queueTitle: section.title,
            tracks: tracks,
            metrics: metrics,
          ),
        );
      },
    );
  }

  /// Lead section first, the rest in composed order. When there is
  /// no personalized section at all, composed order is shown as-is
  /// and every section is a horizontal shelf.
  static List<FeedSection> _displayOrder(List<FeedSection> sections) {
    final lead = _leadSection(sections);
    if (lead == null) return sections;
    return [lead, for (final s in sections) if (!identical(s, lead)) s];
  }

  static FeedSection? _leadSection(List<FeedSection> sections) {
    for (final section in sections) {
      if (section.id == 'for_you') return section;
    }
    for (final section in sections) {
      if (section.reasonCode == FeedReason.personalized) return section;
    }
    return null;
  }
}

/// Single songs, one by one: vertical tappable rows with artwork,
/// title and artists, playing through the existing player with the
/// whole section as the queue (same loadPlaylist call HomeTrackShelf
/// makes).
class _LeadSection extends StatelessWidget {
  final FeedSection section;
  final Map<String, Track> tracksById;

  const _LeadSection({required this.section, required this.tracksById});

  @override
  Widget build(BuildContext context) {
    final queue = resolvedPluginTracks(section.tracks, tracksById);
    final rows =
        section.tracks.take(HomeFeedSnapshotSections.leadRowLimit).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSectionTitle(section.title),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              for (final candidate in rows)
                _row(context, candidate, queue),
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    TrackCandidate candidate,
    List<Track> queue,
  ) {
    final track = tracksById[candidate.trackId] ??
        (candidate.playableId == null
            ? null
            : tracksById[candidate.playableId]);
    if (track == null) {
      // Restored snapshot, plugin data not back yet: real metadata,
      // real artwork, honestly not tappable. No invented track.
      return ListTile(
        key: ValueKey('feed-lead:${candidate.trackId}'),
        enabled: false,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LoadImageCached(
            imageUrl: candidate.artwork ?? '',
            width: 48,
            height: 48,
          ),
        ),
        title: Text(
          candidate.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          [
            candidate.primaryArtist,
            ...candidate.featuredArtists,
          ].join(', '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    final queueIndex = queue.indexWhere((t) => t.id == track.id);
    return SongCardWidget(
      key: ValueKey('feed-lead:${track.id}'),
      song: track,
      onTap: () => context
          .read<BloomeePlayerCubit>()
          .bloomeePlayer
          .loadPlaylist(
            Playlist(tracks: queue, title: section.title),
            idx: queueIndex < 0 ? 0 : queueIndex,
            doPlay: true,
          ),
      onOptionsTap: () =>
          showMoreBottomSheet(context, track, showSinglePlay: true),
    );
  }
}
