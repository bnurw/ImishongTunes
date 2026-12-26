/// Client country model + server sector song-selection guidance.
///
/// Owner rules (2026-12-26):
/// * The user's country selection is an input, NOT the primary
///   ranking authority. The server decides the sector and returns
///   guidance; that guidance is only a soft input to the fixed
///   feed algorithm.
/// * Taste is primary. Sector guidance never overrides taste,
///   Not Interested / suppression, or the quality gate, and it
///   is never a hard filter: a song outside the sector stays in
///   the feed, at most slightly demoted, and a song inside it is
///   at most slightly boosted (client-capped, see
///   sector_guidance.dart).
/// * Unknown country and guest mode are first-class: the feed
///   works fully with no selection and no guidance (delta 0).
/// * Unknown is explicit (null code), never a guessed IN/US.
library;

enum CountrySelectionSource { userSelected, autoDetected, unknown }

extension CountrySelectionSourceWire on CountrySelectionSource {
  String get wire => switch (this) {
        CountrySelectionSource.userSelected => 'user_selection',
        CountrySelectionSource.autoDetected => 'device_locale',
        CountrySelectionSource.unknown => 'unknown',
      };

  static CountrySelectionSource fromWire(Object? value) => switch (value) {
        'user_selection' || 'userSelected' =>
          CountrySelectionSource.userSelected,
        'device_locale' || 'autoDetected' =>
          CountrySelectionSource.autoDetected,
        _ => CountrySelectionSource.unknown,
      };
}

/// 'bd'/' BD ' -> 'BD'; '', null, 'Bangladesh', 'B1' -> null.
String? normalizeCountryCodeOrNull(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim().toUpperCase();
  return RegExp(r'^[A-Z]{2}$').hasMatch(trimmed) ? trimmed : null;
}

String? _normalizeTerm(Object? value) {
  if (value is! String) return null;
  final term = value.trim().toLowerCase();
  if (term.isEmpty || term.length > 64) return null;
  return term;
}

double _clampWeight(Object? value, {double fallback = 0}) {
  final n = value is num ? value.toDouble() : double.tryParse('$value');
  if (n == null || n.isNaN || n.isInfinite) return fallback;
  return n.clamp(0.0, 1.0).toDouble();
}

/// What the device knows about the user's country. [code] is an
/// ISO 3166-1 alpha-2 code or null when unknown.
class CountrySelection {
  final String? code;
  final CountrySelectionSource source;
  final DateTime updatedAt;

  const CountrySelection({
    required this.code,
    required this.source,
    required this.updatedAt,
  });

  factory CountrySelection.unknown({DateTime? at}) => CountrySelection(
        code: null,
        source: CountrySelectionSource.unknown,
        updatedAt: at ?? DateTime.now().toUtc(),
      );

  factory CountrySelection.of(
    String? code,
    CountrySelectionSource source, {
    DateTime? at,
  }) {
    final normalized = normalizeCountryCodeOrNull(code);
    return CountrySelection(
      code: normalized,
      // A missing/invalid code can never claim a real source.
      source:
          normalized == null ? CountrySelectionSource.unknown : source,
      updatedAt: at ?? DateTime.now().toUtc(),
    );
  }

  bool get isKnown => code != null;

  Map<String, dynamic> toJson() => {
        'code': code,
        'source': source.wire,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  static CountrySelection? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final code = normalizeCountryCodeOrNull(raw['code'] ?? raw['country_code']);
    final at = DateTime.tryParse('${raw['updated_at'] ?? raw['updatedAt'] ?? ''}');
    if (at == null) return null;
    return CountrySelection(
      code: code,
      source: code == null
          ? CountrySelectionSource.unknown
          : CountrySelectionSourceWire.fromWire(raw['source']),
      updatedAt: at.toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CountrySelection &&
      code == other.code &&
      source == other.source &&
      updatedAt == other.updatedAt;

  @override
  int get hashCode => Object.hash(code, source, updatedAt);

  @override
  String toString() =>
      'CountrySelection(${code ?? 'unknown'}, ${source.wire}, $updatedAt)';
}

/// One server boost/suppress rule. [field] is one of
/// language|genre|mood|tag|source|chart. Suppress is a soft
/// penalty only — the client never removes a song for it.
class SectorRule {
  final String field;
  final String value;

  /// 0..1 strength; direction comes from boost vs suppress list.
  final double weight;

  const SectorRule({
    required this.field,
    required this.value,
    required this.weight,
  });

  static const _fields = {'language', 'genre', 'mood', 'tag', 'source', 'chart'};

  static SectorRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final field = _normalizeTerm(raw['field']);
    final value = _normalizeTerm(raw['value']);
    if (field == null || value == null || !_fields.contains(field)) {
      return null;
    }
    return SectorRule(
      field: field,
      value: value,
      weight: _clampWeight(raw['weight'], fallback: 0.5),
    );
  }

  Map<String, dynamic> toJson() =>
      {'field': field, 'value': value, 'weight': weight};
}

/// A regional / trending source the server wants favoured.
/// Guidance only: the client does not fetch, require, or filter
/// by it; matching candidates get a small soft boost.
class SectorSourceHint {
  /// Plugin/source identifier as it appears in candidate
  /// sourceNames (substring match), or null.
  final String? sourceId;

