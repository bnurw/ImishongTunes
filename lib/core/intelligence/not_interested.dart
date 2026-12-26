import 'dart:convert';

enum NotInterestedScope { video, song, artist }

class HiddenItem {
  final NotInterestedScope scope;
  final String key; // videoId | signature | artist
  final String label;

  /// Track the user was looking at when hiding. Lets Undo/Settings
  /// restore also lift the taste-profile suppression for that exact
  /// track (the two stores must move together). Null on items stored
  /// before this field existed.
  final String? trackId;

  /// When hidden (epoch ms). Null on legacy items. Recorded for
  /// Settings display/future expiry policy; hiding itself does not
  /// silently expire -- only Undo, Settings restore, or a strong
  /// active signal (like / chosen play) lifts it.
  final int? hiddenAtMs;
  const HiddenItem(this.scope, this.key, this.label,
      {this.trackId, this.hiddenAtMs});
  Map<String, dynamic> toJson() => {
        'scope': scope.name,
        'key': key,
        'label': label,
        if (trackId != null) 'trackId': trackId,
        if (hiddenAtMs != null) 'hiddenAtMs': hiddenAtMs,
      };
  static HiddenItem? fromJson(Map<String, dynamic> j) {
    final scope = NotInterestedScope.values
        .where((s) => s.name == j['scope'])
        .firstOrNull;
    if (scope == null) return null;
    final key = j['key']?.toString() ?? '';
    if (key.isEmpty) return null;
    return HiddenItem(scope, key, j['label']?.toString() ?? '',
        trackId: j['trackId']?.toString(),
        hiddenAtMs: j['hiddenAtMs'] is int ? j['hiddenAtMs'] as int : null);
  }
}

/// Three-scope Not Interested. Artist is a soft negative, never a ban.
/// Direct search never hides: [isHidden] is for Home/Auto-Mix/Reco only.
class NotInterestedStore {
  final List<HiddenItem> items = [];

  /// Punctuation/case-insensitive normalisation so the signature made
  /// from ContentClassifier's cleanTitle in the song menu matches the
  /// candidate cleanTitle/baseTitle produced by track_candidate.dart
  /// (different cleaners; raw lower-casing alone missed matches).
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Canonical artist-scope key (menu and ranking must agree).
  static String artistKey(String artist) => _norm(artist);

  static String signature(String cleanTitle, String primaryArtist) =>
      '${_norm(cleanTitle)}|${_norm(primaryArtist)}';

  void add(HiddenItem item) {
    items.removeWhere((i) => i.scope == item.scope && i.key == item.key);
    items.add(item);
  }

  void restore(HiddenItem item) =>
      items.removeWhere((i) => i.scope == item.scope && i.key == item.key);

  bool isHidden({
    required String videoId,
    required String cleanTitle,
    required String primaryArtist,
  }) =>
      items.any((i) =>
          (i.scope == NotInterestedScope.video && i.key == videoId) ||
          (i.scope == NotInterestedScope.song &&
              i.key == signature(cleanTitle, primaryArtist)));

  /// Candidate-side check: try every title form the feed carries
  /// (cleanTitle keeps version words, baseTitle strips them), so a
  /// song-scope hide catches the same song under another video id.
  bool isHiddenCandidate({
    required String trackId,
    required Iterable<String> titles,
    required String primaryArtist,
  }) =>
      items.any((i) =>
          (i.scope == NotInterestedScope.video && i.key == trackId) ||
          (i.scope == NotInterestedScope.song &&
              titles.any(
                  (t) => i.key == signature(t, primaryArtist))));

  /// Soft artist penalty for ranking (0 = none, capped, decays by restore).
  double artistPenalty(String artist) => items.any((i) =>
          i.scope == NotInterestedScope.artist &&
          (i.key == _norm(artist) ||
              i.key == artist.toLowerCase().trim()))
      ? 0.25
      : 0;

  /// Smart Replace identity migration: a video-scope hide keyed by the
  /// old track id must follow the replacement, and stored trackIds
  /// must point at the live id. Returns how many items moved.
  int migrateTrackId(String oldId, String newId) {
    if (oldId == newId || oldId.isEmpty || newId.isEmpty) return 0;
    var moved = 0;
    for (var n = 0; n < items.length; n++) {
      final i = items[n];
      final keyMoves =
          i.scope == NotInterestedScope.video && i.key == oldId;
      if (keyMoves || i.trackId == oldId) {
        items[n] = HiddenItem(i.scope, keyMoves ? newId : i.key, i.label,
            trackId: newId, hiddenAtMs: i.hiddenAtMs);
        moved++;
      }
    }
    return moved;
  }

  String encode() => jsonEncode(items.map((i) => i.toJson()).toList());

  static NotInterestedStore decode(String raw) {
    final store = NotInterestedStore();
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final e in list) {
          if (e is Map<String, dynamic>) {
            final item = HiddenItem.fromJson(e);
            // add() dedupes scope+key: a corrupt/duplicated stored
            // list cannot resurrect stale duplicate entries.
            if (item != null) store.add(item);
          }
        }
      }
    } catch (_) {}
    return store;
  }
}
