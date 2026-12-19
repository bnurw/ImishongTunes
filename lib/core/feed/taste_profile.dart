import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:path_provider/path_provider.dart';

enum SignalType { search, trackClick, playStart, playComplete, repeat, skip, like, dislike, addToPlaylist, notInterested, artistSkip, impression }
enum TimeBucket { morning, afternoon, evening, night }

TimeBucket bucketOf(DateTime t) =>
    t.hour < 12 ? TimeBucket.morning : t.hour < 17 ? TimeBucket.afternoon : t.hour < 21 ? TimeBucket.evening : TimeBucket.night;

class SignalEvent {
  final SignalType type; final String trackId; final String artist;
  final String? language; final DateTime at; final double listenedRatio;
  SignalEvent(this.type, this.trackId, this.artist, {this.language, DateTime? at, this.listenedRatio = 0}) : at = at ?? DateTime.now();
  Map<String, dynamic> toJson() => {'t': type.index, 'id': trackId, 'a': artist, 'l': language, 'at': at.millisecondsSinceEpoch, 'r': listenedRatio};
  factory SignalEvent.fromJson(Map<String, dynamic> m) => SignalEvent(SignalType.values[m['t'] as int], '${m['id']}', '${m['a']}', language: m['l'] as String?, at: DateTime.fromMillisecondsSinceEpoch(m['at'] as int), listenedRatio: (m['r'] as num?)?.toDouble() ?? 0);
}

/// On-device taste profile. appLanguage is NEVER read here.
/// countryCode only for trending; musicLanguages unlimited dynamic map.
class TasteProfile {
  String? countryCode;
  final Map<String, double> musicLanguages = {};
  final Map<String, double> artistAffinity = {};
  final Map<String, double> tempArtistPenalty = {};
  final Set<String> suppressed = {};
  final List<SignalEvent> events = [];
  final Map<String, DateTime> lastPlayed = {};
  final Map<String, int> playCounts = {};

  double _decay(DateTime at) {
    final days = DateTime.now().difference(at).inHours / 24;
    return pow(0.5, days / 14).toDouble(); // 14-day half-life
  }

  void record(SignalEvent e) {
    events.add(e);
    final w = _decay(e.at);
    double delta = switch (e.type) {
      SignalType.playComplete => 3, SignalType.repeat => 5,
      SignalType.like || SignalType.addToPlaylist => 6,
      SignalType.search => 4, SignalType.notInterested || SignalType.dislike => -10,
      SignalType.skip => e.listenedRatio < 0.2 ? -3 : e.listenedRatio < 0.5 ? -1 : e.listenedRatio < 0.8 ? 0.5 : 3,
      _ => 0,
    };
    if (e.type == SignalType.notInterested || e.type == SignalType.dislike) suppressed.add(e.trackId);
    if (e.type == SignalType.artistSkip) tempArtistPenalty[e.artist] = (tempArtistPenalty[e.artist] ?? 0) + 0.2;
    if (delta != 0) {
      artistAffinity[e.artist] = (artistAffinity[e.artist] ?? 0) + delta * w;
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
    final cutoff = DateTime.now().subtract(const Duration(days: 90));
    events.removeWhere((e) => e.at.isBefore(cutoff));
  }

  List<String> get topArtists => (artistAffinity.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(10).map((e) => e.key).toList();

  /// Trending fallback hierarchy; never appLanguage.
  String get trendingTitle => countryCode != null
      ? 'Trending in $countryCode'
      : musicLanguages.isNotEmpty
          ? 'Top ${musicLanguages.keys.first.toUpperCase()}'
          : 'Global Trending';

  Future<File> _file() async => File('${(await getApplicationDocumentsDirectory()).path}/taste_profile.json');

  Future<void> save() async {
    try {
      await (await _file()).writeAsString(jsonEncode({
        'country': countryCode, 'langs': musicLanguages, 'artists': artistAffinity,
        'suppressed': suppressed.toList(), 'counts': playCounts,
        'events': events.map((e) => e.toJson()).toList(),
      }));
    } catch (_) {}
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      countryCode = m['country'] as String?;
      (m['langs'] as Map?)?.forEach((k, v) => musicLanguages['$k'] = (v as num).toDouble());
      (m['artists'] as Map?)?.forEach((k, v) => artistAffinity['$k'] = (v as num).toDouble());
      suppressed.addAll((m['suppressed'] as List? ?? []).map((e) => '$e'));
      (m['counts'] as Map?)?.forEach((k, v) => playCounts['$k'] = v as int);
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
