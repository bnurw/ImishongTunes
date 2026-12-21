class RankingConfig {
  final int configVersion;
  final double immediate, evergreen, discovery, variety;
  final int maxPerArtist, maxPerSongGroup;
  final Duration shownCooldown, skipCooldown, notInterestedCooldown;
  final Map<String, double> weights;
  const RankingConfig({
    this.configVersion = 1,
    this.immediate = 0.38, this.evergreen = 0.28,
    this.discovery = 0.24, this.variety = 0.10,
    this.maxPerArtist = 2, this.maxPerSongGroup = 1,
    this.shownCooldown = const Duration(hours: 6),
    this.skipCooldown = const Duration(days: 2),
    this.notInterestedCooldown = const Duration(days: 30),
    this.weights = const {
      'qualified_play': 3, 'replay': 5, 'favorite': 6,
      'early_skip': -3, 'not_interested': -10, 'search_intent': 1,
    },
  });

  static const defaults = RankingConfig();

  static RankingConfig fromRemote(Map<String, dynamic>? m) {
    if (m == null) return defaults;
    try {
      final c = RankingConfig(
        configVersion: (m['config_version'] as num?)?.toInt() ?? 1,
        immediate: (m['immediate'] as num?)?.toDouble() ?? defaults.immediate,
        evergreen: (m['evergreen'] as num?)?.toDouble() ?? defaults.evergreen,
        discovery: (m['discovery'] as num?)?.toDouble() ?? defaults.discovery,
        variety: (m['variety'] as num?)?.toDouble() ?? defaults.variety,
        maxPerArtist: (m['max_per_artist'] as num?)?.toInt() ?? defaults.maxPerArtist,
        maxPerSongGroup: (m['max_per_song_group'] as num?)?.toInt() ?? defaults.maxPerSongGroup,
      );
      final sum = c.immediate + c.evergreen + c.discovery + c.variety;
      if (sum < 0.9 || sum > 1.1 || c.maxPerArtist < 1) return defaults;
      return c;
    } catch (_) {
      return defaults;
    }
  }
}

class ShelfCandidate {
  final String songId, artist, songGroupId;
  final double score;
  final bool evergreen, discovery, variety;
  const ShelfCandidate(this.songId, this.artist, this.songGroupId, this.score,
      {this.evergreen = false, this.discovery = false, this.variety = false});
}

List<ShelfCandidate> applySlotBudget(List<ShelfCandidate> pool, RankingConfig cfg,
    {int shelfSize = 20, Set<String> cooldown = const {}}) {
  final sorted = [...pool]..sort((a, b) => b.score.compareTo(a.score));
  final out = <ShelfCandidate>[];
  final artistCount = <String, int>{};
  final groupCount = <String, int>{};
  for (final c in sorted) {
    if (out.length >= shelfSize) break;
    if (cooldown.contains(c.songId)) continue;
    if ((artistCount[c.artist] ?? 0) >= cfg.maxPerArtist) continue;
    if ((groupCount[c.songGroupId] ?? 0) >= cfg.maxPerSongGroup) continue;
    out.add(c);
    artistCount[c.artist] = (artistCount[c.artist] ?? 0) + 1;
    groupCount[c.songGroupId] = (groupCount[c.songGroupId] ?? 0) + 1;
  }
  return out;
}

class DualMemoryTaste {
  final Map<String, double> shortTerm = {};
  final Map<String, double> longTerm = {};
  void record(String artist, double weight, {bool favorite = false}) {
    shortTerm[artist] = (shortTerm[artist] ?? 0) + weight;
    if (weight > 0 || favorite) {
      longTerm[artist] = (longTerm[artist] ?? 0) + weight.abs();
    }
  }
  double score(String artist) =>
      (shortTerm[artist] ?? 0) * 0.6 + (longTerm[artist] ?? 0) * 0.4;
}

class UserAdaptation {
  double discoveryShare;
  UserAdaptation({this.discoveryShare = 0.24});
  void observe({required bool discoveryPlayed, required bool replayFavorite}) {
    if (discoveryPlayed) discoveryShare += 0.01;
    if (replayFavorite) discoveryShare -= 0.01;
    discoveryShare = discoveryShare.clamp(0.10, 0.35);
  }
}

class ConfigQuality {
  final int version;
  final double qualifiedRate, skipRate, refreshNoClickRate;
  const ConfigQuality(this.version, this.qualifiedRate, this.skipRate, this.refreshNoClickRate);
  bool get healthy => skipRate < 0.4 && refreshNoClickRate < 0.5;
}

int chooseConfigVersion(ConfigQuality baseline, ConfigQuality candidate) {
  if (!candidate.healthy) return baseline.version;
  return candidate.qualifiedRate > baseline.qualifiedRate
      ? candidate.version
      : baseline.version;
}

enum PlayTier { earlySkip, weakPlay, qualifiedPlay, completeOrReplay }

PlayTier playTier({required int listenedSec, required int durationSec}) {
  if (durationSec <= 0) return PlayTier.weakPlay;
  final ratio = listenedSec / durationSec;
  if (ratio >= 0.8 && durationSec >= 30) return PlayTier.completeOrReplay;
  if (durationSec < 60) {
    if (ratio >= 0.5 && durationSec >= 30) return PlayTier.qualifiedPlay;
    if (ratio >= 0.4) return PlayTier.weakPlay;
  } else {
    if (listenedSec >= 30 && ratio >= 0.25) return PlayTier.qualifiedPlay;
    if (listenedSec >= 15) return PlayTier.weakPlay;
  }
  if (listenedSec <= 10) return PlayTier.earlySkip;
  return PlayTier.weakPlay;
}

double artistMultiplier(int alreadyOnShelf) =>
    alreadyOnShelf == 0 ? 1.0 : alreadyOnShelf == 1 ? 0.70 : 0.25;

bool isObjectiveChart(String shelf) =>
    shelf == 'Billboard' || shelf == 'Trending Now' || shelf == 'Top Searches Today';

bool moodCoherent(String sessionMood, String trackGenre) =>
    sessionMood.isEmpty || trackGenre.toLowerCase().contains(sessionMood.toLowerCase());
