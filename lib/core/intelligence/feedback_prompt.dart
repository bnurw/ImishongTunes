/// Non-intrusive feedback: max once per session, 5-day cooldown after
/// vote or dismiss. Pure logic, persistence by caller.
class FeedbackPromptGate {
  static const cooldown = Duration(days: 5);
  bool _shownThisSession = false;
  DateTime? lastPromptAt;

  FeedbackPromptGate({this.lastPromptAt});

  bool shouldShow({DateTime? now}) {
    if (_shownThisSession) return false;
    final last = lastPromptAt;
    if (last != null && (now ?? DateTime.now()).difference(last) < cooldown) {
      return false;
    }
    return true;
  }

  void markShown({DateTime? now}) {
    _shownThisSession = true;
    lastPromptAt = now ?? DateTime.now();
  }
}
