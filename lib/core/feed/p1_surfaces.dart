import 'dart:convert';

import 'feed_composition.dart';
import 'listener_signals.dart';
import 'track_candidate.dart';

export 'listener_signals.dart' show ArtistSegment;

/// P1 surfaces (Spotify-algo audit 2026-12-26): Release Radar rule,
/// weekly discovery mix, why-this-song mapping, plus P2 guards
/// (collaborative >=5 threshold, AI-persona label/exclusion).
/// Pure logic + store abstraction, no UI, no network. The concrete
/// file store lives in feed_engine.dart (documents-dir JSON, the
/// taste_profile.dart pattern); this file defines the contract.
///
/// P0 merged: artist segments come from listener_signals.dart
/// (single ArtistSegment vocabulary; P1's duplicate enum removed).
///
/// Nur decisions (2026-12-26):
/// - P1-1 Loved Artist has TWO separate sources, tracked and
///   labelled separately: Favorites (explicit) and Active Listening
///   (moderate/super segment from chosen plays). Neither is merged
///   into the other; a track carries which source admitted it.
/// - The Top-10 list is a POPULARITY fallback only, never a
///   preference and never "loved". It fills Release Radar only when
///   there is no loved artist at all (no favorites AND no active
///   listening), and then the section is labelled as popular, not
///   loved. As soon as one loved artist exists the fallback is
///   dropped entirely -- it never tops up a thin loved list.
/// - A missing or unreliable release date means do not show.
/// Unknown origin/segment never inflates anything.

/// Spotify's only hard number: super = >15 active streams/month.
/// Thin wrapper over P0's artistSegmentForActivePlays so thresholds
/// stay config-tunable in one place. Note P0 adds `none` for 0
/// active plays (P1 folded 0 into light); lovedArtists below checks
/// moderate/super explicitly, so 0 never counts as loved.
ArtistSegment segmentForActivePlays(
  int activePlays30d, {
  int moderateMin = 3,
  int superThreshold = 15,
}) =>
    artistSegmentForActivePlays(activePlays30d,
        moderateMin: moderateMin, superThreshold: superThreshold);

String _norm(String s) => normalizeText(s);

/// Which source admitted an artist to Release Radar. Favorites and
/// active listening are loved sources; popularityFallback is NOT
/// loved and is never labelled as such.
enum LovedArtistSource { favorite, activeListening, popularityFallback }

/// Loved-artist sources, kept separate (Nur P1-1). All sets are
/// normalized artist names. [popularityFallback] is populated only
/// when both loved sources are empty, and capped at 10.
class LovedArtistSources {
  final Set<String> favorites;
  final Set<String> activeListening;
  final Set<String> popularityFallback;
  LovedArtistSources({
    Set<String> favorites = const {},
    Set<String> activeListening = const {},
    Set<String> popularityFallback = const {},
  })  : favorites = Set.unmodifiable(favorites),
        activeListening = Set.unmodifiable(activeListening),
        popularityFallback = Set.unmodifiable(popularityFallback);

  /// Artists the user actually loves: favorites + active listening.
  Set<String> get loved => {...favorites, ...activeListening};

  bool get hasLoved => favorites.isNotEmpty || activeListening.isNotEmpty;

  /// True when Radar would run on popularity alone. Such a section
  /// must be labelled popular, never "artists you love".
  bool get usingPopularityFallback =>
      !hasLoved && popularityFallback.isNotEmpty;

  /// Artists eligible for Radar: loved when any exist, otherwise
  /// the popularity fallback (fill only, never a top-up).
  Set<String> get eligible => hasLoved ? loved : popularityFallback;

  Set<LovedArtistSource> sourcesFor(String artist) {
    final a = _norm(artist);
    return {
      if (favorites.contains(a)) LovedArtistSource.favorite,
      if (activeListening.contains(a)) LovedArtistSource.activeListening,
      if (usingPopularityFallback && popularityFallback.contains(a))
        LovedArtistSource.popularityFallback,
    };
  }

  bool isLoved(String artist) => loved.contains(_norm(artist));

