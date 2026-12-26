import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../intelligence/global_config.dart';
import '../intelligence/health_metrics.dart';
import '../intelligence/self_healing.dart';
import 'ranking_config.dart';
import 'tunes_sync.dart';

/// Step 7 audit wiring (2): real remote-config fetch into
/// [SafeConfigStore] (plan 2.7). http only, no new dependency.
///
/// ASSUMED SERVER SCHEMA — documented, not silently invented: no
/// `feature_flags` reference existed anywhere in the code at HEAD
/// ce54502; the plan (2.7) names a server `feature_flags`. This
/// fetcher therefore assumes:
///   feature_flags(key text, value jsonb, version int)
/// with rows:
///   key='global_config'  value = GlobalConfig JSON (schemaVersion,
///                        version, killSwitch, feedMixProbe, ...)
///   key='ranking_config' value = RankingConfig JSON (config_version,
///                        immediate, evergreen, discovery, variety, ...)
///   key='feed_mix_probe' value = true/false (convenience flag row;
///                        merged into the global payload)
/// `value` may also be a JSON-encoded string; it is decoded once.
/// Anything else (wrong types, out-of-range, half config) is
/// rejected by the existing strict validators and the previous good
/// config stays active. If the real table differs, only
/// [parseFeatureFlagRows] needs to change — validation, atomic
/// apply, rollback and health counting are schema-independent.
/// Until Nur confirms/creates that table, fetches simply fail or
/// return no rows and the app keeps its current config.
///
/// Failure behaviour: offline / timeout / 5xx -> retry once after a
/// short delay, then give up quietly with the previous good config.
/// 4xx is not retried (it will not fix itself). Nothing here can
/// block Home or playback; callers fire-and-forget.
typedef RemoteConfigFetcher = Future<http.Response> Function(
    Uri uri, Map<String, String> headers);

enum RemoteConfigOutcome {
  applied,
  rejected, // fetched but failed validation / stale: previous kept
  unavailable, // offline, server down, no rows: previous kept
}

class RemoteConfigService {
  final SafeConfigStore store;
  final HealthCounters? health;
  final HealingMonitor? monitor;
  final RemoteConfigFetcher _fetch;
  final Duration timeout;
  final int maxAttempts;
  final Future<void> Function(Duration) _sleep;

  RemoteConfigService({
    required this.store,
    this.health,
    this.monitor,
    RemoteConfigFetcher? fetcher,
    this.timeout = const Duration(seconds: 8),
    this.maxAttempts = 2,
    Future<void> Function(Duration)? sleep,
  })  : _fetch = fetcher ??
            ((uri, headers) => http.get(uri, headers: headers)),
        _sleep = sleep ?? Future.delayed;

  Uri get _uri => Uri.parse(
      '${TunesSync.supabaseUrl}/rest/v1/feature_flags'
      '?select=key,value,version');

  Map<String, String> get _headers => {
        'apikey': TunesSync.publishableKey,
        'Authorization':
            'Bearer ${TunesSync.accessToken ?? TunesSync.publishableKey}',
        'Content-Type': 'application/json',
      };

