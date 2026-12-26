import 'dart:convert';
import 'dart:io';

import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/home_views/notification_view.dart';
import 'package:Bloomee/screens/widgets/feed_card.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/feed/feed_item.dart';
import 'package:Bloomee/services/feed/feed_rules.dart';
import 'package:Bloomee/services/feed/feed_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

/// Settings in memory instead of Isar.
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
    {
      'id': 'store',
      'kind': 'app',
      'home': true,
      'title': {'en': 'Bloomee is on the Store', 'de': 'Bloomee im Store'},
      'body': 'Automatic updates.',
      'action': {'label': 'Get it', 'url': 'https://example.com/store'},
    },
    {'id': 'form', 'kind': 'form', 'home': true, 'title': 'Join the beta'},
    {'id': 'draft', 'draft': true, 'title': 'Not live yet'},
    {'id': 'android', 'platforms': ['android'], 'title': 'Android only'},
  ]
};

/// Bounded settle: pumpAndSettle's default timeout is 10 minutes, so
/// a frame that never settles hangs CI for 10 minutes instead of
/// failing with a usable message. Also give the cubit (built in the
/// real zone inside runAsync) a real-async turn after taps, so its
/// unawaited mark/dismiss futures actually complete before the
/// assertions read state.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle(const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate, const Duration(seconds: 30));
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
  final now = DateTime.utc(2026, 12, 10);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('inbox_test');
    File('${dir.path}/feed.json').writeAsStringSync(jsonEncode(_feed));
    settings = _Settings()
      // Installed a while ago, so Home may show a card.
      ..strings[SettingKeys.feedMemory] = jsonEncode(
          FeedMemory(firstRun: now.subtract(const Duration(days: 5)))
              .toJson());
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  NotificationCubit cubit({String? update}) => NotificationCubit(
        settingsDao: settings,
        // The published URL, served from a temp cache: not a preview.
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
        // Server announcements are not under test here (the mail
        // test covers them); injecting an empty loader keeps this
        // widget test off the network/http-timeout path entirely.
        announcements: () async => const [],
        startDelay: Duration.zero,
      );

  /// Builds the cubit with real async (file reads) and waits until the
  /// feed and the update are in.
  Future<NotificationCubit> ready(WidgetTester tester, {String? update}) async {
    late NotificationCubit c;
    await tester.runAsync(() async {
      c = cubit(update: update);
      // Wait for ALL startup loads to settle, not just the first
      // state that looks ready: real-zone completions landing
      // during the fake-async widget phase made these tests race.
      await c.initialLoad.timeout(const Duration(seconds: 10));
      expect(c.state.items, isNotEmpty, reason: 'feed loaded');
      if (update != null) {
        expect(c.state.update, update, reason: 'update loaded');
      }
    });
    return c;
  }

  Widget app(NotificationCubit c, Widget child) => BlocProvider.value(
        value: c,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      );

  testWidgets('inbox lists the update and live entries; opening the tab '
      'marks nothing read, tapping an entry marks only it', (tester) async {
    final c = await ready(tester, update: '3.2.0+90');
    expect(c.state.unread, 3, reason: 'update + two live entries');

    await tester.pumpWidget(app(c, const NotificationView()));
    await settle(tester);

    // Step 8 (stale-17): feedUpdateTitle was rebranded to
    // "Imishong Tunes {version} is available" (app_en.arb); the old
    // Bloomee expectation is outdated, behaviour intentionally changed.
    expect(find.text('Imishong Tunes 3.2.0+90 is available'), findsOneWidget);
    expect(find.text('Bloomee is on the Store'), findsOneWidget);
    expect(find.text('Join the beta'), findsOneWidget);
    expect(find.text('Not live yet'), findsNothing, reason: 'draft');
    expect(find.text('Android only'), findsNothing, reason: 'other platform');
    // Mail list (Nur, 2026-12-26): rows are subject + snippet + unread
    // dot only. The action button and full body live in the detail,
    // there is no "New" tag, and opening the tab marks NOTHING read —
    // the red dot stays until each entry is actually opened. (The
    // pre-mail expectations here — "Get it"/"New" in the list and
    // unread dropping to 0 on open — contradicted that approved spec.)
    expect(find.text('Get it'), findsNothing, reason: 'action is in detail');
    expect(find.text('New'), findsNothing, reason: 'unread dot, not a tag');
    expect(c.state.unread, 3, reason: 'opening the inbox marks nothing');
    expect(c.state.hasUnread, isTrue);
    expect(
        c.state.newIds,
        containsAll(
            [NotificationState.updateKey, 'store', 'form']));

    // Tapping an entry opens its detail (action button there) and
    // marks only that entry read.
    await tester.tap(find.text('Bloomee is on the Store'));
    await settle(tester);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('feed-detail-store')),
            matching: find.text('Get it')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('feed-detail-store')),
            matching: find.text('Automatic updates.')),
        findsOneWidget);
    expect(c.state.newIds, isNot(contains('store')));
    expect(c.state.newIds,
        containsAll([NotificationState.updateKey, 'form']));
    expect(c.state.unread, 2);
    await tester.pageBack();
    await settle(tester);

    // Swipe "Join the beta" away (mail-style; there is no X button in
    // the inbox any more).
    await tester.drag(find.text('Join the beta'), const Offset(-500, 0));
    await settle(tester);
    expect(find.text('Join the beta'), findsNothing);
    expect(
        FeedMemory.fromJson(
                jsonDecode(settings.strings[SettingKeys.feedMemory]!))
            .dismissed,
        {'form'});
    // Only the never-opened update is still unread: the dot stays.
    expect(c.state.newIds, {NotificationState.updateKey});
    expect(c.state.hasUnread, isTrue);

    // Preview shows the draft (debug builds only).
    expect(c.canPreview, isTrue);
    await tester.tap(find.byTooltip('Preview drafts'));
    await settle(tester);
    expect(find.text('Not live yet'), findsOneWidget);
    expect(find.text('Draft'), findsOneWidget);

    // Let the undo snackbar expire so no timer is left pending.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await real(tester, c.close);
  });

  testWidgets('Home cards come one at a time, the next right after closing',
      (tester) async {
    final c = await ready(tester);
    await tester.pumpWidget(app(c, const HomeFeedCard()));
    await settle(tester);
    expect(find.text('Bloomee is on the Store'), findsOneWidget);

    expect(find.text('Join the beta'), findsNothing, reason: 'one at a time');

    await tester.tap(find.byKey(const ValueKey('home-dismiss-store')));
    await settle(tester);
    expect(find.text('Bloomee is on the Store'), findsNothing);
    expect(find.text('Join the beta'), findsOneWidget, reason: 'next in line');
    expect(c.state.items.map((i) => i.id), contains('store'),
        reason: 'still in the inbox');

    await tester.tap(find.byKey(const ValueKey('home-dismiss-form')));
    await settle(tester);
    expect(find.byType(FeedCard), findsNothing);
    expect(c.state.homeCard, isNull, reason: 'queue empty');

    await real(tester, () => c.setShowOnHome(false));
    expect(settings.bools[SettingKeys.feedOnHome], isFalse);
    await tester.pumpWidget(const SizedBox());
    await real(tester, c.close);
  });

  testWidgets('entries follow the app language', (tester) async {
    final c = await ready(tester);
    await tester.pumpWidget(BlocProvider.value(
      value: c,
      child: const MaterialApp(
        locale: Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NotificationView(),
      ),
    ));
    await settle(tester);
    expect(find.text('Bloomee im Store'), findsOneWidget);
    expect(find.text('Join the beta'), findsOneWidget, reason: 'English');
    await tester.pumpWidget(const SizedBox());
    await real(tester, c.close);
  });
}
