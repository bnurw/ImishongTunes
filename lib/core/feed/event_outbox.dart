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
  /// Offline queue cap (plan 2.8, Step 7): at most [maxEvents] events
  /// are retained. When full, the OLDEST unsynced (pending/failed)
  /// events are dropped first (FIFO); synced events are pruned before
  /// any unsynced one. New events are always accepted — a full queue
  /// drops history, never the user's latest action. Starting value,
  /// to tune with real data (plan section 7.3).
  static const int maxEvents = 1000;

  final Map<String, TuneEvent> events = {};
  final Map<String, List<String>> batches = {};

  bool add(TuneEvent e) {
    if (events.containsKey(e.eventId)) return false;
    events[e.eventId] = e;
    prune();
    return true;
  }

  /// Enforce [maxEvents], oldest first. Insertion order is arrival
  /// order (Dart maps preserve it), so FIFO = front of the map.
  void prune() {
    if (events.length <= maxEvents) return;
    // Synced history goes first, then oldest unsynced.
    for (final id in events.keys.toList()) {
      if (events.length <= maxEvents) return;
      if (events[id]!.syncStatus == SyncStatus.synced) events.remove(id);
    }
    while (events.length > maxEvents) {
      events.remove(events.keys.first);
    }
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
