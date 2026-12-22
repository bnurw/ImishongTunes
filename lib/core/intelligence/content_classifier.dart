import 'parsed_track.dart';
import 'title_cleaner.dart';

class ContentClassifier {
  static final _playlistWords = RegExp(
    r'\b(jukebox|non[-\s]?stop|full album|playlist|top\s*\d+|mashup|best of)\b',
    caseSensitive: false,
  );

  /// Classify one item. [knownArtists] verifies entity splits: a split is
  /// only trusted when one side matches a known artist/channel.
  static ParsedTrack classify({
    required String title,
    String? channel,
    String? source,
    int? durationSec,
    List<String> knownArtists = const [],
  }) {
    final cleaned = TitleCleaner.clean(title);
    var type = ContentType.unknown;
    var confidence = 0.4;
    final lower = title.toLowerCase();

    if (RegExp(r'\b(live performance|concert|live session|unplugged session)\b')
        .hasMatch(lower)) {
      type = ContentType.live;
      confidence = 0.8;
    } else if (_playlistWords.hasMatch(lower)) {
      type = lower.contains('jukebox') ? ContentType.jukebox : ContentType.playlist;
      confidence = 0.85;
    } else if (durationSec != null && durationSec < 45) {
      // Short tune/BGM is valid content, never suppressed or demoted.
      final tuneWords = RegExp(
          r'\b(tune|bgm|theme|ringtone|interlude|flute|piano|ost|intro|outro|instrumental)\b',
          caseSensitive: false);
      type = tuneWords.hasMatch(title)
          ? ContentType.shortTune
          : ContentType.short;
      confidence = 0.85;
    } else if (durationSec != null && durationSec > 25 * 60) {
      type = ContentType.jukebox;
      confidence = 0.65;
    } else if (durationSec != null && durationSec >= 90 && durationSec <= 8 * 60) {
      type = ContentType.track;
      confidence = 0.75;
    } else if (durationSec != null && durationSec > 8 * 60) {
      // Long performance (qawwali/classical/live) may still be a track:
      // low confidence so the gate never suppresses it.
      type = ContentType.mix;
      confidence = 0.45;
    }

    final trustedSource = source == 'ytmusic' ||
        (channel != null && channel.trim().endsWith('- Topic'));
    // Trusted music source wins over duration guesses, but never over
    // explicit jukebox/playlist wording in the title.
    if (trustedSource && !_playlistWords.hasMatch(lower)) {
      type = ContentType.track;
      confidence = 0.95;
    }

    // Entity split "Artist - Song" / "Song | Artist", verified only.
    var cleanTitle = cleaned.cleanTitle;
    var artists = <String>[];
    final parts = cleanTitle
        .split(RegExp(r'\s+[-–—|]\s+'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length >= 2 && knownArtists.isNotEmpty) {
      final known = knownArtists.map((a) => a.toLowerCase()).toSet();
      if (known.contains(parts.first.toLowerCase())) {
        artists = [parts.first];
        cleanTitle = parts.sublist(1).join(' - ');
      } else if (known.contains(parts[1].toLowerCase())) {
        cleanTitle = parts.first;
        artists = [parts[1]];
      }
    }
    if (artists.isEmpty && channel != null && channel.trim().endsWith('- Topic')) {
      artists = [channel.trim().replaceAll(RegExp(r'\s*-\s*Topic$'), '')];
    }

    return ParsedTrack(
      contentType: type,
      cleanTitle: cleanTitle,
      originalTitle: title,
      artists: artists,
      movie: cleaned.movie,
      version: cleaned.version,
      language: TitleCleaner.detectLanguage(title),
      confidence: confidence.clamp(0.0, 1.0),
    );
  }
}
