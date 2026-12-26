// Country server client (2026-12-26): selection model, sector
// guidance soft blend, sync queue. Written, NOT RUN.
//
// Pass: sector guidance nudges ranking; signed-in upload+fetch.
// Fail/guard: guest/unknown make no network call and rank
// taste-only; sector never filters, never overrides taste /
// suppression / quality; offline queues with backoff.
import 'dart:convert';

import 'package:Bloomee/core/country/country_models.dart';
import 'package:Bloomee/core/feed/discovery.dart' show rankCandidates;
import 'package:Bloomee/core/feed/sector_guidance.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/services/country_sync_service.dart';
import 'package:Bloomee/services/plugin/plugin_locale_context.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

TrackCandidate _c(
  String id,
  String artist, {
  String? language,
  List<String> genres = const [],
  List<String> tags = const [],
  int? chartRank,
  double qualityPenalty = 0,
}) =>
    TrackCandidate(
      trackId: id,
      title: 'Song $id',
      primaryArtist: artist,
      musicLanguage: language,
      genres: genres,
      tags: tags,
      chartRank: chartRank,
      qualityPenalty: qualityPenalty,
    );

const _guidance = CountrySectorGuidance(
  sectorCountry: 'BD',
  languageWeights: {'bn': 1, 'en': 0.4},
  genreWeights: {'folk': 0.8},
  moodWeights: {'calm': 0.5},
  trendingSource: SectorSourceHint(
      countryCode: 'BD', kind: 'trending', weight: 1),
  boostRules: [SectorRule(field: 'tag', value: 'regional', weight: 1)],
  suppressRules: [SectorRule(field: 'genre', value: 'metal', weight: 1)],
);

class _MemoryStore implements CountryKeyValueStore {
  final map = <String, String>{};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async => map[key] = value;
}

