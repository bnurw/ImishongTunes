import 'dart:math' as math;

import '../feed/listener_signals.dart';

export '../feed/listener_signals.dart'
    show PlayInitiation, PlayOrigin, PlayOriginDetail, PlaybackContext;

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

  /// P0-1 origin carried through to the taste event. The tracker
  /// does NOT scale [weight] by origin: TasteProfile is the single
  /// place origin weighting happens, so it can never double-apply.
  final PlayOrigin origin;

  /// Full P0-1 detail (entry + initiation + context) when the
  /// caller recorded it; [origin] is derived from it. Null for
  /// legacy callers that only supplied a summary [origin].
  final PlayOriginDetail? originDetail;
  const SignalResult(this.signal, this.weight,
      {this.origin = PlayOrigin.unknown, this.originDetail});
}

class PlaybackSignalTracker {
  final int durationSec;

  /// How this play was reached (P0-1); unknown when the caller
  /// does not know, which taste treats as programmed. Derived
  /// from [originDetail] when one is supplied (detail wins over a
  /// conflicting summary, so the three recorded facts -- entry,
  /// initiation, context -- are never overridden by a stale
  /// source-name classification).
  final PlayOrigin origin;
  final PlayOriginDetail? originDetail;
  double actualListenedSec = 0;
  int forwardSeekCount = 0;
  bool _rewound = false;
  double _listenedAfterRewind = 0;
  bool _validSkipIntro = false;
  bool repeated = false;

  PlaybackSignalTracker({
    required this.durationSec,
    PlayOrigin origin = PlayOrigin.unknown,
    this.originDetail,
  }) : origin = originDetail?.origin ?? origin;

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
      return SignalResult(PlaybackSignal.repeatPlay, isShort ? 0.95 : 0.85,
          origin: origin, originDetail: originDetail);
    }
    final completeRatio = isShort ? 0.85 : 0.75;
    if (ratio >= completeRatio) {
      return SignalResult(PlaybackSignal.completePlay, 0.8, origin: origin, originDetail: originDetail);
    }
    if (_rewound &&
        _listenedAfterRewind >= math.min(10, durationSec * 0.20)) {
      return SignalResult(PlaybackSignal.rewindReplay, 0.60, origin: origin, originDetail: originDetail);
    }
    if (forwardSeekCount >= 2 && ratio < 0.40) {
      return SignalResult(PlaybackSignal.scrubAndSkip, -0.30, origin: origin, originDetail: originDetail);
    }
    if (_validSkipIntro) {
      return SignalResult(PlaybackSignal.skipIntro, 0.0, origin: origin, originDetail: originDetail);
    }
    final earlyLimit = isShort
        ? math.min(5, durationSec * 0.25)
        : math.min(30, durationSec * 0.20);
    if (actualListenedSec < earlyLimit) {
      return SignalResult(PlaybackSignal.earlySkip, -0.5, origin: origin, originDetail: originDetail);
    }
    return SignalResult(PlaybackSignal.neutral, 0.0, origin: origin, originDetail: originDetail);
  }
}
