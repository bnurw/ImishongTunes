import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ServerAnnouncement a(String id) => ServerAnnouncement(id: id, title: id);

  group('unreadAnnouncementIds (red dot rule, mail semantics)', () {
    test('unseen announcement is unread', () {
      expect(
        unreadAnnouncementIds([a('1')], seenIds: {}, hiddenIds: {}),
        {'1'},
      );
    });

    test('opened announcement is not unread; tab open alone never '
        'adds to seen, so the dot stays until it is opened', () {
      expect(
        unreadAnnouncementIds([a('1')], seenIds: {'1'}, hiddenIds: {}),
        isEmpty,
      );
    });

    test('swiped-away announcement is not unread', () {
      expect(
        unreadAnnouncementIds([a('1')], seenIds: {}, hiddenIds: {'1'}),
        isEmpty,
      );
    });

    test('only the new one counts among seen ones', () {
      expect(
        unreadAnnouncementIds([a('1'), a('2')],
            seenIds: {'1'}, hiddenIds: {}),
        {'2'},
      );
    });
  });

  test('hidden + seen together: nothing unread, dot clear', () {
    expect(
      unreadAnnouncementIds([a('1'), a('2')],
          seenIds: {'1'}, hiddenIds: {'2'}),
      isEmpty,
    );
  });

  test('state hasUnread follows newIds (feed + update + server)', () {
    expect(const NotificationState().hasUnread, isFalse);
    expect(
      const NotificationState(newIds: {'server:1'}).hasUnread,
      isTrue,
    );
    expect(
      const NotificationState(newIds: {'feed-1'}).hasUnread,
      isTrue,
    );
    expect(
      const NotificationState(newIds: {NotificationState.updateKey})
          .hasUnread,
      isTrue,
    );
    expect(const NotificationState(newIds: {}).unread, 0);
    expect(NotificationState.serverAnnouncementKey('1'), 'server:1');
  });
}
