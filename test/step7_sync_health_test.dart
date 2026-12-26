import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:Bloomee/core/feed/event_outbox.dart';
import 'package:Bloomee/core/feed/remote_config.dart';
import 'package:Bloomee/core/feed/sync_queue.dart';
import 'package:Bloomee/core/feed/taste_merge.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/core/intelligence/global_config.dart';
import 'package:Bloomee/core/intelligence/health_metrics.dart';
import 'package:Bloomee/core/intelligence/mood_vote.dart';
import 'package:Bloomee/core/intelligence/self_healing.dart';

// Step 7 + Nur audit wirings criteria. Written, NOT run: Nur tests
// on device, CI last (Step 8). No network: fetchers are injected.

Map<String, dynamic> profile({
  Map<String, double> artists = const {},
  Map<String, int> counts = const {},
  List<String> suppressed = const [],
}) =>
    {
      'schemaVersion': 2,
      'country': 'BD',
      'langs': {'bn': 0.8},
      'longTerm': {'version': 2, 'artists': artists},
      'shortTerm': {
        'version': 2,
        'artists': const <String, double>{},
        'updatedAt': const <String, int>{},
      },
      'session': {
        'version': 2,
        'artists': const <String, double>{},
        'startedAt': 0,
      },
      'evidence': const <String, int>{},
      'pendingLongTerm': const <String, double>{},
      'suppressed': suppressed,
      'counts': counts,
      'tempArtistPenalty': const <String, double>{},
      'events': const [],
    };

