import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:Bloomee/services/db/dao/lyrics_dao.dart';
import 'package:Bloomee/services/db/dao/playlist_dao.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/dao/track_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/meta_resolver/cross_plugin_resolver.dart';
import 'package:Bloomee/services/not_interested_service.dart';
import 'package:Bloomee/services/plugin/plugin_service.dart';
import 'package:Bloomee/src/rust/api/plugin/models.dart';
import 'package:Bloomee/src/rust/api/plugin/plugin_info.dart';
import 'package:Bloomee/src/rust/api/plugin/types.dart';
import 'package:path_provider/path_provider.dart';

class SmartTrackReplacementCandidate {
  final Track track;
  final String pluginId;
  final String pluginName;
  final double confidence;

  /// Quality-gate identity vs the original (audit 2026-12-26):
  /// strong = proven same recording, suspect = same
  /// title+artist+version but duration unproven, distinct =
  /// different version/recording (remix/live/cover...). The
  /// feed quality gate treats distinct versions as different
  /// tracks; Smart Replace must not silently swap one in.
  final DuplicateMatch identity;

  /// Additional identity+version verification, computed
  /// independently of the [identity] label (owner decision
  /// 2026-12-26, "B"): exact normalized base title, exact
  /// normalized primary artist, and the same version tag set
  /// (see [SmartTrackReplacementService.hasExactIdentity]).
  /// A suspect candidate is auto-acceptable only when this
  /// holds; the suspect label alone is never sufficient.
  final bool exactIdentityVerified;

  const SmartTrackReplacementCandidate({
    required this.track,
    required this.pluginId,
    required this.pluginName,
    required this.confidence,
    this.identity = DuplicateMatch.suspect,
    this.exactIdentityVerified = false,
  });

  bool get differentVersion => identity == DuplicateMatch.distinct;

  /// Safe to play automatically, without asking. See
  /// [SmartTrackReplacementService.isAutoAcceptable].
  bool get autoAcceptable => SmartTrackReplacementService.isAutoAcceptable(
        confidence: confidence,
        identity: identity,
        exactIdentityVerified: exactIdentityVerified,
      );

  /// Strong enough to stop searching further plugins. See
  /// [SmartTrackReplacementService.isEarlyAcceptable].
  bool get earlyAcceptable => SmartTrackReplacementService.isEarlyAcceptable(
        confidence: confidence,
        identity: identity,
      );

  /// Safe to also write into the playlists automatically. See
  /// [SmartTrackReplacementService.isPersistable].
  bool get persistable => SmartTrackReplacementService.isPersistable(
        confidence: confidence,
        identity: identity,
      );
}

/// A replacement written to the library.
class TrackReplacement {
  final Track original;
  final Track replacement;

  /// Names of the playlists that changed.
  final List<String> playlists;

  /// Per-store identity-migration counts (decision C, 2026-12-26).
  /// Null only for replacements constructed outside
  /// [SmartTrackReplacementService.applyReplacement].
  final TrackIdentityMigrationResult? migration;

  const TrackReplacement({
    required this.original,
    required this.replacement,
    required this.playlists,
    this.migration,
  });
}

/// What one identity migration actually moved, store by store.
///
/// A store that failed (corrupt JSON, IO error, ...) is named in
/// [failures] and left untouched; every other store still migrated.
/// Counts are entries changed, not stores touched, so a zero means
/// "nothing of the old id was there", not "skipped".
class TrackIdentityMigrationResult {
  /// Playlists whose entries were rewritten, `_DOWNLOADS` and
  /// `recently_played` included; `_LOCAL_MUSIC` never counts here.
  final int playlistsChanged;
  final bool lyricsMoved;

  /// 1 when the old id's mood vote moved to the new id.
  final int moodVotesMoved;

  /// True when both ids had a vote: the new id's existing vote won
  /// and the old id's vote was dropped (never silently overwritten).
  final bool moodVoteConflictKeptExisting;

  final int visitEntriesUpdated;
  final int tasteEventsUpdated;

  /// Plays merged from the old id's taste count into the new id's
  /// (summed, so no listening history is lost in a merge).
  final int tastePlayCountMerged;
  final int tasteSuppressedUpdated;
  final int exposureEventsUpdated;

  /// Old -> new alias persisted for any store not rewritten here
  /// (sync/learning queues, hidden items, in-memory copies, ...).
  final bool aliasRecorded;

  /// Store labels that failed and were left untouched.
  final List<String> failures;

  const TrackIdentityMigrationResult({
    this.playlistsChanged = 0,
    this.lyricsMoved = false,
    this.moodVotesMoved = 0,
    this.moodVoteConflictKeptExisting = false,
    this.visitEntriesUpdated = 0,
    this.tasteEventsUpdated = 0,
    this.tastePlayCountMerged = 0,
    this.tasteSuppressedUpdated = 0,
    this.exposureEventsUpdated = 0,
    this.aliasRecorded = false,
    this.failures = const [],
  });

