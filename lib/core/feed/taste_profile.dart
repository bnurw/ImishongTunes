import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:path_provider/path_provider.dart';

import '../intelligence/personal_lens.dart';
import 'exposure_tracking.dart' show ResourceCaps;
import 'listener_signals.dart';

export 'listener_signals.dart'
    show ArtistSegment, PlayOrigin, PlayOriginDetail, classifyPlayOrigin;

enum SignalType { search, trackClick, playStart, playComplete, repeat, skip, like, dislike, addToPlaylist, notInterested, artistSkip, impression }
enum TimeBucket { morning, afternoon, evening, night }

TimeBucket bucketOf(DateTime t) =>
    t.hour < 12 ? TimeBucket.morning : t.hour < 17 ? TimeBucket.afternoon : t.hour < 21 ? TimeBucket.evening : TimeBucket.night;

class SignalEvent {
  final SignalType type; final String trackId; final String artist;
  final String? language; final DateTime at; final double listenedRatio;

  /// P0-1: how this play was reached. Null = stored before P0-1
  /// (legacy, neutral weight); [PlayOrigin.unknown] = recorded
  /// now without a known origin (programmed weight, conservative).
  final PlayOrigin? origin;

  /// Full origin detail (entry + initiation + context) when the
  /// real caller recorded it; [origin] is derived from it.
  final PlayOriginDetail? originDetail;
  SignalEvent(this.type, this.trackId, this.artist, {this.language, DateTime? at, this.listenedRatio = 0, PlayOrigin? origin, this.originDetail}) : origin = originDetail?.origin ?? origin, at = at ?? DateTime.now();
  Map<String, dynamic> toJson() => {'t': type.index, 'id': trackId, 'a': artist, 'l': language, 'at': at.millisecondsSinceEpoch, 'r': listenedRatio, if (origin != null) 'o': origin!.name, if (originDetail != null) 'od': originDetail!.toJson()};
  factory SignalEvent.fromJson(Map<String, dynamic> m) => SignalEvent(SignalType.values[m['t'] as int], '${m['id']}', '${m['a']}', language: m['l'] as String?, at: DateTime.fromMillisecondsSinceEpoch(m['at'] as int), listenedRatio: (m['r'] as num?)?.toDouble() ?? 0, origin: playOriginFromName(m['o']), originDetail: PlayOriginDetail.fromJson(m['od']));

  /// Tolerant parse for stored data: a single bad entry returns null
  /// instead of losing the whole profile.
  static SignalEvent? tryFromJson(Object? raw) {
    try {
      if (raw is! Map) return null;
      final m = Map<String, dynamic>.from(raw);
      final t = m['t'];
      final at = m['at'];
      if (t is! int || t < 0 || t >= SignalType.values.length) return null;
      if (at is! int) return null;
      return SignalEvent(
        SignalType.values[t],
        '${m['id'] ?? ''}',
        '${m['a'] ?? ''}',
        language: m['l'] is String ? m['l'] as String : null,
        at: DateTime.fromMillisecondsSinceEpoch(at),
        listenedRatio: (m['r'] as num?)?.toDouble() ?? 0,
        // Missing/invalid origin in old history -> null (neutral),
        // never a crash and never guessed active.
        origin: playOriginFromName(m['o']),
        originDetail: PlayOriginDetail.fromJson(m['od']),
      );
    } catch (_) {
      return null;
    }
  }
}

/// On-device taste profile, three layers (Step 2):
/// - long-term ([artistAffinity]): only moves once evidence accumulates
///   for an artist, or on an explicit negative (dislike/notInterested).
/// - short-term ([shortTermArtist]): recent interest, 3-day half-life.
/// - session ([sessionArtist]): this sitting's interest, expires after
///   [sessionTtl]; rapid interest (search then play) boosts this layer
///   and short-term, never long-term directly.
/// appLanguage is NEVER read here. countryCode only for trending;
/// musicLanguages unlimited dynamic map.
///
/// Persistence (schema v2) is migration-protected: save writes a temp
/// file, validates it, keeps the previous file as `.bak`, then renames
/// atomically. Load never half-applies: it parses into locals first,
/// migrates v1 in memory, quarantines corrupt data (never deletes it),
/// and falls back to the `.bak` copy before giving up.
class TasteProfile {
  static const int schemaVersion = 2;

