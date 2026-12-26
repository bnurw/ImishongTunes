import 'package:Bloomee/blocs/media_player/bloomee_player_cubit.dart';
import 'package:Bloomee/blocs/settings_cubit/cubit/settings_cubit.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/common_views/changelog_reader.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/about.dart';
import 'package:Bloomee/screens/widgets/up_next_panel.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'support/player_test_fixture.dart';

class _Settings extends Cubit<SettingsState> implements SettingsCubit {
  _Settings() : super(SettingsInitial());
  int writes = 0;
  @override
  Future<void> putSettingStr(String key, String value) async {
    writes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends TestMusicPlayer {
  int? selected;
  @override
  Future<void> skipToQueueItem(int index) async {
    selected = index;
  }
}

Widget _app(Widget child) => MaterialApp(
      theme: AppTheme().defaultThemeData,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );


// Step 8 (stale-17): pumpAndSettle() times out on these screens because
// a perpetual frame source (playing progress / ambient artwork / panel
// animation) keeps scheduling frames, so the tree never "settles".
// Bounded pumps advance the same animations the assertions depend on
// (menus, dialogs, panel slide, scroll) without waiting for idle.
// Assertions are unchanged.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() => PackageInfo.setMockInitialValues(
      appName: 'Bloomee',
      packageName: 'test.bloomee',
      version: '3.1.0',
      buildNumber: '0',
      buildSignature: ''));

  testWidgets(
      'long release builds visible changes and persists once across rebuilds',
      (tester) async {
    final settings = _Settings();
    addTearDown(settings.close);
    final entries = List.generate(1000, (i) => '- Release entry $i').join('\n');
    final text = '## [3.1.0] - 2026-10-21\n### Fixed\n$entries';
    var revision = 0;
    late StateSetter rebuild;
    await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
      value: settings,
      child: _app(StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        return MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(revision == 0 ? 1 : 1.05)),
            child: ChangelogScreen(changelogText: text));
      })),
    ));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Release entry 0', findRichText: true), findsOneWidget);
    expect(find.byType(ChangeItemWidget).evaluate().length, lessThan(35));
    expect(find.text('Release entry 999', findRichText: true), findsNothing);
    rebuild(() => revision++);
    await settle(tester);
    expect(settings.writes, 1);
    await tester.tap(find.byType(ExpansionTile));
    await settle(tester);
    expect(find.byType(ChangeItemWidget), findsNothing);
    await tester.tap(find.byType(ExpansionTile));
    await settle(tester);
    expect(find.text('Release entry 0', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'About remains scrollable on small screens and animation does not rebuild painters',
      (tester) async {
    // Step 8 (stale-17): About was redesigned (single _ArcsPainter in a
    // ListView, version line "Version x+y"). The old test matched wave
    // and particles with the identical finder (both matched every
    // CustomPaint -> "Bad state: Too many elements" at line 101),
    // dragged a CustomScrollView that no longer exists, and expected
    // 'v3.1.3+0' while the mock PackageInfo is 3.1.0+0. Intent kept:
    // small screen, no overflow, painter instance stable, scrollable
    // to the version line.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 520);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(const About()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final arcs = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter != null &&
        w.painter.runtimeType.toString() == '_ArcsPainter');
    expect(arcs, findsOneWidget);
    final painter = tester.widget<CustomPaint>(arcs).painter;
    await tester.pump(const Duration(milliseconds: 100));
    expect(identical(tester.widget<CustomPaint>(arcs).painter, painter),
        isTrue);
    await tester.scrollUntilVisible(
        find.text('Version 3.1.0+0'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    expect(find.text('Version 3.1.0+0').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'mobile queue opens, closes and scrolls lazily with repeated songs',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = _Player();
    final cubit = BloomeePlayerCubit(player);
    addTearDown(() async {
      await cubit.close();
      await player.closeStreams();
    });
    final tracks =
        List.generate(1000, (i) => MediaItem(id: 'song_$i', title: 'Song $i'));
    tracks[1] = tracks[0];
    player.queue.add(tracks);
    player.mediaItem.add(tracks[500]);
    final controller = UpNextPanelController();
    await tester.pumpWidget(BlocProvider.value(
      value: cubit,
      child: _app(Scaffold(
          body: LayoutBuilder(
              builder: (context, constraints) => UpNextPanel(
                  peekHeight: 60,
                  parentHeight: constraints.maxHeight,
                  controller: controller)))),
    ));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(controller.isExpanded, isFalse);
    controller.toggle();
    await settle(tester);
    expect(controller.isExpanded, isTrue);
    expect(find.text('Song 500'), findsOneWidget);
    expect(_queueRows.evaluate().length, lessThan(30));
    await tester.fling(
        find.byType(CustomScrollView), const Offset(0, -600), 1800);
    await settle(tester);
    expect(tester.takeException(), isNull);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(0);
    await settle(tester);
    expect(find.text('Song 0'), findsNWidgets(2));
    final second = _queueRows.at(1);
    await tester.tap(second);
    await tester.pump();
    expect(player.selected, 1);
    expect(controller.collapse(), isTrue);
    await settle(tester);
    expect(controller.isExpanded, isFalse);
    expect(tester.takeException(), isNull);
  });
}

/// Queue rows are private to up_next_panel.dart; match them by type name.
final _queueRows = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_QueueItem',
    description: 'queue row');
