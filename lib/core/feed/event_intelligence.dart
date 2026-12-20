import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Unified Event Intelligence — 100% on-device.
/// Critical events persist immediately; impressions buffer + batch flush.
enum EventType {
  searchSubmitted, searchRefined, searchResultImpression,
  searchResultClicked, searchResultPlayed, searchResultDownloaded,
  searchAbandoned, searchSuggestionSelected,
  playStarted, playPaused, playResumed, trackCompleted, trackSkipped,
  trackReplayed, trackRepeated, queueAdded, queueRemoved,
  screenViewed, sectionImpression, shelfImpression, contentClicked,
  artistViewed, albumViewed, playlistViewed, categoryViewed,
  contentLiked, contentUnliked, notInterested, contentHidden,
  contentShared, playlistAdded, playlistRemoved,
  downloadRequested, downloadStarted, downloadCompleted, downloadFailed,
  downloadCancelled, downloadDeleted, downloadedTrackPlayed,
  downloadedTrackReplayed,
  favoriteAdded, favoriteRemoved, playlistCreated, playlistUpdated,
  playlistDeleted, trackSaved, trackRemoved, artistFollowed,
  libraryTrackPlayed,
}

const _critical = {
  EventType.contentLiked, EventType.contentUnliked,
  EventType.downloadCompleted, EventType.notInterested,
  EventType.playlistAdded, EventType.playlistRemoved,
  EventType.favoriteAdded, EventType.favoriteRemoved,
  EventType.playlistCreated, EventType.playlistDeleted,
};

class AppEvent {
  final String eventId;
  final EventType type;
  final String? contentId, contentType, artistId, albumId, playlistId;
  final String? categoryId, sourceScreen, sourceSection, sessionId;
  final int timestamp;
  final Map<String, Object?> payload; // compact only
  final int schemaVersion = 1;
  AppEvent(this.type,
      {this.contentId, this.contentType, this.artistId, this.albumId,
      this.playlistId, this.categoryId, this.sourceScreen,
      this.sourceSection, this.sessionId,
      this.payload = const {}})
      : eventId = '${DateTime.now().microsecondsSinceEpoch}-${type.name}',
        timestamp = DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> toJson() => {
        'eventId': eventId, 'type': type.name, 'contentId': contentId,
        'contentType': contentType, 'artistId': artistId,
        'albumId': albumId, 'playlistId': playlistId,
        'categoryId': categoryId, 'sourceScreen': sourceScreen,
        'sourceSection': sourceSection, 'sessionId': sessionId,
        'timestamp': timestamp, 'payload': payload,
        'schemaVersion': schemaVersion,
      };
}

class EventIntelligence {
  static final instance = EventIntelligence._();
  EventIntelligence._();
  final _buffer = <AppEvent>[];
  final _seen = <String>{};
  Timer? _timer;
  static const maxBuffer = 200;
  static const retentionDays = 45;

  void start() {
    _timer ??= Timer.periodic(
        const Duration(seconds: 20), (_) => flush());
  }

  void track(AppEvent e) {
    // Dedup: same type+content within same second = duplicate callback.
    final key = '${e.type.name}:${e.contentId}:${e.timestamp ~/ 1000}';
    if (!_seen.add(key)) return;
    if (_critical.contains(e.type)) {
      _persist([e]); // immediate, background
    } else {
      _buffer.add(e);
      if (_buffer.length >= maxBuffer) flush();
    }
  }

  Future<void> flush() async {
    if (_buffer.isEmpty) return;
    final batch = List<AppEvent>.from(_buffer);
    _buffer.clear();
    await _persist(batch);
  }

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/events.jsonl');
  }

  Future<void> _persist(List<AppEvent> events) async {
    try {
      final f = await _file();
      final sink = f.openWrite(mode: FileMode.append);
      for (final e in events) {
        sink.writeln(jsonEncode(e.toJson()));
      }
      await sink.close();
    } catch (_) {}
  }

  /// Retention: drop raw events older than [retentionDays].
  /// Never touches library/favorites/downloads.
  Future<void> cleanup() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final cutoff = DateTime.now()
          .subtract(const Duration(days: retentionDays))
          .millisecondsSinceEpoch;
      final lines = await f.readAsLines();
      final kept = lines.where((l) {
        try {
          return (jsonDecode(l)['timestamp'] as int) >= cutoff;
        } catch (_) {
          return false;
        }
      }).toList();
      await f.writeAsString(kept.join('\n'));
    } catch (_) {}
  }
}
