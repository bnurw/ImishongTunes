import 'dart:async';

import 'package:Bloomee/blocs/lyrics/lyrics_cubit.dart';
import 'package:Bloomee/blocs/media_player/bloomee_player_cubit.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/utils/lyrics_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

/// Cover-tap lyrics (Nur, 2026-12-26).
///
/// Fourth tap state: cover -> character -> crystal wave -> lyrics
/// (in the marked cover area) -> cover. Reuses the existing lyrics
/// system: [LyricsCubit] already loads on every track change, synced
/// lines come from `parsedLyrics`, active line from [lyricIndexAt]
/// against the engine position (+ saved offset), same as the
/// fullscreen lyrics view. Style follows Nur's reference: big white
/// current line, grey upcoming lines, synced auto-scroll.
///
/// Honest states only: loading spinner while fetching, plain lyrics
/// when only plain exists, "no lyrics found" empty state otherwise —
/// never fake lines, never the previous track's lyrics.
///
/// Nur (2026-12-26): lyrics live only inside the marked cover
/// area, no separate box. Nur (2026-12-27): ONLY lyrics — no
/// cover image card and no scrim behind the lines; this panel
/// is transparent over the player's dark ambient background
/// (the player renders no artwork in lyrics mode). Lines rise
/// and fade away inside it —
/// rounded fade at top/bottom edges, top lines very light, bottom
/// lighter, middle current line bold. Tap a line to seek the song
/// to it, scroll inside the area, side target button returns to
/// the current line. In lyrics mode scroll/seek wins over the
/// cover volume drag (disabled by the player in this mode); tap
/// on empty area still cycles back to cover.
class CoverLyricsPanel extends StatelessWidget {
  const CoverLyricsPanel({super.key, required this.currentTrackId});

  /// Track now playing; lyrics for any other track are stale and
  /// must not show (track just changed, cubit still fetching).
  final String currentTrackId;

  /// Tap cycle length: cover, character, crystal wave, lyrics.
  static const int tapModeCount = 4;

  /// Next tap mode, wrapping lyrics back to cover. Pure, for tests.
  static int nextMode(int mode) => (mode + 1) % tapModeCount;

  /// Active-line font tuned to panel width (Nur: one lyric line
  /// must not wrap into three lines; adequate space inside).
  /// ~340px cover -> ~20px, capped 18..22. Pure, for tests.
  static double activeFontForWidth(double width) =>
      (width * 0.059).clamp(18.0, 22.0);

  /// Line alpha by distance from current: middle bold/full,
  /// neighbours clearly readable grey, far lines lighter but
  /// still visible. White/grey only — Nur corrected 2026-12-26:
  /// lyrics will NOT be colorful; inactive visibility was too
  /// low, so alpha raised moderately (neighbour 0.69, floor
  /// 0.38). Pure, for tests.
  static double alphaForDistance(int distance) =>
      distance == 0 ? 1 : (0.78 - distance * 0.09).clamp(0.38, 0.69);

