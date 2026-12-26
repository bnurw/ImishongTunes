import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Disk cache dedicated to announcement/news images (Nur, 2026-12-26):
/// download once, then serve from disk — the image must not be fetched
/// from the server again on every open (egress), and a failed load must
/// be fixed by a bounded retry, never by repeated downloads.
///
/// The default cache manager revalidates after ~30 days; announcements
/// are short-lived and their image URL is immutable per announcement,
/// so a 365-day stale period means: one download, ever, per image.
/// Capped at 30 objects so old announcement banners cannot grow the
/// cache without bound.
class AnnouncementImageCache extends CacheManager {
  static const key = 'announcementImages';
  static const stalePeriod = Duration(days: 365);
  static const maxObjects = 30;

  static final AnnouncementImageCache instance = AnnouncementImageCache._();

  AnnouncementImageCache._()
      : super(Config(
          key,
          stalePeriod: stalePeriod,
          maxNrOfCacheObjects: maxObjects,
        ));

  /// Bounded retry schedule, used ONLY after a load failure.
  /// Attempt 0 is the first load; retries wait 2s, then 10s, then 30s,
  /// then stop for the rest of the session and show the placeholder.
  /// A successful (or cached) load never schedules anything.
  static const retryDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  static bool shouldRetry(int failedAttempts) =>
      failedAttempts >= 1 && failedAttempts <= retryDelays.length;

  static Duration? retryDelay(int failedAttempts) =>
      shouldRetry(failedAttempts) ? retryDelays[failedAttempts - 1] : null;
}
