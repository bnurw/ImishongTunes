/// Unified candidate model + deduplication for the personalized Home Feed.
/// Phase 1 of 4: model, normalization, matching. No backend.
///
/// Duplicate identity (owner decision 2026-12-26, low false-drop):
/// same normalised title+artist alone is NEVER a duplicate. A hard
/// duplicate needs strong identity: same ISRC, same provider track
/// id, or same base title + artist + version signature with
/// durations within tolerance. Remix/live/acoustic/instrumental/
/// etc. are distinct versions. When title+artist+version match but
/// a duration is missing, identity is unproven: the pair is only
/// "suspect" (demote/mark), never hard-dropped.
class TrackCandidate {
  final String trackId;
  final String title;
  final String cleanTitle;
  final String primaryArtist;
  final List<String> featuredArtists;
  final String? album;
  final Duration? duration;
  final DateTime? releaseDate;
  // Mutable enrichment (gateway fix part A): deduplicate() unions
  // genres/tags and fills language/chartRank from a proven-
  // duplicate copy that carried them, so section/chart enrichment
  // survives the cross-source merge instead of depending on which
  // copy won. Null/empty still means unknown, never guessed.
  String? musicLanguage;
  List<String> genres;
  List<String> tags;
  int? chartRank;
  final Set<String> sourceIds;
  final Set<String> sourceNames;
  final bool playable;
  final String? playableProvider;
  final String? playableId;
  final String? artwork;
  final double metadataConfidence;

  /// Recording identity when a source actually provides it
  /// (normalised: no hyphens/spaces, upper-case). Null = unknown;
  /// the current plugin model carries no ISRC, so this stays null
  /// there instead of being guessed.
  final String? isrc;

  /// P2-2: explicit source metadata only. true = labeled AI persona,
  /// false = source says not AI, null = unknown (current plugin
  /// model). Never inferred/detected/guessed.
  final bool? aiPersona;
  double finalScore;

  /// P0-3 quality-gate demotion (title-spam / upload burst /
  /// suspect duplicate). Set by the gate before ranking;
  /// rankCandidates subtracts it from finalScore. 0 = untouched.
  /// Not persisted in snapshots (section order already reflects
  /// it, like finalScore).
  double qualityPenalty;

  /// P0-3 suspect-duplicate mark: a same title+artist+version
  /// track exists but identity could not be proven (a duration
  /// is missing and no ISRC/provider identity settles it). The
  /// track stays in the feed, demoted via [qualityPenalty];
  /// this flag only records why. Never set on the user's own
  /// library/downloads/local tracks.
  bool qualitySuspect;

  TrackCandidate({
    required this.trackId,
    required this.title,
    required this.primaryArtist,
    this.featuredArtists = const [],
    this.album,
    this.duration,
    this.releaseDate,
    this.musicLanguage,
    this.genres = const [],
    this.tags = const [],
    this.chartRank,
    Set<String>? sourceIds,
    Set<String>? sourceNames,
    this.playable = false,
    this.playableProvider,
    this.playableId,
    this.artwork,
    this.metadataConfidence = 1,
    String? isrc,
    this.aiPersona,
    this.finalScore = 0,
    this.qualityPenalty = 0,
    this.qualitySuspect = false,
  })  : cleanTitle = normalizeTitle(title),
        isrc = normalizeIsrc(isrc),
        sourceIds = sourceIds ?? {},
        sourceNames = sourceNames ?? {};

  int get sourceCount => sourceNames.length;

  /// Normalised title with version segments removed, e.g.
  /// "Song (DJ X Remix)" -> "song". A version word that is part
  /// of the title proper ("Live Forever") stays in the base.
  late final String baseTitle = _parseVersion(cleanTitle).$1;

  /// Canonical version descriptor, '' for the plain version.
  /// "Song (DJ X Remix)" -> "dj remix x"; "Song - Live" -> "live".
  /// Different remixers/venues stay distinct (low false-drop).
  late final String versionSignature = _parseVersion(cleanTitle).$2;

  /// Normalised primary artist, featured-artist suffix removed so
  /// "A feat. B" and "A" identify the same primary artist.
  late final String artistKey = _artistKey(primaryArtist);

