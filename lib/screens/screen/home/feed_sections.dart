import 'dart:async';

import 'package:Bloomee/blocs/media_player/bloomee_player_cubit.dart';
import 'package:Bloomee/core/feed/exposure_tracking.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/listener_signals.dart';
import 'package:Bloomee/core/feed/p1_surfaces.dart';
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

  /// P1-4 exposure sink; defaults to FeedEngine.instance. Tests /
  /// previews can inject a recorder. Never blocks scroll/play.
  final void Function({
    required ExposureKind kind,
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    Duration visibleFor,
    double? visibleFraction,
    double? listenedRatio,
    PlayOrigin? origin,
    PlayOriginDetail? originDetail,
  })? onExposure;

  const HomeFeedSnapshotSections({
    super.key,
    required this.snapshot,
    required this.tracksById,
    required this.metrics,
    this.onExposure,
  });

  void _record({
    required ExposureKind kind,
    required TrackCandidate track,
    required FeedSection section,
    Duration visibleFor = Duration.zero,
    double? visibleFraction,
  }) {
    try {
      final sink = onExposure ?? FeedEngine.instance.recordExposure;
      sink(
        kind: kind,
        trackId: track.trackId,
        artist: track.primaryArtist,
        sectionId: section.id,
        // Per-track reason keeps taste_probe excluded from fatigue
        // and carries the Radar loved-source tag.
        reasonCode: section.reasonFor(track),
        visibleFor: visibleFor,
        visibleFraction: visibleFraction,
        // Loophole fix: a feed surface is NOT programmed by
        // itself. Impression/visibility carry no play origin
        // (not plays); a click is a manual tap = active, with
        // the full detail. Play/completion come from
        // FeedEngine.signal with the player's recorded detail.
        originDetail: kind == ExposureKind.click
            ? PlayOriginDetail(
                entrySource: 'feed:${section.id}',
                initiation: PlayInitiation.user,
                context: PlaybackContext.manual,
              )
            : null,
      );
    } catch (_) {
      // Tracking error never blocks scroll/play (P1-4).
    }
  }

  /// Vertical lead rows shown on Home (Nur: For You shows 4 songs
  /// one below another, the rest of the sections go sideways).
  /// Tapping the For You title opens the full section page where
  /// every song can be scrolled and selected. The playback queue
  /// still contains the whole lead section.
  static const leadRowLimit = 4;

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
            child: _LeadSection(
              section: section,
              tracksById: tracksById,
              record: _record,
              snapshotId: snapshot.snapshotId,
              onOpen: () => _openSection(context, section),
            ),
          );
        }
        final tracks = resolvedPluginTracks(section.tracks, tracksById);
        if (tracks.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 15),
          child: _ShelfExposureReporter(
            key: ValueKey('feed-exposure:${snapshot.snapshotId}:${section.id}'),
            section: section,
            record: _record,
            builder: (onVisibility) => HomeTrackShelf(
              key: ValueKey('feed-shelf:${section.id}'),
              label: section.title,
              queueTitle: section.title,
              tracks: tracks,
              metrics: metrics,
              subtitle: _subtitleFor(section),
              onLabelTap: () => _openSection(context, section),
              onTrackVisibility: onVisibility,
              // Manual shelf tap: user + manual, entry = this
              // feed section. The player records it for the tapped
              // track only; queue continuation is autoplay.
              originDetail: PlayOriginDetail(
                entrySource: 'feed:${section.id}',
                initiation: PlayInitiation.user,
                context: PlaybackContext.manual,
              ),
              onTrackClicked: (track) {
                for (final c in section.tracks) {
                  if (c.trackId == track.id) {
                    // Tap = click only, never played (P1-4).
                    _record(
                        kind: ExposureKind.click,
                        track: c,
                        section: section);
                    break;
                  }
                }
              },
            ),
          ),
        );
      },
    );
  }

  void _openSection(BuildContext context, FeedSection section) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _FeedSectionPage(
          section: section,
          tracksById: tracksById,
          record: _record,
          snapshotId: snapshot.snapshotId,
        ),
      ),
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
String? _becauseArtist(FeedSection s) =>
    s.reasonCode == FeedReason.becauseArtist &&
            s.title.startsWith('Because You Listened to ')
        ? s.title.substring('Because You Listened to '.length)
        : null;

typedef _RecordExposure = void Function({
  required ExposureKind kind,
  required TrackCandidate track,
  required FeedSection section,
  Duration visibleFor,
  double? visibleFraction,
});

/// P1-3 display line: the section subtitle (weekly date label, or
/// the Radar why line) plus the simple why-this-song line when they
/// differ. One plain line, never a score.
String? _subtitleFor(FeedSection section) {
  final why = feedWhyText(section, artist: _becauseArtist(section));
  final subtitle = section.subtitle;
  if (subtitle == null || subtitle.isEmpty) return why;
  if (why == null || why == subtitle) return subtitle;
  return '$subtitle \u00b7 $why';
}

