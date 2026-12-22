import 'dart:convert';

/// Privacy-safe anonymous learning events, queued locally only in Step 1.
/// No user id, name or email ever enters an event.
class LearningEvent {
  final String type;
  final String? normalizedQuery;
  final String? selectedId;
  final String? replacedFromId;
  final String? replacedToId;
  final int? durationSec;
  final String? source;
  final DateTime timestamp;

  LearningEvent({
    required this.type,
    this.normalizedQuery,
    this.selectedId,
    this.replacedFromId,
    this.replacedToId,
    this.durationSec,
    this.source,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'type': type,
        if (normalizedQuery != null) 'normalizedQuery': normalizedQuery,
        if (selectedId != null) 'selectedId': selectedId,
        if (replacedFromId != null) 'replacedFromId': replacedFromId,
        if (replacedToId != null) 'replacedToId': replacedToId,
        if (durationSec != null) 'durationSec': durationSec,
        if (source != null) 'source': source,
        'timestamp': timestamp.toIso8601String(),
      };

  static LearningEvent? fromJson(Map<String, dynamic> j) {
    final ts = DateTime.tryParse(j['timestamp']?.toString() ?? '');
    if (ts == null || j['type'] is! String) return null;
    return LearningEvent(
      type: j['type'] as String,
      normalizedQuery: j['normalizedQuery']?.toString(),
      selectedId: j['selectedId']?.toString(),
      replacedFromId: j['replacedFromId']?.toString(),
      replacedToId: j['replacedToId']?.toString(),
      durationSec: (j['durationSec'] as num?)?.toInt(),
      source: j['source']?.toString(),
      timestamp: ts,
    );
  }
}

/// Bounded FIFO queue: 90-day retention + max row cap, oldest pruned first.
/// Persistence is a plain JSON string the caller stores (no new Isar
/// collection, so old databases open with zero migration risk).
class EventQueue {
  static const int maxEvents = 1500;
  static const Duration retention = Duration(days: 90);

  final List<LearningEvent> _events = [];
  bool enabled;

  EventQueue({this.enabled = true});

  int get length => _events.length;
  List<LearningEvent> get events => List.unmodifiable(_events);

  void add(LearningEvent event, {DateTime? now}) {
    if (!enabled) return; // opt-out: nothing is queued at all
    _events.add(event);
    prune(now: now);
  }

  void prune({DateTime? now}) {
    final cutoff = (now ?? DateTime.now()).subtract(retention);
    _events.removeWhere((e) => e.timestamp.isBefore(cutoff));
    while (_events.length > maxEvents) {
      _events.removeAt(0); // FIFO
    }
  }

  String encode() => jsonEncode(_events.map((e) => e.toJson()).toList());

  static EventQueue decode(String raw, {bool enabled = true}) {
    final queue = EventQueue(enabled: enabled);
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final e = LearningEvent.fromJson(item);
            if (e != null) queue._events.add(e);
          }
        }
      }
    } catch (_) {
      // Corrupt local queue must never crash the app.
    }
    queue.prune();
    return queue;
  }
}