void main() {
  group('feed-mix probe flag (audit 1)', () {
    test('default OFF in safe default and fresh store', () {
      expect(GlobalConfig.safeDefault.feedMixProbe, isFalse);
      expect(SafeConfigStore().feedMixProbe, isFalse);
    });

    test('validated bool true enables; non-bool rejects whole config', () {
      final ok = GlobalConfig.tryParse(
          {'schemaVersion': 1, 'version': 3, 'feedMixProbe': true});
      expect(ok?.feedMixProbe, isTrue);
      expect(
          GlobalConfig.tryParse(
              {'schemaVersion': 1, 'version': 3, 'feedMixProbe': 'yes'}),
          isNull);
      expect(
          GlobalConfig.tryParse(
              {'schemaVersion': 1, 'version': 3, 'feedMixProbe': 1}),
          isNull);
    });

    test('kill switch forces probe off in store', () {
      final store = SafeConfigStore();
      final applied = store.applyRemote(
        globalJson: {
          'schemaVersion': 1,
          'version': 3,
          'killSwitch': true,
          'feedMixProbe': true,
        },
        rankingJson: {'config_version': 3},
      );
      expect(applied, isTrue);
      expect(store.feedMixProbe, isFalse);
    });
  });

  group('remote config fetch (audit 2)', () {
    RemoteConfigService service(
      SafeConfigStore store,
      HealthCounters health,
      RemoteConfigFetcher fetcher,
    ) =>
        RemoteConfigService(
          store: store,
          health: health,
          fetcher: fetcher,
          sleep: (_) async {},
        );

    test('flag row applies probe; ranking preserved', () async {
      final store = SafeConfigStore();
      final health = HealthCounters();
      final svc = service(store, health, (uri, headers) async {
        expect(uri.path, contains('feature_flags'));
        return http.Response(
            jsonEncode([
              {'key': 'feed_mix_probe', 'value': true, 'version': 5},
            ]),
            200);
      });
      expect(await svc.refresh(), RemoteConfigOutcome.applied);
      expect(store.feedMixProbe, isTrue);
      expect(health.configApplied, 1);
    });

    test('invalid payload rejected, previous good kept, counted',
        () async {
      final store = SafeConfigStore();
      final health = HealthCounters();
      final svc = service(store, health, (uri, headers) async {
        return http.Response(
            jsonEncode([
              {
                'key': 'global_config',
                'value': {
                  'schemaVersion': 1,
                  'version': 9,
                  'feedMixProbe': 'on',
                },
                'version': 9,
              },
            ]),
            200);
      });
      expect(await svc.refresh(), RemoteConfigOutcome.rejected);
      expect(store.feedMixProbe, isFalse);
      expect(health.configValidationFailures, 1);
    });

    test('offline retries once then unavailable, config untouched',
        () async {
      final store = SafeConfigStore();
      var calls = 0;
      final svc = service(store, HealthCounters(), (uri, headers) async {
        calls++;
        throw Exception('offline');
      });
      expect(await svc.refresh(), RemoteConfigOutcome.unavailable);
      expect(calls, 2);
      expect(store.global.version, 0);
    });

    test('4xx is not retried', () async {
      var calls = 0;
      final svc = service(SafeConfigStore(), HealthCounters(),
          (uri, headers) async {
        calls++;
        return http.Response('nope', 404);
      });
      expect(await svc.refresh(), RemoteConfigOutcome.unavailable);
      expect(calls, 1);
    });
  });

  group('health counters + monitor (audit 3)', () {
    test('delta window and encode/decode round trip', () {
      final c = HealthCounters()
        ..recordSession()
        ..recordGenerationSuccess()
        ..recordPlay();
      final baseline = c.copy();
      c
        ..recordSession()
        ..recordInvalidFeed()
        ..recordSkip();
      final delta = c.deltaSince(baseline);
      expect(delta.sessions, 1);
      expect(delta.invalidFeeds, 1);
      expect(delta.plays, 0);
      expect(delta.skips, 1);
      final restored = HealthCounters.decode(c.encode());
      expect(restored.sessions, 2);
      expect(HealthCounters.decode('garbage').sessions, 0);
    });

    test('monitor rolls back only with enough real sample', () {
      final store = SafeConfigStore();
      store.applyRemote(
        globalJson: {'schemaVersion': 1, 'version': 2},
        rankingJson: {'config_version': 2},
      );
      final counters = HealthCounters();
      final monitor = HealingMonitor(store: store, counters: counters);
      monitor.markConfigApplied();
      // Small sample, terrible rates: no rollback (plan 2.10).
      for (var i = 0; i < 10; i++) {
        counters
          ..recordSession()
          ..recordInvalidFeed()
          ..recordGenerationFailure();
      }
      expect(monitor.evaluateNow().action, HealingAction.keep);
      expect(store.global.version, 2);
      // Enough sample with two severe factors: rollback.
      for (var i = 0; i < 300; i++) {
        counters
          ..recordSession()
          ..recordInvalidFeed()
          ..recordGenerationFailure();
      }
      expect(monitor.evaluateNow().action, HealingAction.rollbackConfig);
      expect(store.global.version, 0);
    });
  });

  group('mood winner (Step 7)', () {
    List<Map<String, String>> rows(String mood, int n) =>
        List.generate(n, (_) => {'mood': mood});

    test('needs >=5 votes and >=50% and strict lead', () {
      expect(TunesSync.moodWinnerFromRows(rows('sad', 4)), isNull);
      expect(
          TunesSync.moodWinnerFromRows([...rows('sad', 3), ...rows('happy', 3)]),
          isNull); // 50/50 tie undecided
      expect(
          TunesSync.moodWinnerFromRows([...rows('sad', 5), ...rows('happy', 4)]),
          SongMood.sad);
      expect(
          TunesSync.moodWinnerFromRows(
              [...rows('sad', 4), ...rows('custom:x', 1)]),
          SongMood.sad); // custom counts in total, cannot win
      expect(
          TunesSync.moodWinnerFromRows(
              [...rows('sad', 4), ...rows('custom:x', 5)]),
          isNull); // share below 50% of true total
    });

    test('tally tie is undecided', () {
      expect(
          const MoodVoteTally({SongMood.sad: 3, SongMood.happy: 3}).winner,
          isNull);
    });
  });

  group('taste merge, no direct overwrite (Step 7 + 2.3)', () {
    test('union: neither side loses data, counts take max', () {
      final merged = mergeTasteProfiles(
        local: profile(artists: {'A': 2, 'B': 1}, counts: {'s1': 5}),
        server: profile(
            artists: {'A': -3, 'C': 4},
            counts: {'s1': 3, 's2': 7},
            suppressed: ['x']),
      )!;
      final artists =
          (merged['longTerm'] as Map)['artists'] as Map<String, double>;
      expect(artists.keys, containsAll(['A', 'B', 'C']));
      expect(artists['A'], -3); // stronger magnitude wins
      expect((merged['counts'] as Map)['s1'], 5); // max, not sum
      expect((merged['counts'] as Map)['s2'], 7);
      expect(merged['suppressed'], contains('x'));
    });

    test('old flat server shape merges; garbage returns null', () {
      final merged = mergeTasteProfiles(
        local: profile(artists: {'A': 1}),
        server: {
          'artists': {'B': 2},
          'counts': {'s9': 1},
          'langs': {'en': 0.5},
          'topArtists': ['B'],
        },
      )!;
      final artists =
          (merged['longTerm'] as Map)['artists'] as Map<String, double>;
      expect(artists.keys, containsAll(['A', 'B']));
      expect(mergeTasteProfiles(local: profile(), server: {'nope': 1}),
          isNull);
    });

    test('inputs are not mutated', () {
      final local = profile(artists: {'A': 1});
      final before = jsonEncode(local);
      mergeTasteProfiles(local: local, server: profile(artists: {'A': 9}));
      expect(jsonEncode(local), before);
    });
  });

  group('offline queue cap FIFO + guest (Step 7 + 2.8)', () {
    SyncOp op(String user, String song) => SyncOp(
          type: SyncOpType.moodVote,
          userId: user,
          payload: {'song_id': song, 'mood': 'sad'},
          queuedAt: DateTime(2026),
        );

    test('guest refused; cap drops oldest, newest always accepted', () {
      final q = SyncQueue();
      expect(q.enqueue(op('', 's0')), isFalse);
      for (var i = 0; i < SyncQueue.maxOps + 5; i++) {
        expect(q.enqueue(op('u1', 's$i')), isTrue);
      }
      expect(q.length, SyncQueue.maxOps);
      expect(q.ops.first.payload['song_id'], 's5');
      expect(q.ops.last.payload['song_id'], 's${SyncQueue.maxOps + 4}');
    });

    test('flush stops at first failure, other account untouched',
        () async {
      final q = SyncQueue()
        ..enqueue(op('u1', 'a'))
        ..enqueue(op('u2', 'b'))
        ..enqueue(op('u1', 'c'));
      var attempts = 0;
      final sent = await q.flush('u1', (o) async {
        attempts++;
        return attempts > 1; // first send fails (server down)
      });
      expect(sent, 0);
      expect(q.length, 3);
      final sent2 = await q.flush('u1', (o) async => true);
      expect(sent2, 2);
      expect(q.ops.single.userId, 'u2');
    });

    test('event outbox cap prunes synced first, then oldest', () {
      final box = EventOutbox();
      TuneEvent e(int i) => TuneEvent(
            eventId: 'e$i',
            userId: 'u',
            eventType: 'play',
            occurredAt: DateTime(2026),
            source: 'test',
            sessionId: 's',
          );
      for (var i = 0; i < EventOutbox.maxEvents + 3; i++) {
        box.add(e(i));
      }
      expect(box.events.length, EventOutbox.maxEvents);
      expect(box.events.containsKey('e0'), isFalse);
      expect(box.events.containsKey('e${EventOutbox.maxEvents + 2}'), isTrue);
    });
  });
}
