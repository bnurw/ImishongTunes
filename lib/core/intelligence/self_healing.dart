import '../feed/ranking_config.dart';
import 'global_config.dart';

/// Step 5: self-healing + safe remote config (plan 2.7 + 2.10).
///
/// Pure decision logic: no storage, no network, no playback access.
/// Playback isolation is structural here — nothing in this file can
/// stop, pause or reconfigure the player; the worst outcome is a
/// config rollback or one named module being disabled.

/// Holds the current validated config pair plus the previous validated
/// pair, so rollback is always "return to the last config that passed
/// validation", never a guess and never a half-applied payload.
class SafeConfigStore {
  GlobalConfig _global;
  RankingConfig _ranking;
  GlobalConfig? _prevGlobal;
  RankingConfig? _prevRanking;

  SafeConfigStore({
    GlobalConfig global = GlobalConfig.safeDefault,
    RankingConfig ranking = RankingConfig.defaults,
  })  : _global = global,
        _ranking = ranking;

  GlobalConfig get global => _global;
  RankingConfig get ranking => _ranking;
  bool get canRollback => _prevGlobal != null && _prevRanking != null;

  /// Apply a remote payload atomically: BOTH parts must validate or
  /// NOTHING changes. Returns true only when the new pair is active.
  bool applyRemote({
    required Map<String, dynamic> globalJson,
    required Map<String, dynamic> rankingJson,
  }) {
    final nextGlobal = GlobalConfig.tryParse(globalJson);
    final nextRanking = RankingConfig.tryFromRemote(rankingJson);
    if (nextGlobal == null || nextRanking == null) return false;
    if (nextGlobal.version < _global.version) return false; // stale
    if (nextRanking.configVersion < _ranking.configVersion) return false;
    _prevGlobal = _global;
    _prevRanking = _ranking;
    // Kill switch: safe defaults, but the previous pair stays available
    // for rollback once the switch is lifted by a newer config.
    _global =
        nextGlobal.killSwitch ? GlobalConfig.safeDefault : nextGlobal;
    _ranking = nextRanking;
    return true;
  }

  /// Return to the previous validated pair. False when there is none
  /// (first config ever): caller keeps current, app keeps running.
  bool rollback() {
    if (!canRollback) return false;
    _global = _prevGlobal!;
    _ranking = _prevRanking!;
    _prevGlobal = null;
    _prevRanking = null;
    return true;
  }

  /// Module-level disable check. 'playback' is always enabled.
  bool moduleEnabled(String module) => _global.moduleEnabled(module);

  /// Feed-mix probe flag from the current validated config. Default
  /// OFF (see GlobalConfig.feedMixProbe); kill switch / feed-module
  /// disable also force it off, so a bad config can never leave the
  /// probe running on safe defaults.
  bool get feedMixProbe =>
      _global.feedMixProbe && !_global.killSwitch && moduleEnabled('feed');

  /// P0-1 weights from the current validated config.
  double get activePlayWeight => _global.activePlayWeight;
  double get programmedPlayWeight => _global.programmedPlayWeight;

  /// P0-2 segment thresholds from the current validated config.
  int get moderateListenerMin => _global.moderateListenerMin;
  int get superListenerThreshold => _global.superListenerThreshold;

  /// P0-3 quality gate kill switch: remote config disables it by
  /// naming 'quality_gate' in disabledModules (Step 5 module
  /// rule); the global kill switch also forces it off, returning
  /// exactly Step 3 candidate behaviour.
  bool get qualityGateEnabled =>
      !_global.killSwitch && moduleEnabled('quality_gate');
}

/// Health signals for one config version, measured on device.
/// Counts, not rates, so sample size is always visible (plan 2.10).
class HealthSample {
  final int sessions; // sample size denominator
  final int crashes;
  final int exceptions;
  final int invalidFeeds;
  final int generationFailures;
  final int playbackInterferences;
  final int configValidationFailures;
  final int plays;
  final int skips;

  const HealthSample({
    this.sessions = 0,
    this.crashes = 0,
    this.exceptions = 0,
    this.invalidFeeds = 0,
    this.generationFailures = 0,
    this.playbackInterferences = 0,
    this.configValidationFailures = 0,
    this.plays = 0,
    this.skips = 0,
  });

  double _rate(int n) => sessions == 0 ? 0 : n / sessions;
  double get crashRate => _rate(crashes);
  double get playRate =>
      (plays + skips) == 0 ? 0 : plays / (plays + skips);
}

enum HealingAction { keep, rollbackConfig, disableModule }

class HealingDecision {
  final HealingAction action;
  final List<String> reasons;
  final String? module;
  const HealingDecision(this.action, this.reasons, {this.module});
}

/// Multi-factor rollback decision (plan 2.10).
///
/// - Insufficient sample -> never roll back (wait for data).
/// - Play-rate drop ALONE -> never roll back: a new algorithm showing
///   more new songs may temporarily lower play rate; that is not a bug.
/// - Rollback needs a health check first ([previousConfigHealthy]):
///   rolling back to an also-unhealthy config helps nobody.
/// - Severe factors: crash, invalid feed, generation failure, playback
///   interference, config validation failure. One extreme factor or
///   two moderate factors trigger rollback; playback interference
///   alone disables the feed module instead of touching playback.
HealingDecision evaluateHealing(
  HealthSample s, {
  required bool previousConfigHealthy,
  int minSessions = 200,
  String feedModule = 'feed',
}) {
  if (s.sessions < minSessions) {
    return const HealingDecision(
        HealingAction.keep, ['insufficient_sample']);
  }
  if (s.playbackInterferences > 0 &&
      s.crashRate < 0.02 &&
      s.invalidFeeds == 0) {
    return HealingDecision(
      HealingAction.disableModule,
      ['playback_interference'],
      module: feedModule,
    );
  }
  final severe = <String>[
    if (s.crashRate >= 0.02) 'crash_rate',
    if (_rateOf(s.invalidFeeds, s.sessions) >= 0.05) 'invalid_feed',
    if (_rateOf(s.generationFailures, s.sessions) >= 0.05)
      'generation_failure',
    if (s.playbackInterferences > 0) 'playback_interference',
    if (_rateOf(s.configValidationFailures, s.sessions) >= 0.05)
      'config_validation_failure',
    if (_rateOf(s.exceptions, s.sessions) >= 0.10) 'exception_rate',
  ];
  final extreme = s.crashRate >= 0.05 ||
      _rateOf(s.invalidFeeds, s.sessions) >= 0.20;
  if (severe.isEmpty) {
    // Includes playRate collapse with everything else healthy: keep.
    return const HealingDecision(HealingAction.keep, ['healthy']);
  }
  if (severe.length < 2 && !extreme) {
    return HealingDecision(HealingAction.keep, ['watch', ...severe]);
  }
  if (!previousConfigHealthy) {
    return HealingDecision(
        HealingAction.keep, ['previous_unhealthy', ...severe]);
  }
  return HealingDecision(HealingAction.rollbackConfig, severe);
}

double _rateOf(int n, int sessions) => sessions == 0 ? 0 : n / sessions;
