import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../intelligence/self_healing.dart';
import 'listener_signals.dart';
import 'taste_profile.dart';
import 'thresholds.dart';

/// Step 6: exposure tracking + fatigue + quality metrics + resource
/// caps (plan 2.5 + 2.8), plus real-event counters feeding Step 5's
/// [HealthSample].
///
/// Hard rule (2.5): an impression is NEVER a play or taste signal.
/// Nothing in this file writes to [TasteProfile]; exposure feeds only
/// fatigue/cooldown. Six events are kept separate (P1-4): impression
/// ([ExposureKind.shown], legacy name), visibility
/// ([ExposureKind.visible], duration + visible fraction), dwell
/// ([ExposureKind.dwell], or a visible event meeting the dwell
/// bar), click ([ExposureKind.click], a tap -- not a play), play
/// ([ExposureKind.played], playback actually started) and
/// completion ([ExposureKind.completion], listened through, with
/// ratio). A quick scroll past a card is not a dwell, and neither
/// is a rejection. Only dwell-without-play feeds fatigue; an
/// impression or click alone changes nothing.

/// Resource caps (plan 2.8). Starting numbers, grounded in sizes that
/// already exist in the code — NOT proven values; tune with real
/// device data (Nur correction 3). Rationale per cap:
abstract final class ResourceCaps {
  /// Existing `capPool` default in feed_hardening.dart; kept as-is.
  static const int candidatePool = 500;

  /// Exposure events kept. A feed session shows tens of cards, so
  /// 2000 covers weeks of shelves while staying a small JSON file
  /// (each event ~120 bytes -> ~240 KB worst case).
  static const int exposureHistoryEvents = 2000;

  /// Matches Thresholds.retentionDays (45), the existing retention
  /// horizon; older exposure no longer says anything about fatigue.
  static const int exposureHistoryDays = Thresholds.retentionDays;

  /// Taste signal events: existing _prune already drops >90 days;
  /// this bounds count too, so heavy use cannot grow the file
  /// without limit inside that window.
  static const int tasteEvents = 5000;
  static const int tasteEventDays = 90;

  /// Offline event queue (Step 7 sync). No queue exists at HEAD yet;
  /// this is the cap it must adopt: FIFO, oldest dropped first when
  /// full (see [BoundedQueue]), drops counted, never silent growth.
  static const int offlineQueueEvents = 1000;

  /// PlaybackResolver cache entries. TTL already existed (30 days,
  /// discovery.dart) but count was unbounded; 500 small entries
  /// (~200 bytes each) is ~100 KB.
  static const int resolverCacheEntries = 500;
  static const int resolverCacheDays = 30;
}

/// Bounded FIFO queue: when full, the OLDEST entry is dropped to make
/// room (plan 2.8 decision for Step 6/7) and the drop is counted so
/// loss is visible, never silent. Newest data is the most valuable
/// for taste sync, so new events are never refused.
class BoundedQueue<T> {
  final int capacity;
  final List<T> _items = [];
  int droppedCount = 0;
  BoundedQueue({this.capacity = ResourceCaps.offlineQueueEvents});

  int get length => _items.length;
  List<T> get items => List.unmodifiable(_items);

  void add(T item) {
    _items.add(item);
    while (_items.length > capacity) {
      _items.removeAt(0);
      droppedCount++;
    }
  }

  T? takeFirst() => _items.isEmpty ? null : _items.removeAt(0);
}

/// Order is persisted (JSON index): shown/visible/played keep their
/// original indices; dwell/click/completion are appended so stored
/// history from before P1-4 still decodes identically.
enum ExposureKind { shown, visible, played, dwell, click, completion }

/// How a visible event reads: flashed past while scrolling, or
/// actually dwelt on. Boundary = existing viewable threshold
/// (Thresholds.viewableDurationMs, 1000 ms at >=50% visible).
enum VisibilityClass { quickScroll, dwell }

