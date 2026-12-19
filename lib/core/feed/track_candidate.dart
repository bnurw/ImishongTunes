/// Unified candidate model + deduplication for the personalized Home Feed.
/// Phase 1 of 4: model, normalization, matching. No backend.
class TrackCandidate {
  final String trackId;
  final String title;
  final String cleanTitle;
  final String primaryArtist;
  final List<String> featuredArtists;
  final String? album;
  final Duration? duration;
  final DateTime? releaseDate;
  final String? musicLanguage;
  final List<String> genres;
  final List<String> tags;
  final int? chartRank;
  final Set<String> sourceIds;
  final Set<String> sourceNames;
  final bool playable;
  final String? playableProvider;
  final String? playableId;
  final String? artwork;
  final double metadataConfidence;
  double finalScore;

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
    this.finalScore = 0,
  })  : cleanTitle = normalizeTitle(title),
        sourceIds = sourceIds ?? {},
        sourceNames = sourceNames ?? {};

  int get sourceCount => sourceNames.length;
  String get dedupKey =>
      '${normalizeText(cleanTitle)}::${normalizeText(primaryArtist)}';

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

/// Merge duplicates: same dedupKey merges sources, keeps playable first.
List<TrackCandidate> deduplicate(List<TrackCandidate> input) {
  final byKey = <String, TrackCandidate>{};
  for (final c in input.where((c) => c.isValid)) {
    final existing = byKey[c.dedupKey];
    if (existing == null) {
      byKey[c.dedupKey] = c;
    } else {
      existing.sourceIds.addAll(c.sourceIds);
      existing.sourceNames.addAll(c.sourceNames);
      if (!existing.playable && c.playable) byKey[c.dedupKey] = c
        ..sourceIds.addAll(existing.sourceIds)
        ..sourceNames.addAll(existing.sourceNames);
    }
  }
  return byKey.values.toList();
}

/// Session displayed-track index: no duplicate songs across batches.
class DisplayedTrackIndex {
  final _shown = <String>{};
  bool claim(TrackCandidate c) => _shown.add(c.dedupKey);
  bool contains(TrackCandidate c) => _shown.contains(c.dedupKey);
  void reset() => _shown.clear();
  int get length => _shown.length;
}