  /// Positive signals needed before long-term taste moves for an artist.
  static const int evidenceThreshold = 3;
  static const Duration sessionTtl = Duration(hours: 6);
  static const Duration rapidInterestWindow = Duration(minutes: 30);

  String? countryCode;

  /// P0-1 origin weights, fed from SafeConfigStore by FeedEngine
  /// (defaults match GlobalConfig defaults so direct callers and
  /// tests get audit behaviour without config wiring).
  double activePlayWeight = 1.0;
  double programmedPlayWeight = 0.6;
  final Map<String, double> musicLanguages = {};

  /// Long-term artist taste (the pre-Step-2 map, name kept for callers).
  final Map<String, double> artistAffinity = {};
  final Map<String, double> shortTermArtist = {};
  final Map<String, double> sessionArtist = {};

  /// Positive-signal count per artist; gates long-term movement.
  final Map<String, int> artistEvidence = {};

  /// Positive delta held back until [evidenceThreshold] is reached.
  final Map<String, double> _pendingLongTerm = {};
  final Map<String, DateTime> _shortUpdatedAt = {};
  final Map<String, DateTime> _lastSearchAt = {};
  DateTime _sessionStartedAt = DateTime.now();

  final Map<String, double> tempArtistPenalty = {};
  final Set<String> suppressed = {};
  final List<SignalEvent> events = [];
  final Map<String, DateTime> lastPlayed = {};
  final Map<String, int> playCounts = {};

  /// Set when load recovered from backup/quarantine, for honest reporting.
  String? lastRecoveryNote;

  double _decay(DateTime at) {
    final days = DateTime.now().difference(at).inHours / 24;
    return pow(0.5, days / 14).toDouble(); // 14-day half-life
  }

  void _expireSessionIfStale(DateTime now) {
    if (now.difference(_sessionStartedAt) > sessionTtl) {
      sessionArtist.clear();
      _sessionStartedAt = now;
    }
  }

  /// Blended affinity used for ranking: long-term is the base,
  /// short-term and session interest tilt it (see [PersonalLens]).
  double blendedArtistAffinity(String artist) => PersonalLens.blendedAffinity(
        longTerm: artistAffinity[artist] ?? 0,
        shortTerm: shortTermArtist[artist] ?? 0,
        session: sessionArtist[artist] ?? 0,
      );

  double get maxBlendedAffinity {
    final artists = <String>{
      ...artistAffinity.keys,
      ...shortTermArtist.keys,
      ...sessionArtist.keys,
    };
    var best = 0.0;
    for (final a in artists) {
      final v = blendedArtistAffinity(a);
      if (v > best) best = v;
    }
    return best;
  }

