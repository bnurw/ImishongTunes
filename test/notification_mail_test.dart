import 'dart:convert';
import 'dart:io';

import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/home_views/notification_view.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/feed/feed_item.dart';
import 'package:Bloomee/services/feed/feed_rules.dart';
import 'package:Bloomee/services/feed/feed_service.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsDAO {
  final strings = <String, String>{};
  final bools = <String, bool>{};
  @override
  Future<String?> getSettingStr(String key, {String? defaultValue}) async =>
      strings[key] ?? defaultValue;
  @override
  Future<void> putSettingStr(String key, String value) async =>
      strings[key] = value;
  @override
  Future<bool?> getSettingBool(String key, {bool? defaultValue}) async =>
      bools[key] ?? defaultValue;
  @override
  Future<void> putSettingBool(String key, bool value) async =>
      bools[key] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _feed = {
  'items': [
    {'id': 'one', 'kind': 'announcement', 'title': 'First news', 'body': 'Body one'},
    {'id': 'two', 'kind': 'notice', 'title': 'Second news', 'body': 'Body two'},
  ]
};

/// Bounded settle across the two zones these tests live in.
///
/// The cubit is built inside runAsync (real zone) for its file IO,
/// so its broadcast stream controller was created in the real zone
/// and every emit schedules listener delivery as a REAL-zone
/// microtask. Tap handlers run in the fake-async zone: they await
/// the cubit's already-completed futures, so the emit itself only
/// happens when a pump flushes fake microtasks. The previous
/// settle ran the real-async turn BEFORE pumping, so the delivery
/// microtask was queued in the real zone after runAsync had
/// already returned and no fake pump could ever run it — state
/// updated, but BlocBuilder never rebuilt (CI #229: the closed
/// Home card "Bloomee is on the Store" was still in the tree).
///
/// Order that works: pump (fake microtasks run, tap handler emits)
/// -> runAsync (real-zone stream delivery reaches BlocBuilder)
/// -> pumpAndSettle (rebuild + animations, bounded: the default
/// pumpAndSettle timeout is 10 minutes). Two rounds, because a
/// rebuild can fire a chained emit (dismiss -> snackbar/undo,
/// preview toggle, announcement refetch on tab open).
Future<void> settle(WidgetTester tester) async {
  for (var round = 0; round < 2; round++) {
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 30));
  }
}

/// Awaits a cubit operation in the real zone the cubit was built
/// in, with a hard timeout so a hang fails in seconds, not at the
/// 10-minute test timeout. Awaiting these futures from the
/// fake-async test body (markUpdateSeen / close, with no pump in
/// between) is what hung the update test for 10 minutes.
Future<void> real(WidgetTester tester, Future<void> Function() action) =>
    tester.runAsync(() => action().timeout(const Duration(seconds: 10)));