  bool get hasFailures => failures.isNotEmpty;

  String get summary => 'playlists=$playlistsChanged '
      'lyrics=${lyricsMoved ? 1 : 0} '
      'moodVotesMoved=$moodVotesMoved '
      'moodConflictKeptExisting=$moodVoteConflictKeptExisting '
      'visitEntries=$visitEntriesUpdated '
      'tasteEvents=$tasteEventsUpdated '
      'tastePlayCountMerged=$tastePlayCountMerged '
      'tasteSuppressed=$tasteSuppressedUpdated '
      'exposureEvents=$exposureEventsUpdated '
      'aliasRecorded=$aliasRecorded '
      'failures=${failures.isEmpty ? 'none' : failures.join(',')}';
}

/// Finds working copies of tracks whose source is gone, from the loaded
/// resolver plugins, and swaps them into the library.
///
/// Two ways in:
///  * [searchCandidates]: every plugin at once, loose threshold. The Smart
///    Replace dialog, where the user picks. Manual choice is unchanged by
///    the auto rules below: even a different version may be picked there,
///    where it is labelled as such.
///  * [findAutoReplacements]: playback fallback. Plugins in the user's
///    priority order, a time budget, a shared in-flight search and a small
///    cache. Auto acceptance is gated by identity+version verification
///    (owner decision 2026-12-26, "B"); a confidence score alone -- even
///    80%+ -- is never automatically safe. See [isAutoAcceptable],
///    [isEarlyAcceptable] and [isPersistable].
class SmartTrackReplacementService {
  /// Lowest score listed in the dialog.
  static const double listMinConfidence = 0.45;

  /// Lowest score that may be played automatically. Necessary, never
  /// sufficient: [isAutoAcceptable] also requires proven identity
  /// (strong), or suspect identity plus exact title+artist+version
  /// verification. A different song by the same artist scores about
  /// 0.42-0.50, a cover about 0.65-0.76; the same song under a
  /// noisier title stays above 0.85.
  static const double autoMinConfidence = 0.8;

  /// Lowest score at which the auto search may stop early -- and only
  /// for a strong-identity candidate ([isEarlyAcceptable]). A 92%+
  /// suspect (e.g. duration unknown) never stops the search: later
  /// plugins may still hold a proven copy.
  static const double earlyAcceptMinConfidence = 0.92;

  /// Lowest score for which an automatic replacement is also written to
  /// the playlists -- and only with strong identity ([isPersistable]).
  /// Duration unknown or mismatched is never strong, so it blocks
  /// auto-persist however high the score. An exact title and artist
  /// match scores at least 0.92.
  static const double persistMinConfidence = 0.9;

  /// Exact identity+version verification between two candidates:
  /// same normalized base title (official-video/lyrics/remaster/feat
  /// labels stripped, version labels kept out of the base), same
  /// normalized primary artist (featured-artist suffix ignored), and
  /// the same version tag set ([TrackCandidate.versionSignature] is
  /// the sorted descriptor set, so equality is set equality: plain
  /// vs remix, or remix vs live, never verifies). Empty title/artist
  /// never verifies. This is checked independently of the
  /// [DuplicateMatch] label, so a suspect candidate cannot ride on
  /// the label alone if that classification ever changes.
  static bool hasExactIdentity(TrackCandidate a, TrackCandidate b) =>
      a.baseTitle.isNotEmpty &&
      a.baseTitle == b.baseTitle &&
      a.artistKey.isNotEmpty &&
      a.artistKey == b.artistKey &&
      a.versionSignature == b.versionSignature;

  /// May this candidate be played automatically, without asking?
  ///
  ///  * Below [autoMinConfidence]: never, whatever the identity.
  ///  * Strong identity: yes -- proven same recording.
  ///  * Suspect identity: only with [exactIdentityVerified] (exact
  ///    normalized title+artist, same version tag set). The suspect
  ///    label alone is insufficient. Such a candidate may play, but
  ///    see [isEarlyAcceptable]/[isPersistable]: with duration
  ///    unknown/mismatched it neither stops the search nor is
  ///    written to the playlists.
  ///  * Distinct identity (different version/recording): never,
  ///    however high the score. Manual dialog pick only.
  static bool isAutoAcceptable({
    required double confidence,
    required DuplicateMatch identity,
    required bool exactIdentityVerified,
  }) {
    if (confidence < autoMinConfidence) return false;
    return switch (identity) {
      DuplicateMatch.strong => true,
      DuplicateMatch.suspect => exactIdentityVerified,
      DuplicateMatch.distinct => false,
    };
  }

  /// May the auto search stop at this candidate instead of trying
  /// later plugins? Only at [earlyAcceptMinConfidence] or above AND
  /// with strong identity. A suspect candidate at 92%+ (duration
  /// unknown/mismatched, identity unproven) never early-accepts.
  static bool isEarlyAcceptable({
    required double confidence,
    required DuplicateMatch identity,
  }) =>
      confidence >= earlyAcceptMinConfidence &&
      identity == DuplicateMatch.strong;