/// P1-4 per-track visibility accumulator, fed real geometry
/// samples (fraction of the card on screen). Impression fires once
/// when the fraction first exceeds 0; visible time accumulates
/// only while at least half the card is on screen; finish emits
/// one visibility event with that duration + peak fraction, which
/// ExposureHistory classifies as quick-scroll vs dwell. Samples
/// are ~250 ms apart; an interval longer than 600 ms (background,
/// jank) is not counted, since visibility during it is unknown.
class _VisibilityAccumulator {
  bool _impressionSent = false;
  Duration _visibleFor = Duration.zero;
  double _peakFraction = 0;
  double _lastFraction = 0;
  DateTime? _lastSampleAt;
  bool _finished = false;

  void sample(
    double fraction,
    void Function(ExposureKind kind, Duration visibleFor, double fraction)
        emit,
  ) {
    if (_finished) return;
    final now = DateTime.now();
    final f = fraction.clamp(0.0, 1.0).toDouble();
    final lastAt = _lastSampleAt;
    if (lastAt != null && _lastFraction >= 0.5) {
      final delta = now.difference(lastAt);
      if (delta <= const Duration(milliseconds: 600)) {
        _visibleFor += delta;
      }
    }
    _lastSampleAt = now;
    _lastFraction = f;
    if (f > _peakFraction) _peakFraction = f;
    if (f > 0 && !_impressionSent) {
      _impressionSent = true;
      emit(ExposureKind.shown, Duration.zero, f);
    }
  }

  void finish(
    void Function(ExposureKind kind, Duration visibleFor, double fraction)
        emit,
  ) {
    if (_finished) return;
    _finished = true;
    // Only a track that actually entered the screen gets a
    // visibility event; off-screen shelf columns record nothing.
    if (_impressionSent) {
      emit(ExposureKind.visible, _visibleFor, _peakFraction);
    }
  }
}

/// Shelf reporter: HomeTrackShelf samples each track's real
/// on-screen fraction (scroll offset + viewport + screen rect);
/// this accumulates per candidate. Tracks whose plugin object is
/// not rendered never sample, so they record nothing -- honest,
/// unlike the old section-level build/dispose proxy which counted
/// off-screen columns as shown.
class _ShelfExposureReporter extends StatefulWidget {
  final FeedSection section;
  final _RecordExposure record;
  final Widget Function(
      void Function(Track track, double visibleFraction) onVisibility)
      builder;
  const _ShelfExposureReporter({
    super.key,
    required this.section,
    required this.record,
    required this.builder,
  });
  @override
  State<_ShelfExposureReporter> createState() =>
      _ShelfExposureReporterState();
}

class _ShelfExposureReporterState extends State<_ShelfExposureReporter> {
  final _accumulators = <String, _VisibilityAccumulator>{};
  bool _disposed = false;

  void _emit(TrackCandidate track, ExposureKind kind,
      Duration visibleFor, double fraction) {
    widget.record(
      kind: kind,
      track: track,
      section: widget.section,
      visibleFor: visibleFor,
      visibleFraction: fraction,
    );
  }

