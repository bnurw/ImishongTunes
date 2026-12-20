/// Centralized, versioned behavioral thresholds.
/// Experimental defaults, not universal standards.
class Thresholds {
  static const version = 1;
  static const viewableVisibleFraction = 0.5;
  static const viewableDurationMs = 1000;
  static const veryShortPlaybackSec = 5;
  static const earlySkipBoundarySec = 30;
  static const meaningfulListeningSec = 30;
  static const hookWindowStartSec = 5;
  static const hookWindowEndSec = 12;
  static const impressionFlushSec = 20;
  static const retentionDays = 45;
  static const promoMaxPerDay = 1;
  static const promoMaxPerWeek = 3;
}