void main() {
  late Directory dir;
  late _Settings settings;
  final now = DateTime.utc(2026, 12, 26);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mail_test');
    settings = _Settings()
      ..strings[SettingKeys.feedMemory] = jsonEncode(
          FeedMemory(firstRun: now.subtract(const Duration(days: 5)))
              .toJson());
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<NotificationCubit> ready(WidgetTester tester,
      {String? update}) async {
    late NotificationCubit c;
    await tester.runAsync(() async {
      c = NotificationCubit(
        settingsDao: settings,
        feed: FeedService(
          source: FeedService.defaultUrl,
          cacheDir: () async {
            final cache = File('${dir.path}/feed_cache.json');
            if (!cache.existsSync()) {
              cache.writeAsStringSync(jsonEncode({
                'body': jsonEncode(_feed),
                'fetchedAt': now.toIso8601String(),
              }));
            }
            return dir;
          },
          now: () => now,
        ),
        now: () => now,
        audience: () async => const FeedAudience(
            platform: 'windows', storeBuild: false, appVersion: '3.1.1'),
        checkUpdate: () async => update,
        // Deliverable announcements come through the cubit (gate +
        // latest-only in production); inject one directly here.
        announcements: () async => const [
          ServerAnnouncement(
            id: 'srv1',
            title: 'Server news',
            body: '## Notification updated\nServer body text.',
          ),
        ],
        startDelay: Duration.zero,
      );
      // Wait for ALL startup loads to settle (see inbox test):
      // polling partial state let real-zone completions race the
      // fake-async widget phase.
      await c.initialLoad.timeout(const Duration(seconds: 10));
      expect(c.state.items.length, 2, reason: 'feed loaded');
      expect(c.state.announcements, isNotEmpty,
          reason: 'announcements loaded');
    });
    return c;
  }

  testWidgets('tab open keeps unread + dot; tap opens detail, '
      'marks only that entry read', (tester) async {
    final c = await ready(tester);
    const serverKey = 'server:srv1';
    expect(c.state.newIds, containsAll(['one', 'two', serverKey]));
    expect(c.state.hasUnread, isTrue);

    await tester.pumpWidget(BlocProvider.value(
      value: c,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NotificationView(),
      ),
    ));
    // Settle fully: the tab-open announcement fetch has completed,
    // so anything it might wrongly mark read would show up here.
    await settle(tester);
    // Mail list, and opening the tab cleared nothing — the red dot
    // stays until every entry has actually been opened.
    expect(find.text('First news'), findsOneWidget);
    expect(find.text('Server news'), findsOneWidget);
    expect(c.state.newIds, containsAll(['one', 'two', serverKey]));
    expect(c.state.hasUnread, isTrue);

    // Opening the announcement marks only it read; its detail shows
    // headed sections (heading, then text under it).
    await tester.tap(find.text('Server news'));
    await settle(tester);
    // Scoped to the detail list: the same text is also the row
    // snippet in the inbox underneath.
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('announcement-detail-srv1')),
            matching: find.text('Notification updated')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('announcement-detail-srv1')),
            matching: find.text('Server body text.')),
        findsOneWidget);
    // The read mark is persisted through the cubit's settings store,
    // not only held in memory.
    expect(settings.strings[SettingKeys.seenServerAnnouncements],
        contains('srv1'));
    expect(c.state.newIds, isNot(contains(serverKey)));
    expect(c.state.newIds, containsAll(['one', 'two']));
    expect(c.state.hasUnread, isTrue);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.text('First news'));
    await settle(tester);
    // Full detail inside the app; only 'one' is read now.
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('feed-detail-one')),
            matching: find.text('Body one')),
        findsOneWidget);
    expect(c.state.newIds, isNot(contains('one')));
    expect(c.state.newIds, contains('two'));
    expect(c.state.hasUnread, isTrue);
    await tester.pageBack();
    await settle(tester);

    // Last unread opened: dot finally clears.
    await tester.tap(find.text('Second news'));
    await settle(tester);
    expect(c.state.newIds, isEmpty);
    expect(c.state.hasUnread, isFalse);
    await tester.pumpWidget(const SizedBox());
    await real(tester, c.close);
  });

  testWidgets('update entry: unread until opened, markUpdateSeen '
      'clears only it', (tester) async {
    final c = await ready(tester, update: '9.9.9+99');
    await tester.runAsync(() async {
      await c.initialLoad.timeout(const Duration(seconds: 10));
      expect(c.state.update, '9.9.9+99');
    });
    expect(c.state.newIds, contains(NotificationState.updateKey));
    await real(tester, c.markUpdateSeen);
    expect(c.state.newIds, isNot(contains(NotificationState.updateKey)));
    expect(c.state.newIds, containsAll(['one', 'two', 'server:srv1']));
    expect(c.state.hasUnread, isTrue);
    await real(tester, c.close);
  });

  group('parseAnnouncementSections', () {
    test('markdown headings become sections, text under each', () {
      final sections = parseAnnouncementSections(
          '## Notification updated\nRows now.\n\n'
          '## Swipe updated\nSwipe to delete.');
      expect(sections.map((s) => s.heading),
          ['Notification updated', 'Swipe updated']);
      expect(sections.map((s) => s.text),
          ['Rows now.', 'Swipe to delete.']);
    });

    test('bold and colon heading lines are accepted', () {
      final sections = parseAnnouncementSections(
          '**Notification updated**\nRows now.\n\n'
          'Swipe updated:\nSwipe to delete.');
      expect(sections.map((s) => s.heading),
          ['Notification updated', 'Swipe updated']);
    });

    test('plain body without headings falls back to one section', () {
      final sections = parseAnnouncementSections(
          'We fixed a few things in this release and made the app '
          'faster for everyone using it every day.');
      expect(sections, hasLength(1));
      expect(sections.single.heading, isNull);
      expect(sections.single.text, contains('fixed a few things'));
    });

    test('snippet is first section text, markers stripped', () {
      expect(
        announcementSnippet('## Notification updated\n**Rows** now.'),
        'Rows now.',
      );
      expect(announcementSnippet(null), isNull);
      expect(announcementSnippet('  '), isNull);
    });
  });
}
