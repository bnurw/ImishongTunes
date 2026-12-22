import 'dart:math' as math;

/// Duration-proportional seek/scrub + short tune/BGM signal tracking.
/// No fixed-second rules: a 15s tune and a 4-minute song differ.
enum PlaybackSignal {
  completePlay,
  repeatPlay,
  rewindReplay,
  skipIntro,
  scrubAndSkip,
  earlySkip,
  neutral,
}

class SignalResult {
  final PlaybackSignal signal;
  final double weight;
  const SignalResult(this.signal, this.weight);
}

class PlaybackSignalTracker {
  final int durationSec;
  double actualListenedSec = 0;
  int forwardSeekCount = 0;
  bool _rewound = false;
  double _listenedAfterRewind = 0;
  bool _validSkipIntro = false;
  bool repeated = false;

  PlaybackSignalTracker({required this.durationSec});

  bool get isShort => durationSec < 45;
  double get ratio =>
      durationSec <= 0 ? 0 : actualListenedSec / durationSec;
  double get microSeekThreshold =>
      (durationSec * 0.05).clamp(2.0, 5.0).toDouble();

  /// Normal playback tick only; seek jumps never counted here.
  void onPlayed(double deltaSec) {
    if (deltaSec > 0 && deltaSec <= 3.0) {
      actualListenedSec += deltaSec;
      if (_rewound) _listenedAfterRewind += deltaSec;
    }
  }

  void onRepeat() => repeated = true;

  /// Call once on onSeekEnd (rapid drag counts once).
  void onSeekEnd({
    required int fromSec,
    required int toSec,
    required int listenedAfterSec,
  }) {
    final jump = toSec - fromSec;
    if (jump.abs() < microSeekThreshold) return;
    if (jump < 0) {
      _rewound = true;
      _listenedAfterRewind = listenedAfterSec.toDouble();
      return;
    }
    forwardSeekCount++;
    if (durationSec >= 60 &&
        fromSec <= durationSec * 0.25 &&
        listenedAfterSec >= math.min(30, durationSec * 0.25)) {
      _validSkipIntro = true;
    }
  }

  SignalResult finalize() {
    if (repeated) {
      return SignalResult(
          PlaybackSignal.repeatPlay, isShort ? 0.95 : 0.85);
    }
    final completeRatio = isShort ? 0.85 : 0.75;
    if (ratio >= completeRatio) {
      return const SignalResult(PlaybackSignal.completePlay, 0.8);
    }
    if (_rewound &&
        _listenedAfterRewind >= math.min(10, durationSec * 0.20)) {
      return const SignalResult(PlaybackSignal.rewindReplay, 0.60);
    }
    if (forwardSeekCount >= 2 && ratio < 0.40) {
      return const SignalResult(PlaybackSignal.scrubAndSkip, -0.30);
    }
    if (_validSkipIntro) {
      return const SignalResult(PlaybackSignal.skipIntro, 0.0);
    }
    final earlyLimit = isShort
        ? math.min(5, durationSec * 0.25)
        : math.min(30, durationSec * 0.20);
    if (actualListenedSec < earlyLimit) {
      return const SignalResult(PlaybackSignal.earlySkip, -0.5);
    }
    return const SignalResult(PlaybackSignal.neutral, 0.0);
  }
}
