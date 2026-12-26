import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:http/http.dart' as http;

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/country/country_models.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';

/// Country selection sync + server sector guidance fetch.
///
/// Follows the existing Tunes patterns exactly: publishable key
/// only over http (TunesSync.supabaseUrl / publishableKey /
/// accessToken / userId), guest = TunesSync.userId == null,
/// persisted state in SettingsDAO string settings, fail-open
/// local on every error (remote_config.dart / sync_service.dart
/// behaviour). No service key, no new dependency.
///
/// Guest: selection is stored on-device and queued as pending;
/// nothing leaves the device and no sector fetch is attempted.
/// The feed runs fully on taste alone. On sign-in the pending
/// selection uploads and the sector guidance is fetched.
///
/// Signed-in: upload via RPC `tunes_set_country`, then fetch
/// guidance via RPC `tunes_country_sector_for_me` (contract in
/// PART-CLIENT.md). Server sector priority governs; the device
/// selection is only the input the server decides from.
///
/// Offline/failure: the latest selection stays queued with
/// attempt count + backoff; cached guidance (if any) keeps
/// serving; with no cache the feed is guidance-free. Nothing
/// here blocks UI — callers fire-and-forget.
typedef CountryHttpPost = Future<http.Response> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
);

abstract interface class CountryKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class _SettingsDaoStore implements CountryKeyValueStore {
  final SettingsDAO _dao;
  _SettingsDaoStore(this._dao);
  @override
  Future<String?> read(String key) => _dao.getSettingStr(key);
  @override
  Future<void> write(String key, String value) =>
      _dao.putSettingStr(key, value);
}

/// Adapter for callers that already hold get/put functions
/// (e.g. SettingsCubit's SettingsRepository).
class FunctionCountryStore implements CountryKeyValueStore {
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  const FunctionCountryStore(this._read, this._write);
  @override
  Future<String?> read(String key) => _read(key);
  @override
  Future<void> write(String key, String value) => _write(key, value);
}

class CountrySyncResult {
  final CountrySelection selection;

  /// Guidance now in effect (fresh, cached, or null = none).
  final CountrySectorGuidance? sector;

  /// True when the selection still needs uploading (guest or
  /// offline/failure). Device-only until a signed-in sync lands.
  final bool pendingUpload;

  const CountrySyncResult({
    required this.selection,
    required this.sector,
    required this.pendingUpload,
  });
}

class CountrySyncService {
  final CountryKeyValueStore _store;
  final String? Function() _userId;
  final String? Function() _accessToken;
  final String Function() _publishableKey;
  final String _supabaseUrl;
  final CountryHttpPost _post;
  final DateTime Function() _now;

  CountrySyncService({
    CountryKeyValueStore? store,
    String? Function()? userId,
    String? Function()? accessToken,
    String Function()? publishableKey,
    String? supabaseUrl,
    CountryHttpPost? post,
    DateTime Function()? now,
  })  : _store = store ?? _SettingsDaoStore(SettingsDAO(DBProvider.db)),
        _userId = userId ?? (() => TunesSync.userId),
        _accessToken = accessToken ?? (() => TunesSync.accessToken),
        _publishableKey = publishableKey ?? (() => TunesSync.publishableKey),
        _supabaseUrl = supabaseUrl ?? TunesSync.supabaseUrl,
        _post = post ??
            ((uri, headers, body) =>
                http.post(uri, headers: headers, body: body)),
        _now = now ?? (() => DateTime.now().toUtc());

  /// Last guidance loaded/fetched in this process, for the feed
  /// and plugin locale boundary. Null = guidance-free feed
  /// (guest, unknown, offline with no cache) — fully working.
  static CountrySectorGuidance? cachedSector;

  static CountrySelection? cachedSelection;

  bool get _signedIn {
    final id = _userId();
    return id != null && id.isNotEmpty;
  }

  Map<String, String> get _headers => {
        'apikey': _publishableKey(),
        'Authorization': 'Bearer ${_accessToken() ?? _publishableKey()}',
        'Content-Type': 'application/json',
      };

  // ---- local state -------------------------------------------------------

  Future<CountrySelection> loadSelection() async {
    try {
      final raw = await _store.read(SettingKeys.countrySelection);
      if (raw != null && raw.isNotEmpty) {
        final parsed = CountrySelection.fromJson(jsonDecode(raw));
        if (parsed != null) return cachedSelection = parsed;
      }
      // Migration: a pre-existing stored countryCode (user choice
      // or earlier auto-detect, indistinguishable) is adopted as
      // autoDetected so it can sync, without claiming the user
      // picked it in the new selector.
      final legacy = await _store.read(SettingKeys.countryCode);
      final code = normalizeCountryCodeOrNull(legacy);
      if (code != null) {
        return cachedSelection = CountrySelection.of(
          code,
          CountrySelectionSource.autoDetected,
          at: _now(),
        );
      }
    } catch (e) {
      log('Country selection load failed: $e', name: 'CountrySync');
    }
    return cachedSelection = CountrySelection.unknown(at: _now());
  }

  Future<CountrySectorGuidance?> loadCachedSector() async {
    if (cachedSector != null) return cachedSector;
    try {
      final raw = await _store.read(SettingKeys.countrySectorCache);
      if (raw != null && raw.isNotEmpty) {
        cachedSector = CountrySectorGuidance.fromJson(jsonDecode(raw));
      }
    } catch (e) {
      log('Country sector cache load failed: $e', name: 'CountrySync');
    }
    return cachedSector;
  }

