/// Non-intrusive feedback, doubt-driven: ask only when the system is
/// unsure (Did-you-mean, Smart Replace, low-confidence result), never on
/// a fixed calendar alone. Same context cools down, a different doubt
/// may still ask — people re-search and re-listen to the same song for
/// a long time, so one global 5-day silence would miss real signals.
class FeedbackPromptGate {
  static const contextCooldown = Duration(days: 2);
  static const maxPerSession = 2;

  int _shownThisSession = 0;
  final Map<String, DateTime> lastByContext;

  FeedbackPromptGate({Map<String, DateTime>? lastByContext})
      : lastByContext = lastByContext ?? {};

  /// [uncertain] must be true: confident results never ask.
  bool shouldShow({
    required String context,
    required bool uncertain,
    DateTime? now,
  }) {
    if (!uncertain) return false;
    if (_shownThisSession >= maxPerSession) return false;
    final last = lastByContext[context];
    if (last != null &&
        (now ?? DateTime.now()).difference(last) < contextCooldown) {
      return false;
    }
    return true;
  }

  void markShown(String context, {DateTime? now}) {
    _shownThisSession++;
    lastByContext[context] = now ?? DateTime.now();
  }
}