  /// Country whose regional/trending chart this is, or null.
  final String? countryCode;

  /// 'regional' | 'trending' | other server label (kept verbatim,
  /// lower-cased; unknown labels still only soft-boost).
  final String kind;
  final double weight;

  const SectorSourceHint({
    this.sourceId,
    this.countryCode,
    required this.kind,
    required this.weight,
  });

  static SectorSourceHint? fromJson(Object? raw, {required String kind}) {
    if (raw is String) {
      final id = _normalizeTerm(raw);
      return id == null
          ? null
          : SectorSourceHint(sourceId: id, kind: kind, weight: 0.5);
    }
    if (raw is! Map) return null;
    final id = _normalizeTerm(raw['source_id'] ?? raw['sourceId'] ?? raw['id']);
    final country =
        normalizeCountryCodeOrNull(raw['country_code'] ?? raw['countryCode']);
    if (id == null && country == null) return null;
    return SectorSourceHint(
      sourceId: id,
      countryCode: country,
      kind: _normalizeTerm(raw['kind']) ?? kind,
      weight: _clampWeight(raw['weight'], fallback: 0.5),
    );
  }

  Map<String, dynamic> toJson() => {
        'source_id': sourceId,
        'country_code': countryCode,
        'kind': kind,
        'weight': weight,
      };
}

/// Server sector response: which sector the server placed this
/// user in, plus song-selection guidance the client algorithm
/// blends in softly. Server priority governs the sector (the
/// device selection is not primary), but taste/NI/quality still
/// govern the feed — see sector_guidance.dart for the caps.
class CountrySectorGuidance {
  /// Server-decided sector country, or null when the server has
  /// no sector for this user (feed then runs guidance-free).
  final String? sectorCountry;

  /// Priority music languages with weights, e.g. {'bn': 1, 'en': .4}.
  final Map<String, double> languageWeights;
  final Map<String, double> genreWeights;
  final Map<String, double> moodWeights;
  final SectorSourceHint? regionalSource;
  final SectorSourceHint? trendingSource;
  final List<SectorRule> boostRules;
  final List<SectorRule> suppressRules;

  /// Server-suggested overall strength 0..1. The client clamps
  /// the final delta regardless (hard cap), so a server value
  /// can never overpower taste.
  final double overallWeight;
  final int version;
  final DateTime? fetchedAt;

  const CountrySectorGuidance({
    required this.sectorCountry,
    this.languageWeights = const {},
    this.genreWeights = const {},
    this.moodWeights = const {},
    this.regionalSource,
    this.trendingSource,
    this.boostRules = const [],
    this.suppressRules = const [],
    this.overallWeight = 1,
    this.version = 0,
    this.fetchedAt,
  });

  bool get hasGuidance =>
      languageWeights.isNotEmpty ||
      genreWeights.isNotEmpty ||
      moodWeights.isNotEmpty ||
      regionalSource != null ||
      trendingSource != null ||
      boostRules.isNotEmpty ||
      suppressRules.isNotEmpty;

  /// Ordered priority languages, strongest first.
  List<String> get priorityLanguages {
    final entries = languageWeights.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [for (final e in entries) e.key];
  }

