import 'dart:async';
import 'dart:math' as math;

import 'package:Bloomee/blocs/media_player/bloomee_player_cubit.dart';
import 'package:Bloomee/core/feed/listener_signals.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/core/models/media_playlist_model.dart';
import 'package:Bloomee/screens/screen/home/home_layout.dart';
import 'package:Bloomee/screens/widgets/more_bottom_sheet.dart';
import 'package:Bloomee/screens/widgets/song_tile.dart';
import 'package:audio_service/audio_service.dart' as audio;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:icons_plus/icons_plus.dart';

/// Songs in columns of rows beside a vertical label (Recently, Last.fm
/// picks), in the original design. Only visible columns are built, and the
/// playing song is looked up once for the whole shelf.
class HomeTrackShelf extends StatefulWidget {
  final String label;
  final List<Track> tracks;
  final HomeMetrics metrics;

  /// Queue title when a song is played from here.
  final String queueTitle;

  /// Tapping the label, e.g. to open the full history.
  final VoidCallback? onLabelTap;
  final int rows;

  /// P1-4: fired with the tapped track before playback starts.
  /// A tap is a CLICK, not a play (playback may fail/skip);
  /// play/completion are recorded from the playback signal path.
  /// Optional; errors must never block play (caller guards).
  final void Function(Track track)? onTrackClicked;

  /// Legacy alias for [onTrackClicked] (same tap event, despite
  /// the name). Used only when [onTrackClicked] is null, so a
  /// caller setting both never double-records.
  final void Function(Track track)? onTrackPlayed;

  /// P1-4 real visibility: sampled from actual geometry (shelf
  /// scroll offset + list viewport rect + screen rect), per track,
  /// as the fraction of the track's column slot on screen (0..1).
  /// Called on every sample (~250 ms + on shelf scroll) while
  /// mounted, including 0 for off-screen columns, so the caller
  /// can accumulate true visible time. Not a build/dispose proxy.
  /// Honest limits: slot fraction approximates the card, sampling
  /// can miss flashes shorter than the interval, and a shelf
  /// scrolled off vertically reports 0 via the screen intersection.
  final void Function(Track track, double visibleFraction)?
      onTrackVisibility;

  /// P1-3: muted why-this-song line under the label. Null = none.
  final String? subtitle;

  /// P0-1 origin detail for a manual tap on this shelf (entry +
  /// user + manual, supplied by the caller who knows the surface).
  /// Forwarded to the player for the tapped track only; queue
  /// continuation after it is system autoplay. Null = caller did
  /// not record it (origin unknown, never guessed from the label).
  final PlayOriginDetail? originDetail;

  const HomeTrackShelf({
    super.key,
    required this.label,
    required this.tracks,
    required this.metrics,
    required this.queueTitle,
    this.onLabelTap,
    this.rows = 3,
    this.onTrackClicked,
    this.onTrackPlayed,
    this.onTrackVisibility,
    this.subtitle,
    this.originDetail,
  });

  static const rowHeight = 70.0;

  @override
  State<HomeTrackShelf> createState() => _HomeTrackShelfState();
}