  void record(SignalEvent e) {
    // Step 6 (plan 2.5): an impression is NEVER a play/taste signal.
    // It is not stored here at all; exposure lives in
    // ExposureHistory and feeds fatigue/cooldown only.
    if (e.type == SignalType.impression) return;
    events.add(e);
    _expireSessionIfStale(e.at);
    // Not-Interested is idempotent per track and reversible by a
    // strong ACTIVE signal: liking, playlisting, or choosing to
    // play a suppressed track to completion lifts the suppression.
    // Programmed/autoplay completion never does -- the user did not
    // choose it. (Before: suppression was permanent and every
    // repeat NI stacked another -10 on the artist.)
    final explicitNegativeEarly =
        e.type == SignalType.notInterested || e.type == SignalType.dislike;
    final alreadySuppressed = suppressed.contains(e.trackId);
    if (!explicitNegativeEarly &&
        alreadySuppressed &&
        (e.type == SignalType.like ||
            e.type == SignalType.addToPlaylist ||
            ((e.type == SignalType.playComplete ||
                    e.type == SignalType.repeat) &&
                e.origin == PlayOrigin.active))) {
      suppressed.remove(e.trackId);
    }
    final w = _decay(e.at);
    double baseDelta = switch (e.type) {
      SignalType.playComplete => 3, SignalType.repeat => 5,
      SignalType.like || SignalType.addToPlaylist => 6,
      SignalType.search => 4, SignalType.notInterested || SignalType.dislike => -10,
      SignalType.skip => e.listenedRatio < 0.2 ? -3 : e.listenedRatio < 0.5 ? -1 : e.listenedRatio < 0.8 ? 0.5 : 3,
      _ => 0,
    };
    // P0-1: an active complete/repeat is stronger fandom evidence
    // than a programmed one. Only positive play deltas scale:
    // like/playlist/search are active choices by definition, and a
    // skip penalty is equal from either origin (a skip is a skip).
    final isPlay = e.type == SignalType.playComplete ||
        e.type == SignalType.repeat;
    final originFactor = isPlay && baseDelta > 0
        ? playOriginWeight(e.origin,
            activeWeight: activePlayWeight,
            programmedWeight: programmedPlayWeight)
        : 1.0;
    var delta = baseDelta * originFactor;
    if (explicitNegativeEarly && alreadySuppressed) delta = 0;
    if (e.type == SignalType.notInterested || e.type == SignalType.dislike) suppressed.add(e.trackId);
    if (e.type == SignalType.artistSkip) tempArtistPenalty[e.artist] = (tempArtistPenalty[e.artist] ?? 0) + 0.2;
    if (e.type == SignalType.search) _lastSearchAt[e.artist] = e.at;

    // Rapid interest: searched this artist, then actually played them
    // soon after. Strong session/short-term signal, not long-term proof.
    var rapidBoost = 0.0;
    if (e.type == SignalType.playComplete || e.type == SignalType.repeat) {
      final searchedAt = _lastSearchAt[e.artist];
      if (searchedAt != null &&
          e.at.difference(searchedAt) <= rapidInterestWindow &&
          !e.at.isBefore(searchedAt)) {
        rapidBoost = 2 * originFactor;
      }
    }

    if (delta != 0 || rapidBoost != 0) {
      final scaled = delta * w;
      sessionArtist[e.artist] =
          (sessionArtist[e.artist] ?? 0) + scaled + rapidBoost;
      shortTermArtist[e.artist] =
          (shortTermArtist[e.artist] ?? 0) + scaled + rapidBoost;
      _shortUpdatedAt[e.artist] = e.at;

      final explicitNegative =
          e.type == SignalType.notInterested || e.type == SignalType.dislike;
      if (explicitNegative || delta < 0) {
        // Explicit rejection / skips are allowed to move long-term at
        // once; only positive taste needs accumulated proof.
        artistAffinity[e.artist] = (artistAffinity[e.artist] ?? 0) + scaled;
      } else if (delta > 0) {
        final evidence = (artistEvidence[e.artist] ?? 0) + 1;
        artistEvidence[e.artist] = evidence;
        if (evidence >= evidenceThreshold) {
          final pending = _pendingLongTerm.remove(e.artist) ?? 0;
          artistAffinity[e.artist] =
              (artistAffinity[e.artist] ?? 0) + pending + scaled;
        } else {
          _pendingLongTerm[e.artist] =
              (_pendingLongTerm[e.artist] ?? 0) + scaled;
        }
      }

      final lang = e.language;
      if (lang != null && lang.isNotEmpty && delta > 0) {
        musicLanguages[lang] = (musicLanguages[lang] ?? 0) + delta * w;
      }
    }
    if (e.type == SignalType.playComplete || e.type == SignalType.repeat) {
      lastPlayed[e.trackId] = e.at;
      playCounts[e.trackId] = (playCounts[e.trackId] ?? 0) + 1;
    }
    _normalizeLanguages();
    _prune();
  }

