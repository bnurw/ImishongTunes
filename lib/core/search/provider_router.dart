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
  void recordSuccess(String p) => _failures[p] = 0;
}
