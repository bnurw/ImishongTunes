import 'package:Bloomee/services/announcement_image_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AnnouncementImageCache retry policy', () {
    test('pass: no retry before any failure', () {
      expect(AnnouncementImageCache.shouldRetry(0), isFalse);
      expect(AnnouncementImageCache.retryDelay(0), isNull);
    });

    test('pass: backoff 2s, 10s, 30s on failures', () {
      expect(AnnouncementImageCache.retryDelay(1),
          const Duration(seconds: 2));
      expect(AnnouncementImageCache.retryDelay(2),
          const Duration(seconds: 10));
      expect(AnnouncementImageCache.retryDelay(3),
          const Duration(seconds: 30));
    });

    test('fail-safe: retries stop after the schedule (no loop)', () {
      expect(AnnouncementImageCache.shouldRetry(4), isFalse);
      expect(AnnouncementImageCache.retryDelay(4), isNull);
      expect(AnnouncementImageCache.retryDelay(100), isNull);
    });

    test('pass: cache is download-once (365d stale, capped objects)', () {
      expect(AnnouncementImageCache.stalePeriod,
          const Duration(days: 365));
      expect(AnnouncementImageCache.maxObjects, 30);
    });
  });
}