  /// Undo/Settings-restore for Not Interested: lift suppression
  /// and reverse the most recent NI/dislike delta for [trackId]
  /// across the three layers (artist taken from the stored event,
  /// so callers need not know it). No stored event (pruned/legacy)
  /// still lifts suppression; taste is then left as-is rather than
  /// inventing a compensating boost. Returns true if suppression
  /// was present.
  bool undoNotInterested(String trackId) {
    final wasSuppressed = suppressed.remove(trackId);
    for (var i = events.length - 1; i >= 0; i--) {
      final e = events[i];
      if (e.trackId != trackId) continue;
      if (e.type != SignalType.notInterested &&
          e.type != SignalType.dislike) {
        continue;
      }
      events.removeAt(i);
      final back = 10 * _decay(e.at);
      artistAffinity[e.artist] = (artistAffinity[e.artist] ?? 0) + back;
      shortTermArtist[e.artist] =
          (shortTermArtist[e.artist] ?? 0) + back;
      sessionArtist[e.artist] = (sessionArtist[e.artist] ?? 0) + back;
      break;
    }
    return wasSuppressed;
  }

  /// P0-2: trailing-30-day active plays for [artist] and the
  /// segment they imply. Programmed/unknown/legacy plays never
  /// count toward super -- fandom is chosen listening. Computed
  /// from [events] each call, never stored; short/corrupt history
  /// simply yields light/none and the feed is unchanged.
  ({int activePlays30d, int totalPlays30d, ArtistSegment segment})
      artistSegmentInfo(
    String artist, {
    DateTime? now,
    int moderateMin = 3,
    int superThreshold = 15,
    double halfLifeDays = segmentRecencyHalfLifeDays,
  }) {
    final at = now ?? DateTime.now();
    final cutoff = at.subtract(const Duration(days: 30));
    var active = 0;
    var total = 0;
    final activeTimes = <DateTime>[];
    for (final e in events) {
      if (e.artist != artist) continue;
      if (e.type != SignalType.playComplete &&
          e.type != SignalType.repeat) {
        continue;
      }
      if (e.at.isBefore(cutoff) || e.at.isAfter(at)) continue;
      total++;
      if (e.origin == PlayOrigin.active) { active++; activeTimes.add(e.at); }
    }
    return (
      activePlays30d: active,
      totalPlays30d: total,
      // Nur 2026-12-26: recency-weighted segment so old interest
      // does not suppress new; raw counts above stay for reporting.
      segment: artistSegmentForActivePlayTimes(activeTimes,
          now: at,
          moderateMin: moderateMin,
          superThreshold: superThreshold,
          halfLifeDays: halfLifeDays),
    );
  }

  ArtistSegment artistSegment(
    String artist, {
    DateTime? now,
    int moderateMin = 3,
    int superThreshold = 15,
    double halfLifeDays = segmentRecencyHalfLifeDays,
  }) =>
      artistSegmentInfo(artist,
              now: now,
              moderateMin: moderateMin,
              superThreshold: superThreshold,
              halfLifeDays: halfLifeDays)
          .segment;

