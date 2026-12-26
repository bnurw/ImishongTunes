import 'dart:convert';
import 'package:http/http.dart' as http;

import '../intelligence/mood_vote.dart';

/// Supabase sync for Imishong Tunes (publishable key only, RLS enforced).
class TunesSync {
  static const supabaseUrl = 'https://dkyqjzcenrbpcgnoonzn.supabase.co';
  // Publishable key is filled at build config; never service_role.
  static String publishableKey = 'sb_publishable_T7lr0dkRf-OZyWEyRovXbA_hRH8FWiN';
  static String? accessToken;
  static String? userId;

  static Map<String, String> get _headers => {
        'apikey': publishableKey,
        'Authorization': 'Bearer ${accessToken ?? publishableKey}',
        'Content-Type': 'application/json',
      };

  static String get googleLoginUrl =>
      '$supabaseUrl/auth/v1/authorize?provider=google&redirect_to=imishongtunes://login-callback';

  static Future<bool> syncTaste(Map<String, dynamic> taste) async {
    if (userId == null || publishableKey.isEmpty) return false;
    try {
      final res = await http.post(
        Uri.parse('$supabaseUrl/rest/v1/tunes_taste'),
        headers: {..._headers, 'Prefer': 'resolution=merge-duplicates'},
        body: jsonEncode({'user_id': userId, 'profile': taste}),
      ).timeout(const Duration(seconds: 10));
      return res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// Download this user's server taste profile (Step 7), or null
  /// when there is none / guest / server down. The caller MERGES it
  /// with local (taste_merge.dart) — this never overwrites local.
  /// Table/columns are the ones syncTaste already writes:
  /// tunes_taste(user_id, profile).
  static Future<Map<String, dynamic>?> downloadTaste() async {
    if (userId == null || publishableKey.isEmpty) return null;
    try {
      final res = await http.get(
        Uri.parse('$supabaseUrl/rest/v1/tunes_taste'
            '?user_id=eq.$userId&select=profile&limit=1'),
        headers: _headers,
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode >= 300) return null;
      final rows = jsonDecode(res.body);
      if (rows is! List || rows.isEmpty) return null;
      final profile = (rows.first as Map)['profile'];
      return profile is Map
          ? Map<String, dynamic>.from(profile)
          : null;
    } catch (_) {
      return null; // server down: caller keeps local + cached feed
    }
  }

  /// Upload one mood vote (Step 7). ASSUMED schema, documented in
  /// the Step 7 NOTE (no tunes_mood_votes reference existed in code):
  /// tunes_mood_votes(user_id, song_id, mood, title, artist,
  /// updated_at), unique (user_id, song_id) so re-voting replaces
  /// the user's own vote. Guest (no userId) never uploads.
  static Future<bool> uploadMoodVote({
    required String songId,
    required String mood,
    String? title,
    String? artist,
  }) async {
    if (userId == null || publishableKey.isEmpty) return false;
    try {
      final res = await http.post(
        Uri.parse('$supabaseUrl/rest/v1/tunes_mood_votes'
            '?on_conflict=user_id,song_id'),
        headers: {..._headers, 'Prefer': 'resolution=merge-duplicates'},
        body: jsonEncode({
          'user_id': userId,
          'song_id': songId,
          'mood': mood,
          'title': title,
          'artist': artist,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }),
      ).timeout(const Duration(seconds: 10));
      return res.statusCode < 300;
    } catch (_) {
      return false; // caller queues it (SyncQueue) for later
    }
  }

  /// Pure winner tally over raw vote rows (Step 7): winner only with
  /// >= 5 votes and >= 50% share and a strict lead (MoodVoteTally).
  /// Custom categories count toward the total (honest denominator)
  /// but can never be the winning mood. Returns null when undecided.
  static SongMood? moodWinnerFromRows(List<dynamic> rows) {
    final votes = <SongMood, int>{};
    var custom = 0;
    for (final row in rows) {
      final mood = row is Map ? '${row['mood']}' : '';
      final known =
          SongMood.values.where((m) => m.name == mood).firstOrNull;
      if (known != null) {
        votes[known] = (votes[known] ?? 0) + 1;
      } else if (mood.isNotEmpty) {
        custom++;
      }
    }
    final total = votes.values.fold(0, (a, b) => a + b) + custom;
    if (total < 5 || votes.isEmpty) return null;
    final sorted = votes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = sorted.first;
    if (top.value / total < 0.5) return null;
    if (sorted.length > 1 && sorted[1].value >= top.value) return null;
    return top.key;
  }

  /// Read the crowd winner for a song, or null when undecided /
  /// server down (caller falls back to its cached winner). Reading
  /// is allowed signed-out only if RLS permits it; failure is null,
  /// never a crash and never a fake winner.
  static Future<SongMood?> fetchMoodWinner(String songId) async {
    if (publishableKey.isEmpty) return null;
    try {
      final res = await http.get(
        Uri.parse('$supabaseUrl/rest/v1/tunes_mood_votes'
            '?song_id=eq.${Uri.encodeQueryComponent(songId)}'
            '&select=mood&limit=1000'),
        headers: _headers,
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode >= 300) return null;
      final rows = jsonDecode(res.body);
      if (rows is! List) return null;
      return moodWinnerFromRows(rows);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> syncEvents(List<Map<String, dynamic>> events) async {
    if (userId == null || publishableKey.isEmpty || events.isEmpty) return false;
    try {
      final res = await http.post(
        Uri.parse('$supabaseUrl/rest/v1/tunes_events'),
        headers: {..._headers, 'Prefer': 'resolution=ignore-duplicates'},
        body: jsonEncode(events),
      ).timeout(const Duration(seconds: 10));
      return res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }
}
