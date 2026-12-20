import 'thresholds.dart';

enum NotifyDecision { send, schedule, delay, skip, expire }
enum FeedbackCase { aOpenedNoPlay, bOpenedPlayed, cOpenedSkipped, dDismissed }
enum TasteStage { aInitial, bEarly, cConfidence, dAdaptation }

class NotificationCandidate {
  final String id, category;
  final double relevance, freshness;
  final int expiryMs;
  const NotificationCandidate(this.id, this.category,
      {this.relevance = 0.5, this.freshness = 0.5, required this.expiryMs});
}

class NotificationEngine {
  int sentToday = 0, sentThisWeek = 0;
  final Set<String> _sentIds = {};

  NotifyDecision decide(NotificationCandidate c, {required int nowMs,
      required int hour}) {
    if (nowMs > c.expiryMs) return NotifyDecision.expire;
    if (_sentIds.contains(c.id)) return NotifyDecision.skip; // duplicate
    if (hour >= 23 || hour < 7) return NotifyDecision.delay; // quiet hours
    if (sentToday >= Thresholds.promoMaxPerDay ||
        sentThisWeek >= Thresholds.promoMaxPerWeek) {
      return NotifyDecision.schedule;
    }
    final score = c.relevance * 0.7 + c.freshness * 0.3;
    if (score < 0.35) return NotifyDecision.skip;
    _sentIds.add(c.id);
    sentToday++; sentThisWeek++;
    return NotifyDecision.send;
  }

  /// Exact 4-case feedback. Music Interest vs Notification
  /// Engagement strictly separate.
  FeedbackCase classify({required bool opened, required int playSec,
      required bool completed}) {
    if (!opened) return FeedbackCase.dDismissed;
    if (playSec >= Thresholds.meaningfulListeningSec || completed) {
      return FeedbackCase.bOpenedPlayed;
    }
    if (playSec >= Thresholds.veryShortPlaybackSec) {
      return FeedbackCase.cOpenedSkipped;
    }
    return FeedbackCase.aOpenedNoPlay;
  }

  TasteStage stageFor(int meaningfulPlays) {
    if (meaningfulPlays <= 1) return TasteStage.aInitial;
    if (meaningfulPlays <= 5) return TasteStage.bEarly;
    if (meaningfulPlays <= 20) return TasteStage.cConfidence;
    return TasteStage.dAdaptation;
  }
}