  /// Streams-per-listener per artist (single on-device listener,
  /// so active plays/30d IS streams per listener), for every
  /// artist with any play in the window. Sorted strongest first.
  Map<String, int> activeStreamsPerListener({DateTime? now}) {
    final at = now ?? DateTime.now();
    final cutoff = at.subtract(const Duration(days: 30));
    final counts = <String, int>{};
    for (final e in events) {
      if (e.origin != PlayOrigin.active) continue;
      if (e.type != SignalType.playComplete &&
          e.type != SignalType.repeat) {
        continue;
      }
      if (e.at.isBefore(cutoff) || e.at.isAfter(at)) continue;
      counts[e.artist] = (counts[e.artist] ?? 0) + 1;
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Map.fromEntries(entries);
  }

  void seedLanguages(Iterable<String> codes) {
    for (final c in codes) { musicLanguages[c] = (musicLanguages[c] ?? 0) + 5; }
    _normalizeLanguages();
  }

  void _normalizeLanguages() {
    final total = musicLanguages.values.fold(0.0, (a, b) => a + b);
    if (total <= 0) return;
    musicLanguages.updateAll((_, v) => v / total);
  }

  void _prune() {
    final cutoff = DateTime.now()
        .subtract(const Duration(days: ResourceCaps.tasteEventDays));
    events.removeWhere((e) => e.at.isBefore(cutoff));
    // Step 6 resource cap (2.8): bound count as well as age.
    if (events.length > ResourceCaps.tasteEvents) {
      events.removeRange(0, events.length - ResourceCaps.tasteEvents);
    }
    // Short-term interest fades with a 3-day half-life.
    final now = DateTime.now();
    for (final artist in shortTermArtist.keys.toList()) {
      final updated = _shortUpdatedAt[artist];
      if (updated == null) continue;
      final days = now.difference(updated).inHours / 24;
      if (days <= 0) continue;
      final faded =
          shortTermArtist[artist]! * pow(0.5, days / 3).toDouble();
      if (faded.abs() < 0.01) {
        shortTermArtist.remove(artist);
        _shortUpdatedAt.remove(artist);
      } else {
        shortTermArtist[artist] = faded;
        _shortUpdatedAt[artist] = now;
      }
    }
  }

  List<String> get topArtists {
    final artists = <String>{
      ...artistAffinity.keys,
      ...shortTermArtist.keys,
      ...sessionArtist.keys,
    }.toList()
      ..sort((a, b) =>
          blendedArtistAffinity(b).compareTo(blendedArtistAffinity(a)));
    return artists.take(10).toList();
  }

  /// Trending fallback hierarchy; never appLanguage.
  String get trendingTitle => countryCode != null
      ? 'Trending in $countryCode'
      : musicLanguages.isNotEmpty
          ? 'Top ${musicLanguages.keys.first.toUpperCase()}'
          : 'Global Trending';

  // --- Persistence: schema v2 with migration protection ---

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'country': countryCode,
        'langs': musicLanguages,
        'longTerm': {'version': schemaVersion, 'artists': artistAffinity},
        'shortTerm': {
          'version': schemaVersion,
          'artists': shortTermArtist,
          'updatedAt': _shortUpdatedAt
              .map((k, v) => MapEntry(k, v.millisecondsSinceEpoch)),
        },
        'session': {
          'version': schemaVersion,
          'artists': sessionArtist,
          'startedAt': _sessionStartedAt.millisecondsSinceEpoch,
        },
        'evidence': artistEvidence,
        'pendingLongTerm': _pendingLongTerm,
        'suppressed': suppressed.toList(),
        'counts': playCounts,
        'tempArtistPenalty': tempArtistPenalty,
        'events': events.map((e) => e.toJson()).toList(),
      };

  /// v1 (flat, no schemaVersion) -> v2 (three layers). Pure and
  /// testable: the old artist map becomes long-term, and those artists
  /// count as already-proven so their taste is not frozen by the gate.
  static Map<String, dynamic> migrateV1toV2(Map<String, dynamic> v1) {
    final artists = v1['artists'] is Map ? v1['artists'] as Map : const {};
    return {
      'schemaVersion': schemaVersion,
      'country': v1['country'],
      'langs': v1['langs'] ?? const {},
      'longTerm': {'version': schemaVersion, 'artists': artists},
      'shortTerm': {
        'version': schemaVersion,
        'artists': const <String, double>{},
        'updatedAt': const <String, int>{},
      },
      'session': {
        'version': schemaVersion,
        'artists': const <String, double>{},
        'startedAt': DateTime.now().millisecondsSinceEpoch,
      },
      'evidence': {for (final k in artists.keys) '$k': evidenceThreshold},
      'pendingLongTerm': const <String, double>{},
      'suppressed': v1['suppressed'] ?? const [],
      'counts': v1['counts'] ?? const {},
      'tempArtistPenalty': const <String, double>{},
      'events': v1['events'] ?? const [],
    };
  }

