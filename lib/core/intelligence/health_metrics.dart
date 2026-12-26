import 'dart:async';
import 'dart:convert';

import 'self_healing.dart';

/// Step 7 audit wiring (3): real health counters feeding
/// [evaluateHealing] (plan 2.10). Counts only — no user data, no song
/// ids, nothing that identifies anyone. Every counter is incremented
/// from a real event at its call site (feed generation outcome,
/// config validation, play/skip signal); there are no fixtures and
/// no invented numbers. A counter with no live hook yet stays 0 and
/// is documented as such rather than faked:
/// - crashes: no global error handler is wired in this step
///   (main.dart untouched); [recordCrash] exists for that wiring.
/// - playbackInterferences: no player hook reports interference yet;
///   [recordPlaybackInterference] exists for when one does. Feed code
///   structurally cannot touch playback (see self_healing.dart).
class HealthCounters {
  int sessions = 0;
  int crashes = 0;
  int exceptions = 0;
  int invalidFeeds = 0;
  int generationFailures = 0;
  int generationSuccesses = 0;
  int playbackInterferences = 0;
  int configValidationFailures = 0;
  int configApplied = 0;
  int plays = 0;
  int skips = 0;

  HealthCounters();

  void recordSession() => sessions++;
  void recordCrash() => crashes++;
  void recordException() => exceptions++;
  void recordInvalidFeed() => invalidFeeds++;
  void recordGenerationFailure() => generationFailures++;
  void recordGenerationSuccess() => generationSuccesses++;
  void recordPlaybackInterference() => playbackInterferences++;
  void recordConfigValidationFailure() => configValidationFailures++;
  void recordConfigApplied() => configApplied++;
  void recordPlay() => plays++;
  void recordSkip() => skips++;

  HealthSample snapshot() => HealthSample(
        sessions: sessions,
        crashes: crashes,
        exceptions: exceptions,
        invalidFeeds: invalidFeeds,
        generationFailures: generationFailures,
        playbackInterferences: playbackInterferences,
        configValidationFailures: configValidationFailures,
        plays: plays,
        skips: skips,
      );

  /// Counters accumulated since [baseline] (e.g. since the current
  /// config was applied), so a config is judged on its own window,
  /// not on history from before it existed. Never negative.
  HealthSample deltaSince(HealthCounters baseline) {
    int d(int now, int before) => now > before ? now - before : 0;
    return HealthSample(
      sessions: d(sessions, baseline.sessions),
      crashes: d(crashes, baseline.crashes),
      exceptions: d(exceptions, baseline.exceptions),
      invalidFeeds: d(invalidFeeds, baseline.invalidFeeds),
      generationFailures:
          d(generationFailures, baseline.generationFailures),
      playbackInterferences:
          d(playbackInterferences, baseline.playbackInterferences),
      configValidationFailures:
          d(configValidationFailures, baseline.configValidationFailures),
      plays: d(plays, baseline.plays),
      skips: d(skips, baseline.skips),
    );
  }

  HealthCounters copy() => HealthCounters()
    ..sessions = sessions
    ..crashes = crashes
    ..exceptions = exceptions
    ..invalidFeeds = invalidFeeds
    ..generationFailures = generationFailures
    ..generationSuccesses = generationSuccesses
    ..playbackInterferences = playbackInterferences
    ..configValidationFailures = configValidationFailures
    ..configApplied = configApplied
    ..plays = plays
    ..skips = skips;

  Map<String, dynamic> toJson() => {
        'sessions': sessions,
        'crashes': crashes,
        'exceptions': exceptions,
        'invalidFeeds': invalidFeeds,
        'generationFailures': generationFailures,
        'generationSuccesses': generationSuccesses,
        'playbackInterferences': playbackInterferences,
        'configValidationFailures': configValidationFailures,
        'configApplied': configApplied,
        'plays': plays,
        'skips': skips,
      };

  String encode() => jsonEncode(toJson());

  /// Corrupt/absent persisted counters decode to zero, never crash:
  /// losing health history only delays a rollback decision (sample
  /// size gate), it must never break the app.
  static HealthCounters decode(String? raw) {
    final c = HealthCounters();
    if (raw == null || raw.isEmpty) return c;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return c;
      int v(String k) {
        final x = m[k];
        return x is int && x >= 0 ? x : 0;
      }

      c
        ..sessions = v('sessions')
        ..crashes = v('crashes')
        ..exceptions = v('exceptions')
        ..invalidFeeds = v('invalidFeeds')
        ..generationFailures = v('generationFailures')
        ..generationSuccesses = v('generationSuccesses')
        ..playbackInterferences = v('playbackInterferences')
        ..configValidationFailures = v('configValidationFailures')
        ..configApplied = v('configApplied')
        ..plays = v('plays')
        ..skips = v('skips');
    } catch (_) {
      return HealthCounters();
    }
    return c;
  }
}

/// Periodic + event-driven healing evaluation over real counters.
///
/// - [evaluateNow] judges the window since the current config was
///   applied ([markConfigApplied] resets the window) and, on a
///   rollback decision, actually rolls the [SafeConfigStore] back.
///   A disable-module decision is reported via [onDecision]; the
///   caller records the module as locally disabled (remote config
///   remains the source of truth for disabledModules).
/// - Previous-config health: the window BEFORE the current config
///   was applied. If that window already had severe factors, rolling
///   back is pointless and evaluateHealing keeps the current config.
///   This is an approximation from on-device counts, documented as
///   such; thresholds remain Step 5 starting values.
/// - Periodic: [start] runs a timer (default 30 min, foreground
///   only — no background exact-time reliance); feed generation also
///   calls [maybeEvaluate] every [evaluateEveryGenerations] outcomes
///   so a busy session is judged without waiting for the timer.
class HealingMonitor {
  final SafeConfigStore store;
  final HealthCounters counters;
  final void Function(HealingDecision decision)? onDecision;
  final int evaluateEveryGenerations;

  HealthCounters _windowStart;
  bool _previousHealthy = true;
  int _generationsSinceEvaluate = 0;
  Timer? _timer;

  HealingMonitor({
    required this.store,
    required this.counters,
    this.onDecision,
    this.evaluateEveryGenerations = 20,
  }) : _windowStart = counters.copy();

  /// Call after a new remote config is applied: the pre-apply window
  /// becomes the "previous config" evidence, and judging of the new
  /// config starts from a clean window.
  void markConfigApplied() {
    final before = counters.deltaSince(_windowStart);
    _previousHealthy = evaluateHealing(
          before,
          previousConfigHealthy: true,
        ).action ==
        HealingAction.keep;
    _windowStart = counters.copy();
    _generationsSinceEvaluate = 0;
  }

  HealingDecision evaluateNow() {
    final sample = counters.deltaSince(_windowStart);
    final decision = evaluateHealing(
      sample,
      previousConfigHealthy: _previousHealthy && store.canRollback,
    );
    if (decision.action == HealingAction.rollbackConfig) {
      if (store.rollback()) {
        // Judging restarts for the restored config.
        _windowStart = counters.copy();
        _previousHealthy = true;
      }
    }
    if (decision.action != HealingAction.keep) {
      onDecision?.call(decision);
    }
    _generationsSinceEvaluate = 0;
    return decision;
  }

  /// Call on every feed generation outcome (success or failure).
  void maybeEvaluate() {
    _generationsSinceEvaluate++;
    if (_generationsSinceEvaluate >= evaluateEveryGenerations) {
      evaluateNow();
    }
  }

  void start({Duration period = const Duration(minutes: 30)}) {
    _timer?.cancel();
    _timer = Timer.periodic(period, (_) => evaluateNow());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
