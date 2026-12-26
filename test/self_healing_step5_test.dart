import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/feed_composition.dart';
import 'package:Bloomee/core/feed/ranking_config.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/core/intelligence/global_config.dart';
import 'package:Bloomee/core/intelligence/self_healing.dart';

// Step 5 criteria (plan 2.7 + 2.10). Written, NOT run: Nur tests on
// device, CI last (Step 8).

Map<String, dynamic> goodGlobal({int version = 2}) => {
      'schemaVersion': 1,
      'version': version,
      'killSwitch': false,
      'weights': {'qualified_play': 3},
      'disabledModules': ['discovery'],
    };

Map<String, dynamic> goodRanking({int version = 2}) => {
      'config_version': version,
      'immediate': 0.38,
      'evergreen': 0.28,
      'discovery': 0.24,
      'variety': 0.10,
      'max_per_artist': 2,
    };

void main() {
  group('strict remote config validation (2.7)', () {
    test('valid config parses, unknown field ignored', () {
      final c = GlobalConfig.tryParse({...goodGlobal(), 'futureField': 1});
      expect(c, isNotNull);
      expect(c!.version, 2);
      expect(c.moduleEnabled('discovery'), isFalse);
      expect(c.moduleEnabled('feed'), isTrue);
      expect(c.moduleEnabled('playback'), isTrue); // never disableable
    });

    test('one bad value rejects the whole config', () {
      expect(
          GlobalConfig.tryParse({...goodGlobal(), 'killSwitch': 'yes'}),
          isNull);
      expect(
          GlobalConfig.tryParse({
            ...goodGlobal(),
            'weights': {'x': 999}
          }),
          isNull); // out of range
      expect(
          GlobalConfig.tryParse({
            ...goodGlobal(),
            'typoMap': {'a': 1}
          }),
          isNull); // wrong type, not coerced
      expect(GlobalConfig.tryParse({...goodGlobal(), 'schemaVersion': 99}),
          isNull); // incompatible schema
      expect(GlobalConfig.tryParse({'version': 2}), isNull); // half config
    });

    test('ranking: bad type/range/sum rejected, no partial apply', () {
      expect(RankingConfig.tryFromRemote(goodRanking()), isNotNull);
      expect(
          RankingConfig.tryFromRemote(
              {...goodRanking(), 'immediate': 'high'}),
          isNull);
      expect(
          RankingConfig.tryFromRemote({...goodRanking(), 'immediate': 2}),
          isNull);
      expect(
          RankingConfig.tryFromRemote({...goodRanking(), 'variety': 0.9}),
          isNull); // sum out of range
      expect(RankingConfig.tryFromRemote({'immediate': 0.4}), isNull);
    });
  });

  group('SafeConfigStore atomic apply + rollback', () {
    test('invalid payload changes nothing; rollback returns previous', () {
      final store = SafeConfigStore();
      expect(
          store.applyRemote(
              globalJson: goodGlobal(), rankingJson: goodRanking()),
          isTrue);
      expect(store.global.version, 2);
      // One bad ranking value: whole payload rejected, v2 stays.
      expect(
          store.applyRemote(
              globalJson: goodGlobal(version: 3),
              rankingJson: {...goodRanking(version: 3), 'variety': 5}),
          isFalse);
      expect(store.global.version, 2);
      expect(store.ranking.configVersion, 2);
      // Stale version rejected.
      expect(
          store.applyRemote(
              globalJson: goodGlobal(version: 1),
              rankingJson: goodRanking(version: 1)),
          isFalse);
      // Rollback to previous validated pair (defaults v0/v1).
      expect(store.rollback(), isTrue);
      expect(store.global.version, 0);
      expect(store.rollback(), isFalse); // nothing older
    });
  });

  group('multi-factor rollback decision (2.10)', () {
    test('low sample never rolls back, even with crashes', () {
      final d = evaluateHealing(
          const HealthSample(sessions: 10, crashes: 5),
          previousConfigHealthy: true);
      expect(d.action, HealingAction.keep);
    });

    test('play-rate drop alone never rolls back', () {
      final d = evaluateHealing(
          const HealthSample(sessions: 1000, plays: 10, skips: 990),
          previousConfigHealthy: true);
      expect(d.action, HealingAction.keep);
    });

    test('crash + invalid feed with enough sample rolls back', () {
      final d = evaluateHealing(
          const HealthSample(
              sessions: 1000, crashes: 30, invalidFeeds: 80),
          previousConfigHealthy: true);
      expect(d.action, HealingAction.rollbackConfig);
    });

    test('unhealthy previous config blocks rollback (health check)', () {
      final d = evaluateHealing(
          const HealthSample(
              sessions: 1000, crashes: 30, invalidFeeds: 80),
          previousConfigHealthy: false);
      expect(d.action, HealingAction.keep);
    });

    test('playback interference disables feed module, not playback', () {
      final d = evaluateHealing(
          const HealthSample(sessions: 1000, playbackInterferences: 3),
          previousConfigHealthy: true);
      expect(d.action, HealingAction.disableModule);
      expect(d.module, 'feed');
    });
  });

  group('feed-mix probe (Nur 2026-12-26)', () {
    TrackCandidate t(String id, double score) => TrackCandidate(
        trackId: id,
        title: 'Song $id',
        primaryArtist: 'Artist $id',
        finalScore: score);

    test('interleave is W,W,S then alternating, nothing dropped', () {
      final tracks = [
        t('s1', 10), t('s2', 9), t('s3', 8),
        t('w1', 3), t('w2', 2), t('w3', 1),
      ];
      final mixed = interleaveMatchBands(tracks);
      expect(mixed.tracks.map((e) => e.trackId).toList(),
          ['w1', 'w2', 's1', 'w3', 's2', 's3']);
      expect(mixed.probes.map((e) => e.trackId).toSet(),
          {'w1', 'w2', 'w3'});
    });

    test('equal scores: order unchanged, no probes', () {
      final tracks = [t('a', 1), t('b', 1), t('c', 1), t('d', 1)];
      final mixed = interleaveMatchBands(tracks);
      expect(mixed.probes, isEmpty);
      expect(mixed.tracks.map((e) => e.trackId).toList(),
          ['a', 'b', 'c', 'd']);
    });

    test('composeFeed mixProbe off by default, on marks taste_probe', () {
      FeedSection shelf() => FeedSection(
            id: 'for_you',
            title: 'For You',
            reasonCode: FeedReason.personalized,
            tracks: [
              t('s1', 10), t('s2', 9), t('s3', 8),
              t('w1', 3), t('w2', 2), t('w3', 1),
            ],
          );
      final plain = composeFeed([shelf()]);
      expect(plain.single.trackReasons, isEmpty);
      final mixed = composeFeed([shelf()], mixProbe: true);
      expect(
          mixed.single.trackReasons.values
              .where((r) => r == FeedReason.tasteProbe)
              .length,
          3);
    });
  });
}