  /// May an automatic replacement also be written to the playlists?
  /// Only at [persistMinConfidence] or above AND with strong
  /// identity. Duration unknown/mismatched blocks auto-persist.
  static bool isPersistable({
    required double confidence,
    required DuplicateMatch identity,
  }) =>
      confidence >= persistMinConfidence &&
      identity == DuplicateMatch.strong;

  static const Duration _autoBudget = Duration(seconds: 15);
  static const int _autoQueries = 3;
  static const int _autoLimit = 3;
  static const int _cacheCapacity = 64;
  static const Duration _foundTtl = Duration(minutes: 30);
  static const Duration _notFoundTtl = Duration(minutes: 5);

  /// Playlists a replacement never rewrites. Only local music:
  /// a local file's identity is the file itself, so swapping it for
  /// a streamed copy would orphan the user's own library entry.
  ///
  /// `_DOWNLOADS` and `recently_played` ARE rewritten (decision C):
  /// the playlist record now points at the replacement. Honest
  /// limit: the downloaded file on disk is neither moved nor
  /// deleted, and the replacement is not thereby downloaded -- the
  /// old file stays where it was until the download manager or the
  /// user deals with it.
  static const Set<String> _skipPlaylists = {
    SettingKeys.localMusicPlaylist,
  };

  /// Settings key for the old -> new track-id alias map (JSON object,
  /// insertion-ordered, capped at [trackIdAliasCap]).
  ///
  /// There is no `SettingKeys.trackIdAliases` in HEAD yet (checked
  /// against the Step 6/7/8 staging copy of setting_keys.dart,
  /// 2026-12-26), so the key lives here until it is promoted there;
  /// the stored string must not change when that happens.
  static const String trackIdAliasesSettingKey = 'trackIdAliases';
  static const int trackIdAliasCap = 500;

  static const String tasteProfileFileName = 'taste_profile.json';
  static const String exposureHistoryFileName = 'exposure_history.json';

  // App-lifetime broadcast: screens showing a playlist listen to apply
  // replacements without reloading.
  static final StreamController<TrackReplacement> _applied =
      StreamController<TrackReplacement>.broadcast();
  static Stream<TrackReplacement> get applied => _applied.stream;

  final CrossPluginResolver _resolver;
  final CrossPluginResolver _autoResolver;
  final PluginService _pluginService;
  final PlaylistDAO _playlistDao;
  final SettingsDAO _settingsDao;
  final LyricsDAO _lyricsDao;

  /// Documents directory holding taste_profile.json /
  /// exposure_history.json. Injectable for tests.
  final Future<Directory> Function() _documentsDirectory;

  final LinkedHashMap<String, _CachedSearch> _cache = LinkedHashMap();
  final Map<String, Future<List<SmartTrackReplacementCandidate>>> _inFlight =
      {};

  String? _pluginsKey;
  List<PluginInfo> _plugins = const [];

  SmartTrackReplacementService({
    required PluginService pluginService,
    required PlaylistDAO playlistDao,
    required SettingsDAO settingsDao,
    required LyricsDAO lyricsDao,
    Future<Directory> Function()? documentsDirectory,
  })  : _resolver = CrossPluginResolver(pluginService: pluginService),
        _autoResolver = CrossPluginResolver(
          pluginService: pluginService,
          pluginTimeout: const Duration(seconds: 8),
        ),
        _pluginService = pluginService,
        _playlistDao = playlistDao,
        _settingsDao = settingsDao,
        _lyricsDao = lyricsDao,
        _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory;

  factory SmartTrackReplacementService.create(PluginService pluginService) {
    final trackDao = TrackDAO(DBProvider.db);
    return SmartTrackReplacementService(
      pluginService: pluginService,
      playlistDao: PlaylistDAO(DBProvider.db, trackDao),
      settingsDao: SettingsDAO(DBProvider.db),
      lyricsDao: LyricsDAO(DBProvider.db),
    );
  }

  // ── Search ───────────────────────────────────────────────────────────────

  /// Candidates for the Smart Replace dialog, best first.
  Future<List<SmartTrackReplacementCandidate>> searchCandidates(
    Track original, {
    int limit = 8,
  }) async {
    if (isLocalMediaId(original.id)) return const [];
    final plugins = await _resolverPlugins();
    if (plugins.isEmpty) return const [];

    final scored = await _resolver.resolveTrack(
      target: TrackMatchTarget.fromTrack(original),
      pluginIds: [for (final p in plugins) p.manifest.id],
      minConfidence: listMinConfidence,
      excludeTrackIds: {original.id},
      limit: limit,
    );
    return _withNames(scored, plugins, original);
  }

