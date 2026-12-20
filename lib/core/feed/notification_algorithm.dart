/// Notification algorithm (Imishong-style): rank by relevance,
/// recency, unread first; cap frequency; never spam.
class NotificationItem {
  final String id, title, body;
  final int timestamp;
  final bool read, home;
  final double relevance; // taste match 0..1
  const NotificationItem(this.id, this.title, this.body,
      {required this.timestamp, this.read = false, this.home = false,
      this.relevance = 0.5});
}

class NotificationAlgorithm {
  static const maxPerDay = 3;
  static List<NotificationItem> rank(List<NotificationItem> items) {
    final now = DateTime.now().millisecondsSinceEpoch;
    double score(NotificationItem n) {
      final ageHours = (now - n.timestamp) / 3600000;
      final recency = ageHours < 24 ? 1.0 : (ageHours < 168 ? 0.5 : 0.2);
      return (n.read ? 0 : 2) + n.relevance + recency;
    }
    return [...items]..sort((a, b) => score(b).compareTo(score(a)));
  }
  static bool shouldShowHome(NotificationItem n, int shownToday) =>
      n.home && !n.read && shownToday < maxPerDay;
}