/// Dwell needs BOTH the duration bar and, when the caller measured
/// it, at least half the card actually on screen. A null fraction
/// is a legacy caller that could not measure geometry; duration
/// alone decides, as before.
VisibilityClass classifyVisible(Duration visibleFor,
        {double? visibleFraction}) =>
    visibleFor.inMilliseconds >= Thresholds.viewableDurationMs &&
            (visibleFraction == null || visibleFraction >= 0.5)
        ? VisibilityClass.dwell
        : VisibilityClass.quickScroll;

double? _clamp01(double? v) =>
    v == null || v.isNaN ? null : v.clamp(0.0, 1.0).toDouble();

class ExposureEvent {
  final ExposureKind kind;
  final String trackId;
  final String artist;
  final String? sectionId;

  /// Reason code from composition (plan 2.4), e.g. 'taste_probe' for
  /// Step 5 feed-mix probe tracks. Probe exposure is counted
  /// separately and never treated as rejection/fatigue: the user was
  /// deliberately shown a weaker match to learn from a tap, so not
  /// tapping it must not punish the track or artist.
  final String? reasonCode;
  final Duration visibleFor; // only meaningful for visible/dwell

  /// Fraction of the card actually on screen (0..1) at its peak,
  /// measured from real geometry by the UI. Null = not measured
  /// (legacy callers); never guessed.
  final double? visibleFraction;

  /// Listened ratio 0..1 for played/completion when known.
  final double? listenedRatio;
  final DateTime at;

  /// P0-1 origin of the PLAY this event relates to, when known.
  /// Impression/visibility/dwell are not plays and carry null --
  /// a feed surface is not 'programmed' by itself (manual tap =
  /// active, autoplay = programmed; resolvePlayOrigin decides).
  /// Click carries active (the tap was the user's). Played/
  /// completion carry the real origin from the signal path.
  final PlayOrigin? origin;

  ExposureEvent({
    required this.kind,
    required this.trackId,
    required this.artist,
    this.sectionId,
    this.reasonCode,
    this.visibleFor = Duration.zero,
    double? visibleFraction,
    double? listenedRatio,
    this.origin,
    DateTime? at,
  })  : visibleFraction = _clamp01(visibleFraction),
        listenedRatio = _clamp01(listenedRatio),
        at = at ?? DateTime.now();

  /// Dwell-without-play fatigue only ever comes from programmed
  /// exposure (P0-1): dwelling on a song you searched for yourself
  /// is not the feed failing to convert.
  bool get countsForFatigue => origin != PlayOrigin.active;

  bool get isProbe => reasonCode == 'taste_probe';

  /// Impression = the card entered the screen at all. Never taste,
  /// never fatigue, never a play.
  bool get isImpression => kind == ExposureKind.shown;

  /// Dwell = explicit dwell event, or a visibility event meeting
  /// the duration + fraction bar.
  bool get isDwell =>
      kind == ExposureKind.dwell ||
      (kind == ExposureKind.visible &&
          classifyVisible(visibleFor, visibleFraction: visibleFraction) ==
              VisibilityClass.dwell);

  VisibilityClass? get visibility =>
      kind == ExposureKind.visible || kind == ExposureKind.dwell
          ? classifyVisible(visibleFor, visibleFraction: visibleFraction)
          : null;

  Map<String, dynamic> toJson() => {
        'k': kind.index,
        'id': trackId,
        'a': artist,
        's': sectionId,
        'r': reasonCode,
        'v': visibleFor.inMilliseconds,
        'at': at.millisecondsSinceEpoch,
        if (origin != null) 'o': origin!.name,
        if (visibleFraction != null) 'vf': visibleFraction,
        if (listenedRatio != null) 'lr': listenedRatio,
      };