  /// Per-track tracking tag, e.g. 'loved_source:favorite',
  /// 'loved_source:favorite+active_listening',
  /// 'loved_source:popularity_fallback'. Null = not eligible.
  String? sourceTagFor(String artist) {
    final sources = sourcesFor(artist);
    if (sources.isEmpty) return null;
    String name(LovedArtistSource s) => switch (s) {
          LovedArtistSource.favorite => 'favorite',
          LovedArtistSource.activeListening => 'active_listening',
          LovedArtistSource.popularityFallback => 'popularity_fallback',
        };
    final parts = [
      for (final s in LovedArtistSource.values)
        if (sources.contains(s)) name(s),
    ];
    return 'loved_source:${parts.join('+')}';
  }
}

/// Build the separate loved-artist sources. [fallbackTopArtists] is
/// the Top-10 popularity list: used only when no loved artist
/// exists, capped at 10 here regardless of caller, and never
/// counted as loved.
LovedArtistSources lovedArtistSources({
  Map<String, int> activePlaysByArtist = const {},
  Iterable<String> favoriteArtists = const [],
  Iterable<String> fallbackTopArtists = const [],
  int moderateMin = 3,
  int superThreshold = 15,
}) {
  final active = <String>{};
  activePlaysByArtist.forEach((artist, plays) {
    final segment = segmentForActivePlays(plays,
        moderateMin: moderateMin, superThreshold: superThreshold);
    if (segment == ArtistSegment.moderate ||
        segment == ArtistSegment.superListener) {
      final a = _norm(artist);
      if (a.isNotEmpty) active.add(a);
    }
  });
  final favorites = favoriteArtists.map(_norm).where((a) => a.isNotEmpty).toSet();
  final fallback = (favorites.isEmpty && active.isEmpty)
      ? fallbackTopArtists
          .map(_norm)
          .where((a) => a.isNotEmpty)
          .take(10)
          .toSet()
      : const <String>{};
  return LovedArtistSources(
    favorites: favorites,
    activeListening: active,
    popularityFallback: fallback,
  );
}

/// Legacy flat view for older callers: the eligible set (loved, or
/// popularity fallback only when nothing is loved). Prefer
/// [lovedArtistSources] so the source stays labelled.
Set<String> lovedArtists({
  Map<String, int> activePlaysByArtist = const {},
  Iterable<String> favoriteArtists = const [],
  Iterable<String> fallbackTopArtists = const [],
  int moderateMin = 3,
  int superThreshold = 15,
}) =>
    lovedArtistSources(
      activePlaysByArtist: activePlaysByArtist,
      favoriteArtists: favoriteArtists,
      fallbackTopArtists: fallbackTopArtists,
      moderateMin: moderateMin,
      superThreshold: superThreshold,
    ).eligible;

/// Is this release date trustworthy enough to show in Radar?
/// Missing, implausible-year and future dates are not. Neither is
/// the year-precision sentinel: the plugin adapter only knows the
/// album YEAR and encodes it as Jan 1 00:00 (plugin_source_adapter),
/// so that exact value means "sometime that year", not a release
/// day -- showing it as new would be a guess. Trade-off: a genuine
/// Jan 1 midnight release is also excluded until a source supplies
/// real day/time precision. A Jan 1 date WITH a time is trusted.
bool isReliableReleaseDate(DateTime? released, {DateTime? now}) {
  if (released == null) return false;
  if (released.year < 1900 || released.year > 2100) return false;
  if (released.isAfter(now ?? DateTime.now())) return false;
  final yearPrecisionSentinel = released.month == 1 &&
      released.day == 1 &&
      released.hour == 0 &&
      released.minute == 0 &&
      released.second == 0 &&
      released.millisecond == 0 &&
      released.microsecond == 0;
  return !yearPrecisionSentinel;
}

