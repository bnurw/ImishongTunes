import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/sync_service.dart';

/// Google login via Supabase Auth: browser -> deep link callback ->
/// session in secure storage -> taste sync. Guest mode untouched.
class AuthService {
  static const _storage = FlutterSecureStorage();
  static StreamSubscription<Uri>? _sub;
  static String? email;

  static bool get isSignedIn => TunesSync.userId != null;

  /// Notifies when sign-in state flips (session restore, browser
  /// callback, sign-out) so the login page can react live instead
  /// of reading [isSignedIn] once at build time.
  static final ValueNotifier<bool> signedInNotifier =
      ValueNotifier<bool>(false);

  static void _publishSignedIn() {
    final value = isSignedIn;
    if (signedInNotifier.value != value) signedInNotifier.value = value;
  }

  static Future<void> init() async {
    await _restore();
    _publishSignedIn();
    final links = AppLinks();
    final initial = await links.getInitialLink();
    if (initial != null) await handleCallback(initial);
    _sub ??= links.uriLinkStream.listen(handleCallback);
    // Step 7: remote config + queue flush + taste merge round.
    // Signed-out still refreshes config (not user data); guest
    // taste/votes never leave the device (SyncService enforces).
    unawaited(SyncService.syncNow());
  }

  static Future<void> _restore() async {
    try {
      final raw = await _storage.read(key: 'tunes_session');
      if (raw == null) return;
      final s = jsonDecode(raw) as Map<String, dynamic>;
      TunesSync.accessToken = s['access_token']?.toString();
      TunesSync.userId = s['user_id']?.toString();
      email = s['email']?.toString();
      final expiresAt = (s['expires_at'] as num?)?.toInt() ?? 0;
      if (DateTime.now().millisecondsSinceEpoch ~/ 1000 > expiresAt) {
        await _refresh(s['refresh_token']?.toString());
      }
    } catch (_) {
      // Corrupt session: stay guest, never crash.
    }
  }

  static Future<bool> handleCallback(Uri uri) async {
    if (uri.scheme != 'imishongtunes' || uri.host != 'login-callback') {
      return false;
    }
    final params = Uri.splitQueryString(uri.fragment);
    final access = params['access_token'];
    if (access == null || access.isEmpty) return false;
    try {
      final res = await http.get(
        Uri.parse('${TunesSync.supabaseUrl}/auth/v1/user'),
        headers: {
          'apikey': TunesSync.publishableKey,
          'Authorization': 'Bearer $access',
        },
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode >= 300) return false;
      final user = jsonDecode(res.body) as Map<String, dynamic>;
      TunesSync.accessToken = access;
      TunesSync.userId = user['id']?.toString();
      email = user['email']?.toString();
      await _storage.write(
        key: 'tunes_session',
        value: jsonEncode({
          'access_token': access,
          'refresh_token': params['refresh_token'],
          'expires_at': int.tryParse(params['expires_at'] ?? '') ??
              DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          'user_id': TunesSync.userId,
          'email': email,
        }),
      );
      _publishSignedIn();
      unawaited(SyncService.syncNow());
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _refresh(String? refreshToken) async {
    if (refreshToken == null || refreshToken.isEmpty) {
      await signOut();
      return;
    }
    try {
      final res = await http.post(
        Uri.parse(
            '${TunesSync.supabaseUrl}/auth/v1/token?grant_type=refresh_token'),
        headers: {
          'apikey': TunesSync.publishableKey,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'refresh_token': refreshToken}),
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode >= 300) {
        await signOut();
        return;
      }
      final s = jsonDecode(res.body) as Map<String, dynamic>;
      TunesSync.accessToken = s['access_token']?.toString();
      final user = s['user'] as Map<String, dynamic>?;
      TunesSync.userId = user?['id']?.toString() ?? TunesSync.userId;
      email = user?['email']?.toString() ?? email;
      await _storage.write(
        key: 'tunes_session',
        value: jsonEncode({
          'access_token': TunesSync.accessToken,
          'refresh_token': s['refresh_token'] ?? refreshToken,
          'expires_at': s['expires_at'],
          'user_id': TunesSync.userId,
          'email': email,
        }),
      );
      _publishSignedIn();
    } catch (_) {
      // Offline: keep session, retry next launch.
    }
  }

  /// Step 7: download + merge + upload (never direct overwrite).
  /// The old flat upload shape is gone; merge still understands it
  /// on download for profiles uploaded by older builds.
  static Future<void> syncTasteNow() async {
    if (!isSignedIn) return;
    await SyncService.syncTasteMerged();
  }

  static Future<void> signInWithGoogle() async {
    final uri = Uri.parse(
        'https://dkyqjzcenrbpcgnoonzn.supabase.co/auth/v1/authorize'
        '?provider=google&redirect_to=imishongtunes://login-callback');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  static Future<void> signOut() async {
    TunesSync.accessToken = null;
    TunesSync.userId = null;
    email = null;
    _publishSignedIn();
    await _storage.delete(key: 'tunes_session');
  }
}
