import 'dart:math';

String uuidV7() {
  final ms = DateTime.now().millisecondsSinceEpoch;
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[0] = (ms >> 40) & 0xff; b[1] = (ms >> 32) & 0xff;
  b[2] = (ms >> 24) & 0xff; b[3] = (ms >> 16) & 0xff;
  b[4] = (ms >> 8) & 0xff; b[5] = ms & 0xff;
  b[6] = (b[6] & 0x0f) | 0x70;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
}

enum VersionType { original, remix, slowedReverb, lofi, nightcore, acoustic, live, cover, instrumental, unknown }

VersionType versionOf(String title) {
  final t = title.toLowerCase();
  if (t.contains('lofi')) return VersionType.lofi;
  if (t.contains('slowed')) return VersionType.slowedReverb;
  if (t.contains('nightcore')) return VersionType.nightcore;
  if (t.contains('remix')) return VersionType.remix;
  if (t.contains('acoustic')) return VersionType.acoustic;
  if (t.contains('live')) return VersionType.live;
  if (t.contains('cover')) return VersionType.cover;
  if (t.contains('instrumental')) return VersionType.instrumental;
  return VersionType.original;
}

class CanonicalSong {
  final String bloomeSongId;
  final String songGroupId;
  final String? parentSongId;
  final VersionType versionType;
  String? mergedIntoSongId;
  final String normalizedTitle;
  final String artist;
  final int? durationMs;
  final String? isrc;
  final double confidence;
  CanonicalSong({required this.bloomeSongId, required this.songGroupId, this.parentSongId,
    required this.versionType, this.mergedIntoSongId, required this.normalizedTitle,
    required this.artist, this.durationMs, this.isrc, this.confidence = 0.5});
}

class ProviderMapping {
  final String providerId;
  final String providerSongId;
  final String bloomeSongId;
  const ProviderMapping(this.providerId, this.providerSongId, this.bloomeSongId);
  String get key => '$providerId|$providerSongId';
}

class MergeRecord {
  final String sourceSongId, targetSongId, reason, actor;
  final double confidence;
  final DateTime mergedAt;
  bool reversed = false;
  MergeRecord(this.sourceSongId, this.targetSongId, this.reason, this.confidence, this.actor)
      : mergedAt = DateTime.now().toUtc();
}

class SongIdentityStore {
  final Map<String, CanonicalSong> songs = {};
  final Map<String, ProviderMapping> mappings = {};
  final List<MergeRecord> merges = [];

  String resolveCanonicalSongId(String id) {
    var cur = id;
    final seen = <String>{};
    while (songs[cur]?.mergedIntoSongId != null && seen.add(cur)) {
      cur = songs[cur]!.mergedIntoSongId!;
    }
    return cur;
  }

  bool merge(String source, String target, String reason, double confidence, String actor) {
    if (source == target) return false;
    if (resolveCanonicalSongId(target) == source) return false; // cycle
    final s = songs[source];
    if (s == null || songs[target] == null) return false;
    s.mergedIntoSongId = target;
    merges.add(MergeRecord(source, target, reason, confidence, actor));
    return true;
  }

  void reverseMerge(String source) {
    songs[source]?.mergedIntoSongId = null;
    for (final m in merges.where((m) => m.sourceSongId == source)) {
      m.reversed = true;
    }
  }

  CanonicalSong resolve({required String providerId, required String providerSongId,
      required String title, required String artist, int? durationMs, String? isrc}) {
    final existing = mappings['$providerId|$providerSongId'];
    if (existing != null) return songs[resolveCanonicalSongId(existing.bloomeSongId)]!;
    final version = versionOf(title);
    final norm = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '').trim();
    for (final s in songs.values) {
      if (s.mergedIntoSongId != null) continue;
      final exact = isrc != null && s.isrc == isrc && s.versionType == version;
      final high = s.normalizedTitle == norm &&
          s.artist.toLowerCase() == artist.toLowerCase() &&
          s.versionType == version &&
          durationMs != null && s.durationMs != null &&
          (durationMs - s.durationMs!).abs() < 3000;
      if (exact || high) {
        mappings['$providerId|$providerSongId'] =
            ProviderMapping(providerId, providerSongId, s.bloomeSongId);
        return s;
      }
    }
    final id = uuidV7();
    final song = CanonicalSong(bloomeSongId: id, songGroupId: id, versionType: version,
        normalizedTitle: norm, artist: artist, durationMs: durationMs, isrc: isrc);
    songs[id] = song;
    mappings['$providerId|$providerSongId'] = ProviderMapping(providerId, providerSongId, id);
    return song;
  }
}
