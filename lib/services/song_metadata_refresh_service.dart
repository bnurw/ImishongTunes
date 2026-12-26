import 'package:Bloomee/core/di/service_locator.dart';
import 'package:Bloomee/core/models/exported.dart';
import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:Bloomee/services/bloomee_player.dart';
import 'package:Bloomee/services/db/dao/track_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/src/rust/api/plugin/commands.dart';
import 'package:Bloomee/src/rust/api/plugin/types.dart';

enum SongMetadataRefreshStatus {
  success,

  /// The plugin answered with a different track id, an empty
  /// title/artist, or a duration that cannot be the same recording.
  /// Nothing was written: changing identity is Smart Replace's job
  /// (it migrates taste/mood/exposure/downloads), never a silent
  /// metadata overwrite.
  identityMismatch,
  invalidMediaId,
  pluginUnavailable,
  failed,
}

class SongMetadataRefreshResult {
  final SongMetadataRefreshStatus status;
  final Track? track;

  const SongMetadataRefreshResult({required this.status, this.track});

  bool get isSuccess => status == SongMetadataRefreshStatus.success;
}

/// Pure identity gate, unit-testable without plugins/DB.
/// Returns null when [refreshed] may replace [original]'s metadata,
/// otherwise the rejection status.
SongMetadataRefreshStatus? metadataIdentityRejection(
  Track original,
  Track refreshed,
) {
  if (refreshed.id != original.id) {
    return SongMetadataRefreshStatus.identityMismatch;
  }
  if (refreshed.title.trim().isEmpty ||
      refreshed.artists.every((a) => a.name.trim().isEmpty)) {
    return SongMetadataRefreshStatus.identityMismatch;
  }
  // Wrong-title partial guard (Nur review 2026-12-26): same id but
  // BOTH title and artist share no word with the original means the
  // plugin almost certainly returned a different song. Either one
  // matching still passes — fixing a garbled title OR a wrong
  // artist is exactly what metadata refresh is for.
  if (!_sharesWord(original.title, refreshed.title) &&
      !_sharesWord(
        original.artists.map((a) => a.name).join(' '),
        refreshed.artists.map((a) => a.name).join(' '),
      )) {
    return SongMetadataRefreshStatus.identityMismatch;
  }
  final oldMs = original.durationMs?.toInt();
  final newMs = refreshed.durationMs?.toInt();
  if (oldMs != null && oldMs > 0 && newMs != null && newMs > 0) {
    final diff = (newMs - oldMs).abs();
    // Allowed wobble: 10% of duration, clamped to [3s, 30s].
    // Plain "diff > 10s AND diff > 10%" (= max(10s, 10%)) was too
    // loose for short songs: a 30s track could grow 9s (+30%, a
    // different version) and pass. Plain OR would be too strict
    // for long songs (15s on 10min is metadata wobble). Clamp
    // keeps both ends sane; boundary tests cover short/long.
    final allowed = (oldMs ~/ 10).clamp(3000, 30000);
    if (diff > allowed) {
      return SongMetadataRefreshStatus.identityMismatch;
    }
  }
  return null;
}

bool _sharesWord(String a, String b) {
  Set<String> words(String s) => s
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((w) => w.length > 1)
      .toSet();
  final wa = words(a);
  if (wa.isEmpty) return true; // nothing to compare, no proof
  return wa.intersection(words(b)).isNotEmpty;
}

class SongMetadataRefreshService {
  SongMetadataRefreshService._();

  /// One refresh per track at a time; a second tap joins nothing
  /// and writes nothing.
  static final Set<String> _inFlight = {};

  static Future<SongMetadataRefreshResult> refreshTrack(
    Track track, {
    BloomeeMusicPlayer? player,
  }) async {
    final parts = tryParseMediaId(track.id);
    if (parts == null) {
      return const SongMetadataRefreshResult(
        status: SongMetadataRefreshStatus.invalidMediaId,
      );
    }
    if (!_inFlight.add(track.id)) {
      return const SongMetadataRefreshResult(
        status: SongMetadataRefreshStatus.failed,
      );
    }
    try {
      final pluginService = ServiceLocator.pluginService;
      if (!pluginService.isInitialized) {
        return const SongMetadataRefreshResult(
          status: SongMetadataRefreshStatus.pluginUnavailable,
        );
      }

      final isLoaded = await pluginService.isPluginLoaded(
        pluginId: parts.pluginId,
        pluginType: PluginType.contentResolver,
      );
      if (!isLoaded) {
        return const SongMetadataRefreshResult(
          status: SongMetadataRefreshStatus.pluginUnavailable,
        );
      }

      final response = await pluginService
          .execute(
            pluginId: parts.pluginId,
            request: PluginRequest.contentResolver(
              ContentResolverCommand.getTrackDetails(id: parts.localId),
            ),
          )
          .timeout(const Duration(seconds: 15));

      if (response is! PluginResponse_TrackDetails) {
        return const SongMetadataRefreshResult(
          status: SongMetadataRefreshStatus.failed,
        );
      }

      final refreshedTrack = response.field0;
      final rejection = metadataIdentityRejection(track, refreshedTrack);
      if (rejection != null) {
        return SongMetadataRefreshResult(status: rejection);
      }

      await TrackDAO(DBProvider.db).upsertTrack(refreshedTrack);

      if (player != null) {
        await player.replaceTrackInQueue(refreshedTrack, original: track);
      }

      return SongMetadataRefreshResult(
        status: SongMetadataRefreshStatus.success,
        track: refreshedTrack,
      );
    } catch (_) {
      return const SongMetadataRefreshResult(
        status: SongMetadataRefreshStatus.failed,
      );
    } finally {
      _inFlight.remove(track.id);
    }
  }
}
