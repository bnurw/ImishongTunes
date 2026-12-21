import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/feed/canonical_song.dart';
import 'package:Bloomee/core/feed/event_outbox.dart';

void main() {
  test('uuidv7 format', () {
    final id = uuidV7();
    expect(id[14], '7');
    expect(uuidV7(), isNot(id));
  });
  test('version separation', () {
    expect(versionOf('Song lofi'), VersionType.lofi);
    expect(versionOf('Song slowed'), VersionType.slowedReverb);
    expect(versionOf('Song remix'), VersionType.remix);
    expect(versionOf('Song cover'), VersionType.cover);
    expect(versionOf('Song live'), VersionType.live);
  });
  test('merge cycle prevention and reversal', () {
    final s = SongIdentityStore();
    final a = s.resolve(providerId: 'yt', providerSongId: '1', title: 'A', artist: 'X');
    final b = s.resolve(providerId: 'yt', providerSongId: '2', title: 'B', artist: 'Y');
    expect(s.merge(a.bloomeSongId, b.bloomeSongId, 'dup', 0.9, 'test'), true);
    expect(s.merge(b.bloomeSongId, a.bloomeSongId, 'dup', 0.9, 'test'), false);
    s.reverseMerge(a.bloomeSongId);
    expect(s.resolveCanonicalSongId(a.bloomeSongId), a.bloomeSongId);
  });
  test('event dedup and delta batch', () {
    final o = EventOutbox();
    TuneEvent ev(String id) => TuneEvent(eventId: id, userId: 'guest', eventType: 'song_play',
        occurredAt: DateTime.now().toUtc(), source: 'online', sessionId: 's1');
    expect(o.add(ev('e1')), true);
    expect(o.add(ev('e1')), false);
    final b1 = o.createBatch()!;
    expect(o.deltaFor(b1, 'song_play'), 1);
    o.add(ev('e2'));
    final b2 = o.createBatch()!;
    expect(o.deltaFor(b2, 'song_play'), 1);
    o.ack(['e1']);
    expect(o.events['e1']!.syncStatus, SyncStatus.synced);
    expect(o.events['e2']!.syncStatus, SyncStatus.batched);
  });
  test('qualified play', () {
    expect(isQualifiedPlay(listenedMs: 16000), true);
    expect(isQualifiedPlay(listenedMs: 5000, durationMs: 100000), false);
    expect(isQualifiedPlay(listenedMs: 45000, durationMs: 100000), true);
  });
  test('guest migration idempotent', () {
    final o = EventOutbox();
    o.add(TuneEvent(eventId: 'e1', userId: 'guest', eventType: 'song_play',
        occurredAt: DateTime.now().toUtc(), source: 'online', sessionId: 's1'));
    o.migrateGuestToAuth('guest', 'auth-uuid');
    o.migrateGuestToAuth('guest', 'auth-uuid');
    expect(o.events.length, 1);
    expect(o.events['e1']!.userId, 'auth-uuid');
  });
}