/// P1-1 Release Radar: new, unplayed tracks from loved artists
/// (favorites and/or active listening, labelled per track), or --
/// only when no loved artist exists at all -- from the Top-10
/// popularity fallback, labelled popular, never loved.
/// Honest-empty rules: missing/unreliable release date -> excluded
/// (never guessed, see [isReliableReleaseDate]); future-dated ->
/// excluded; already played -> excluded (leaves the section once
/// played); no eligible artists -> no section (null).
/// Order inside is objective by release date (newest first), kept via
/// [FeedSection.preserveOrder] through composition.
/// [sources] wins when provided; the flat [loved] set is the legacy
/// path (source unknown, generic loved label).
FeedSection? releaseRadarSection(
  List<TrackCandidate> candidates, {
  required Set<String> loved,
  required Set<String> playedTrackIds,
  LovedArtistSources? sources,
  DateTime? now,
  int windowDays = 30,
  int limit = 20,
  bool includeAiPersona = false,
}) {
  final eligible = sources?.eligible ?? loved;
  if (eligible.isEmpty) return null;
  final at = now ?? DateTime.now();
  final cutoff = at.subtract(Duration(days: windowDays));
  final seen = <String>{};
  // Eligibility is checked BEFORE the dedupe claim, so a dateless
  // duplicate cannot block a dated copy of the same track.
  final tracks = candidates.where((t) {
    if (!t.isValid) return false;
    if (!eligible.contains(_norm(t.primaryArtist))) return false;
    if (playedTrackIds.contains(t.trackId)) return false;
    final released = t.releaseDate;
    if (!isReliableReleaseDate(released, now: at)) return false;
    if (released!.isBefore(cutoff)) return false;
    if (!programmingAllowed(t, includeAiPersona: includeAiPersona)) {
      return false;
    }
    return seen.add(t.dedupKey);
  }).toList()
    ..sort((a, b) {
      final byDate = b.releaseDate!.compareTo(a.releaseDate!);
      return byDate != 0 ? byDate : a.title.compareTo(b.title);
    });
  if (tracks.isEmpty) return null;
  final shown = tracks.take(limit).toList();
  final popularityOnly = sources?.usingPopularityFallback ?? false;
  return FeedSection(
    id: 'release_radar',
    title: popularityOnly
        ? 'New From Popular Artists'
        : 'New From Artists You Love',
    reasonCode: FeedReason.releaseRadar,
    tracks: shown,
    preserveOrder: true,
    subtitle: _radarWhyLine(sources, shown),
    // Which source admitted each track (favorite / active
    // listening / both / popularity fallback), for tracking and
    // the why line. Legacy flat-set callers get no tag.
    trackReasons: {
      if (sources != null)
        for (final t in shown)
          if (sources.sourceTagFor(t.primaryArtist) != null)
            t.dedupKey: sources.sourceTagFor(t.primaryArtist)!,
    },
  );
}

/// Simple why line for a Radar section, from the sources actually
/// present among the shown tracks. Never a score, never "loved"
/// for the popularity fallback.
String _radarWhyLine(
    LovedArtistSources? sources, List<TrackCandidate> shown) {
  if (sources == null) return feedWhyEnglish['feedWhyReleaseRadar']!;
  if (sources.usingPopularityFallback) {
    return feedWhyEnglish['feedWhyReleaseRadarPopular']!;
  }
  var anyFavorite = false;
  var anyActive = false;
  for (final t in shown) {
    final s = sources.sourcesFor(t.primaryArtist);
    anyFavorite = anyFavorite || s.contains(LovedArtistSource.favorite);
    anyActive =
        anyActive || s.contains(LovedArtistSource.activeListening);
  }
  if (anyFavorite && !anyActive) {
    return feedWhyEnglish['feedWhyReleaseRadarFavorite']!;
  }
  if (anyActive && !anyFavorite) {
    return feedWhyEnglish['feedWhyReleaseRadarActive']!;
  }
  return feedWhyEnglish['feedWhyReleaseRadar']!;
}