  Future<void> _persistSelection(CountrySelection selection) async {
    cachedSelection = selection;
    await _store.write(
        SettingKeys.countrySelection, jsonEncode(selection.toJson()));
    // Keep the legacy key in step for existing readers; unknown
    // stays '' (explicit unknown, never a guessed country).
    await _store.write(SettingKeys.countryCode, selection.code ?? '');
  }

  // ---- pending queue (latest selection only: country is state,
  // not an event stream, so a newer choice supersedes a queued
  // older one instead of replaying stale countries) ------------

  Future<Map<String, dynamic>?> _readPending() async {
    try {
      final raw = await _store.read(SettingKeys.countrySyncQueue);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writePending(
    CountrySelection selection, {
    required int attempts,
    DateTime? nextRetryAt,
  }) async {
    await _store.write(
      SettingKeys.countrySyncQueue,
      jsonEncode({
        'selection': selection.toJson(),
        'attempts': attempts,
        'next_retry_at': nextRetryAt?.toUtc().toIso8601String(),
      }),
    );
  }

  Future<void> _clearPending() =>
      _store.write(SettingKeys.countrySyncQueue, '');

  Future<bool> get hasPendingUpload async =>
      (await _readPending()) != null;

  // ---- public API --------------------------------------------------------

  /// Record a selection locally, then sync if signed in.
  /// A user choice is never overwritten by a later auto-detect.
  Future<CountrySyncResult> recordSelection(
    CountrySelection selection,
  ) async {
    var effective = selection;
    if (selection.source == CountrySelectionSource.autoDetected) {
      final current = await loadSelection();
      if (current.source == CountrySelectionSource.userSelected &&
          current.isKnown) {
        effective = current;
      }
    }
    await _persistSelection(effective);
    await _writePending(effective, attempts: 0);
    return syncPending();
  }

  /// Upload the pending selection (signed-in only) and fetch
  /// fresh sector guidance. Guest: returns local state with
  /// pendingUpload=true and makes NO network call. Every
  /// failure is fail-open local. Never throws.
  Future<CountrySyncResult> syncPending({bool force = false}) async {
    final selection = cachedSelection ?? await loadSelection();
    final cached = await loadCachedSector();
    final pending = await _readPending();

    if (!_signedIn || _publishableKey().isEmpty) {
      return CountrySyncResult(
        selection: selection,
        sector: cached,
        pendingUpload: pending != null,
      );
    }

    if (pending != null && !force) {
      final next = DateTime.tryParse('${pending['next_retry_at'] ?? ''}');
      if (next != null && _now().isBefore(next)) {
        return CountrySyncResult(
          selection: selection,
          sector: cached,
          pendingUpload: true,
        );
      }
    }

    var uploaded = pending == null;
    if (pending != null) {
      final queued =
          CountrySelection.fromJson(pending['selection']) ?? selection;
      uploaded = await _uploadSelection(queued);
      if (uploaded) {
        await _clearPending();
      } else {
        final attempts = ((pending['attempts'] as num?)?.toInt() ?? 0) + 1;
        // Backoff 1m, 2m, 4m ... capped 1h; next syncNow /
        // sign-in / country change retries after it.
        final delayMinutes = attempts >= 7 ? 60 : (1 << (attempts - 1));
        await _writePending(
          queued,
          attempts: attempts,
          nextRetryAt: _now().add(Duration(minutes: delayMinutes)),
        );
        return CountrySyncResult(
          selection: selection,
          sector: cached,
          pendingUpload: true,
        );
      }
    }

    final fresh = await _fetchSector(selection);
    return CountrySyncResult(
      selection: selection,
      sector: fresh ?? cached,
      pendingUpload: !uploaded,
    );
  }

  /// Fetch guidance without a pending upload (e.g. sign-in with
  /// an already-synced selection). Guest: cached only, no call.
  Future<CountrySectorGuidance?> refreshSector() async {
    final result = await syncPending(force: true);
    return result.sector;
  }

  // ---- RPC (publishable key http only) -----------------------------------

  Future<bool> _uploadSelection(CountrySelection selection) async {
    if (selection.code == null) return true; // unknown: no server row
    try {
      final res = await _post(
        Uri.parse('$_supabaseUrl/rest/v1/rpc/tunes_set_country'),
        _headers,
        jsonEncode({
          'p_country': selection.code,
          'p_source': selection.source.wire,
        }),
      ).timeout(const Duration(seconds: 10));
      return res.statusCode < 300;
    } catch (e) {
      log('tunes_set_country failed: $e', name: 'CountrySync');
      return false;
    }
  }

  Future<CountrySectorGuidance?> _fetchSector(
    CountrySelection selection,
  ) async {
    try {
      final res = await _post(
        Uri.parse('$_supabaseUrl/rest/v1/rpc/tunes_country_sector_for_me'),
        _headers,
        jsonEncode(<String, dynamic>{}),
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode >= 300) return null;
      final guidance = CountrySectorGuidance.fromRpcResponse(
        jsonDecode(res.body),
        fetchedAt: _now(),
      );
      if (guidance == null) return null;
      cachedSector = guidance;
      await _store.write(
          SettingKeys.countrySectorCache, jsonEncode(guidance.toJson()));
      return guidance;
    } catch (e) {
      log('tunes_country_sector_for_me failed: $e', name: 'CountrySync');
      return null; // fail-open: cached / guidance-free feed
    }
  }
}