  /// Replacements safe to play without asking, best first; empty if none.
  /// Never throws.
  Future<List<SmartTrackReplacementCandidate>> findAutoReplacements(
    Track original,
  ) {
    if (isLocalMediaId(original.id)) return Future.value(const []);

    final cached = _cache.remove(original.id);
    if (cached != null && DateTime.now().isBefore(cached.expires)) {
      _cache[original.id] = cached; // most recently used goes last
      return Future.value(cached.candidates);
    }

    return _inFlight[original.id] ??=
        _searchAuto(original).whenComplete(() => _inFlight.remove(original.id));
  }

  /// Drops the cached result for [trackId], e.g. after none of its
  /// replacements could be played.
  void forget(String trackId) => _cache.remove(trackId);

  Future<List<SmartTrackReplacementCandidate>> _searchAuto(
    Track original,
  ) async {
    var found = const <SmartTrackReplacementCandidate>[];
    try {
      final plugins = await _resolverPlugins();
      if (plugins.isNotEmpty) {
        final target = TrackMatchTarget.fromTrack(original);
        final queries = _autoResolver
            .buildTrackQueries(target)
            .take(_autoQueries)
            .toList(growable: false);
        // The resolver's own early accept is score-only: it would
        // stop at the first 92%+ text match even if that candidate
        // is only suspect (duration unknown, identity unproven),
        // before later plugins could offer a proven copy. It is
        // therefore disabled (double.infinity can never be met) and
        // the stop decision is made here, per plugin, on identity:
        // the search continues plugin by plugin until a candidate
        // is early-acceptable (92%+ AND strong identity, see
        // isEarlyAcceptable) or the plugins/budget run out. Within
        // one plugin all queries still run; the resolver cannot
        // judge identity mid-plugin.
        final deadline = DateTime.now().add(_autoBudget);
        final byTrackId = <String, SmartTrackReplacementCandidate>{};
        for (final plugin in plugins) {
          final remaining = deadline.difference(DateTime.now());
          if (remaining <= Duration.zero) break;
          final scored = await _autoResolver
              .resolveTrack(
                target: target,
                pluginIds: [plugin.manifest.id],
                sequential: true,
                minConfidence: autoMinConfidence,
                earlyAcceptThreshold: double.infinity,
                excludeTrackIds: {original.id},
                limit: _autoLimit,
                queries: queries,
              )
              .timeout(remaining, onTimeout: () => const []);
          var stop = false;
          for (final candidate in _withNames(scored, plugins, original)) {
            // Auto-play never swaps in an unverified candidate
            // without asking, however high the text score: distinct
            // versions are out, and suspect identity needs exact
            // title+artist+version verification (isAutoAcceptable).
            if (!candidate.autoAcceptable) continue;
            final existing = byTrackId[candidate.track.id];
            if (existing == null ||
                candidate.confidence > existing.confidence) {
              byTrackId[candidate.track.id] = candidate;
            }
            if (candidate.earlyAcceptable) stop = true;
          }
          if (stop) break;
        }
        // Proven copies first (they may also persist), then score:
        // a suspect copy must not shadow a strong one just because
        // its text score is higher.
        found = byTrackId.values.toList()
          ..sort((a, b) {
            final aStrong = a.identity == DuplicateMatch.strong;
            final bStrong = b.identity == DuplicateMatch.strong;
            if (aStrong != bStrong) return aStrong ? -1 : 1;
            return b.confidence.compareTo(a.confidence);
          });
        if (found.length > _autoLimit) {
          found = found.sublist(0, _autoLimit);
        }
      }
    } catch (e) {
      log('Auto replacement search failed for ${original.id}: $e',
          name: 'SmartTrackReplacementService');
    }

    _cache[original.id] = _CachedSearch(
      found,
      DateTime.now().add(found.isEmpty ? _notFoundTtl : _foundTtl),
    );
    while (_cache.length > _cacheCapacity) {
      _cache.remove(_cache.keys.first);
    }
    return found;
  }

  static TrackCandidate _identityOf(Track t) => TrackCandidate(
        trackId: t.id,
        title: t.title,
        primaryArtist: t.artists.isNotEmpty ? t.artists.first.name : '',
        duration: t.durationMs == null
            ? null
            : Duration(milliseconds: t.durationMs!.toInt()),
      );

  List<SmartTrackReplacementCandidate> _withNames(
    List<ScoredTrackCandidate> scored,
    List<PluginInfo> plugins,
    Track original,
  ) {
    final names = {for (final p in plugins) p.manifest.id: p.name};
    final origin = _identityOf(original);
    return [
      for (final c in scored)
        () {
          final candidateIdentity = _identityOf(c.track);
          return SmartTrackReplacementCandidate(
            track: c.track,
            pluginId: c.pluginId,
            pluginName: names[c.pluginId] ?? c.pluginId,
            confidence: c.confidence,
            identity: duplicateMatch(origin, candidateIdentity),
            exactIdentityVerified:
                hasExactIdentity(origin, candidateIdentity),
          );
        }(),
    ];
  }

  // ── Apply ────────────────────────────────────────────────────────────────

