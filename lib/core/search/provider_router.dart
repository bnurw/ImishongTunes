class ProviderRouter {
  final List<String> priority;
  static final Map<String, int> _failures = {};
  static final Map<String, DateTime> _cooldownUntil = {};
  ProviderRouter(this.priority);
  String? next() {
    for (final p in priority) {
      final until = _cooldownUntil[p];
      if (until == null || DateTime.now().isAfter(until)) return p;
    }
    return null;
  }
  bool isAvailable(String p) {
    final until = _cooldownUntil[p];
    return until == null || DateTime.now().isAfter(until);
  }

  void recordFailure(String p) {
    _failures[p] = (_failures[p] ?? 0) + 1;
    if (_failures[p]! >= 3) {
      _cooldownUntil[p] = DateTime.now().add(const Duration(minutes: 3));
      _failures[p] = 0;
    }
  }
  /// Empty result: try the next provider, but this is NOT a failure.
  /// A healthy plugin must not cool down because the user searched
  /// three strange names in a row.
  void recordEmpty(String p) {}

  bool get allInCooldown =>
      priority.isNotEmpty && priority.every((p) => !isAvailable(p));

  /// Half-open probe: when every provider is in cooldown (e.g. a brief
  /// network drop), allow one probe of the primary provider instead of
  /// blocking search for the whole cooldown.
  String? probeCandidate() => allInCooldown ? priority.first : null;

  void recordSuccess(String p) {
    _failures[p] = 0;
    _cooldownUntil.remove(p);
  }

  /// Test/reset hook.
  static void resetAll() {
    _failures.clear();
    _cooldownUntil.clear();
  }
}
