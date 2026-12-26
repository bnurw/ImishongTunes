import 'package:Bloomee/services/announcement_delivery.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final published = DateTime.utc(2026, 12, 26, 12);
  ServerAnnouncement item({bool urgent = false, DateTime? createdAt}) =>
      ServerAnnouncement(
        id: 'a1',
        title: 'Update',
        urgent: urgent,
        createdAt: createdAt ?? published,
      );

  group('isAnnouncementDeliverable', () {
    test('new user sees What\'s New immediately on install', () {
      final install = DateTime.utc(2026, 12, 27, 9);
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: install,
          lastReconnectAt: null,
        ),
        isTrue,
      );
    });

    test('regular post-install announcement held until reconnect', () {
      final install = DateTime.utc(2026, 12, 1);
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: published.add(const Duration(hours: 1)),
          lastReconnectAt: null,
        ),
        isFalse,
      );
    });

    test('offline then online after publication: delivered', () {
      final install = DateTime.utc(2026, 12, 1);
      final reconnect = published.add(const Duration(hours: 5));
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: reconnect,
          lastReconnectAt: reconnect,
        ),
        isTrue,
      );
    });

    test('reconnect before publication does not deliver early', () {
      final install = DateTime.utc(2026, 12, 1);
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: published.add(const Duration(hours: 1)),
          lastReconnectAt: published.subtract(const Duration(hours: 2)),
        ),
        isFalse,
      );
    });

    test('fallback delivers if device never goes offline', () {
      final install = DateTime.utc(2026, 12, 1);
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: published.add(const Duration(hours: 48)),
          lastReconnectAt: null,
        ),
        isTrue,
      );
    });

    test('urgent bypasses the gate', () {
      final install = DateTime.utc(2026, 12, 1);
      expect(
        isAnnouncementDeliverable(
          announcement: item(urgent: true),
          firstSeenAt: install,
          now: published,
          lastReconnectAt: null,
        ),
        isTrue,
      );
    });

    test('server can disable reconnect requirement', () {
      final install = DateTime.utc(2026, 12, 1);
      const policy = AnnouncementDeliveryPolicy(requireReconnect: false);
      expect(
        isAnnouncementDeliverable(
          announcement: item(),
          firstSeenAt: install,
          now: published,
          lastReconnectAt: null,
          policy: policy,
        ),
        isTrue,
      );
    });
  });

  group('latestWhatsNewOnly', () {
    test('old and new together: only latest shown, urgent kept', () {
      final old = ServerAnnouncement(
          id: 'old', title: 'Old', createdAt: DateTime.utc(2026, 12, 20));
      final urgent = ServerAnnouncement(
          id: 'u',
          title: 'Urgent',
          urgent: true,
          createdAt: DateTime.utc(2026, 12, 21));
      final result = latestWhatsNewOnly([old, item(), urgent]);
      expect(result.map((a) => a.id), ['u', 'a1']);
    });
  });

  group('AnnouncementDeliveryPolicy.fromServerValue', () {
    test('valid server value applies, legacy delay ignored', () {
      final p = AnnouncementDeliveryPolicy.fromServerValue({
        'newUserDelayHours': 24,
        'requireReconnect': false,
        'reconnectFallbackHours': 12,
      });
      expect(p.requireReconnect, isFalse);
      expect(p.reconnectFallbackHours, 12);
    });

    test('malformed value falls back to defaults as a whole', () {
      final p = AnnouncementDeliveryPolicy.fromServerValue(
          {'requireReconnect': 'yes'});
      expect(p.requireReconnect, isTrue);
      expect(p.reconnectFallbackHours, 48);
    });
  });
}