  /// Replaces [original] with [replacement] everywhere the old
  /// track's identity lives (decision C, 2026-12-26):
  ///
  ///  * every playlist except `_LOCAL_MUSIC` -- `_DOWNLOADS` and
  ///    `recently_played` entries included (positions kept, one
  ///    transaction; the downloaded file itself is not moved);
  ///  * lyrics;
  ///  * mood votes and visit history (settings JSON);
  ///  * taste_profile.json and exposure_history.json in the
  ///    documents directory (atomic rewrite, previous file kept
  ///    as `.bak`; a corrupt file is left exactly as found);
  ///  * an old -> new alias in settings, for any store not
  ///    rewritten above.
  ///
  /// No store's failure blocks the others: each is isolated, logged
  /// and named in [TrackIdentityMigrationResult.failures]. The one
  /// exception is the playlist transaction itself -- if it fails,
  /// the remaining stores still migrate and the counts are logged,
  /// then the original error is rethrown so callers do not report
  /// a playlist swap that never happened.
  Future<TrackReplacement> applyReplacement({
    required Track original,
    required Track replacement,
  }) async {
    // A manual pick may still choose a different version --
    // that is the user's call in the dialog, where it is now
    // labelled. This method only records the swap; the auto
    // path reaches here only through the identity gates
    // (see _searchAuto/isAutoAcceptable and the persist gate
    // in the player).
    forget(original.id);
    final oldId = original.id;
    final newId = replacement.id;
    final failures = <String>[];

    var playlists = const <String>[];
    Object? playlistError;
    StackTrace? playlistStack;
    try {
      final result = await _playlistDao.replaceTrackInPlaylists(
        oldId,
        replacement,
        skipPlaylists: _skipPlaylists,
      );
      playlists = result.playlists;
    } catch (e, st) {
      playlistError = e;
      playlistStack = st;
      failures.add('playlists');
      log('Failed to replace $oldId in playlists: $e',
          name: 'SmartTrackReplacementService');
    }

    var lyricsMoved = false;
    if (oldId != newId) {
      try {
        await _lyricsDao.updateMediaId(oldId, newId);
        lyricsMoved = true;
      } catch (e) {
        failures.add('lyrics');
        log('Failed to move lyrics to $newId: $e',
            name: 'SmartTrackReplacementService');
      }
    }

    final mood = await _guard(
      'moodVotes',
      failures,
      () => _migrateMoodVotes(oldId, newId),
      (moved: 0, conflictKeptExisting: false),
    );
    final visitEntries = await _guard(
      'visitHistory',
      failures,
      () => _migrateVisitHistory(original, replacement),
      0,
    );
    final taste = await _guard(
      'tasteProfile',
      failures,
      () => _migrateTasteProfile(oldId, newId),
      (
        events: 0,
        playCountMerged: 0,
        countsKeyMerged: false,
        suppressed: 0,
        warnings: const <String>[]
      ),
    );
    for (final warning in taste.warnings) {
      failures.add('tasteProfile: $warning');
      log('Taste profile partially migrated for $oldId -> $newId: $warning',
          name: 'SmartTrackReplacementService');
    }
    final exposureEvents = await _guard(
      'exposureHistory',
      failures,
      () => _migrateExposureHistory(oldId, newId),
      0,
    );
    // Not-Interested hidden items: video-scope keys and stored
    // trackIds follow the replacement (previously only the alias
    // was recorded and nothing resolved it, so the hide silently
    // stopped applying to the replacement). In-memory taste
    // suppression moves too, or the next profile.save() would
    // overwrite the file migration above with the old id.
    await _guard(
      'hiddenItems',
      failures,
      () => NotInterestedService.migrateTrackId(oldId, newId),
      0,
    );
    if (oldId != newId &&
        FeedEngine.instance.profile.suppressed.remove(oldId)) {
      FeedEngine.instance.profile.suppressed.add(newId);
    }
    // Last, and unconditional: whatever above failed or was never
    // rewritten (queues, caches, in-memory copies) can still be
    // resolved through the alias.
    final aliasRecorded = await _guard(
      'trackIdAliases',
      failures,
      () => _recordAlias(oldId, newId),
      false,
    );

    final migration = TrackIdentityMigrationResult(
      playlistsChanged: playlists.length,
      lyricsMoved: lyricsMoved,
      moodVotesMoved: mood.moved,
      moodVoteConflictKeptExisting: mood.conflictKeptExisting,
      visitEntriesUpdated: visitEntries,
      tasteEventsUpdated: taste.events,
      tastePlayCountMerged: taste.playCountMerged,
      tasteSuppressedUpdated: taste.suppressed,
      exposureEventsUpdated: exposureEvents,
      aliasRecorded: aliasRecorded,
      failures: List.unmodifiable(failures),
    );
    log('Identity migration $oldId -> $newId: ${migration.summary}',
        name: 'SmartTrackReplacementService');

    if (playlistError != null) {
      Error.throwWithStackTrace(playlistError, playlistStack!);
    }

    final applied = TrackReplacement(
      original: original,
      replacement: replacement,
      playlists: playlists,
      migration: migration,
    );
    _applied.add(applied);
    log(
        'Replaced $oldId with $newId in '
        '${playlists.length} playlist(s)',
        name: 'SmartTrackReplacementService');
    return applied;
  }