  static Map<String, double> _weights(Object? raw) {
    final out = <String, double>{};
    if (raw is Map) {
      for (final e in raw.entries) {
        final term = _normalizeTerm(e.key);
        if (term == null) continue;
        final w = _clampWeight(e.value);
        if (w > 0) out[term] = w;
      }
    } else if (raw is List) {
      // Ordered list form: earlier = stronger (1, .8, .6, ... floor .2).
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is Map) {
          final term = _normalizeTerm(
              item['code'] ?? item['language'] ?? item['name'] ?? item['value']);
          if (term == null) continue;
          final w = _clampWeight(item['weight'],
              fallback: (1 - i * 0.2).clamp(0.2, 1.0).toDouble());
          if (w > 0) out[term] = w;
        } else {
          final term = _normalizeTerm(item);
          if (term == null) continue;
          out[term] = (1 - i * 0.2).clamp(0.2, 1.0).toDouble();
        }
      }
    }
    return Map.unmodifiable(out);
  }

  static List<SectorRule> _rules(Object? raw) {
    if (raw is Map) {
      // Server priority form: {tags: [...], languages: [...]}
      return List.unmodifiable([
        for (final e in raw.entries)
          if (e.value is List)
            for (final v in e.value as List)
              if (SectorRule.fromJson({
                'field': e.key == 'languages' ? 'language' : 'tag',
                'value': v,
                'weight': 0.5,
              }) case final rule?)
                rule,
      ]);
    }
    if (raw is! List) return const [];
    return List.unmodifiable([
      for (final item in raw)
        if (SectorRule.fromJson(item) case final rule?) rule,
    ]);
  }

  /// Parse an RPC response body: a map, or a one-row list whose
  /// row may wrap the payload under 'sector'/'guidance'/'data'.
  /// Returns null for anything unrecognisable — caller keeps the
  /// previous cached guidance / runs guidance-free (fail-open).
  static CountrySectorGuidance? fromRpcResponse(Object? raw,
      {DateTime? fetchedAt}) {
    Object? payload = raw;
    if (payload is List) {
      if (payload.isEmpty) return null;
      payload = payload.first;
    }
    if (payload is! Map) return null;
    var map = Map<String, dynamic>.from(payload);
    for (final key in ['sector', 'guidance', 'data', 'result']) {
      final inner = map[key];
      if (inner is Map && map.length <= 2) {
        map = Map<String, dynamic>.from(inner);
        break;
      }
    }
    // Server contract: tunes_country_sector_for_me row carries
    // guidance under priority jsonb (schema 1); merge it in.
    final priority = map['priority'];
    if (priority is Map) {
      map = {...Map<String, dynamic>.from(priority), ...map};
    }
    final sector = normalizeCountryCodeOrNull(map['sector_country'] ??
            map['sectorCountry'] ??
            map['selected_country'] ??
            map['country_code']) ??
        // Global fallback row: sector name only, no country.
        (map['is_global_fallback'] == true ? null : null);
    final guidance = CountrySectorGuidance(
      sectorCountry: sector,
      languageWeights: _weights(map['language_weights'] ??
          map['priority_languages'] ??
          map['languages']),
      genreWeights: _weights(map['genre_weights'] ?? map['genres']),
      moodWeights: _weights(map['mood_weights'] ?? map['moods']),
      regionalSource: SectorSourceHint.fromJson(
          map['regional_source'] ?? map['regionalSource'] ?? map['regional_trending'],
          kind: 'regional'),
      trendingSource: SectorSourceHint.fromJson(
          map['trending_source'] ?? map['trendingSource'] ?? map['regional_trending'],
          kind: 'trending'),
      boostRules: _rules(map['boost_rules'] ?? map['boost']),
      suppressRules: _rules(map['suppress_rules'] ?? map['suppress']),
      overallWeight:
          _clampWeight(map['overall_weight'] ?? map['weight'], fallback: 1),
      version: (map['config_version'] as num?)?.toInt() ?? (map['version'] as num?)?.toInt() ?? 0,
      fetchedAt: fetchedAt ?? DateTime.now().toUtc(),
    );
    // A response with neither a sector nor any guidance carries
    // no information; treat as unavailable, keep previous cache.
    if (sector == null && !guidance.hasGuidance) return null;
    return guidance;
  }

  Map<String, dynamic> toJson() => {
        'sector_country': sectorCountry,
        'language_weights': languageWeights,
        'genre_weights': genreWeights,
        'mood_weights': moodWeights,
        'regional_source': regionalSource?.toJson(),
        'trending_source': trendingSource?.toJson(),
        'boost_rules': [for (final r in boostRules) r.toJson()],
        'suppress_rules': [for (final r in suppressRules) r.toJson()],
        'overall_weight': overallWeight,
        'version': version,
        'fetched_at': fetchedAt?.toUtc().toIso8601String(),
      };

  static CountrySectorGuidance? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final parsed = fromRpcResponse(raw);
    if (parsed == null) return null;
    return CountrySectorGuidance(
      sectorCountry: parsed.sectorCountry,
      languageWeights: parsed.languageWeights,
      genreWeights: parsed.genreWeights,
      moodWeights: parsed.moodWeights,
      regionalSource: parsed.regionalSource,
      trendingSource: parsed.trendingSource,
      boostRules: parsed.boostRules,
      suppressRules: parsed.suppressRules,
      overallWeight: parsed.overallWeight,
      version: parsed.version,
      fetchedAt: DateTime.tryParse('${raw['fetched_at'] ?? ''}')?.toUtc() ??
          parsed.fetchedAt,
    );
  }
}
