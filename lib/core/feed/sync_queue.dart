import 'dart:convert';

/// Step 7 offline sync queue (plan Step 7 + 2.8).
///
/// Signed-in work that could not reach the server (mood vote upload,
/// taste upload) is queued here and flushed FIFO when the server is
/// reachable again. Rules, all deliberate:
/// - Cap: at most [maxOps] pending ops. When full, the OLDEST op is
///   dropped (FIFO) and the new op is always accepted — the queue
///   drops stale history, never the user's latest action. Starting
///   value, to tune with real data (plan section 7.3).
/// - Guest data NEVER enters this queue: enqueueing requires a
///   signed-in user id, and ops carry that id so a queue left by one
///   account is never flushed under another. Guest votes/taste stay
///   on the device only (plan Step 7).
/// - Server down = queue + cached data; nothing here blocks Home.
/// - Persistence is a plain JSON string the caller stores in
///   settings (no new Isar collection, zero migration risk).
enum SyncOpType { moodVote, tasteUpload }

class SyncOp {
  final SyncOpType type;
  final String userId;
  final Map<String, dynamic> payload;
  final DateTime queuedAt;

  const SyncOp({
    required this.type,
    required this.userId,
    required this.payload,
    required this.queuedAt,
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'userId': userId,
        'payload': payload,
        'queuedAt': queuedAt.toIso8601String(),
      };

  static SyncOp? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = SyncOpType.values
        .where((t) => t.name == raw['type'])
        .firstOrNull;
    final userId = raw['userId'];
    final payload = raw['payload'];
    final queuedAt = DateTime.tryParse('${raw['queuedAt']}');
    if (type == null || userId is! String || userId.isEmpty) return null;
    if (payload is! Map || queuedAt == null) return null;
    return SyncOp(
      type: type,
      userId: userId,
      payload: Map<String, dynamic>.from(payload),
      queuedAt: queuedAt,
    );
  }
}

class SyncQueue {
  static const int maxOps = 500;

  final List<SyncOp> _ops = [];

  SyncQueue();

  int get length => _ops.length;
  bool get isEmpty => _ops.isEmpty;
  List<SyncOp> get ops => List.unmodifiable(_ops);

  /// Enqueue for [userId]. A null/empty user id (guest) is refused:
  /// guest data stays on device, it is not queued for later upload
  /// under whoever signs in next. Returns false when refused.
  /// A newer mood vote for the same song replaces the queued older
  /// one (only the latest vote matters), keeping its FIFO position
  /// at the back as the newest action.
  bool enqueue(SyncOp op) {
    if (op.userId.isEmpty) return false;
    if (op.type == SyncOpType.moodVote) {
      _ops.removeWhere((o) =>
          o.type == SyncOpType.moodVote &&
          o.userId == op.userId &&
          o.payload['song_id'] == op.payload['song_id']);
    }
    if (op.type == SyncOpType.tasteUpload) {
      // Only the newest taste snapshot is worth uploading.
      _ops.removeWhere(
          (o) => o.type == SyncOpType.tasteUpload && o.userId == op.userId);
    }
    _ops.add(op);
    while (_ops.length > maxOps) {
      _ops.removeAt(0); // FIFO: oldest dropped first
    }
    return true;
  }

  /// Flush ops for [userId] oldest-first through [send]. Stops at the
  /// first failure (server still down): that op and everything after
  /// it stay queued, order preserved. Ops belonging to a different
  /// account are left untouched. Returns how many were sent.
  Future<int> flush(
    String userId,
    Future<bool> Function(SyncOp op) send,
  ) async {
    var sent = 0;
    while (true) {
      final index = _ops.indexWhere((o) => o.userId == userId);
      if (index < 0) break;
      final op = _ops[index];
      bool ok;
      try {
        ok = await send(op);
      } catch (_) {
        ok = false;
      }
      if (!ok) break;
      _ops.removeAt(index);
      sent++;
    }
    return sent;
  }

  String encode() => jsonEncode(_ops.map((o) => o.toJson()).toList());

  /// Corrupt persisted queue decodes to empty, never crash. (Losing
  /// queued uploads is bad; crashing the app over them is worse, and
  /// the local votes/taste themselves are stored separately.)
  static SyncQueue decode(String? raw) {
    final queue = SyncQueue();
    if (raw == null || raw.isEmpty) return queue;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final item in list) {
          final op = SyncOp.fromJson(item);
          if (op != null) queue._ops.add(op);
        }
      }
    } catch (_) {
      return SyncQueue();
    }
    while (queue._ops.length > maxOps) {
      queue._ops.removeAt(0);
    }
    return queue;
  }
}
