/// Step 7 taste download/merge (plan Step 7 + 2.3 migration
/// protection). Pure functions over profile JSON maps — this file
/// never touches TasteProfile storage, so the merge rule is testable
/// in isolation and the caller decides when/if to apply.
///
/// THE MERGE RULE (written before code, per plan Step 7):
/// Server copy NEVER directly overwrites local, and local never
/// directly overwrites server. Both are merged into a NEW profile:
/// - Artist affinity (long/short/session), language weights:
///   union of keys; when both sides have a key, keep the value with
///   the larger magnitude (stronger evidence wins, sign preserved).
///   Summing was rejected: re-syncing the same device would double
///   its own taste every round.
/// - Play counts, artist evidence: union; both sides -> max
///   (same reasoning: counts must not inflate on re-sync).
/// - Suppressed (not-interested): union. A suppression on either
///   device is respected everywhere; merge never resurrects it.
/// - Events: union, de-duplicated by (type, track, timestamp),
///   newest kept, capped at [maxMergedEvents].
/// - Country: local wins when set (this device's context), else
///   server's.
/// - Schema: result is always the current v2 shape. A server copy in
///   the old flat upload shape ({artists, counts, langs, topArtists},
///   what syncTaste used to send) is first migrated the same way
///   TasteProfile.migrateV1toV2 does, on a copy.
/// Neither side's data is lost: every key from either profile is
/// present in the result. Applying the result is the caller's job,
/// through TasteProfile.tryApplyJson (all-or-nothing) followed by
/// the atomic, backup-keeping save() — so a failed apply leaves the
/// local profile exactly as it was (plan 2.3).
library;

const int tasteSchemaVersion = 2;
const int maxMergedEvents = 2000;

Map<String, double> _doubleMap(Object? raw) {
  final out = <String, double>{};
  if (raw is Map) {
    raw.forEach((k, v) {
      if (v is num && v.isFinite) out['$k'] = v.toDouble();
    });
  }
  return out;
}

Map<String, int> _intMap(Object? raw) {
  final out = <String, int>{};
  if (raw is Map) {
    raw.forEach((k, v) {
      if (v is num && v.isFinite) out['$k'] = v.toInt();
    });
  }
  return out;
}

/// Normalise either profile shape to v2. Returns null when the map
/// is not recognisable as a taste profile at all (caller keeps
/// local untouched — corrupt server data must not hurt the device).
Map<String, dynamic>? normalizeTasteProfile(Map<String, dynamic> raw) {
  final version = raw['schemaVersion'];
  if (version is int && version >= tasteSchemaVersion) {
    if (raw['longTerm'] is! Map ||
        raw['shortTerm'] is! Map ||
        raw['session'] is! Map) {
      return null;
    }
    return raw;
  }
  // Old flat upload shape / v1 local shape.
  if (raw['artists'] is! Map && raw['counts'] is! Map) return null;
  final artists = raw['artists'] is Map ? raw['artists'] as Map : const {};
  return {
    'schemaVersion': tasteSchemaVersion,
    'country': raw['country'],
    'langs': raw['langs'] ?? const {},
    'longTerm': {'version': tasteSchemaVersion, 'artists': artists},
    'shortTerm': {
      'version': tasteSchemaVersion,
      'artists': const <String, double>{},
      'updatedAt': const <String, int>{},
    },
    'session': {
      'version': tasteSchemaVersion,
      'artists': const <String, double>{},
      'startedAt': 0,
    },
    'evidence': {for (final k in artists.keys) '$k': 3},
    'pendingLongTerm': const <String, double>{},
    'suppressed': raw['suppressed'] ?? const [],
    'counts': raw['counts'] ?? const {},
    'tempArtistPenalty': const <String, double>{},
    'events': raw['events'] ?? const [],
  };
}

Map<String, double> _mergeAffinity(
    Map<String, double> local, Map<String, double> server) {
  final out = Map<String, double>.of(server);
  local.forEach((k, v) {
    final s = out[k];
    if (s == null || v.abs() >= s.abs()) out[k] = v;
  });
  return out;
}

Map<String, int> _mergeCounts(
    Map<String, int> local, Map<String, int> server) {
  final out = Map<String, int>.of(server);
  local.forEach((k, v) {
    final s = out[k];
    if (s == null || v > s) out[k] = v;
  });
  return out;
}

List<dynamic> _mergeEvents(Object? localRaw, Object? serverRaw) {
  final byKey = <String, dynamic>{};
  void addAll(Object? raw) {
    if (raw is! List) return;
    for (final e in raw) {
      if (e is! Map) continue;
      byKey['${e['t']}|${e['id']}|${e['at']}'] = e;
    }
  }

  addAll(serverRaw);
  addAll(localRaw);
  final events = byKey.values.toList()
    ..sort((a, b) {
      final at = (a as Map)['at'];
      final bt = (b as Map)['at'];
      return (at is num ? at : 0).compareTo(bt is num ? bt : 0);
    });
  return events.length <= maxMergedEvents
      ? events
      : events.sublist(events.length - maxMergedEvents);
}

/// Merge [local] with the downloaded [server] profile. Returns the
/// merged v2 profile, or null when either side is unrecognisable
/// (caller keeps local exactly as-is). Inputs are never mutated.
Map<String, dynamic>? mergeTasteProfiles({
  required Map<String, dynamic> local,
  required Map<String, dynamic> server,
}) {
  final l = normalizeTasteProfile(local);
  final s = normalizeTasteProfile(server);
  if (l == null || s == null) return null;

  Map<String, double> layer(Map<String, dynamic> p, String key) =>
      _doubleMap((p[key] as Map)['artists']);

  final suppressed = <String>{
    if (l['suppressed'] is List)
      for (final e in l['suppressed'] as List) '$e',
    if (s['suppressed'] is List)
      for (final e in s['suppressed'] as List) '$e',
  };

  return {
    'schemaVersion': tasteSchemaVersion,
    'country': l['country'] is String ? l['country'] : s['country'],
    'langs': _mergeAffinity(_doubleMap(l['langs']), _doubleMap(s['langs'])),
    'longTerm': {
      'version': tasteSchemaVersion,
      'artists': _mergeAffinity(layer(l, 'longTerm'), layer(s, 'longTerm')),
    },
    'shortTerm': {
      'version': tasteSchemaVersion,
      'artists':
          _mergeAffinity(layer(l, 'shortTerm'), layer(s, 'shortTerm')),
      // Local timestamps win: short-term decay is this device's clock.
      'updatedAt': (l['shortTerm'] as Map)['updatedAt'] ?? const {},
    },
    'session': {
      'version': tasteSchemaVersion,
      'artists': _mergeAffinity(layer(l, 'session'), layer(s, 'session')),
      'startedAt': (l['session'] as Map)['startedAt'] ?? 0,
    },
    'evidence': _mergeCounts(_intMap(l['evidence']), _intMap(s['evidence'])),
    'pendingLongTerm': _mergeAffinity(
        _doubleMap(l['pendingLongTerm']), _doubleMap(s['pendingLongTerm'])),
    'suppressed': suppressed.toList(),
    'counts': _mergeCounts(_intMap(l['counts']), _intMap(s['counts'])),
    'tempArtistPenalty': _mergeAffinity(_doubleMap(l['tempArtistPenalty']),
        _doubleMap(s['tempArtistPenalty'])),
    'events': _mergeEvents(l['events'], s['events']),
  };
}