  void _onVisibility(Track track, double fraction) {
    if (_disposed) return;
    for (final candidate in widget.section.tracks) {
      if (candidate.trackId == track.id) {
        _accumulators
            .putIfAbsent(candidate.trackId, _VisibilityAccumulator.new)
            .sample(fraction,
                (kind, visibleFor, f) => _emit(candidate, kind, visibleFor, f));
        break;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final candidate in widget.section.tracks) {
      _accumulators[candidate.trackId]?.finish(
          (kind, visibleFor, f) => _emit(candidate, kind, visibleFor, f));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_onVisibility);
}

/// Lead-row reporter: samples this row's own RenderBox against the
/// screen rect (~250 ms + first frame), so a row built by the
/// sliver but off screen records no impression, and visible time
/// counts only while at least half the row is on screen.
class _RowVisibilityReporter extends StatefulWidget {
  final FeedSection section;
  final TrackCandidate track;
  final _RecordExposure record;
  final Widget child;
  const _RowVisibilityReporter({
    super.key,
    required this.section,
    required this.track,
    required this.record,
    required this.child,
  });
  @override
  State<_RowVisibilityReporter> createState() =>
      _RowVisibilityReporterState();
}

class _RowVisibilityReporterState extends State<_RowVisibilityReporter> {
  final _accumulator = _VisibilityAccumulator();
  Timer? _timer;

  void _emit(ExposureKind kind, Duration visibleFor, double fraction) {
    widget.record(
      kind: kind,
      track: widget.track,
      section: widget.section,
      visibleFor: visibleFor,
      visibleFraction: fraction,
    );
  }

  void _sample() {
    if (!mounted) return;
    try {
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || box.size.isEmpty) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final screen = Offset.zero & MediaQuery.sizeOf(context);
      final visible = rect.intersect(screen);
      final fraction = visible.isEmpty
          ? 0.0
          : (visible.width * visible.height) /
              (rect.width * rect.height);
      _accumulator.sample(fraction, _emit);
    } catch (_) {
      // Tracking error never blocks scroll/play (P1-4).
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _sample());
    _timer = Timer.periodic(
        const Duration(milliseconds: 250), (_) => _sample());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _accumulator.finish(_emit);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _LeadSection extends StatelessWidget {
  final FeedSection section;
  final Map<String, Track> tracksById;
  final _RecordExposure record;
  final String snapshotId;
  final VoidCallback onOpen;

  const _LeadSection({
    required this.section,
    required this.tracksById,
    required this.record,
    required this.snapshotId,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final queue = resolvedPluginTracks(section.tracks, tracksById);
    final rows =
        section.tracks.take(HomeFeedSnapshotSections.leadRowLimit).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          child: Row(
            children: [
              Flexible(child: HomeSectionTitle(section.title)),
              const Padding(
                padding: EdgeInsets.only(left: 2, top: 5),
                child: Icon(Icons.chevron_right_rounded, size: 22),
              ),
            ],
          ),
        ),
        if (_subtitleFor(section) != null)
          Padding(
            padding: const EdgeInsets.only(left: 20, top: 2),
            child: Text(
              _subtitleFor(section)!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              for (final candidate in rows)
                _RowVisibilityReporter(
                  key: ValueKey(
                      'feed-exposure:$snapshotId:${section.id}:${candidate.trackId}'),
                  section: section,
                  track: candidate,
                  record: record,
                  child: _row(context, candidate, queue),
                ),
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
      onTap: () {
        // Tap = click only; played/completion come from the
        // playback signal path (FeedEngine.signal), not the tap.
        record(
            kind: ExposureKind.click, track: candidate, section: section);
        context
          .read<BloomeePlayerCubit>()
          .bloomeePlayer
          .loadPlaylist(
            Playlist(tracks: queue, title: section.title),
            idx: queueIndex < 0 ? 0 : queueIndex,
            doPlay: true,
            originDetail: PlayOriginDetail(
              entrySource: 'feed:${section.id}',
              initiation: PlayInitiation.user,
              context: PlaybackContext.manual,
            ),
          );
      },
      onOptionsTap: () =>
          showMoreBottomSheet(context, track, showSinglePlay: true),
    );
  }
}


/// Full section page (For You / Recently Played / Weekly / New For
/// You / any feed section): every song in the section, vertical
/// scroll, tap to play with the whole section as queue. Opened by
/// tapping the section title on Home.
class _FeedSectionPage extends StatelessWidget {
  final FeedSection section;
  final Map<String, Track> tracksById;
  final _RecordExposure record;
  final String snapshotId;

  const _FeedSectionPage({
    required this.section,
    required this.tracksById,
    required this.record,
    required this.snapshotId,
  });

  @override
  Widget build(BuildContext context) {
    final queue = resolvedPluginTracks(section.tracks, tracksById);
    return Scaffold(
      appBar: AppBar(title: Text(section.title)),
      body: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: section.tracks.length,
        itemBuilder: (context, i) {
          final candidate = section.tracks[i];
          return _RowVisibilityReporter(
            key: ValueKey(
                'feed-detail:$snapshotId:${section.id}:${candidate.trackId}'),
            section: section,
            track: candidate,
            record: record,
            child: _sectionRow(
                context, section, candidate, queue, tracksById, record),
          );
        },
      ),
    );
  }
}

Widget _sectionRow(
  BuildContext context,
  FeedSection section,
  TrackCandidate candidate,
  List<Track> queue,
  Map<String, Track> tracksById,
  _RecordExposure record,
) {
  final track = tracksById[candidate.trackId] ??
      (candidate.playableId == null
          ? null
          : tracksById[candidate.playableId]);
  if (track == null) {
    return ListTile(
      key: ValueKey('feed-detail-row:${candidate.trackId}'),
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
      title: Text(candidate.title,
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [candidate.primaryArtist, ...candidate.featuredArtists].join(', '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
  final queueIndex = queue.indexWhere((t) => t.id == track.id);
  return SongCardWidget(
    key: ValueKey('feed-detail-row:${track.id}'),
    song: track,
    onTap: () {
      record(kind: ExposureKind.click, track: candidate, section: section);
      context.read<BloomeePlayerCubit>().bloomeePlayer.loadPlaylist(
            Playlist(tracks: queue, title: section.title),
            idx: queueIndex < 0 ? 0 : queueIndex,
            doPlay: true,
            originDetail: PlayOriginDetail(
              entrySource: 'feed:${section.id}',
              initiation: PlayInitiation.user,
              context: PlaybackContext.manual,
            ),
          );
    },
    onOptionsTap: () =>
        showMoreBottomSheet(context, track, showSinglePlay: true),
  );
}
