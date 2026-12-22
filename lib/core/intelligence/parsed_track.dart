enum ContentType { track, song, short, shortTune, playlist, jukebox, mix, live, nonMusic, unknown }
enum TrackVersion { original, remix, slowed, lofi, cover, live, acoustic, karaoke }

class ParsedTrack {
  final ContentType contentType;
  final String cleanTitle;
  final String originalTitle;
  final List<String> artists;
  final String? movie;
  final TrackVersion version;
  final String language; // bn|hi|en|ta|te|other
  final double confidence; // 0..1

  const ParsedTrack({
    required this.contentType,
    required this.cleanTitle,
    this.originalTitle = '',
    this.artists = const [],
    this.movie,
    this.version = TrackVersion.original,
    this.language = 'other',
    this.confidence = 0.5,
  });

  /// Confidence gate: below this, never suppress/filter content.
  bool get canSuppress =>
      confidence >= 0.6 &&
      contentType != ContentType.track &&
      contentType != ContentType.song &&
      contentType != ContentType.live &&
      contentType != ContentType.shortTune;
}
