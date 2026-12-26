// Written 2026-12-26, NOT RUN (Nur tests himself).
//
// Decision C: Smart Replace migrates the old track's identity in
// every store. These tests cover the pure transforms and the
// atomic JSON-file rewrite; the settings/playlist orchestration in
// applyReplacement needs DAO doubles and is not covered here.
import 'dart:convert';
import 'dart:io';

import 'package:Bloomee/services/meta_resolver/smart_track_replacement_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('migrateMoodVotesMap', () {
    test('moves the old vote to the new id', () {
      final votes = <String, dynamic>{'old': 'happy', 'other': 'sad'};
      final outcome = migrateMoodVotesMap(votes, 'old', 'new');
      expect(outcome.moved, 1);
      expect(outcome.conflictKeptExisting, isFalse);
      expect(votes, {'other': 'sad', 'new': 'happy'});
    });

    test('conflict keeps the existing new-id vote', () {
      final votes = <String, dynamic>{'old': 'happy', 'new': 'calm'};
      final outcome = migrateMoodVotesMap(votes, 'old', 'new');
      expect(outcome.moved, 0);
      expect(outcome.conflictKeptExisting, isTrue);
      expect(votes, {'new': 'calm'});
    });

    test('no old vote and same-id are no-ops', () {
      final votes = <String, dynamic>{'new': 'calm'};
      expect(migrateMoodVotesMap(votes, 'old', 'new').moved, 0);
      expect(migrateMoodVotesMap(votes, 'new', 'new').moved, 0);
      expect(votes, {'new': 'calm'});
    });
  });

  group('migrateVisitHistoryEntries', () {
    test('updates id/title/artist, preserves everything else', () {
      final entries = <dynamic>[
        {
          'id': 'old',
          'title': 'Dead Copy',
          'artist': 'Someone',
          'source': 'playlist',
          'at': '2026-12-26T00:00:00.000',
        },
        {'id': 'other', 'title': 'Keep', 'artist': 'Me', 'source': 'home'},
        'not-a-map',
        {
          'id': 'old',
          'title': 'Dead Copy',
          'artist': 'Someone',
          'source': 'search',
          'at': '2026-12-25T00:00:00.000',
          'extra': true,
        },
      ];
      final updated = migrateVisitHistoryEntries(
        entries,
        oldId: 'old',
        newId: 'new',
        newTitle: 'Working Copy',
        newArtist: 'Real Artist',
      );
      expect(updated, 2);
      expect(entries[0]['id'], 'new');
      expect(entries[0]['title'], 'Working Copy');
      expect(entries[0]['artist'], 'Real Artist');
      expect(entries[0]['source'], 'playlist');
      expect(entries[1]['id'], 'other');
      expect(entries[2], 'not-a-map');
      expect(entries[3]['extra'], isTrue);
    });
  });

  group('migrateTasteProfileMap', () {
    test('events, counts merged by sum, suppressed replaced+deduped', () {
      final root = <String, dynamic>{
        'schemaVersion': 2,
        'events': [
          {'t': 2, 'id': 'old', 'a': 'X', 'at': 1},
          {'t': 2, 'id': 'new', 'a': 'X', 'at': 2},
          {'t': 5, 'id': 'old', 'a': 'X', 'at': 3},
        ],
        'counts': {'old': 7, 'new': 3, 'other': 1},
        'suppressed': ['old', 'new', 'other'],
      };
      final outcome = migrateTasteProfileMap(root, 'old', 'new');
      expect(outcome.events, 2);
      expect(outcome.playCountMerged, 7);
      expect(outcome.countsKeyMerged, isTrue);
      expect(outcome.suppressed, 1);
      expect(outcome.warnings, isEmpty);
      expect((root['events'] as List).map((e) => e['id']),
          ['new', 'new', 'new']);
      expect(root['counts'], {'new': 10, 'other': 1});
      expect(root['suppressed'], ['new', 'other']);
    });

    test('counts move when the new id has none, even a zero count', () {
      final root = <String, dynamic>{
        'events': <dynamic>[],
        'counts': {'old': 0},
        'suppressed': <dynamic>[],
      };
      final outcome = migrateTasteProfileMap(root, 'old', 'new');
      expect(outcome.countsKeyMerged, isTrue);
      expect(root['counts'], {'new': 0});
    });

    test('non-numeric counts left untouched, events still migrate', () {
      final root = <String, dynamic>{
        'events': [
          {'id': 'old'}
        ],
        'counts': {'old': 'many'},
        'suppressed': <dynamic>[],
      };
      final outcome = migrateTasteProfileMap(root, 'old', 'new');
      expect(outcome.events, 1);
      expect(outcome.countsKeyMerged, isFalse);
      expect(outcome.warnings, hasLength(1));
      expect(root['counts'], {'old': 'many'});
    });

    test('missing sections are fine', () {
      final outcome =
          migrateTasteProfileMap(<String, dynamic>{}, 'old', 'new');
      expect(outcome.events, 0);
      expect(outcome.warnings, isEmpty);
    });
  });

  group('migrateExposureHistoryMap', () {
    test('honours both id and trackId keys, counts entries once', () {
      final root = <String, dynamic>{
        'schemaVersion': 1,
        'events': [
          {'k': 0, 'id': 'old', 'at': 1},
          {'k': 1, 'trackId': 'old', 'at': 2},
          {'k': 1, 'id': 'old', 'trackId': 'old', 'at': 3},
          {'k': 1, 'id': 'other', 'at': 4},
        ],
      };
      expect(migrateExposureHistoryMap(root, 'old', 'new'), 3);
      final events = root['events'] as List;
      expect(events[0]['id'], 'new');
      expect(events[1]['trackId'], 'new');
      expect(events[2]['id'], 'new');
      expect(events[2]['trackId'], 'new');
      expect(events[3]['id'], 'other');
    });
  });

  group('recordTrackIdAliasMap', () {
    test('records, repoints chains, drops cycles', () {
      final aliases = <String, dynamic>{'older': 'old', 'new': 'elsewhere'};
      recordTrackIdAliasMap(aliases, 'old', 'new', cap: 500);
      expect(aliases, {'older': 'new', 'old': 'new'});
    });

    test('cap evicts oldest first, newest survives', () {
      final aliases = <String, dynamic>{'a': '1', 'b': '2', 'c': '3'};
      final evicted = recordTrackIdAliasMap(aliases, 'old', 'new', cap: 3);
      expect(evicted, 1);
      expect(aliases.keys.toList(), ['b', 'c', 'old']);
    });

    test('re-recording refreshes recency', () {
      final aliases = <String, dynamic>{'old': 'x', 'b': '2'};
      recordTrackIdAliasMap(aliases, 'old', 'new', cap: 2);
      expect(aliases.keys.toList(), ['b', 'old']);
      expect(aliases['old'], 'new');
    });
  });

  group('rewriteJsonFileAtomically', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('smart_replace_test');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('changed file rewritten, previous kept as .bak', () async {
      final file = File('${dir.path}/taste_profile.json');
      await file.writeAsString(jsonEncode({
        'events': [
          {'id': 'old'}
        ]
      }));
      final changed = await rewriteJsonFileAtomically(file, (root) {
        (root['events'] as List).first['id'] = 'new';
        return true;
      });
      expect(changed, isTrue);
      expect(jsonDecode(await file.readAsString()), {
        'events': [
          {'id': 'new'}
        ]
      });
      expect(
          jsonDecode(await File('${file.path}.bak').readAsString()), {
        'events': [
          {'id': 'old'}
        ]
      });
      expect(await File('${file.path}.smart-replace.tmp').exists(), isFalse);
    });

    test('no change leaves file and .bak untouched', () async {
      final file = File('${dir.path}/exposure_history.json');
      const original = '{"events":[]}';
      await file.writeAsString(original);
      final changed =
          await rewriteJsonFileAtomically(file, (root) => false);
      expect(changed, isFalse);
      expect(await file.readAsString(), original);
      expect(await File('${file.path}.bak').exists(), isFalse);
    });

    test('corrupt file throws and stays byte-for-byte untouched', () async {
      final file = File('${dir.path}/taste_profile.json');
      const corrupt = '{"events": [broken';
      await file.writeAsString(corrupt);
      await expectLater(
        rewriteJsonFileAtomically(file, (root) => true),
        throwsFormatException,
      );
      expect(await file.readAsString(), corrupt);
      expect(await File('${file.path}.bak').exists(), isFalse);
    });

    test('missing file is not an error', () async {
      final file = File('${dir.path}/nope.json');
      expect(await rewriteJsonFileAtomically(file, (root) => true), isFalse);
      expect(await file.exists(), isFalse);
    });
  });
}