/// ISO-like week key (year + week number, Monday start by default).
/// [weekStartWeekday] uses DateTime.weekday values (Mon=1..Sun=7).
String weekKeyFor(DateTime date, {int weekStartWeekday = DateTime.monday}) {
  final day = DateTime(date.year, date.month, date.day);
  final shift = (day.weekday - weekStartWeekday) % 7;
  final weekStart = day.subtract(Duration(days: shift));
  // Week number anchored to Jan 1 of the week-start's year; stable
  // within a week, which is all freezing needs.
  final jan1 = DateTime(weekStart.year);
  final week = (weekStart.difference(jan1).inDays / 7).floor() + 1;
  return '${weekStart.year}-W${week.toString().padLeft(2, '0')}';
}

/// Stable FNV-1a hash, for the weekly seed/tie-break. Deterministic
/// across runs and platforms (unlike Object.hashCode).
int stableSeedHash(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}

/// Frozen weekly mix (P1-2). Persisted whole -- seed + week key +
/// ordered track ids + track metadata -- through a
/// [WeeklyDiscoveryStore], so the same week restores the EXACT list
/// after restart/cache-clear, and a new week generates a new mix.
/// This class itself does no IO.
class WeeklyDiscovery {
  static const int schemaVersion = 1;
  final String weekKey;
  final DateTime generatedAt;

  /// Generation seed, persisted with the mix. It drove the
  /// tie-break ordering at generation time; restoring never
  /// regenerates from it (the stored track list is exact), it is
  /// kept so a mix is reproducible/auditable.
  final int seed;
  final List<TrackCandidate> tracks;
  final Map<String, String> trackReasons;
  const WeeklyDiscovery({
    required this.weekKey,
    required this.generatedAt,
    required this.tracks,
    this.trackReasons = const {},
    this.seed = 0,
  });

  /// Ordered track ids -- the frozen identity of the mix.
  List<String> get trackIds => [for (final t in tracks) t.trackId];

  FeedSection toSection() => FeedSection(
        id: 'weekly_discovery:$weekKey',
        title: 'Your Weekly Discovery',
        // Dated label: a kept last-week list says so honestly.
        subtitle:
            'Week of ${generatedAt.year}-${generatedAt.month.toString().padLeft(2, '0')}-${generatedAt.day.toString().padLeft(2, '0')}',
        reasonCode: FeedReason.weeklyDiscovery,
        tracks: tracks,
        preserveOrder: true,
        // Frozen list == final display: cross-section dedupe in
        // composition/validation must not shrink this shelf when
        // another section shows the same track (loophole fix).
        dedupeExempt: true,
        trackReasons: trackReasons,
      );

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'weekKey': weekKey,
        'seed': seed,
        'trackIds': trackIds,
        'generatedAt': generatedAt.toIso8601String(),
        'trackReasons': trackReasons,
        'tracks': [
          for (final t in tracks)
            {
              'trackId': t.trackId,
              'title': t.title,
              'primaryArtist': t.primaryArtist,
              'featuredArtists': t.featuredArtists,
              'album': t.album,
              'artwork': t.artwork,
              'releaseDate': t.releaseDate?.toIso8601String(),
              'genres': t.genres,
              'playable': t.playable,
              'playableId': t.playableId,
              'playableProvider': t.playableProvider,
              'aiPersona': t.aiPersona,
            },
        ],
      };

  static WeeklyDiscovery? fromJson(Object? raw) {
    try {
      if (raw is! Map<String, dynamic>) return null;
      final weekKey = raw['weekKey'];
      final generatedAt = DateTime.tryParse('${raw['generatedAt'] ?? ''}');
      final rawTracks = raw['tracks'];
      if (weekKey is! String || generatedAt == null || rawTracks is! List) {
        return null;
      }
      final tracks = <TrackCandidate>[];
      for (final m in rawTracks) {
        if (m is! Map<String, dynamic>) continue;
        final t = TrackCandidate(
          trackId: '${m['trackId'] ?? ''}',
          title: '${m['title'] ?? ''}',
          primaryArtist: '${m['primaryArtist'] ?? ''}',
          featuredArtists: [
            for (final e in (m['featuredArtists'] as List? ?? const []))
              if (e is String) e,
          ],
          album: m['album'] is String ? m['album'] as String : null,
          artwork: m['artwork'] is String ? m['artwork'] as String : null,
          releaseDate: DateTime.tryParse('${m['releaseDate'] ?? ''}'),
          genres: [
            for (final e in (m['genres'] as List? ?? const []))
              if (e is String) e,
          ],
          playable: m['playable'] == true,
          playableId: m['playableId'] is String ? m['playableId'] as String : null,
          playableProvider:
              m['playableProvider'] is String ? m['playableProvider'] as String : null,
          aiPersona: m['aiPersona'] is bool ? m['aiPersona'] as bool : null,
        );
        if (t.isValid) tracks.add(t);
      }
      if (tracks.isEmpty) return null;
      // Exact restore: when trackIds were persisted, the mix is
      // those ids in that order. A listed id with no track data, or
      // a duplicate id, means the store is corrupt/incomplete --
      // return null rather than silently serving a partial mix.
      // Legacy JSON without trackIds/seed (pre-store snapshot
      // re-seed) still loads, seed derived from the week key.
      var ordered = tracks;
      final rawIds = raw['trackIds'];
      if (rawIds is List) {
        final ids = [for (final e in rawIds) if (e is String) e];
        if (ids.length != rawIds.length ||
            ids.toSet().length != ids.length) {
          return null;
        }
        final byId = {for (final t in tracks) t.trackId: t};
        if (ids.any((id) => !byId.containsKey(id))) return null;
        ordered = [for (final id in ids) byId[id]!];
        if (ordered.isEmpty) return null;
      }
      final rawSeed = raw['seed'];
      final reasons = raw['trackReasons'];
      return WeeklyDiscovery(
        weekKey: weekKey,
        generatedAt: generatedAt,
        seed: rawSeed is num
            ? rawSeed.toInt()
            : stableSeedHash('weekly:$weekKey'),
        tracks: ordered,
        trackReasons: reasons is Map
            ? {
                for (final e in reasons.entries)
                  if (e.key is String && e.value is String)
                    e.key as String: e.value as String,
              }
            : const {},
      );
    } catch (_) {
      return null;
    }
  }
}