  /// Grouping key: base title + artist + version. Plain titles
  /// keep the historical "title::artist" shape; versioned titles
  /// append "::version" so a remix never groups with the original.
  /// This key alone does NOT prove a duplicate (duration/ISRC/
  /// provider identity decides that, see [duplicateMatch]); it
  /// only narrows which candidates are worth comparing.
  String get dedupKey => versionSignature.isEmpty
      ? '$baseTitle::$artistKey'
      : '$baseTitle::$artistKey::$versionSignature';

  bool get isValid =>
      trackId.isNotEmpty &&
      title.trim().isNotEmpty &&
      primaryArtist.trim().isNotEmpty &&
      (duration == null || duration! > Duration.zero);
}

final _stripPatterns = [
  RegExp(r'\(\s*official\s+(video|audio|music video)\s*\)', caseSensitive: false),
  RegExp(r'\[\s*official\s+(video|audio)\s*\]', caseSensitive: false),
  RegExp(r'\(\s*lyrics?\s*\)', caseSensitive: false),
  RegExp(r'\(\s*remaster(ed)?[^)]*\)', caseSensitive: false),
  RegExp(r'\(\s*feat\.?[^)]*\)', caseSensitive: false),
  RegExp(r'\bft\.?\s+.*$', caseSensitive: false),
];

