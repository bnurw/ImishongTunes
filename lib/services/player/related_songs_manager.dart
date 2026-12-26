import 'dart:developer';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/plugin_source_adapter.dart'
    show governPluginRadioTracks;
import 'package:Bloomee/core/intelligence/not_interested.dart'
    show NotInterestedStore;
import 'package:Bloomee/services/not_interested_service.dart';
import 'package:Bloomee/services/player/player_engine.dart';
import 'package:Bloomee/services/plugin/plugin_service.dart';
import 'package:Bloomee/src/rust/api/plugin/commands.dart';
import 'package:rxdart/rxdart.dart';

class RelatedSongsManager {
  final BehaviorSubject<List<Track>> relatedSongs =
      BehaviorSubject<List<Track>>.seeded([]);
  final PluginService _pluginService;
  final Set<String> _fetchedTrackIds = <String>{};

  String? _referenceTrackId;
  String? _referenceLocalId;
  String? _pluginId;
  String? _nextPageToken;
  bool _isFetching = false;
  bool _isExhausted = false;

  /// Appends tracks to the queue (skipping ones already queued).
  void Function(List<Track> items)? onAddQueueItems;

  /// Live queue snapshot for radio governance dedupe (gateway fix
  /// part A). Wired by the player to QueueManager.tracks; null
  /// (tests/other hosts) means dedupe against the seed only.
  List<Track> Function()? queueTracksProvider;

  /// Seed/current track the radio page was fetched for, kept so
  /// governance can apply seed continuity + queue dedupe.
  Track? _seedTrack;

  RelatedSongsManager(this._pluginService);

  /// Tops the queue up with radio tracks for [currentMedia] when it is about
  /// to run out. [remaining] counts the tracks after the current one; it is
  /// read again after each fetch because the queue can change meanwhile.
  Future<void> checkForRelatedSongs({
    required Track currentMedia,
    required int Function() remaining,
    required LoopMode loopMode,
  }) async {
    if (loopMode == LoopMode.all || remaining() > 0) return;

    final autoPlay =
        await SettingsDAO(DBProvider.db).getSettingBool(SettingKeys.autoPlay);
    if (autoPlay != null && !autoPlay) return;

    final parts = tryParseMediaId(currentMedia.id);
    if (parts == null) {
      return;
    }

    if (parts.pluginId == kLocalPluginId) {
      clearRelatedSongs();
      return;
    }

    _seedTrack = currentMedia;
    _syncReferenceState(
      trackId: currentMedia.id,
      pluginId: parts.pluginId,
      localId: parts.localId,
    );

    if (relatedSongs.value.isEmpty) {
      await _fetchNextRadioPage();
    }
    _appendBuffered(remaining);

    if (relatedSongs.value.isEmpty) {
      await _fetchNextRadioPage();
      _appendBuffered(remaining);
    }
  }

  void _appendBuffered(int Function() remaining) {
    if (relatedSongs.value.isNotEmpty && remaining() < 2) {
      onAddQueueItems?.call(relatedSongs.value);
      relatedSongs.add([]);
    }
  }

  void clearRelatedSongs() {
    _seedTrack = null;
    relatedSongs.add([]);
    _fetchedTrackIds.clear();
    _referenceTrackId = null;
    _referenceLocalId = null;
    _pluginId = null;
    _nextPageToken = null;
    _isFetching = false;
    _isExhausted = false;
  }

  void _syncReferenceState({
    required String trackId,
    required String pluginId,
    required String localId,
  }) {
    if (_referenceTrackId == trackId && _pluginId == pluginId) {
      return;
    }

    relatedSongs.add([]);
    _fetchedTrackIds.clear();
    _referenceTrackId = trackId;
    _referenceLocalId = localId;
    _pluginId = pluginId;
    _nextPageToken = null;
    _isFetching = false;
    _isExhausted = false;
  }

  Future<void> _fetchNextRadioPage() async {
    if (_isFetching ||
        _isExhausted ||
        _pluginId == null ||
        _referenceLocalId == null) {
      return;
    }

    _isFetching = true;
    try {
      final response = await _pluginService.execute(
        pluginId: _pluginId!,
        request: PluginRequest.contentResolver(
          ContentResolverCommand.getRadioTracks(
            id: _referenceLocalId!,
            pageToken: _nextPageToken,
          ),
        ),
      );

      // Governance needs the NI store (cached after first load);
      // load failure must never block continuation, so it falls
      // back to taste-profile suppression only.
      NotInterestedStore? hidden;
      try {
        hidden = await NotInterestedService.load();
      } catch (_) {
        hidden = null;
      }
      response.when(
        moreTracks: (pagedTracks) {
          final uniqueTracks = pagedTracks.items.where((track) {
            return _fetchedTrackIds.add(track.id);
          }).toList(growable: false);

          // Gateway fix part A: radio continuation is governed
          // (taste ranking, NI/suppression, quality gate, dedupe
          // vs queue/history) instead of raw plugin order. The
          // original Track objects are returned, so playback is
          // unchanged. Fail-open: any governance error buffers
          // the raw page exactly as before -- continuation must
          // never break because ranking did.
          var governed = uniqueTracks;
          try {
            governed = governPluginRadioTracks(
              uniqueTracks,
              pluginId: _pluginId!,
              profile: FeedEngine.instance.profile,
              queueTracks: queueTracksProvider?.call() ?? const [],
              seedTrack: _seedTrack,
              hidden: hidden,
              config: FeedEngine.instance.configStore.global,
              qualityGateEnabled:
                  FeedEngine.instance.configStore.qualityGateEnabled,
            );
          } catch (e) {
            log('Radio governance failed, raw order kept: $e',
                name: 'RelatedSongsManager');
          }

          if (governed.isNotEmpty) {
            relatedSongs.add([...relatedSongs.value, ...governed]);
            log(
              'Buffered ${governed.length} governed related songs '
              '(${uniqueTracks.length} fetched)',
              name: 'RelatedSongsManager',
            );
          }

          _nextPageToken = pagedTracks.nextPageToken;
          // No next page = exhausted, even if this page buffered
          // tracks; refetching page one only to id-dedupe it was
          // a wasted plugin call on the next timer tick.
          _isExhausted = pagedTracks.nextPageToken == null;
        },
        trackDetails: (_) {},
        albumDetails: (_) {},
        artistDetails: (_) {},
        playlistDetails: (_) {},
        streams: (_) {},
        search: (_) {},
        moreAlbums: (_) {},
        homeSections: (_) {},
        loadMoreItems: (_) {},
        charts: (_) {},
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
    } catch (e) {
      log('Failed to get related songs: $e', name: 'RelatedSongsManager');
    } finally {
      _isFetching = false;
    }
  }

  void dispose() {
    relatedSongs.close();
  }
}