void main() {
  setUp(() {
    CountrySyncService.cachedSector = null;
    CountrySyncService.cachedSelection = null;
  });

  group('CountrySelection', () {
    test('pass: user/auto/unknown round-trip', () {
      for (final source in CountrySelectionSource.values) {
        final s = CountrySelection.of(
            source == CountrySelectionSource.unknown ? null : 'bd', source,
            at: DateTime.utc(2026, 12, 26));
        expect(CountrySelection.fromJson(s.toJson()), s);
      }
    });
    test('fail: invalid code becomes explicit unknown, never IN/US', () {
      final s = CountrySelection.of(
          'Bangladesh', CountrySelectionSource.userSelected);
      expect(s.code, isNull);
      expect(s.source, CountrySelectionSource.unknown);
      expect(CountrySelection.fromJson({'code': 'BD'}), isNull);
    });
  });

  group('sector guidance parsing', () {
    test('pass: full RPC payload with song-selection guidance', () {
      final g = CountrySectorGuidance.fromRpcResponse([
        {
          'sector_country': 'bd',
          'priority_languages': [
            {'code': 'bn', 'weight': 1},
            'en',
          ],
          'genre_weights': {'folk': 0.8, 'bad': 'x'},
          'mood_weights': {'calm': 2}, // clamped to 1
          'regional_source': {'source_id': 'ytmusic', 'weight': 0.5},
          'trending_source': {'country_code': 'BD'},
          'boost_rules': [
            {'field': 'language', 'value': 'bn', 'weight': 1},
            {'field': 'bogus', 'value': 'x'},
          ],
          'suppress_rules': [
            {'field': 'genre', 'value': 'metal', 'weight': 1},
          ],
          'overall_weight': 5, // clamped to 1
          'version': 3,
        }
      ]);
      expect(g, isNotNull);
      expect(g!.sectorCountry, 'BD');
      expect(g.priorityLanguages.first, 'bn');
      expect(g.moodWeights['calm'], 1);
      expect(g.boostRules, hasLength(1));
      expect(g.overallWeight, 1);
    });
    test('fail: empty/garbage response is unavailable, not a sector', () {
      expect(CountrySectorGuidance.fromRpcResponse([]), isNull);
      expect(CountrySectorGuidance.fromRpcResponse({'x': 1}), isNull);
      expect(CountrySectorGuidance.fromRpcResponse('BD'), isNull);
    });
  });

  group('soft blend: taste primary, no hard filter', () {
    test('pass: in-sector language/genre/trending gets small boost', () {
      final delta = sectorDeltaFor(
          _c('1', 'A', language: 'bn', genres: ['folk'], chartRank: 3),
          _guidance);
      expect(delta, greaterThan(0));
      expect(delta, lessThanOrEqualTo(maxSectorDelta));
    });
    test('fail: out-of-sector and unknown songs are not filtered', () {
      final profile = TasteProfile();
      final ranked = rankCandidates(
        [
          _c('out', 'A', language: 'hi', genres: ['metal']),
          _c('unknown', 'B'),
          _c('in', 'C', language: 'bn'),
        ],
        profile,
        sectorGuidance: _guidance,
      );
      expect(ranked.map((c) => c.trackId),
          containsAll(['out', 'unknown', 'in']));
      expect(ranked, hasLength(3));
      // Unknown metadata: no penalty for being unknown.
      expect(sectorDeltaFor(_c('u', 'B'), _guidance), 0);
      // Suppress rule demotes softly, never removes.
      expect(
          sectorDeltaFor(_c('m', 'A', genres: ['metal']), _guidance),
          greaterThanOrEqualTo(-maxSectorDelta));
    });
    test('fail: sector cannot override strong taste', () {
      final profile = TasteProfile()..artistAffinity['Loved'] = 50;
      final ranked = rankCandidates(
        [
          _c('sector', 'New', language: 'bn', genres: ['folk'],
              tags: ['calm', 'regional'], chartRank: 1),
          _c('taste', 'Loved', language: 'hi'),
        ],
        profile,
        sectorGuidance: _guidance,
      );
      expect(ranked.first.trackId, 'taste');
    });
    test('fail: suppressed stays out even with max sector boost', () {
      final profile = TasteProfile()..suppressed.add('ni');
      final ranked = rankCandidates(
        [_c('ni', 'A', language: 'bn', chartRank: 1), _c('ok', 'B')],
        profile,
        sectorGuidance: _guidance,
      );
      expect(ranked.map((c) => c.trackId), ['ok']);
    });
    test('fail: quality-demoted track gets no positive sector boost', () {
      expect(
          sectorDeltaFor(
              _c('q', 'A', language: 'bn', qualityPenalty: 0.3), _guidance),
          0);
    });
    test('pass: no guidance = exact taste-only scores', () {
      final a = _c('1', 'A', language: 'bn')..finalScore = 0.5;
      applySectorGuidance([a], null);
      expect(a.finalScore, 0.5);
    });
  });

  group('plugin locale context', () {
    test('pass: server sector governs over selection', () {
      final ctx = PluginLocaleContext.resolve(
          storedCountryCode: 'IN', sectorCountryCode: 'BD');
      expect(ctx.countryCode, 'BD');
      expect(ctx.sectorCountryCode, 'BD');
    });
    test('fail: no sector falls back to selection, unknown stays null', () {
      expect(
          PluginLocaleContext.resolve(storedCountryCode: 'BD').countryCode,
          'BD');
      expect(PluginLocaleContext.resolve().countryCode, isNull);
    });
  });

  group('CountrySyncService', () {
    test('guest: device-only pending, zero network calls', () async {
      var calls = 0;
      final store = _MemoryStore();
      final svc = CountrySyncService(
        store: store,
        userId: () => null,
        publishableKey: () => 'publishable-test',
        post: (uri, headers, body) async {
          calls++;
          return http.Response('{}', 200);
        },
      );
      final result = await svc.recordSelection(CountrySelection.of(
          'BD', CountrySelectionSource.userSelected));
      expect(calls, 0);
      expect(result.pendingUpload, isTrue);
      expect(result.sector, isNull);
      expect(store.map['countryCode'], 'BD');
      expect(await svc.hasPendingUpload, isTrue);
    });

    test('signed-in: uploads selection, fetches + caches sector',
        () async {
      final seen = <String>[];
      final store = _MemoryStore();
      final svc = CountrySyncService(
        store: store,
        userId: () => 'user-1',
        accessToken: () => 'token-test',
        publishableKey: () => 'publishable-test',
        post: (uri, headers, body) async {
          seen.add(uri.path);
          expect(headers['apikey'], 'publishable-test');
          expect(headers['Authorization'], 'Bearer token-test');
          if (uri.path.endsWith('tunes_set_country')) {
            // Server contract (server.sql): tunes_set_country(
            // p_country text, p_source text) with source in
            // ('user_selection', 'device_locale', 'ip_hint').
            expect(jsonDecode(body), {
              'p_country': 'BD',
              'p_source': 'user_selection',
            });
            // RPC returns the server-determined sector name.
            return http.Response(jsonEncode('bangladesh'), 200);
          }
          // Server contract: tunes_country_sector_for_me() takes
          // no arguments and returns one table row (JSON list)
          // with guidance under the priority jsonb.
          expect(uri.path, '/rest/v1/rpc/tunes_country_sector_for_me');
          expect(jsonDecode(body), isEmpty);
          return http.Response(
              jsonEncode([
                {
                  'selected_country': 'BD',
                  'source': 'user_selection',
                  'sector': 'bangladesh',
                  'config_version': 3,
                  'priority': {
                    'schema': 1,
                    'languages': [
                      {'code': 'bn', 'weight': 1},
                    ],
                    'genre_weights': {'folk': 0.8},
                    'regional_trending': {
                      'source': 'tunes_trending',
                      'scope': 'country',
                      'weight': 0.35,
                    },
                  },
                  'is_global_fallback': false,
                  'updated_at': '2026-12-26T00:00:00Z',
                },
              ]),
              200);
        },
      );
      final result = await svc.recordSelection(CountrySelection.of(
          'BD', CountrySelectionSource.userSelected));
      expect(seen, [
        '/rest/v1/rpc/tunes_set_country',
        '/rest/v1/rpc/tunes_country_sector_for_me',
      ]);
      expect(result.pendingUpload, isFalse);
      expect(result.sector?.sectorCountry, 'BD');
      expect(result.sector?.languageWeights, {'bn': 1.0});
      expect(result.sector?.genreWeights, {'folk': 0.8});
      expect(result.sector?.version, 3);
      expect(CountrySyncService.cachedSector?.sectorCountry, 'BD');
      final cached = jsonDecode(store.map['countrySectorCache']!) as Map;
      expect(cached['sector_country'], 'BD');
      expect(cached['language_weights'], {'bn': 1.0});
    });

    test('fail: offline signed-in queues with backoff, fail-open',
        () async {
      var calls = 0;
      final svc = CountrySyncService(
        store: _MemoryStore(),
        userId: () => 'user-1',
        publishableKey: () => 'publishable-test',
        now: () => DateTime.utc(2026, 12, 26, 12),
        post: (uri, headers, body) async {
          calls++;
          throw Exception('offline');
        },
      );
      final result = await svc.recordSelection(CountrySelection.of(
          'BD', CountrySelectionSource.userSelected));
      expect(result.pendingUpload, isTrue);
      expect(result.sector, isNull);
      expect(await svc.hasPendingUpload, isTrue);
      // Immediate retry is held by backoff (no hammering).
      await svc.syncPending();
      expect(calls, 1);
    });

    test('fail: auto-detect never overwrites a user choice', () async {
      final svc = CountrySyncService(
        store: _MemoryStore(),
        userId: () => null,
        publishableKey: () => 'publishable-test',
        post: (uri, headers, body) async => http.Response('{}', 200),
      );
      await svc.recordSelection(
          CountrySelection.of('BD', CountrySelectionSource.userSelected));
      final result = await svc.recordSelection(
          CountrySelection.of('IN', CountrySelectionSource.autoDetected));
      expect(result.selection.code, 'BD');
      expect(result.selection.source, CountrySelectionSource.userSelected);
    });

    test('fail: server error keeps cached guidance', () async {
      CountrySyncService.cachedSector = _guidance;
      final svc = CountrySyncService(
        store: _MemoryStore(),
        userId: () => 'user-1',
        publishableKey: () => 'publishable-test',
        post: (uri, headers, body) async => http.Response('err', 500),
      );
      final result = await svc.syncPending(force: true);
      expect(result.sector?.sectorCountry, 'BD');
    });
  });
}
