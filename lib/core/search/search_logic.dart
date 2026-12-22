/// Tunable thresholds for search intelligence.
class SearchConfig {
  /// Show "Did you mean…?" below this many results.
  static const typoMinResults = 3;

  /// …or when the top result's text match is below this (0–1).
  /// Plugin search often returns 20+ partial results for a typo,
  /// so result count alone never triggers the suggestion.
  static const typoTopTextMatchThreshold = 0.55;

  /// Primary provider timeout; fallbacks get less so total wait stays low.
  static const primaryTimeout = Duration(seconds: 4);
  static const fallbackTimeout = Duration(milliseconds: 2500);
}

bool shouldSuggestTypo({
  required int resultCount,
  required double topTextMatch,
}) =>
    resultCount < SearchConfig.typoMinResults ||
    topTextMatch < SearchConfig.typoTopTextMatchThreshold;

Duration timeoutForProvider(int index) =>
    index == 0 ? SearchConfig.primaryTimeout : SearchConfig.fallbackTimeout;

/// Stale-while-revalidate: cached data wins over an error screen.
/// Returns fresh data on success, cached data on failure, rethrows
/// only when there is nothing cached.
Future<T> staleWhileRevalidate<T>({
  required T? cached,
  required Future<T> Function() fetch,
}) async {
  try {
    return await fetch();
  } catch (_) {
    if (cached != null) return cached;
    rethrow;
  }
}

/// A tapped "Did you mean: X?" must search only X — never the label.
String cleanSuggestionQuery(String raw) {
  var q = raw.trim();
  q = q.replaceFirst(RegExp(r'^did you mean:\s*', caseSensitive: false), '');
  q = q.replaceAll(RegExp(r'\?+$'), '').trim();
  return q;
}
