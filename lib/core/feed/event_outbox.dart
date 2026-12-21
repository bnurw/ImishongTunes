import 'dart:math';
import 'canonical_song.dart';

enum SyncStatus { pending, batched, synced, failed }

class TuneEvent {
  final String eventId;
  String userId;
  final String? bloomeSongId;
  final String eventType;
  final DateTime occurredAt;
  final String source;
  final String sessionId;
  final int? durationMs;
  SyncStatus syncStatus = SyncStatus.pending;
  String? batchId;
  TuneEvent({required this.eventId, required this.userId, this.bloomeSongId,
    required this.eventType, required this.occurredAt, required this.source,
    required this.sessionId, this.durationMs});
}

bool isQualifiedPlay({required int listenedMs, int? durationMs}) {
  if (listenedMs >= 15000) return true;
  if (durationMs != null && durationMs > 0 && listenedMs >= durationMs * 0.4) return true;
  return false;
}

class EventOutbox {
  final Map<String, TuneEvent> events = {};
  final Map<String, List<String>> batches = {};

  bool add(TuneEvent e) {
    if (events.containsKey(e.eventId)) return false;
    events[e.eventId] = e;
    return true;
  }

  String? createBatch() {
    final pending = events.values.where((e) => e.syncStatus == SyncStatus.pending).toList();
    if (pending.isEmpty) return null;
    final batchId = uuidV7();
    for (final e in pending) {
      e.syncStatus = SyncStatus.batched;
      e.batchId = batchId;
    }
    batches[batchId] = pending.map((e) => e.eventId).toList();
    return batchId;
  }

  void ack(List<String> eventIds) {
    for (final id in eventIds) {
      events[id]?.syncStatus = SyncStatus.synced;
    }
  }

  int deltaFor(String batchId, String eventType) =>
      (batches[batchId] ?? []).where((id) => events[id]?.eventType == eventType).length;

  void migrateGuestToAuth(String guestId, String authUserId) {
    for (final e in events.values.where((e) => e.userId == guestId)) {
      e.userId = authUserId;
    }
  }
}

Duration backoff(int attempt) {
  final base = min(300, pow(2, attempt).toInt());
  return Duration(seconds: base + Random().nextInt(5));
}
