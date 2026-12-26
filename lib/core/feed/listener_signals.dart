import 'dart:math' as math;

/// P0-1/P0-2 (Spotify-algo audit 2026-12-26): active vs programmed
/// listening, and per-artist listener segments.
///
/// One small shared vocabulary so visit history, playback signals,
/// taste, exposure and composition all mean the same thing by
/// "active". No storage, no UI, no new system.
///
/// Nur decision 2026-12-26 (P0-1): a play's origin is NOT the entry
/// source name alone. It combines three facts recorded at play time:
/// entry source + initiation mode (user vs system) + playback
/// context (manual / queue / autoplay). A home-feed tap is
/// user-initiated (active); playlist autoplay is system-initiated
/// (programmed) even though the entry source is the user's own
/// playlist. [PlayOriginDetail] carries all three; [PlayOrigin]
/// stays the derived, backward-compatible summary every existing
/// caller already consumes.

/// How a play was reached, summarised for taste weighting.
/// - [active]: the listener chose this track.
/// - [programmed]: a surface/system served it.
/// - [unknown]: origin was not recorded at play time. Treated as
///   programmed for taste weight (conservative: never inflate taste
///   on a guess). This is distinct from a *missing* origin in old
///   stored history (null), which stays neutral -- see
///   [playOriginWeight].
enum PlayOrigin { active, programmed, unknown }

/// Who started this specific track playing.
/// - [user]: the listener tapped/selected it (or queued it).
/// - [system]: playback advanced on its own (autoplay, radio,
///   playlist/feed continuing without a tap on this track).
/// - [unknown]: not recorded; classification falls back to the
///   entry source alone (legacy behaviour, see [classifyPlayOrigin]).
enum PlayInitiation { user, system, unknown }

/// Playback context the track started in.
/// - [manual]: direct selection / play press for this track.
/// - [queue]: reached through a queue. Provenance matters: a
///   user-built queue is a choice, a system-filled queue is not,
///   so [queue] alone decides nothing -- initiation (or, failing
///   that, entry source) breaks the tie.
/// - [autoplay]: system continued past what the listener picked.
/// - [unknown]: not recorded.
enum PlaybackContext { manual, queue, autoplay, unknown }

/// Full P0-1 origin record: entry source + initiation + context,
/// with [origin] derived from all three by [resolvePlayOrigin].
/// Stored alongside the derived [PlayOrigin] so a future rule
/// change can re-derive instead of guessing from a summary.
class PlayOriginDetail {
  /// Free-form entry source as recorded ('home', 'own_playlist',
  /// 'feed:for_you', 'search', ...). May be null/empty when only
  /// initiation/context were captured.
  final String? entrySource;
  final PlayInitiation initiation;
  final PlaybackContext context;

  const PlayOriginDetail({
    this.entrySource,
    this.initiation = PlayInitiation.unknown,
    this.context = PlaybackContext.unknown,
  });

  /// Derived summary consumed by existing taste/exposure code.
  PlayOrigin get origin => resolvePlayOrigin(
        entrySource: entrySource,
        initiation: initiation,
        context: context,
      );

  PlayOriginDetail copyWith({
    String? entrySource,
    PlayInitiation? initiation,
    PlaybackContext? context,
  }) =>
      PlayOriginDetail(
        entrySource: entrySource ?? this.entrySource,
        initiation: initiation ?? this.initiation,
        context: context ?? this.context,
      );

  Map<String, dynamic> toJson() => {
        if (entrySource != null) 'entrySource': entrySource,
        'initiation': initiation.name,
        'context': context.name,
      };