  static Map<String, double> _doubleMap(Object? raw) {
    final out = <String, double>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is num && v.isFinite) out['$k'] = v.toDouble();
      });
    }
    return out;
  }

  static Map<String, int> _intMap(Object? raw) {
    final out = <String, int>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is num && v.isFinite) out['$k'] = v.toInt();
      });
    }
    return out;
  }

  /// Apply a decoded profile map all-or-nothing. Returns false (and
  /// changes nothing) when the shape is not a recognisable profile.
  bool tryApplyJson(Map<String, dynamic> raw) {
    try {
      final version = raw['schemaVersion'];
      // Step 8: empty map / future schema / non-map artists must be
      // rejected all-or-nothing, not applied as an empty profile.
      if (version is int && version > schemaVersion) return false;
      final isV2 = version is int && version >= schemaVersion;
      if (!isV2 && raw['artists'] is! Map) return false;
      final m = isV2 ? raw : migrateV1toV2(raw);

      final longTerm = m['longTerm'];
      final shortTerm = m['shortTerm'];
      final session = m['session'];
      if (longTerm is! Map || shortTerm is! Map || session is! Map) {
        return false;
      }
      if (longTerm['artists'] is! Map ||
          shortTerm['artists'] is! Map ||
          session['artists'] is! Map) {
        return false;
      }

      // Parse everything into locals first; assign only on success.
      final newCountry = m['country'] is String ? m['country'] as String : null;
      final newLangs = _doubleMap(m['langs']);
      final newLong = _doubleMap(longTerm['artists']);
      final newShort = _doubleMap(shortTerm['artists']);
      final newSession = _doubleMap(session['artists']);
      final newEvidence = _intMap(m['evidence']);
      final newPending = _doubleMap(m['pendingLongTerm']);
      final newPenalty = _doubleMap(m['tempArtistPenalty']);
      final newCounts = _intMap(m['counts']);
      final newSuppressed = <String>{
        if (m['suppressed'] is List)
          for (final e in m['suppressed'] as List) '$e',
      };
      final newShortUpdated = <String, DateTime>{
        for (final e in _intMap(shortTerm['updatedAt']).entries)
          e.key: DateTime.fromMillisecondsSinceEpoch(e.value),
      };
      final startedAt = session['startedAt'];
      final newSessionStarted = startedAt is int
          ? DateTime.fromMillisecondsSinceEpoch(startedAt)
          : DateTime.now();
      final newEvents = <SignalEvent>[
        if (m['events'] is List)
          for (final e in m['events'] as List)
            if (SignalEvent.tryFromJson(e) != null)
              SignalEvent.tryFromJson(e)!,
      ];

      countryCode = newCountry;
      musicLanguages
        ..clear()
        ..addAll(newLangs);
      artistAffinity
        ..clear()
        ..addAll(newLong);
      shortTermArtist
        ..clear()
        ..addAll(newShort);
      sessionArtist
        ..clear()
        ..addAll(newSession);
      artistEvidence
        ..clear()
        ..addAll(newEvidence);
      _pendingLongTerm
        ..clear()
        ..addAll(newPending);
      tempArtistPenalty
        ..clear()
        ..addAll(newPenalty);
      playCounts
        ..clear()
        ..addAll(newCounts);
      suppressed
        ..clear()
        ..addAll(newSuppressed);
      _shortUpdatedAt
        ..clear()
        ..addAll(newShortUpdated);
      _sessionStartedAt = newSessionStarted;
      events
        ..clear()
        ..addAll(newEvents);
      lastPlayed.clear();
      for (final e in events) {
        if (e.type == SignalType.playComplete ||
            e.type == SignalType.repeat) {
          final prev = lastPlayed[e.trackId];
          if (prev == null || e.at.isAfter(prev)) lastPlayed[e.trackId] = e.at;
        }
      }
      _expireSessionIfStale(DateTime.now());
      _prune();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<File> _file() async => File('${(await getApplicationDocumentsDirectory()).path}/taste_profile.json');

  /// Atomic, migration-protected save: write temp -> validate by
  /// re-decoding -> keep previous file as `.bak` -> rename over main.
  /// A process killed mid-save leaves either the old main or a temp
  /// file; a half-written profile never becomes active.
  Future<void> save() async {
    try {
      final main = await _file();
      final tmp = File('${main.path}.tmp');
      final encoded = jsonEncode(toJson());
      await tmp.writeAsString(encoded, flush: true);
      // Validate before activating: must decode as a profile map.
      final check = jsonDecode(await tmp.readAsString());
      if (check is! Map<String, dynamic> ||
          check['schemaVersion'] != schemaVersion) {
        await tmp.delete().catchError((_) => tmp);
        return;
      }
      if (await main.exists()) {
        await main.copy('${main.path}.bak');
      }
      await tmp.rename(main.path);
    } catch (_) {}
  }

  Future<bool> _tryLoadFile(File f) async {
    try {
      if (!await f.exists()) return false;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map<String, dynamic>) return false;
      return tryApplyJson(decoded);
    } catch (_) {
      return false;
    }
  }

  Future<void> load() async {
    try {
      final main = await _file();
      final tmp = File('${main.path}.tmp');
      final bak = File('${main.path}.bak');

      // Leftover temp = a save was interrupted. If main is intact the
      // temp is discarded; the half-written copy never activates.
      if (await tmp.exists() && await main.exists()) {
        await tmp.delete().catchError((_) => tmp);
      }

      if (await _tryLoadFile(main)) return;

      if (await main.exists()) {
        // Corrupt main: quarantine a copy for recovery, never delete
        // the user's data outright, then try the last good backup.
        final stamp = DateTime.now().millisecondsSinceEpoch;
        await main
            .copy('${main.path}.corrupt-$stamp')
            .catchError((_) => main);
        lastRecoveryNote = 'main profile corrupt, quarantined';
        if (await _tryLoadFile(bak)) {
          lastRecoveryNote = 'recovered from backup after corruption';
          // Remove the corrupt main first (quarantine copy already
          // kept) so save() cannot copy it over the good backup.
          await main.delete().catchError((_) => main);
          await save(); // re-activate a clean main from recovered data
          return;
        }
      }

      // No main (e.g. killed between backup and rename): a complete,
      // valid temp may be promoted; an invalid one is quarantined.
      if (await tmp.exists()) {
        if (await _tryLoadFile(tmp)) {
          lastRecoveryNote = 'recovered from interrupted save';
          await save();
          return;
        }
        final stamp = DateTime.now().millisecondsSinceEpoch;
        await tmp
            .rename('${main.path}.corrupt-$stamp')
            .catchError((_) => tmp);
      }
      // Nothing recoverable: start empty, quarantined copies remain.
    } catch (_) {}
  }
}

/// Normalized scoring (Phase 2 weights). Missing signals are neutral.
double scoreCandidate({
  required double artistAffinity, required double languageMatch,
  double behaviorMatch = 0, double moodTimeMatch = 0, double similarity = 0,
  double consensus = 0, double freshness = 0,
  double cooldownPenalty = 0, double negativePenalty = 0, double tempArtistPenalty = 0,
}) =>
    0.28 * artistAffinity + 0.20 * languageMatch + 0.15 * behaviorMatch +
    0.10 * moodTimeMatch + 0.10 * similarity + 0.07 * consensus +
    0.10 * freshness - cooldownPenalty - negativePenalty - tempArtistPenalty;