/// Version labels stay: Remix/Live/Acoustic/Instrumental are distinct.
/// (Remaster/feat/official-video labels are not versions and go.)
String normalizeTitle(String raw) {
  var t = raw.trim();
  for (final p in _stripPatterns) {
    t = t.replaceAll(p, '');
  }
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String normalizeText(String raw) => raw
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// ISRCs compare without separators/case; blank means unknown.
String? normalizeIsrc(String? raw) {
  if (raw == null) return null;
  final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
  return cleaned.isEmpty ? null : cleaned;
}

String _artistKey(String raw) {
  var key = normalizeText(raw);
  for (final marker in [' featuring ', ' feat ', ' ft ']) {
    final at = key.indexOf(marker);
    if (at > 0) key = key.substring(0, at);
  }
  return key.trim();
}

/// Words that mark a distinct version when they appear in a
/// bracketed segment, a " - " suffix, or trailing the title.
const _versionTokens = {
  'remix', 'live', 'acoustic', 'instrumental', 'karaoke', 'demo',
  'nightcore', 'slowed', 'reverb', '8d', 'cover', 'reprise', 'dub',
  'extended', 'edit', 'mix', 'unplugged', 'stripped', 'piano',
  'orchestral', 'sped', 'version', 'radio', 'club',
};

/// Descriptor words that carry no identity inside a version
/// segment ("Official Remix" / "Acoustic Version" are still
/// just the remix / acoustic version).
const _versionStopwords = {
  'official', 'audio', 'video', 'music', 'lyric', 'lyrics', 'the',
  'version', 'ver',
};

/// Split a clean title into (normalised base, version signature).
/// Only bracketed / dash-suffix / trailing version labels count,
/// so "Live Forever" and "Song (Part 2)" keep their full base.
(String, String) _parseVersion(String cleanTitle) {
  var rest = cleanTitle;
  final descriptor = <String>{};
  var tookSegment = false;

  bool takeSegment(String segment) {
    final words = normalizeText(segment).split(' ');
    if (!words.any(_versionTokens.contains)) return false;
    tookSegment = true;
    descriptor.addAll(words.where((w) =>
        w.isNotEmpty && !_versionStopwords.contains(w)));
    return true;
  }

  // Bracketed segments: "(DJ X Remix)", "[Live at Wembley]".
  rest = rest.replaceAllMapped(RegExp(r'\(([^)]*)\)|\[([^\]]*)\]'), (m) {
    final segment = m.group(1) ?? m.group(2) ?? '';
    return takeSegment(segment) ? ' ' : m.group(0)!;
  });

  // Dash suffix: "Song - Radio Edit". Only the last suffix, and
  // only when it actually names a version ("Song - Part 2" stays).
  final dash = rest.lastIndexOf(' - ');
  if (dash > 0 && takeSegment(rest.substring(dash + 3))) {
    rest = rest.substring(0, dash);
  }

  // Trailing version words: "Song Remix", "Song Sped Up".
  final words = normalizeText(rest).split(' ');
  while (words.length > 1) {
    final pair = words.length > 2
        ? '${words[words.length - 2]} ${words.last}'
        : '';
    if (pair == 'sped up' || pair == 'slowed down') {
      descriptor.addAll([words.removeLast(), words.removeLast()]);
      tookSegment = true;
    } else if (_versionTokens.contains(words.last)) {
      final word = words.removeLast();
      if (!_versionStopwords.contains(word)) descriptor.add(word);
      tookSegment = true;
    } else {
      break;
    }
  }

  final base = words.join(' ').trim();
  if (base.isEmpty || !tookSegment) {
    // No version found (or the title is only a version word):
    // the whole normalised title is the base, plain version.
    return (normalizeText(cleanTitle), '');
  }
  final signature = descriptor.toList()..sort();
  return (base, signature.join(' '));
}

/// How strongly two candidates prove to be the same recording.
enum DuplicateMatch {
  /// Proven same recording: safe to collapse to one copy.
  strong,

  /// Same base title+artist+version but identity unproven
  /// (a duration is missing, no ISRC/provider proof): keep
  /// both, demote/mark the weaker copy, never hard-drop.
  suspect,

  /// Different recordings/versions, or no evidence of sameness.
  distinct,
}

/// Strong-identity duplicate test (owner decision 2026-12-26).
/// Same title+artist alone is [DuplicateMatch.distinct] unless
/// version also matches and duration/ISRC/provider identity
/// proves it; missing duration can only ever yield suspect.
DuplicateMatch duplicateMatch(
  TrackCandidate a,
  TrackCandidate b, {
  int toleranceSec = 2,
}) {
  // ISRC is recording identity where available: different ISRCs
  // are different recordings even if everything else matches.
  if (a.isrc != null && b.isrc != null) {
    if (a.isrc != b.isrc) return DuplicateMatch.distinct;
    final da = a.duration?.inSeconds;
    final db = b.duration?.inSeconds;
    // Same ISRC but wildly different durations is a metadata
    // conflict (edit/mistag): suspect, not a hard drop.
    if (da != null && db != null && (da - db).abs() > toleranceSec) {
      return DuplicateMatch.suspect;
    }
    return DuplicateMatch.strong;
  }

  // Same provider track id is the same item, whatever the
  // (possibly re-tagged) title says.
  final provider = a.playableProvider;
  if (provider != null &&
      provider.isNotEmpty &&
      provider == b.playableProvider &&
      a.playableId != null &&
      a.playableId!.isNotEmpty &&
      a.playableId == b.playableId) {
    return DuplicateMatch.strong;
  }

  // Everything else needs base title + artist + version to match.
  if (a.dedupKey != b.dedupKey) return DuplicateMatch.distinct;

  // Same track id re-surfaced (same section pool / same plugin):
  // strong when providers do not contradict each other. Ids are
  // only unique within one provider, so two different non-null
  // providers fall through to the duration test instead.
  if (a.trackId == b.trackId &&
      (a.playableProvider == null ||
          b.playableProvider == null ||
          a.playableProvider == b.playableProvider)) {
    return DuplicateMatch.strong;
  }

  final da = a.duration?.inSeconds;
  final db = b.duration?.inSeconds;
  if (da == null || db == null) return DuplicateMatch.suspect;
  return (da - db).abs() <= toleranceSec
      ? DuplicateMatch.strong
      : DuplicateMatch.distinct;
}

/// Source names that mean "the user's own music": library,
/// downloads and local files are never quality-gated.
bool isOwnLibrarySourceName(String name) => name
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9]+'))
    .any({'library', 'download', 'downloads', 'local'}.contains);

bool isOwnLibraryCandidate(TrackCandidate c) =>
    c.sourceNames.any(isOwnLibrarySourceName) ||
    c.sourceIds.any(isOwnLibrarySourceName);

/// Which copy survives a merge / stays undemoted: the user's own
/// copy first, then playable, then one with a known duration
/// (proven identity beats suspect), then better metadata.
int candidatePreference(TrackCandidate c) =>
    (isOwnLibraryCandidate(c) ? 8 : 0) +
    (c.playable ? 4 : 0) +
    (c.duration != null ? 2 : 0) +
    (c.metadataConfidence >= 1 ? 1 : 0);