  /// Pure row parsing (testable without network): feature_flags rows
  /// -> (globalJson, rankingJson), or null when the rows do not form
  /// a complete, well-typed payload. A lone feed_mix_probe row is
  /// completed with safe defaults at its row version so the flag can
  /// be flipped without publishing a whole global config; ranking
  /// then stays at the store's current values, re-expressed as a
  /// payload so SafeConfigStore's atomic pair-apply still holds.
  ({Map<String, dynamic> global, Map<String, dynamic> ranking})?
      parseFeatureFlagRows(List<dynamic> rows) {
    Map<String, dynamic>? global;
    Map<String, dynamic>? ranking;
    bool? mixProbe;
    var mixProbeVersion = 0;

    Object? decodeValue(Object? v) {
      if (v is String) {
        try {
          return jsonDecode(v);
        } catch (_) {
          return null;
        }
      }
      return v;
    }

    for (final row in rows) {
      if (row is! Map) return null;
      final key = row['key'];
      final value = decodeValue(row['value']);
      final version = row['version'];
      switch (key) {
        case 'global_config':
          if (value is! Map) return null;
          global = Map<String, dynamic>.from(value);
          if (global['version'] == null && version is int) {
            global['version'] = version;
          }
        case 'ranking_config':
          if (value is! Map) return null;
          ranking = Map<String, dynamic>.from(value);
          if (ranking['config_version'] == null && version is int) {
            ranking['config_version'] = version;
          }
        case 'feed_mix_probe':
          if (value is! bool) return null; // validated bool, no coercion
          mixProbe = value;
          if (version is int) mixProbeVersion = version;
        default:
          // Unknown flag rows are ignored (forward compatibility),
          // exactly like unknown config fields in plan 2.7.
          break;
      }
    }

    if (global == null && mixProbe == null) return null;
    global ??= {
      'schemaVersion': GlobalConfig.supportedSchemaVersion,
      'version': mixProbeVersion,
    };
    if (mixProbe != null) global['feedMixProbe'] = mixProbe;
    ranking ??= {
      'config_version': store.ranking.configVersion,
      'immediate': store.ranking.immediate,
      'evergreen': store.ranking.evergreen,
      'discovery': store.ranking.discovery,
      'variety': store.ranking.variety,
      'max_per_artist': store.ranking.maxPerArtist,
      'max_per_song_group': store.ranking.maxPerSongGroup,
    };
    return (global: global, ranking: ranking);
  }

  /// Fetch + validate + atomically apply. Previous good config is
  /// kept on every failure path; validation failures are counted
  /// into health metrics from this real event.
  Future<RemoteConfigOutcome> refresh() async {
    if (TunesSync.publishableKey.isEmpty) {
      return RemoteConfigOutcome.unavailable;
    }
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final res = await _fetch(_uri, _headers).timeout(timeout);
        if (res.statusCode >= 500) {
          if (attempt < maxAttempts) {
            await _sleep(const Duration(milliseconds: 500));
            continue;
          }
          return RemoteConfigOutcome.unavailable;
        }
        if (res.statusCode >= 300) {
          return RemoteConfigOutcome.unavailable; // 4xx: no retry
        }
        final rows = jsonDecode(res.body);
        if (rows is! List || rows.isEmpty) {
          return RemoteConfigOutcome.unavailable;
        }
        final parsed = parseFeatureFlagRows(rows);
        if (parsed == null) {
          health?.recordConfigValidationFailure();
          return RemoteConfigOutcome.rejected;
        }
        final applied = store.applyRemote(
          globalJson: parsed.global,
          rankingJson: parsed.ranking,
        );
        if (!applied) {
          health?.recordConfigValidationFailure();
          return RemoteConfigOutcome.rejected;
        }
        health?.recordConfigApplied();
        monitor?.markConfigApplied();
        return RemoteConfigOutcome.applied;
      } catch (_) {
        // Offline / timeout / malformed body: retry once, then keep
        // the previous good config. Never throws to the caller.
        if (attempt < maxAttempts) {
          await _sleep(const Duration(milliseconds: 500));
          continue;
        }
        return RemoteConfigOutcome.unavailable;
      }
    }
    return RemoteConfigOutcome.unavailable;
  }
}

/// Convenience so callers do not re-derive the ranking payload
/// shape: current ranking config as a remote-shaped map.
Map<String, dynamic> rankingConfigToRemoteJson(RankingConfig c) => {
      'config_version': c.configVersion,
      'immediate': c.immediate,
      'evergreen': c.evergreen,
      'discovery': c.discovery,
      'variety': c.variety,
      'max_per_artist': c.maxPerArtist,
      'max_per_song_group': c.maxPerSongGroup,
    };