  /// Runs one store's migration in isolation: a failure is logged,
  /// named in [failures], and [fallback] (zero counts) returned so
  /// the remaining stores still migrate.
  Future<T> _guard<T>(
    String store,
    List<String> failures,
    Future<T> Function() migrate,
    T fallback,
  ) async {
    try {
      return await migrate();
    } catch (e) {
      failures.add(store);
      log('Identity migration failed for $store, left untouched: $e',
          name: 'SmartTrackReplacementService');
      return fallback;
    }
  }

  /// Mood votes: settings JSON map songId -> mood name. The old
  /// id's vote moves to the new id unless the new id already has
  /// one, which is kept (see [migrateMoodVotesMap]).
  Future<({int moved, bool conflictKeptExisting})> _migrateMoodVotes(
    String oldId,
    String newId,
  ) async {
    const none = (moved: 0, conflictKeptExisting: false);
    if (oldId == newId) return none;
    final raw = await _settingsDao.getSettingStr(SettingKeys.moodVotes);
    if (raw == null || raw.isEmpty) return none;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException(
          'moodVotes is not a JSON object; left untouched');
    }
    final votes = decoded.map((k, v) => MapEntry('$k', v));
    final outcome = migrateMoodVotesMap(votes, oldId, newId);
    if (outcome.moved > 0 || outcome.conflictKeptExisting) {
      await _settingsDao.putSettingStr(
          SettingKeys.moodVotes, jsonEncode(votes));
    }
    return outcome;
  }

  /// Visit history: settings JSON list of {id, title, artist,
  /// source, at}. Entries for the old id take the replacement's
  /// id, title and artist; source/time and unknown fields stay.
  Future<int> _migrateVisitHistory(
    Track original,
    Track replacement,
  ) async {
    if (original.id == replacement.id) return 0;
    final raw = await _settingsDao.getSettingStr(SettingKeys.visitHistory);
    if (raw == null || raw.isEmpty) return 0;
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException(
          'visitHistory is not a JSON list; left untouched');
    }
    final entries = List<dynamic>.from(decoded);
    final updated = migrateVisitHistoryEntries(
      entries,
      oldId: original.id,
      newId: replacement.id,
      newTitle: replacement.title,
      newArtist: replacement.artists.isNotEmpty
          ? replacement.artists.first.name
          : '',
    );
    if (updated > 0) {
      await _settingsDao.putSettingStr(
          SettingKeys.visitHistory, jsonEncode(entries));
    }
    return updated;
  }

  /// taste_profile.json: signal events, play counts (merged by
  /// sum) and the suppressed set. See [migrateTasteProfileMap].
  Future<
      ({
        int events,
        int playCountMerged,
        bool countsKeyMerged,
        int suppressed,
        List<String> warnings
      })> _migrateTasteProfile(String oldId, String newId) async {
    var outcome = (
      events: 0,
      playCountMerged: 0,
      countsKeyMerged: false,
      suppressed: 0,
      warnings: const <String>[]
    );
    if (oldId == newId) return outcome;
    final dir = await _documentsDirectory();
    await rewriteJsonFileAtomically(
      File('${dir.path}/$tasteProfileFileName'),
      (root) {
        outcome = migrateTasteProfileMap(root, oldId, newId);
        return outcome.events > 0 ||
            outcome.countsKeyMerged ||
            outcome.suppressed > 0;
      },
    );
    return outcome;
  }

  /// exposure_history.json: exposure events. See
  /// [migrateExposureHistoryMap].
  Future<int> _migrateExposureHistory(String oldId, String newId) async {
    if (oldId == newId) return 0;
    var updated = 0;
    final dir = await _documentsDirectory();
    await rewriteJsonFileAtomically(
      File('${dir.path}/$exposureHistoryFileName'),
      (root) {
        updated = migrateExposureHistoryMap(root, oldId, newId);
        return updated > 0;
      },
    );
    return updated;
  }

  /// Records old -> new in the capped alias map. A corrupt stored
  /// map is left untouched (and reported as a failure by the
  /// caller) rather than overwritten.
  Future<bool> _recordAlias(String oldId, String newId) async {
    if (oldId == newId || oldId.isEmpty || newId.isEmpty) return false;
    final raw =
        await _settingsDao.getSettingStr(trackIdAliasesSettingKey);
    final aliases = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException(
            'trackIdAliases is not a JSON object; left untouched');
      }
      decoded.forEach((k, v) => aliases['$k'] = v);
    }
    recordTrackIdAliasMap(aliases, oldId, newId, cap: trackIdAliasCap);
    await _settingsDao.putSettingStr(
        trackIdAliasesSettingKey, jsonEncode(aliases));
    return true;
  }

  // ── Plugins ──────────────────────────────────────────────────────────────

  /// Loaded resolver plugins in the user's priority order. Rebuilt only
  /// when the loaded set or the priority setting changes.
  Future<List<PluginInfo>> _resolverPlugins() async {
    final loaded = _pluginService.getLoadedPlugins();
    if (loaded.isEmpty) return const [];
    final priorityRaw = await _settingsDao.getSettingStr(
          SettingKeys.resolverPriority,
          defaultValue: '[]',
        ) ??
        '[]';
    final key = '${([...loaded]..sort()).join(',')}|$priorityRaw';
    if (key == _pluginsKey) return _plugins;

    var priority = const <String>[];
    try {
      priority = (jsonDecode(priorityRaw) as List).cast<String>();
    } catch (e) {
      log('Failed to decode resolver priority: $e',
          name: 'SmartTrackReplacementService');
    }
    int rank(PluginInfo p) {
      final i = priority.indexOf(p.manifest.id);
      return i == -1 ? priority.length : i;
    }

    final loadedIds = loaded.toSet();
    final resolvers = (await _pluginService.getAvailablePlugins())
        .where((p) =>
            p.pluginType == PluginType.contentResolver &&
            loadedIds.contains(p.manifest.id))
        .toList()
      ..sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : a.name.compareTo(b.name);
      });

    _pluginsKey = key;
    return _plugins = List.unmodifiable(resolvers);
  }
}

