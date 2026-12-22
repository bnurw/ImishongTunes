import 'parsed_track.dart';

class CleanedTitle {
  final String cleanTitle;
  final String? movie;
  final TrackVersion version;
  const CleanedTitle(this.cleanTitle, {this.movie, this.version = TrackVersion.original});
}

class TitleCleaner {
  static final _noise = RegExp(
    r'\b(official\s*(music\s*)?(video|audio)|lyric(s)?\s*video|full\s*song|4k|hd|uhd|visualizer|audio\s*song)\b',
    caseSensitive: false,
  );
  static final _movie = RegExp(r'\(from\s+"?([^")]+)"?\)', caseSensitive: false);

  static TrackVersion detectVersion(String title) {
    final t = title.toLowerCase();
    if (t.contains('slowed')) return TrackVersion.slowed;
    if (t.contains('lofi') || t.contains('lo-fi')) return TrackVersion.lofi;
    if (t.contains('remix')) return TrackVersion.remix;
    if (t.contains('karaoke')) return TrackVersion.karaoke;
    if (t.contains('acoustic')) return TrackVersion.acoustic;
    if (t.contains('cover')) return TrackVersion.cover;
    if (RegExp(r'\blive\b').hasMatch(t)) return TrackVersion.live;
    return TrackVersion.original;
  }

  static CleanedTitle clean(String raw) {
    String? movie;
    var s = raw.replaceAllMapped(_movie, (m) {
      movie = m.group(1)?.trim();
      return ' ';
    });
    final version = detectVersion(s);
    s = s.replaceAll(_noise, ' ');
    s = s.replaceAll(RegExp(r'[\[\](){}|]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'[\s\-–—]+$'), '').trim();
    if (s.isEmpty) s = raw.trim();
    return CleanedTitle(s, movie: movie, version: version);
  }

  static String detectLanguage(String text) {
    if (RegExp(r'[\u0980-\u09FF]').hasMatch(text)) return 'bn';
    if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'hi';
    if (RegExp(r'[\u0B80-\u0BFF]').hasMatch(text)) return 'ta';
    if (RegExp(r'[\u0C00-\u0C7F]').hasMatch(text)) return 'te';
    if (RegExp(r'[a-zA-Z]').hasMatch(text)) return 'en';
    return 'other';
  }
}