/// Merge proven duplicates only ([DuplicateMatch.strong]): same
/// title+artist with a different version, a clearly different
/// duration, or a missing duration all survive as separate
/// candidates. Suspect pairs are marked ([TrackCandidate
/// .qualitySuspect] on the weaker copy) but never merged away.
/// Merging keeps the preferred copy and unions its sources, so
/// multi-source consensus is preserved.
List<TrackCandidate> deduplicate(
  List<TrackCandidate> input, {
  int toleranceSec = 2,
}) {
  final kept = <TrackCandidate>[];
  // Only candidates sharing a grouping key, ISRC or provider id
  // can possibly match; index kept copies by all three.
  final byKey = <String, List<int>>{};
  void index(int at, TrackCandidate c) {
    byKey.putIfAbsent('k:${c.dedupKey}', () => []).add(at);
    if (c.isrc != null) byKey.putIfAbsent('i:${c.isrc}', () => []).add(at);
    final provider = c.playableProvider;
    if (provider != null && c.playableId != null) {
      byKey.putIfAbsent('p:$provider:${c.playableId}', () => []).add(at);
    }
  }

  for (final c in input.where((c) => c.isValid)) {
    final probes = <int>{
      ...?byKey['k:${c.dedupKey}'],
      if (c.isrc != null) ...?byKey['i:${c.isrc}'],
      if (c.playableProvider != null && c.playableId != null)
        ...?byKey['p:${c.playableProvider}:${c.playableId}'],
    };
    int? mergeAt;
    for (final at in probes) {
      final match = duplicateMatch(kept[at], c, toleranceSec: toleranceSec);
      if (match == DuplicateMatch.strong) {
        mergeAt = at;
        break;
      }
      if (match == DuplicateMatch.suspect &&
          !isOwnLibraryCandidate(c) &&
          candidatePreference(c) <= candidatePreference(kept[at])) {
        // Mark only; the gate (which has the configured penalty)
        // is what demotes. Own-library copies are never marked.
        c.qualitySuspect = true;
      }
    }
    if (mergeAt == null) {
      index(kept.length, c);
      kept.add(c);
      continue;
    }
    final existing = kept[mergeAt];
    final winner =
        candidatePreference(c) > candidatePreference(existing) ? c : existing;
    final loser = identical(winner, c) ? existing : c;
    winner.sourceIds.addAll(loser.sourceIds);
    winner.sourceNames.addAll(loser.sourceNames);
    // Proven duplicate = one recording: union/fill enrichment so
    // a genre/language/chart signal present on either copy (e.g.
    // one section categorised it, another did not) is not lost.
    winner.genres = {...winner.genres, ...loser.genres}.toList();
    winner.tags = {...winner.tags, ...loser.tags}.toList();
    winner.musicLanguage ??= loser.musicLanguage;
    if (loser.chartRank != null &&
        (winner.chartRank == null || loser.chartRank! < winner.chartRank!)) {
      winner.chartRank = loser.chartRank;
    }
    // A proven duplicate is one recording: keep the lower
    // demotion so a spam-titled re-upload's penalty cannot
    // punish the clean copy it merged into (low false-drop).
    if (loser.qualityPenalty < winner.qualityPenalty) {
      winner.qualityPenalty = loser.qualityPenalty;
    }
    kept[mergeAt] = winner;
    if (!identical(winner, existing)) index(mergeAt, winner);
  }
  return kept;
}

/// Session displayed-track index: no proven-duplicate songs
/// across batches. Suspect pairs (identity unproven) may still
/// show -- low false-drop -- and are marked suspect instead.
class DisplayedTrackIndex {
  final _shown = <TrackCandidate>[];

  bool claim(TrackCandidate c, {int toleranceSec = 2}) {
    for (final shown in _shown) {
      final match = duplicateMatch(shown, c, toleranceSec: toleranceSec);
      if (match == DuplicateMatch.strong) return false;
      if (match == DuplicateMatch.suspect && !isOwnLibraryCandidate(c)) {
        c.qualitySuspect = true;
      }
    }
    _shown.add(c);
    return true;
  }

  bool contains(TrackCandidate c, {int toleranceSec = 2}) => _shown.any(
      (shown) =>
          duplicateMatch(shown, c, toleranceSec: toleranceSec) ==
          DuplicateMatch.strong);

  void reset() => _shown.clear();
  int get length => _shown.length;
}