// ── Identity migration: pure transforms ──────────────────────────────────
//
// Each function mutates the decoded JSON structure in place and
// reports what changed. None of them throws on an unexpected
// section shape: that section is left exactly as found and, where
// the caller needs to know, named in a warning. Corrupt JSON never
// reaches these functions -- decoding happens first and a decode
// failure leaves the stored value untouched.

/// Mood votes map (songId -> mood name): move [oldId]'s vote to
/// [newId]. If [newId] already has a vote it is kept and the old
/// vote dropped -- a vote cast on the replacement itself is newer
/// information than one inherited from the dead source.
({int moved, bool conflictKeptExisting}) migrateMoodVotesMap(
  Map<String, dynamic> votes,
  String oldId,
  String newId,
) {
  if (oldId == newId || !votes.containsKey(oldId)) {
    return (moved: 0, conflictKeptExisting: false);
  }
  final oldVote = votes.remove(oldId);
  if (votes.containsKey(newId)) {
    return (moved: 0, conflictKeptExisting: true);
  }
  votes[newId] = oldVote;
  return (moved: 1, conflictKeptExisting: false);
}

/// Visit-history entries ({id, title, artist, source, at, ...}):
/// entries for [oldId] take the replacement's id/title/artist so
/// history opens the working copy under its real name. Every other
/// field, entry and their order are preserved. Returns entries
/// updated.
int migrateVisitHistoryEntries(
  List<dynamic> entries, {
  required String oldId,
  required String newId,
  required String newTitle,
  required String newArtist,
}) {
  if (oldId == newId) return 0;
  var updated = 0;
  for (final entry in entries) {
    if (entry is Map && entry['id'] == oldId) {
      entry['id'] = newId;
      entry['title'] = newTitle;
      entry['artist'] = newArtist;
      updated++;
    }
  }
  return updated;
}

/// taste_profile.json root: signal `events` (each {id, ...}),
/// play `counts` (trackId -> plays, merged by sum so neither
/// side's listening history is lost) and the `suppressed` id list
/// (replaced, de-duplicated). A section with an unexpected shape
/// is left untouched and named in `warnings`; the other sections
/// still migrate.
({
  int events,
  int playCountMerged,
  bool countsKeyMerged,
  int suppressed,
  List<String> warnings
}) migrateTasteProfileMap(
  Map<String, dynamic> root,
  String oldId,
  String newId,
) {
  var events = 0;
  var playCountMerged = 0;
  var countsKeyMerged = false;
  var suppressed = 0;
  final warnings = <String>[];
  if (oldId == newId) {
    return (
      events: 0,
      playCountMerged: 0,
      countsKeyMerged: false,
      suppressed: 0,
      warnings: warnings
    );
  }

  final rawEvents = root['events'];
  if (rawEvents is List) {
    for (final event in rawEvents) {
      if (event is Map && event['id'] == oldId) {
        event['id'] = newId;
        events++;
      }
    }
  } else if (rawEvents != null) {
    warnings.add('events section not a list, left untouched');
  }

  final rawCounts = root['counts'];
  if (rawCounts is Map) {
    if (rawCounts.containsKey(oldId)) {
      final oldCount = rawCounts[oldId];
      final newCount = rawCounts[newId];
      if (oldCount is num && (newCount == null || newCount is num)) {
        rawCounts.remove(oldId);
        rawCounts[newId] = (newCount as num? ?? 0) + oldCount;
        playCountMerged = oldCount.toInt();
        countsKeyMerged = true;
      } else {
        warnings.add('counts for old/new id not numeric, left untouched');
      }
    }
  } else if (rawCounts != null) {
    warnings.add('counts section not an object, left untouched');
  }

  final rawSuppressed = root['suppressed'];
  if (rawSuppressed is List) {
    if (rawSuppressed.contains(oldId)) {
      final seen = <dynamic>{};
      final deduped = <dynamic>[];
      for (final id in rawSuppressed) {
        final mapped = id == oldId ? newId : id;
        if (id == oldId) suppressed++;
        if (seen.add(mapped)) deduped.add(mapped);
      }
      root['suppressed'] = deduped;
    }
  } else if (rawSuppressed != null) {
    warnings.add('suppressed section not a list, left untouched');
  }

  return (
    events: events,
    playCountMerged: playCountMerged,
    countsKeyMerged: countsKeyMerged,
    suppressed: suppressed,
    warnings: warnings
  );
}

