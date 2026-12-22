import 'dart:convert';
import 'package:http/http.dart' as http;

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
