import 'dart:convert';

enum NotInterestedScope { video, song, artist }

class HiddenItem {
  final NotInterestedScope scope;
  final String key; // videoId | signature | artist
  final String label;
  const HiddenItem(this.scope, this.key, this.label);
  Map<String, dynamic> toJson() =>
      {'scope': scope.name, 'key': key, 'label': label};
  static HiddenItem? fromJson(Map<String, dynamic> j) {
    final scope = NotInterestedScope.values
        .where((s) => s.name == j['scope'])
        .firstOrNull;
    if (scope == null) return null;
    return HiddenItem(scope, j['key']?.toString() ?? '',
        j['label']?.toString() ?? '');
  }
}

/// Three-scope Not Interested. Artist is a soft negative, never a ban.
/// Direct search never hides: [isHidden] is for Home/Auto-Mix/Reco only.
class NotInterestedStore {
  final List<HiddenItem> items = [];

  static String signature(String cleanTitle, String primaryArtist) =>
      '${cleanTitle.toLowerCase().trim()}|${primaryArtist.toLowerCase().trim()}';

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

  /// Soft artist penalty for ranking (0 = none, capped, decays by restore).
  double artistPenalty(String artist) => items.any((i) =>
          i.scope == NotInterestedScope.artist &&
          i.key == artist.toLowerCase().trim())
      ? 0.25
      : 0;

  String encode() => jsonEncode(items.map((i) => i.toJson()).toList());

  static NotInterestedStore decode(String raw) {
    final store = NotInterestedStore();
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final e in list) {
          if (e is Map<String, dynamic>) {
            final item = HiddenItem.fromJson(e);
            if (item != null) store.items.add(item);
          }
        }
      }
    } catch (_) {}
    return store;
  }
}