/// exposure_history.json root: `events`, each carrying the track
/// id under `id` (current schema) or `trackId` (older/foreign
/// writers). Both keys are honoured; an entry counts once.
/// Returns entries updated.
int migrateExposureHistoryMap(
  Map<String, dynamic> root,
  String oldId,
  String newId,
) {
  if (oldId == newId) return 0;
  final rawEvents = root['events'];
  if (rawEvents is! List) return 0;
  var updated = 0;
  for (final event in rawEvents) {
    if (event is! Map) continue;
    var changed = false;
    if (event['id'] == oldId) {
      event['id'] = newId;
      changed = true;
    }
    if (event['trackId'] == oldId) {
      event['trackId'] = newId;
      changed = true;
    }
    if (changed) updated++;
  }
  return updated;
}

/// Alias map (oldId -> newId, insertion-ordered): records
/// [oldId] -> [newId] as the most recent entry, repoints any
/// earlier alias that targeted [oldId] straight at [newId] (no
/// chains to chase), drops a stale [newId] -> ... entry so no
/// cycle can form, and evicts oldest-first beyond [cap].
/// Returns entries evicted.
int recordTrackIdAliasMap(
  Map<String, dynamic> aliases,
  String oldId,
  String newId, {
  required int cap,
}) {
  if (oldId == newId || oldId.isEmpty || newId.isEmpty || cap < 1) {
    return 0;
  }
  for (final key in aliases.keys.toList()) {
    if (aliases[key] == oldId && key != oldId) {
      aliases[key] = newId;
    }
  }
  aliases.remove(newId);
  aliases.remove(oldId); // re-inserted last: most recent
  aliases[oldId] = newId;
  var evicted = 0;
  while (aliases.length > cap) {
    aliases.remove(aliases.keys.first);
    evicted++;
  }
  return evicted;
}

/// Rewrites a JSON-object file through [apply] without ever
/// risking the original:
///
///  * missing file: nothing to migrate, returns false;
///  * corrupt file (undecodable, or not a JSON object): throws
///    [FormatException] and the file is left byte-for-byte
///    untouched -- recovery/quarantine belongs to the owning
///    store, not to a replacement;
///  * [apply] reports no change: file (and its `.bak`) untouched;
///  * changed: the new content is written to a sibling temp file,
///    re-decoded as a sanity check, the previous file copied to
///    `<name>.bak`, then the temp renamed over the original. A
///    crash anywhere before the rename leaves the original (and
///    the backup) intact.
///
/// The temp name is deliberately not `<name>.tmp`: taste_profile's
/// own save/load uses that name and promotes a leftover temp, so
/// sharing it could activate a half-migrated profile.
Future<bool> rewriteJsonFileAtomically(
  File file,
  bool Function(Map<String, dynamic> root) apply,
) async {
  if (!await file.exists()) return false;
  final Object? decoded;
  try {
    decoded = jsonDecode(await file.readAsString());
  } on FormatException catch (e) {
    throw FormatException(
        '${file.path} is corrupt (${e.message}); left untouched');
  }
  if (decoded is! Map<String, dynamic>) {
    throw FormatException(
        '${file.path} is not a JSON object; left untouched');
  }
  if (!apply(decoded)) return false;

  final tmp = File('${file.path}.smart-replace.tmp');
  await tmp.writeAsString(jsonEncode(decoded), flush: true);
  final check = jsonDecode(await tmp.readAsString());
  if (check is! Map<String, dynamic>) {
    await tmp.delete().catchError((_) => tmp);
    throw FormatException(
        'rewritten ${file.path} failed validation; original kept');
  }
  await file.copy('${file.path}.bak');
  await tmp.rename(file.path);
  return true;
}

class _CachedSearch {
  final List<SmartTrackReplacementCandidate> candidates;
  final DateTime expires;

  const _CachedSearch(this.candidates, this.expires);
}
