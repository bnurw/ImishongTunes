import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';

// Step 2 criteria. Written with the implementation; run in Step 8 CI
// (Nur: implement first, he tests on device, CI last).
void main() {
  test('one positive signal does not move long-term, evidence does', () {
    final p = TasteProfile();
    p.record(SignalEvent(SignalType.playComplete, 's1', 'Artist A'));
    expect(p.artistAffinity['Artist A'] ?? 0, 0);
    expect(p.sessionArtist['Artist A'], greaterThan(0));
    expect(p.shortTermArtist['Artist A'], greaterThan(0));

    p.record(SignalEvent(SignalType.playComplete, 's2', 'Artist A'));
    expect(p.artistAffinity['Artist A'] ?? 0, 0);

    p.record(SignalEvent(SignalType.playComplete, 's3', 'Artist A'));
    // Third signal crosses the evidence threshold: held-back delta
    // plus this one lands in long-term together.
    expect(p.artistAffinity['Artist A'], greaterThan(0));
  });

  test('explicit negative moves long-term at once and suppresses', () {
    final p = TasteProfile();
    p.record(SignalEvent(SignalType.notInterested, 's1', 'Artist B'));
    expect(p.artistAffinity['Artist B'], lessThan(0));
    expect(p.suppressed, contains('s1'));
  });

  test('rapid interest boosts session/short-term, not long-term', () {
    final p = TasteProfile();
    final now = DateTime.now();
    p.record(SignalEvent(SignalType.search, '', 'Artist C', at: now));
    final sessionAfterSearch = p.sessionArtist['Artist C'] ?? 0;
    p.record(SignalEvent(SignalType.playComplete, 's1', 'Artist C',
        at: now.add(const Duration(minutes: 5))));
    // playComplete (3) + rapid boost (2) on top of the search signal.
    expect(p.sessionArtist['Artist C'],
        greaterThan(sessionAfterSearch + 3));
    expect(p.artistAffinity['Artist C'] ?? 0, 0);
  });

  test('v1 profile migrates: artists become proven long-term', () {
    final p = TasteProfile();
    final ok = p.tryApplyJson({
      'country': 'BD',
      'langs': {'bn': 1.0},
      'artists': {'Artist D': 12.0},
      'suppressed': ['old-song'],
      'counts': {'old-song': 4},
      'events': [],
    });
    expect(ok, isTrue);
    expect(p.artistAffinity['Artist D'], 12.0);
    expect(p.artistEvidence['Artist D'],
        TasteProfile.evidenceThreshold);
    expect(p.suppressed, contains('old-song'));
    // Migrated artist is not frozen by the evidence gate.
    p.record(SignalEvent(SignalType.playComplete, 's9', 'Artist D'));
    expect(p.artistAffinity['Artist D'], greaterThan(12.0));
  });

  test('corrupt shape applies nothing (all-or-nothing)', () {
    final p = TasteProfile();
    p.record(SignalEvent(SignalType.like, 's1', 'Artist E'));
    p.record(SignalEvent(SignalType.like, 's2', 'Artist E'));
    p.record(SignalEvent(SignalType.like, 's3', 'Artist E'));
    final before = p.artistAffinity['Artist E'];
    final ok = p.tryApplyJson({
      'schemaVersion': 2,
      'longTerm': 'not-a-map',
      'shortTerm': {},
      'session': {},
    });
    expect(ok, isFalse);
    expect(p.artistAffinity['Artist E'], before);
  });

  test('bad stored events are dropped, good ones survive', () {
    final p = TasteProfile();
    final ok = p.tryApplyJson({
      'schemaVersion': 2,
      'longTerm': {'version': 2, 'artists': <String, double>{}},
      'shortTerm': {'version': 2, 'artists': <String, double>{}},
      'session': {'version': 2, 'artists': <String, double>{}},
      'events': [
        {'t': 999, 'id': 'bad', 'a': 'X', 'at': 0},
        {
          't': SignalType.playComplete.index,
          'id': 'good',
          'a': 'Artist F',
          'at': DateTime.now().millisecondsSinceEpoch,
        },
      ],
    });
    expect(ok, isTrue);
    expect(p.events.map((e) => e.trackId), ['good']);
    expect(p.lastPlayed.keys, contains('good'));
  });

  test('toJson round-trips the three layers', () {
    final p = TasteProfile();
    p.record(SignalEvent(SignalType.search, '', 'Artist G'));
    final q = TasteProfile();
    expect(q.tryApplyJson(p.toJson()), isTrue);
    expect(q.sessionArtist['Artist G'], p.sessionArtist['Artist G']);
    expect(q.shortTermArtist['Artist G'], p.shortTermArtist['Artist G']);
    expect(q.artistAffinity['Artist G'] ?? 0, 0);
  });
}