  static ExposureEvent? tryFromJson(Object? raw) {
    try {
      if (raw is! Map) return null;
      final k = raw['k'];
      final at = raw['at'];
      if (k is! int || k < 0 || k >= ExposureKind.values.length) {
        return null;
      }
      if (at is! int) return null;
      final id = '${raw['id'] ?? ''}';
      if (id.isEmpty) return null;
      final v = raw['v'];
      return ExposureEvent(
        kind: ExposureKind.values[k],
        trackId: id,
        artist: '${raw['a'] ?? ''}',
        sectionId: raw['s'] is String ? raw['s'] as String : null,
        reasonCode: raw['r'] is String ? raw['r'] as String : null,
        visibleFor: Duration(milliseconds: v is int && v >= 0 ? v : 0),
        visibleFraction: raw['vf'] is num
            ? (raw['vf'] as num).toDouble()
            : null,
        listenedRatio:
            raw['lr'] is num ? (raw['lr'] as num).toDouble() : null,
        origin: playOriginFromName(raw['o']),
        at: DateTime.fromMillisecondsSinceEpoch(at),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Bounded exposure history. Fatigue/cooldown only — see file header.
class ExposureHistory {
  static const int schemaVersion = 1;
  final List<ExposureEvent> events = [];
  String? lastRecoveryNote;

  void _add(ExposureEvent e) {
    events.add(e);
    prune(now: e.at);
  }

  /// (a) Impression: card actually entered the screen (real
  /// geometry, fraction > 0). Not a view-duration, not a play,
  /// never a taste signal.
  void recordShown({
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    double? visibleFraction,
    PlayOrigin? origin,
    DateTime? at,
  }) =>
      _add(ExposureEvent(
        kind: ExposureKind.shown,
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        visibleFraction: visibleFraction,
        origin: origin,
        at: at,
      ));

  /// Alias with the P1-4 name; same event as [recordShown].
  void recordImpression({
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    double? visibleFraction,
    PlayOrigin? origin,
    DateTime? at,
  }) =>
      recordShown(
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        visibleFraction: visibleFraction,
        origin: origin,
        at: at,
      );

  /// (b) Visibility: card was at least half on screen for
  /// [visibleFor], peaking at [visibleFraction]. Quick scroll and
  /// dwell are distinguished by [classifyVisible] at read time.
  void recordVisible({
    required String trackId,
    required String artist,
    required Duration visibleFor,
    String? sectionId,
    String? reasonCode,
    double? visibleFraction,
    PlayOrigin? origin,
    DateTime? at,
  }) =>
      _add(ExposureEvent(
        kind: ExposureKind.visible,
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        visibleFor: visibleFor,
        visibleFraction: visibleFraction,
        origin: origin,
        at: at,
      ));

  /// (c) Dwell: caller measured the card dwelling. If the numbers
  /// do not actually meet the dwell bar (duration + fraction), the
  /// event is honestly downgraded to a visibility event instead of
  /// inflating fatigue. The feed UI emits visibility only and lets
  /// classification derive dwell, so nothing is double-counted.
  void recordDwell({
    required String trackId,
    required String artist,
    required Duration visibleFor,
    String? sectionId,
    String? reasonCode,
    double? visibleFraction,
    PlayOrigin? origin,
    DateTime? at,
  }) {
    final meetsBar = classifyVisible(visibleFor,
            visibleFraction: visibleFraction) ==
        VisibilityClass.dwell;
    _add(ExposureEvent(
      kind: meetsBar ? ExposureKind.dwell : ExposureKind.visible,
      trackId: trackId,
      artist: artist,
      sectionId: sectionId,
      reasonCode: reasonCode,
      visibleFor: visibleFor,
      visibleFraction: visibleFraction,
      origin: origin,
      at: at,
    ));
  }

  /// (d) Click: the user tapped the card. A click is interest, not
  /// a play -- playback may still fail or be skipped instantly, so
  /// it neither clears dwell fatigue nor counts as played.
  void recordClick({
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    // A click IS a user tap: active by definition, whatever the
    // surface. (The play it may start is classified separately.)
    PlayOrigin? origin = PlayOrigin.active,
    DateTime? at,
  }) =>
      _add(ExposureEvent(
        kind: ExposureKind.click,
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        origin: origin,
        at: at,
      ));

  /// (e) Play: playback actually started. Recorded here only so
  /// exposure conversion can be measured and dwell fatigue can
  /// clear; taste still comes solely from the real playback signal
  /// path (TasteProfile.record).
  void recordPlayed({
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    double? listenedRatio,
    PlayOrigin origin = PlayOrigin.unknown,
    DateTime? at,
  }) =>
      _add(ExposureEvent(
        kind: ExposureKind.played,
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        listenedRatio: listenedRatio,
        origin: origin,
        at: at,
      ));

  /// (f) Completion: the track was listened through (separate from
  /// play-start; a play that is skipped at 5% is played, never
  /// completed). [listenedRatio] is recorded when known.
  void recordCompletion({
    required String trackId,
    required String artist,
    String? sectionId,
    String? reasonCode,
    double? listenedRatio,
    PlayOrigin origin = PlayOrigin.unknown,
    DateTime? at,
  }) =>
      _add(ExposureEvent(
        kind: ExposureKind.completion,
        trackId: trackId,
        artist: artist,
        sectionId: sectionId,
        reasonCode: reasonCode,
        listenedRatio: listenedRatio,
        origin: origin,
        at: at,
      ));

  /// Enforce size + age caps; newest data always survives.
  void prune({DateTime? now}) {
    final cutoff = (now ?? DateTime.now())
        .subtract(const Duration(days: ResourceCaps.exposureHistoryDays));
    events.removeWhere((e) => e.at.isBefore(cutoff));
    if (events.length > ResourceCaps.exposureHistoryEvents) {
      events.removeRange(
          0, events.length - ResourceCaps.exposureHistoryEvents);
    }
  }

  int countOf(ExposureKind kind, {bool? probe}) => events
      .where((e) => e.kind == kind && (probe == null || e.isProbe == probe))
      .length;

  /// Dwell-without-play fatigue for one track, 0..0.3. Only dwells
  /// count (quick scrolls are not evidence of anything), probe
  /// exposure never counts, and a play after the dwells clears it:
  /// only dwells since the last play of this track matter.
  double trackFatigue(String trackId, {DateTime? now}) {
    final since = _lastPlayedAt(trackId);
    final dwells = events.where((e) =>
        e.trackId == trackId &&
        e.countsForFatigue &&
        !e.isProbe &&
        e.isDwell &&
        (since == null || e.at.isAfter(since))).length;
    return math.min(0.3, dwells * 0.05);
  }

  /// Same idea per artist, 0..0.3, for shelf-level fatigue.
  double artistFatigue(String artist) {
    final dwells = events.where((e) =>
        e.artist == artist &&
        e.countsForFatigue &&
        !e.isProbe &&
        e.isDwell).length;
    // A play-start and its completion are one play, not two
    // credits; a completion recorded without a play-start (signal
    // path) still credits once. Impressions/clicks never credit.
    final playedCount = events
        .where((e) => e.artist == artist && e.kind == ExposureKind.played)
        .length;
    final completionCount = events
        .where(
            (e) => e.artist == artist && e.kind == ExposureKind.completion)
        .length;
    final plays = math.max(playedCount, completionCount);
    final net = math.max(0, dwells - plays * 3);
    return math.min(0.3, net * 0.02);
  }

  DateTime? _lastPlayedAt(String trackId) {
    DateTime? last;
    for (final e in events) {
      // Play-start or completion clears dwell fatigue; an
      // impression or click alone never does.
      if (e.trackId == trackId &&
          (e.kind == ExposureKind.played ||
              e.kind == ExposureKind.completion)) {
        if (last == null || e.at.isAfter(last)) last = e.at;
      }
    }
    return last;
  }

  /// Replace contents with [other]'s (persistence load into an
  /// engine-owned instance other code already references).
  void adopt(ExposureHistory other) {
    events
      ..clear()
      ..addAll(other.events);
    lastRecoveryNote = other.lastRecoveryNote;
    prune();
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'events': events.map((e) => e.toJson()).toList(),
      };

  /// All-or-nothing apply. False = shape not recognisable (caller
  /// quarantines + resets); individual bad entries are dropped.
  bool tryApplyJson(Map<String, dynamic> raw) {
    if (raw['schemaVersion'] != schemaVersion) return false;
    final list = raw['events'];
    if (list is! List) return false;
    final parsed = <ExposureEvent>[
      for (final e in list)
        if (ExposureEvent.tryFromJson(e) != null)
          ExposureEvent.tryFromJson(e)!,
    ];
    events
      ..clear()
      ..addAll(parsed);
    prune();
    return true;
  }
}

/// File persistence for [ExposureHistory]: atomic save; corrupt
/// history is quarantined (copy kept, never silently deleted) and
/// reset to empty so the feed keeps running with neutral fatigue
/// (plan 2.5 failure rule). Path injectable for tests.
class ExposureHistoryStore {
  final File file;
  ExposureHistoryStore(this.file);

  Future<void> save(ExposureHistory history) async {
    try {
      history.prune();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(history.toJson()), flush: true);
      // Validate before activating; keep previous good as .bak.
      final check = ExposureHistory();
      final decoded = jsonDecode(await tmp.readAsString());
      if (decoded is! Map<String, dynamic> ||
          !check.tryApplyJson(decoded)) {
        await tmp.delete().catchError((_) => tmp);
        return;
      }
      // Only a previous GOOD file becomes .bak. Copying blindly
      // would overwrite the last good backup with the corrupt main
      // file during corrupt-reset recovery (load() -> save()).
      if (await _isValidHistoryFile(file)) {
        await file.copy('${file.path}.bak');
      }
      await tmp.rename(file.path);
    } catch (_) {}
  }

  Future<bool> _isValidHistoryFile(File f) async {
    try {
      if (!await f.exists()) return false;
      final decoded = jsonDecode(await f.readAsString());
      return decoded is Map<String, dynamic> &&
          ExposureHistory().tryApplyJson(decoded);
    } catch (_) {
      return false;
    }
  }

  Future<ExposureHistory> load() async {
    final history = ExposureHistory();
    if (!await file.exists()) return history;
    final String raw;
    try {
      raw = await file.readAsString();
    } catch (_) {
      // Genuinely unreadable (I/O): neutral fatigue, no crash.
      // Nothing was read, so there is nothing to quarantine.
      history.lastRecoveryNote = 'exposure history unreadable, reset';
      return history;
    }
    // Unparseable JSON is CORRUPT, not unreadable: it must go
    // through quarantine + .bak restore below. (Previously
    // jsonDecode threw into the outer catch, so a '{broken' file
    // was reported 'unreadable, reset', never quarantined, and a
    // good .bak was never restored.)
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      decoded = null;
    }
    if (decoded is Map<String, dynamic> &&
        history.tryApplyJson(decoded)) {
      return history;
    }
    // Corrupt: quarantine a copy (never delete), try .bak, else
    // reset -- feed continues with neutral fatigue either way.
    history.events.clear();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    var quarantined = true;
    try {
      await file.copy('${file.path}.corrupt-$stamp');
    } catch (_) {
      quarantined = false;
    }
    final quarantineNote =
        quarantined ? 'quarantined' : 'quarantine failed';
    final bak = File('${file.path}.bak');
    if (await bak.exists()) {
      try {
        final bakDecoded = jsonDecode(await bak.readAsString());
        if (bakDecoded is Map<String, dynamic> &&
            history.tryApplyJson(bakDecoded)) {
          history.lastRecoveryNote =
              'exposure history corrupt, $quarantineNote, .bak restored';
          return history;
        }
      } catch (_) {}
    }
    history.events.clear();
    history.lastRecoveryNote =
        'exposure history corrupt, $quarantineNote+reset';
    await save(history);
    return history;
  }
}

/// On-device quality metrics from real events only (plan Step 6).
/// Rates are null below [minSample] relevant events — no fake
/// numbers, no decision on a handful of plays. Counts always shown.
class QualityMetrics {
  final int plays; // playComplete + repeat
  final int skips;
  final int replays; // repeat signals
  final int discoveryPlays; // first-ever play of a track in window
  final int distinctArtistsPlayed;
  final int errors; // generation failures + invalid + exceptions
  final int errorDenominator; // generation attempts + sessions
  final int minSample;

  const QualityMetrics({
    required this.plays,
    required this.skips,
    required this.replays,
    required this.discoveryPlays,
    required this.distinctArtistsPlayed,
    required this.errors,
    required this.errorDenominator,
    this.minSample = 30,
  });

  int get playOutcomes => plays + skips;
  bool get hasEnoughSample => playOutcomes >= minSample;

  double? get playThroughRate =>
      hasEnoughSample ? plays / playOutcomes : null;
  double? get skipRate => hasEnoughSample ? skips / playOutcomes : null;
  double? get replayRate =>
      plays >= minSample ? replays / plays : null;
  double? get discoveryRate =>
      plays >= minSample ? discoveryPlays / plays : null;

  /// Distinct artists per play, 0..1 (1 = every play a new artist).
  double? get diversity =>
      plays >= minSample ? distinctArtistsPlayed / plays : null;

  double? get errorRate => errorDenominator >= minSample
      ? errors / errorDenominator
      : null;
}

QualityMetrics computeQualityMetrics({
  required List<SignalEvent> signals,
  HealthCounters? health,
  int minSample = 30,
}) {
  final ordered = [...signals]..sort((a, b) => a.at.compareTo(b.at));
  var plays = 0, skips = 0, replays = 0, discovery = 0;
  final playedTracks = <String>{};
  final artists = <String>{};
  for (final e in ordered) {
    switch (e.type) {
      case SignalType.playComplete:
      case SignalType.repeat:
        plays++;
        if (e.type == SignalType.repeat) replays++;
        if (playedTracks.add(e.trackId)) discovery++;
        artists.add(e.artist);
      case SignalType.skip:
        skips++;
      default:
        break; // impressions etc. are not quality outcomes
    }
  }
  final h = health;
  return QualityMetrics(
    plays: plays,
    skips: skips,
    replays: replays,
    discoveryPlays: discovery,
    distinctArtistsPlayed: artists.length,
    errors: h == null
        ? 0
        : h.generationFailures + h.invalidFeeds + h.exceptions,
    errorDenominator: h == null ? 0 : h.generationAttempts + h.sessions,
    minSample: minSample,
  );
}

/// Real-event counters feeding Step 5's [HealthSample] (its NOTE
/// left this wiring to Step 6). Small service other steps call at
/// the point the event actually happens; it never touches playback.
/// [recordPlaybackInterference] is the hook point: feed/player
/// integration calls it if feed work ever delays, pauses or
/// otherwise interferes with playback — it only counts.
class HealthCounters {
  int sessions = 0;
  int crashes = 0;
  int exceptions = 0;
  int invalidFeeds = 0;
  int generationSuccesses = 0;
  int generationFailures = 0;
  int playbackInterferences = 0;
  int configValidationFailures = 0;
  int plays = 0;
  int skips = 0;

  int get generationAttempts => generationSuccesses + generationFailures;

  void recordSessionStart() => sessions++;
  void recordCrash() => crashes++;
  void recordException() => exceptions++;
  void recordInvalidFeed() => invalidFeeds++;
  void recordFeedGeneration({required bool success}) =>
      success ? generationSuccesses++ : generationFailures++;
  void recordPlaybackInterference() => playbackInterferences++;
  void recordConfigValidationFailure() => configValidationFailures++;
  void recordPlay() => plays++;
  void recordSkip() => skips++;

  HealthSample snapshot() => HealthSample(
        sessions: sessions,
        crashes: crashes,
        exceptions: exceptions,
        invalidFeeds: invalidFeeds,
        generationFailures: generationFailures,
        playbackInterferences: playbackInterferences,
        configValidationFailures: configValidationFailures,
        plays: plays,
        skips: skips,
      );

  /// Start a fresh measurement window (e.g. after a config change,
  /// so a sample describes one config version, plan 2.10).
  void reset() {
    sessions = crashes = exceptions = invalidFeeds = 0;
    generationSuccesses = generationFailures = 0;
    playbackInterferences = configValidationFailures = 0;
    plays = skips = 0;
  }
}