/// Persistence contract for the frozen weekly mix (P1-2). The
/// production store is the documents-dir file store in
/// feed_engine.dart (survives restart and cache-clear; only clear
/// app data / uninstall / a documents wipe loses it -- there is no
/// server sync). [JsonStringWeeklyDiscoveryStore] adapts any
/// settings-JSON key/value backing (e.g. SettingsDAO get/put
/// string) to the same contract.
abstract interface class WeeklyDiscoveryStore {
  Future<WeeklyDiscovery?> load();
  Future<void> save(WeeklyDiscovery weekly);
}

/// Settings-JSON backed store: caller supplies read/write of one
/// string value. Corrupt/missing JSON loads as null (no mix), never
/// throws into feed generation.
class JsonStringWeeklyDiscoveryStore implements WeeklyDiscoveryStore {
  final Future<String?> Function() read;
  final Future<void> Function(String json) write;
  const JsonStringWeeklyDiscoveryStore(
      {required this.read, required this.write});

  @override
  Future<WeeklyDiscovery?> load() async {
    try {
      final raw = await read();
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic>
          ? WeeklyDiscovery.fromJson(decoded)
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(WeeklyDiscovery weekly) async {
    try {
      await write(jsonEncode(weekly.toJson()));
    } catch (_) {
      // Persistence failure never blocks the feed; the in-memory
      // mix still serves this session.
    }
  }
}

/// In-memory store (tests/previews; does not survive restart).
class InMemoryWeeklyDiscoveryStore implements WeeklyDiscoveryStore {
  WeeklyDiscovery? value;
  InMemoryWeeklyDiscoveryStore([this.value]);
  @override
  Future<WeeklyDiscovery?> load() async => value;
  @override
  Future<void> save(WeeklyDiscovery weekly) async {
    value = weekly;
  }
}

/// P1-2 weekly resolution. Same week -> [stored] returned identical
/// (pull-to-refresh never regenerates it). New week + usable pool ->
/// fresh mix of ~20 mostly-unheard tracks, feed-mix probe ordering
/// inside. New week + empty/failed pool -> last week's mix stays,
/// dated (never half-built). No stored + empty pool -> null.
WeeklyDiscovery? resolveWeeklyDiscovery({
  required WeeklyDiscovery? stored,
  required List<TrackCandidate> pool,
  required Set<String> playedTrackIds,
  DateTime? now,
  int weekStartWeekday = DateTime.monday,
  int limit = 20,
  bool includeAiPersona = false,
  int? seed,
}) {
  final at = now ?? DateTime.now();
  final key = weekKeyFor(at, weekStartWeekday: weekStartWeekday);
  if (stored != null && stored.weekKey == key) return stored;
  final seen = <String>{};
  final seenIds = <String>{};
  final usable = pool
      .where((t) =>
          t.isValid &&
          seen.add(t.dedupKey) &&
          // Track ids are the frozen identity of the mix; a
          // duplicate id would make exact restore ambiguous.
          seenIds.add(t.trackId) &&
          programmingAllowed(t, includeAiPersona: includeAiPersona))
      .toList();
  if (usable.isEmpty) return stored; // dated old list, or null
  // Seed is chosen once at generation and persisted with the mix;
  // it only breaks ties between equally-scored tracks, so the same
  // pool + seed always reproduces the same ordering.
  final mixSeed =
      seed ?? stableSeedHash('weekly:$key:${at.millisecondsSinceEpoch}');
  // Mostly unheard first, then score; heard tracks only fill.
  usable.sort((a, b) {
    final aHeard = playedTrackIds.contains(a.trackId) ? 1 : 0;
    final bHeard = playedTrackIds.contains(b.trackId) ? 1 : 0;
    if (aHeard != bHeard) return aHeard - bHeard;
    final byScore = b.finalScore.compareTo(a.finalScore);
    if (byScore != 0) return byScore;
    return stableSeedHash('$mixSeed:${a.trackId}')
        .compareTo(stableSeedHash('$mixSeed:${b.trackId}'));
  });
  final picked = usable.take(limit).toList();
  final mixed = interleaveMatchBands(picked);
  return WeeklyDiscovery(
    weekKey: key,
    generatedAt: at,
    seed: mixSeed,
    tracks: mixed.tracks,
    trackReasons: {
      for (final t in mixed.probes) t.dedupKey: FeedReason.tasteProbe,
    },
  );
}

/// P1-3 why-this-song: one simple line per section, from the reason
/// code only. Objective sections only ever get the objective line;
/// internal codes (taste_probe, dedupe_exception, neutral, unknown)
/// get no user-facing line. No internal score, percentage or rank
/// is ever shown -- [feedWhyText] rejects lookup text that carries
/// one and falls back to the plain English line. Release Radar
/// lines follow the admitting source: favorite / active listening /
/// both / popularity fallback (never "loved" for popularity).
String? feedWhyKey(FeedSection section) {
  if (section.objective) return 'feedWhyTrending';
  if (section.reasonCode == FeedReason.releaseRadar) {
    final tags = section.trackReasons.values.toSet();
    if (tags.isNotEmpty &&
        tags.every((t) => t == 'loved_source:popularity_fallback')) {
      return 'feedWhyReleaseRadarPopular';
    }
    if (tags.isNotEmpty &&
        tags.every((t) => t == 'loved_source:favorite')) {
      return 'feedWhyReleaseRadarFavorite';
    }
    if (tags.isNotEmpty &&
        tags.every((t) => t == 'loved_source:active_listening')) {
      return 'feedWhyReleaseRadarActive';
    }
    return 'feedWhyReleaseRadar';
  }
  return switch (section.reasonCode) {
    FeedReason.becauseArtist => 'feedWhyBecauseArtist',
    FeedReason.weeklyDiscovery => 'feedWhyWeeklyDiscovery',
    FeedReason.onRepeat => 'feedWhyOnRepeat',
    FeedReason.recentlyPlayed => 'feedWhyRecentlyPlayed',
    FeedReason.discoveryNewGenre ||
    FeedReason.discoveryNewArtist =>
      'feedWhyDiscovery',
    FeedReason.personalized => 'feedWhyPersonalized',
    _ => null,
  };
}

/// English defaults for the why keys (l10n keys added to app_en.arb;
/// generated localizations + other locales are a follow-up gen step,
/// until then UI resolves through [lookup] when provided, else these
/// defaults -- never a raw key, never a score). The three source
/// variants are English-default-only until their arb keys land.
const feedWhyEnglish = <String, String>{
  'feedWhyTrending': 'Trending now',
  'feedWhyBecauseArtist': 'Because you played {artist}',
  'feedWhyReleaseRadar': 'New from an artist you love',
  'feedWhyReleaseRadarFavorite': 'New from a favorite artist',
  'feedWhyReleaseRadarActive': 'New from an artist you listen to often',
  'feedWhyReleaseRadarPopular': 'New from popular artists',
  'feedWhyWeeklyDiscovery': 'Fresh picks for this week',
  'feedWhyOnRepeat': 'You keep coming back to these',
  'feedWhyRecentlyPlayed': 'From your recent listening',
  'feedWhyDiscovery': 'Something new near your taste',
  'feedWhyPersonalized': 'Picked for your taste',
};

String? feedWhyText(
  FeedSection section, {
  String? artist,
  String? Function(String key)? lookup,
}) {
  final key = feedWhyKey(section);
  if (key == null) return null;
  var text = lookup?.call(key);
  // A lookup that returns the raw key, an unresolved placeholder, or
  // anything carrying a score/percentage is not a why line: use the
  // plain default instead of showing internals to the user.
  final carriesScore = text != null &&
      RegExp(r'\b\d+(\.\d+)?\s*%|\bscore\b', caseSensitive: false)
          .hasMatch(text);
  if (text == null ||
      text.trim().isEmpty ||
      text.trim() == key ||
      carriesScore ||
      (text.contains('{') && !text.contains('{artist}'))) {
    text = feedWhyEnglish[key];
  }
  if (text == null || text.trim().isEmpty) return null;
  if (text.contains('{artist}')) {
    if (artist == null || artist.trim().isEmpty) return null;
    text = text.replaceAll('{artist}', artist.trim());
  }
  if (text.contains('{')) return null; // unresolved placeholder
  return text;
}

// ---- P2 guards (design/guard only; no fake data, no guessing) ----

/// P2-1 collaborative layer: aggregate pairs only, privacy threshold
/// >=5 unique users (existing Top Searches rule). Below threshold, or
/// for an opted-out user, nothing is served/contributed.
const collaborativeMinUniqueUsers = 5;

bool collaborativeAllowed({required int uniqueUsers, required bool optedIn}) =>
    optedIn && uniqueUsers >= collaborativeMinUniqueUsers;

class CoSavePair {
  final String trackId;
  final String coSavedTrackId;
  final int uniqueUsers;
  const CoSavePair(this.trackId, this.coSavedTrackId, this.uniqueUsers);
}

List<CoSavePair> filterCoSavePairs(
  List<CoSavePair> pairs, {
  required bool optedIn,
}) {
  if (!optedIn) return const [];
  return pairs
      .where((p) => p.uniqueUsers >= collaborativeMinUniqueUsers)
      .toList();
}

/// P2-2 AI persona: only explicit source metadata counts.
/// [TrackCandidate.aiPersona] true = labeled AI persona; null =
/// unknown (today's plugin model) -> no label, no exclusion, ever.
/// Detection/guessing is deliberately not implemented.
bool programmingAllowed(
  TrackCandidate track, {
  bool includeAiPersona = false,
  bool explicitSearchOrFollow = false,
}) {
  if (track.aiPersona != true) return true;
  return includeAiPersona || explicitSearchOrFollow;
}

String? aiPersonaLabelKey(TrackCandidate track) =>
    track.aiPersona == true ? 'feedAiPersonaLabel' : null;