  /// Side target button (Nur): visible while the user is
  /// scrolling, and stays while scrolled away from the current
  /// line; hidden only when following and not scrolling.
  /// Pure, for tests.
  static bool targetVisible(
          {required bool following, required bool scrolling}) =>
      scrolling || !following;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<LyricsCubit, LyricsState>(
      builder: (context, state) {
        final stale = state.track.id != currentTrackId;
        if (stale || state is LyricsInitial || state is LyricsLoading) {
          return const Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        }
        if (state is LyricsLoaded) {
          if (state.lyrics.parsedLyrics?.lyrics.isNotEmpty ?? false) {
            return _CoverSyncedLyrics(
              key: ValueKey((state.track.id, state.lyrics.id)),
              state: state,
            );
          }
          if (state.lyrics.lyricsPlain.trim().isNotEmpty) {
            return _CoverPlainLyrics(text: state.lyrics.lyricsPlain);
          }
        }
        // LyricsError / LyricsNoPlugin / loaded-but-empty: honest
        // empty state, same wording as fullscreen lyrics.
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(MingCute.music_2_line,
                    size: 32, color: Colors.white54),
                const SizedBox(height: 14),
                Text(
                  state is LyricsNoPlugin
                      ? l10n.playerLyricsNoPlugin
                      : l10n.playerNoLyricsFound,
                  textAlign: TextAlign.center,
                  style: Default_Theme.secondoryTextStyle
                      .copyWith(fontSize: 17, color: Colors.white70),
                ),
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => context
                      .read<LyricsCubit>()
                      .getLyrics(state.track, force: true),
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CoverSyncedLyrics extends StatefulWidget {
  const _CoverSyncedLyrics({super.key, required this.state});

  final LyricsLoaded state;

  @override
  State<_CoverSyncedLyrics> createState() => _CoverSyncedLyricsState();
}

class _CoverSyncedLyricsState extends State<_CoverSyncedLyrics> {
  final _scrollController = ItemScrollController();
  StreamSubscription<Duration>? _positionSubscription;
  int _currentIndex = -1;

  /// Following playback until the user scrolls away (same pattern
  /// as fullscreen lyrics); target button / line tap resumes.
  bool _following = true;

  /// True while the user's finger/wheel is actively scrolling, so
  /// the side target button is visible during scrolling itself
  /// (Nur), not only after scrolling away.
  bool _scrolling = false;

  Duration get _offset =>
      Duration(milliseconds: widget.state.lyrics.offset ?? 0);

  @override
  void initState() {
    super.initState();
    final engine = context.read<BloomeePlayerCubit>().bloomeePlayer.engine;
    _currentIndex = lyricIndexAt(
        widget.state.lyrics.parsedLyrics!.lyrics, engine.position + _offset);
    _positionSubscription = engine.positionStream.listen(_onPosition);
  }

  @override
  void didUpdateWidget(_CoverSyncedLyrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Same accuracy as fullscreen: if saved offset/lyrics change,
    // recompute index immediately from current engine position.
    if (oldWidget.state.lyrics.offset != widget.state.lyrics.offset ||
        oldWidget.state.lyrics.id != widget.state.lyrics.id) {
      final engine = context.read<BloomeePlayerCubit>().bloomeePlayer.engine;
      _onPosition(engine.position);
    }
  }

  void _onPosition(Duration rawPosition) {
    if (!mounted) return;
    final next = lyricIndexAt(
        widget.state.lyrics.parsedLyrics!.lyrics, rawPosition + _offset);
    if (next == _currentIndex) return;
    setState(() => _currentIndex = next);
    _scheduleScroll();
  }

  /// Slight smooth rise to the current line (Nur: lines rise and
  /// fade inside the marked area), only while following.
  void _scheduleScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following || !_scrollController.isAttached) return;
      final target = _currentIndex < 0 ? 0 : _currentIndex;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(index: target, alignment: 0.42);
      } else {
        _scrollController.scrollTo(
          index: target,
          alignment: 0.42,
          duration: const Duration(milliseconds: 520),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _resume() {
    setState(() => _following = true);
    _scheduleScroll();
  }

  /// Tap a line: song plays from that line (Nur), same seek maths
  /// as fullscreen lyrics (offset + duration clamp).
  Future<void> _seek(int index) async {
    final player = context.read<BloomeePlayerCubit>().bloomeePlayer;
    final position = lyricSeekPosition(
        widget.state.lyrics.parsedLyrics!.lyrics[index].start,
        _offset,
        player.mediaItem.valueOrNull?.duration ?? Duration.zero);
    _resume();
    await player.seek(position);
    if (mounted) _onPosition(position);
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.state.lyrics.parsedLyrics!.lyrics;
    return LayoutBuilder(
      builder: (context, constraints) {
        final activeFont =
            CoverLyricsPanel.activeFontForWidth(constraints.maxWidth);
        return ClipRRect(
          // Only inside the marked cover area, rounded like it,
          // no separate box/border.
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            children: [
              // Rounded fade at top/bottom edges: lines rise in
              // light at the bottom, fade away very light at top.
              ShaderMask(
                shaderCallback: (rect) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.white,
                    Colors.white,
                    Colors.transparent,
                  ],
                  stops: [0, 0.16, 0.8, 1],
                ).createShader(rect),
                blendMode: BlendMode.dstIn,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    // Target button visible during scrolling (Nur):
                    // shown from scroll start, kept while scrolled
                    // away, hidden again once following resumes.
                    if (notification is ScrollStartNotification &&
                        notification.dragDetails != null &&
                        !_scrolling) {
                      setState(() => _scrolling = true);
                    } else if (notification is ScrollEndNotification &&
                        _scrolling) {
                      setState(() => _scrolling = false);
                    }
                    if (notification is UserScrollNotification &&
                        notification.direction != ScrollDirection.idle &&
                        _following) {
                      setState(() => _following = false);
                    }
                    return false;
                  },
                  child: ScrollablePositionedList.builder(
                    itemScrollController: _scrollController,
                    // Scrollable inside the marked area; lyrics
                    // mode wins over cover volume drag.
                    physics: const BouncingScrollPhysics(),
                    initialScrollIndex: _currentIndex < 0 ? 0 : _currentIndex,
                    initialAlignment: 0.42,
                    itemCount: lines.length,
                    padding: EdgeInsets.fromLTRB(
                      24,
                      constraints.maxHeight * 0.42,
                      24,
                      constraints.maxHeight * 0.55,
                    ),
                    itemBuilder: (context, index) {
                      final active = index == _currentIndex;
                      if (lines[index].text.trim().isEmpty) {
                        return const SizedBox(height: 22);
                      }
                      final distance = (index - _currentIndex).abs();
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Semantics(
                          selected: active,
                          button: true,
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () => _seek(index),
                              borderRadius: BorderRadius.circular(10),
                              child: AnimatedContainer(
                                duration: MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 320),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: active
                                      ? Colors.white.withValues(alpha: 0.14)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: AnimatedDefaultTextStyle(
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 320),
                                  style: Default_Theme.secondoryTextStyle
                                      .copyWith(
                                    // Tuned size: a lyric line wraps
                                    // to at most ~2 lines in the
                                    // cover width, with space around.
                                    fontSize:
                                        active ? activeFont : activeFont * 0.82,
                                    fontWeight: active
                                        ? FontWeight.w900
                                        : FontWeight.w600,
                                    height: 1.35,
                                    letterSpacing: active ? 0.2 : 0,
                                    shadows: active
                                        ? const [
                                            Shadow(
                                                color: Colors.black54,
                                                blurRadius: 12,
                                                offset: Offset(0, 2))
                                          ]
                                        : null,
                                    color: Colors.white.withValues(
                                      alpha: CoverLyricsPanel
                                          .alphaForDistance(distance),
                                    ),
                                  ),
                                  child: Text(
                                    lines[index].text,
                                    // Cap system text scaling so big
                                    // accessibility sizes do not push
                                    // one line into three.
                                    textScaler: MediaQuery.textScalerOf(context)
                                        .clamp(maxScaleFactor: 1.15),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              // Side target button (Nur reference): visible during
              // scrolling and while scrolled away, returns to the
              // current line. Outside the edge-fade ShaderMask so
              // it never fades with the lines.
              Positioned(
                right: 10,
                bottom: 14,
                child: AnimatedOpacity(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 200),
                  opacity: CoverLyricsPanel.targetVisible(
                          following: _following, scrolling: _scrolling)
                      ? 1
                      : 0,
                  child: IgnorePointer(
                    ignoring: !CoverLyricsPanel.targetVisible(
                        following: _following, scrolling: _scrolling),
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: const CircleBorder(),
                      child: IconButton(
                        onPressed: _resume,
                        icon: const Icon(Icons.my_location_rounded,
                            size: 19, color: Colors.white),
                        tooltip: AppLocalizations.of(context)!
                            .lyricsFollowPlayback,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CoverPlainLyrics extends StatelessWidget {
  const _CoverPlainLyrics({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    // Plain lyrics have no timing to sync/seek. Scrollable inside
    // the marked area with the same rounded edge fade, no box.
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: ShaderMask(
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0, 0.1, 0.88, 1],
        ).createShader(rect),
        blendMode: BlendMode.dstIn,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(28, 30, 28, 30),
          child: Text(
            text.trim(),
            textScaler:
                MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
            style: Default_Theme.secondoryTextStyle.copyWith(
              fontSize: 17.5,
              fontWeight: FontWeight.w600,
              height: 1.55,
              color: Colors.white.withValues(alpha: 0.88),
            ),
          ),
        ),
      ),
    );
  }
}