class _HomeTrackShelfState extends State<HomeTrackShelf> {
  final _controller = ScrollController();
  final _listKey = GlobalKey();
  Timer? _visibilityTimer;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_sampleVisibilitySoon);
    _syncVisibilityTimer();
  }

  @override
  void didUpdateWidget(HomeTrackShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncVisibilityTimer();
    _sampleVisibilitySoon();
  }

  void _syncVisibilityTimer() {
    if (widget.onTrackVisibility == null) {
      _visibilityTimer?.cancel();
      _visibilityTimer = null;
      return;
    }
    // Parent (vertical) scrolling does not notify this shelf, so
    // geometry is sampled on a short timer while mounted; shelf
    // (horizontal) scrolling samples immediately via the listener.
    _visibilityTimer ??=
        Timer.periodic(const Duration(milliseconds: 250), (_) {
      _sampleVisibility();
    });
    _sampleVisibilitySoon();
  }

  void _sampleVisibilitySoon() {
    if (widget.onTrackVisibility == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sampleVisibility();
    });
  }

  void _sampleVisibility() {
    final callback = widget.onTrackVisibility;
    if (callback == null || !mounted) return;
    try {
      final box =
          _listKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final listRect = box.localToGlobal(Offset.zero) & box.size;
      final screen = Offset.zero & MediaQuery.sizeOf(context);
      final offset = _controller.hasClients ? _controller.offset : 0.0;
      final columnWidth = widget.metrics.trackColumnWidth;
      for (var i = 0; i < widget.tracks.length; i++) {
        final column = i ~/ widget.rows;
        final row = i % widget.rows;
        final slot = Rect.fromLTWH(
          listRect.left + column * columnWidth - offset,
          listRect.top + row * HomeTrackShelf.rowHeight,
          columnWidth,
          HomeTrackShelf.rowHeight,
        );
        final visible = slot.intersect(listRect).intersect(screen);
        final fraction = visible.isEmpty
            ? 0.0
            : (visible.width * visible.height) /
                (columnWidth * HomeTrackShelf.rowHeight);
        callback(widget.tracks[i], fraction.clamp(0.0, 1.0).toDouble());
      }
    } catch (_) {
      // Tracking error never blocks scroll/play (P1-4).
    }
  }

  @override
  void dispose() {
    _visibilityTimer?.cancel();
    _controller.removeListener(_sampleVisibilitySoon);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tracks = widget.tracks;
    final columns = (tracks.length / widget.rows).ceil();
    final columnWidth = widget.metrics.trackColumnWidth;
    final player = context.read<BloomeePlayerCubit>().bloomeePlayer;

    return Column(
      children: [
        if (HomeMetrics.showsScrollButtons)
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(MingCute.left_line),
                  onPressed: () =>
                      scrollShelf(_controller, -1, step: columnWidth),
                ),
                IconButton(
                  icon: const Icon(MingCute.right_line),
                  onPressed: () =>
                      scrollShelf(_controller, 1, step: columnWidth),
                ),
              ],
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                HomeCategoryLabel(widget.label, onTap: widget.onLabelTap),
                if (widget.subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 20, top: 2),
                    child: Text(
                      widget.subtitle!,
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            Expanded(
              child: SizedBox(
                key: _listKey,
                height: HomeTrackShelf.rowHeight * widget.rows + 10,
                child: StreamBuilder<audio.MediaItem?>(
                  stream: player.mediaItem,
                  initialData: player.mediaItem.valueOrNull,
                  builder: (context, snapshot) {
                    final playingId = snapshot.data?.id;
                    return ListView.builder(
                      controller: _controller,
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      itemExtent: columnWidth,
                      itemCount: columns,
                      itemBuilder: (context, column) {
                        final start = column * widget.rows;
                        final end =
                            math.min(start + widget.rows, tracks.length);
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var i = start; i < end; i++)
                              SongCardWidget(
                                key: ValueKey('${tracks[i].id}#$i'),
                                song: tracks[i],
                                isCurrentTrack: tracks[i].id == playingId,
                                onTap: () => _play(context, i),
                                onOptionsTap: () => showMoreBottomSheet(
                                    context, tracks[i],
                                    showSinglePlay: true),
                              ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  void _play(BuildContext context, int index) {
    try {
      // Click only; played/completion come from playback signals.
      (widget.onTrackClicked ?? widget.onTrackPlayed)
          ?.call(widget.tracks[index]);
    } catch (_) {
      // Exposure tracking never blocks play (P1-4).
    }
    context.read<BloomeePlayerCubit>().bloomeePlayer.loadPlaylist(
          Playlist(tracks: widget.tracks, title: widget.queueTitle),
          idx: index,
          doPlay: true,
          originDetail: widget.originDetail,
        );
  }
}