  /// Tolerant parse for stored data: missing/invalid fields degrade
  /// to unknown (never guessed active); a non-map returns null.
  static PlayOriginDetail? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final source = raw['entrySource'];
    return PlayOriginDetail(
      entrySource: source is String && source.isNotEmpty ? source : null,
      initiation: playInitiationFromName(raw['initiation']),
      context: playbackContextFromName(raw['context']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlayOriginDetail &&
      other.entrySource == entrySource &&
      other.initiation == initiation &&
      other.context == context;

  @override
  int get hashCode => Object.hash(entrySource, initiation, context);

  @override
  String toString() =>
      'PlayOriginDetail($entrySource, ${initiation.name}, '
      '${context.name} -> ${origin.name})';
}

PlayInitiation playInitiationFromName(Object? name) {
  for (final v in PlayInitiation.values) {
    if (v.name == name) return v;
  }
  return PlayInitiation.unknown;
}

PlaybackContext playbackContextFromName(Object? name) {
  for (final v in PlaybackContext.values) {
    if (v.name == name) return v;
  }
  return PlaybackContext.unknown;
}

/// Combine entry source + initiation + context into a [PlayOrigin].
/// Precedence (Nur 2026-12-26), strongest fact first:
/// 1. System initiation OR autoplay context -> programmed, whatever
///    the entry source (own-playlist autoplay, autoplay after a
///    search pick: the listener did not choose *this* track).
/// 2. User initiation -> active, whatever the entry source
///    (home-feed tap, trending-shelf tap: the listener chose it).
/// 3. Manual context with initiation unrecorded -> active: a manual
///    start is an explicit caller-recorded fact, not a guess from
///    the source name.
/// 4. Otherwise (initiation/context unknown, or queue with unknown
///    initiation) fall back to the entry source alone via
///    [classifyPlayOrigin] -- the legacy behaviour, so old callers
///    that only know a source string classify exactly as before.
PlayOrigin resolvePlayOrigin({
  String? entrySource,
  PlayInitiation initiation = PlayInitiation.unknown,
  PlaybackContext context = PlaybackContext.unknown,
}) {
  if (initiation == PlayInitiation.system ||
      context == PlaybackContext.autoplay) {
    return PlayOrigin.programmed;
  }
  if (initiation == PlayInitiation.user ||
      context == PlaybackContext.manual) {
    return PlayOrigin.active;
  }
  return classifyPlayOrigin(entrySource);
}

/// Build a [PlayOriginDetail] from the three recorded facts.
/// `detail.origin` is the derived summary; keep the detail itself
/// wherever storage allows it.
PlayOriginDetail classifyPlayOriginDetail({
  String? entrySource,
  PlayInitiation initiation = PlayInitiation.unknown,
  PlaybackContext context = PlaybackContext.unknown,
}) =>
    PlayOriginDetail(
      entrySource: entrySource,
      initiation: initiation,
      context: context,
    );

/// Classify a free-form source string (visit-history `source`,
/// section ids, route names) into a [PlayOrigin]. Token based.
///
/// SINGLE SOURCE OF TRUTH (loophole fix 2026-12-26): a surface name
/// alone NEVER decides active vs programmed. 'feed', 'home',
/// 'section', 'trending', 'discovery' etc. say where a track was
/// shown, not who started it -- a manual tap there is ACTIVE and
/// autoplay from there is PROGRAMMED, and only the recorded
/// initiation/context ([resolvePlayOrigin]) can tell them apart.
/// So surface-only sources classify [PlayOrigin.unknown] here
/// (taste weights unknown conservatively, but it is never labelled
/// programmed). Only tokens that themselves record a user action
/// (search, own library/playlist) or a system action (autoplay,
/// radio) classify from the name alone.
PlayOrigin classifyPlayOrigin(String? source) {
  if (source == null) return PlayOrigin.unknown;
  final tokens = source
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.isNotEmpty)
      .toSet();
  if (tokens.isEmpty) return PlayOrigin.unknown;
  // System-action tokens first: 'autoplay'/'radio' record that the
  // system, not the listener, started this track, whatever surface
  // or playlist it continued from (same precedence as
  // [resolvePlayOrigin]).
  const programmed = {'autoplay', 'radio'};
  if (tokens.any(programmed.contains)) return PlayOrigin.programmed;
  // Surface / shelf-reason markers next: they say where a track was
  // shown, not who started it, so they must win over any action
  // token embedded in the shelf name. Without this, the reason
  // codes 'because_artist' and 'discovery_new_artist' classified
  // ACTIVE via the bare 'artist' token below -- a feed shelf was
  // being read as the listener visiting an artist page.
  const surfaces = {
    'feed', 'section', 'home', 'discovery', 'explore', 'chart',
    'trending', 'mix', 'because', 'weekly', 'daily', 'personalized',
    'radar',
  };
  if (tokens.any(surfaces.contains)) return PlayOrigin.unknown;
  const active = {
    'search', 'library', 'liked', 'favorite', 'favourite', 'favorites',
    'artist', 'download', 'downloads', 'local', 'history',
  };
  // A bare "playlist" is the user's own playlist in visit history;
  // a plugin/editorial playlist arrives as a feed section instead
  // (already returned unknown above).
  if (tokens.contains('playlist')) return PlayOrigin.active;
  if (tokens.any(active.contains)) return PlayOrigin.active;
  return PlayOrigin.unknown;
}

/// Taste weight factor for a play origin.
/// - active -> [activeWeight] (default 1.0, the reference)
/// - programmed / unknown -> [programmedWeight] (default 0.6)
/// - null (origin missing in history stored before P0-1) -> 1.0
///   neutral, so replaying/migrating old history neither inflates
///   nor deflates taste it already contributed.
double playOriginWeight(
  PlayOrigin? origin, {
  double activeWeight = 1.0,
  double programmedWeight = 0.6,
}) =>
    switch (origin) {
      PlayOrigin.active => activeWeight,
      PlayOrigin.programmed || PlayOrigin.unknown => programmedWeight,
      null => 1.0,
    };

PlayOrigin? playOriginFromName(Object? name) {
  for (final o in PlayOrigin.values) {
    if (o.name == name) return o;
  }
  return null;
}

/// P0-2 per-artist listener segment, trailing 30 days of *active*
/// plays (Spotify interview: super listener = >15 active
/// streams/month; light 1-2, moderate 3-15 by construction).
/// Computed from history, never stored as truth.
///
/// Nur decision 2026-12-26: the 3/15 thresholds are configurable
/// (GlobalConfig.moderateListenerMin / superListenerThreshold,
/// validated whole-or-reject, surfaced via SafeConfigStore) and
/// the count feeding them is recency-weighted (see
/// [weightedActivePlays]) so old interest decays instead of
/// suppressing new interest at full strength until it falls off
/// the 30-day cliff.
enum ArtistSegment { none, light, moderate, superListener }

/// Default segment window / decay. The half-life is remote-tunable
/// via GlobalConfig.segmentRecencyHalfLifeDays; these defaults are
/// what direct callers and tests get without config wiring.
const int segmentWindowDays = 30;
const double segmentRecencyHalfLifeDays = 14.0;

ArtistSegment artistSegmentForActivePlays(
  int activePlays30d, {
  int moderateMin = 3,
  int superThreshold = 15,
}) =>
    artistSegmentForWeightedActivePlays(
      activePlays30d.toDouble(),
      moderateMin: moderateMin,
      superThreshold: superThreshold,
    );

/// Segment from a recency-weighted active-play count. Same bands
/// as the raw count at full recency (3 today = moderate, 15 today
/// = moderate, 16 today = super); aged plays contribute fractions,
/// so e.g. 16 plays 29 days ago weigh ~3.8 at the default
/// half-life -- moderate, no longer super.
ArtistSegment artistSegmentForWeightedActivePlays(
  double weightedActivePlays, {
  int moderateMin = 3,
  int superThreshold = 15,
}) {
  if (weightedActivePlays > superThreshold) {
    return ArtistSegment.superListener;
  }
  if (weightedActivePlays >= moderateMin) return ArtistSegment.moderate;
  // Any in-window active play is at least light, even decayed
  // below 1.0; none means no active play in the window at all.
  if (weightedActivePlays > 0) return ArtistSegment.light;
  return ArtistSegment.none;
}

/// Recency weight of one active play at [at], relative to [now]:
/// 1.0 for the whole first day, then halving every [halfLifeDays]
/// of whole days of age, 0 outside the trailing [windowDays]
/// window or in the future. Age is floored to whole days on
/// purpose: the segment bands are count thresholds (moderate
/// starts at exactly 3), so sub-day decay pushed a listener with
/// exactly 3 active plays today below moderate minutes after the
/// third play (3 x 0.5^(minutes/14d) < 3). Decay still fades a
/// weeks-old burst (16 plays 29 days ago weigh ~3.8); it just does
/// not erode today's count. A non-positive/non-finite
/// half-life falls back to the default rather than dividing by it
/// (config validation should already have rejected such a value;
/// this keeps direct callers safe too).
double segmentRecencyWeight({
  required DateTime at,
  DateTime? now,
  double halfLifeDays = segmentRecencyHalfLifeDays,
  int windowDays = segmentWindowDays,
}) {
  final reference = now ?? DateTime.now();
  if (at.isAfter(reference)) return 0;
  final ageDays =
      reference.difference(at).inMicroseconds / Duration.microsecondsPerDay;
  if (ageDays > windowDays) return 0;
  final halfLife = (halfLifeDays.isFinite && halfLifeDays > 0)
      ? halfLifeDays
      : segmentRecencyHalfLifeDays;
  return math.pow(0.5, ageDays.floorToDouble() / halfLife).toDouble();
}

/// Recency-weighted active-play count for one artist: sum of
/// [segmentRecencyWeight] over its active play times. This is the
/// number segment/active-streams calculations should compare
/// against the configured 3/15 thresholds, so a burst from weeks
/// ago cannot outrank (suppress) this week's listening.
double weightedActivePlays(
  Iterable<DateTime> activePlayTimes, {
  DateTime? now,
  double halfLifeDays = segmentRecencyHalfLifeDays,
  int windowDays = segmentWindowDays,
}) {
  final reference = now ?? DateTime.now();
  var total = 0.0;
  for (final at in activePlayTimes) {
    total += segmentRecencyWeight(
      at: at,
      now: reference,
      halfLifeDays: halfLifeDays,
      windowDays: windowDays,
    );
  }
  return total;
}

/// Segment directly from an artist's active play times, with the
/// configured thresholds and decay applied in one place.
ArtistSegment artistSegmentForActivePlayTimes(
  Iterable<DateTime> activePlayTimes, {
  DateTime? now,
  int moderateMin = 3,
  int superThreshold = 15,
  double halfLifeDays = segmentRecencyHalfLifeDays,
  int windowDays = segmentWindowDays,
}) =>
    artistSegmentForWeightedActivePlays(
      weightedActivePlays(
        activePlayTimes,
        now: now,
        halfLifeDays: halfLifeDays,
        windowDays: windowDays,
      ),
      moderateMin: moderateMin,
      superThreshold: superThreshold,
    );

/// Recency-weighted streams-per-listener per artist (single
/// on-device listener, so weighted active plays IS the weighted
/// streams-per-listener figure), strongest first. Artists whose
/// plays have all aged out of the window are omitted, matching
/// the raw-count calculation's empty result for old history.
Map<String, double> weightedActiveStreamsPerListener(
  Map<String, Iterable<DateTime>> activePlayTimesByArtist, {
  DateTime? now,
  double halfLifeDays = segmentRecencyHalfLifeDays,
  int windowDays = segmentWindowDays,
}) {
  final reference = now ?? DateTime.now();
  final weighted = <String, double>{};
  for (final entry in activePlayTimesByArtist.entries) {
    final value = weightedActivePlays(
      entry.value,
      now: reference,
      halfLifeDays: halfLifeDays,
      windowDays: windowDays,
    );
    if (value > 0) weighted[entry.key] = value;
  }
  final entries = weighted.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return Map.fromEntries(entries);
}

/// Composition priority of a segment for anchor shelves
/// (Because / On Repeat / Daily Mix-For You). Light/none artists
/// are discovery candidates, not anchors, so they add nothing here.
double artistSegmentPriority(ArtistSegment segment) => switch (segment) {
      ArtistSegment.superListener => 1.0,
      ArtistSegment.moderate => 0.5,
      ArtistSegment.light || ArtistSegment.none => 0.0,
    };
