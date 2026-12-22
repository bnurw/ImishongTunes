import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/blocs/settings_cubit/cubit/settings_cubit.dart';
import 'package:Bloomee/core/utils/app_distribution.dart';
import 'package:Bloomee/services/promo_notification_service.dart';
import 'package:Bloomee/services/learning_service.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/services/not_interested_service.dart';
import 'package:Bloomee/screens/screen/home_views/recents_view.dart';
import 'package:Bloomee/services/visit_history_service.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/check_update_view.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/setting_shared_widgets.dart';
import 'package:flutter/material.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:icons_plus/icons_plus.dart';

class UpdatesSettings extends StatelessWidget {
  const UpdatesSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      appBar: AppBar(
        backgroundColor: Default_Theme.themeColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leadingWidth: 64,
        leading: Padding(
          padding: const EdgeInsets.only(left: 12.0),
          child: Center(
            child: IconButton(
              icon: const Icon(
                Icons.arrow_back_rounded,
                color: Default_Theme.primaryColor1,
                size: 24,
              ),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ),
        title: Text(
          l10n.settingsNotifications,
          style: const TextStyle(
            color: Default_Theme.primaryColor1,
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ).merge(Default_Theme.secondoryTextStyleMedium),
        ),
      ),
      body: ListView(
        physics: const BouncingScrollPhysics(),
        padding: settingsPagePadding(context),
        children: [
          // Store installs are updated by the Store.
          if (!AppDistribution.updatesManagedExternally) ...[
            SettingSectionHeader(label: l10n.updateSettingTitle),
            BlocBuilder<SettingsCubit, SettingsState>(
              buildWhen: (prev, curr) =>
                  prev.autoUpdateNotify != curr.autoUpdateNotify,
              builder: (context, state) => SettingCard(
                children: [
                  SettingNavTile(
                    icon: MingCute.download_3_fill,
                    title: l10n.updateCheckForUpdates,
                    subtitle: l10n.updateCheckSubtitle,
                    roundBottom: false,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (context) => const CheckUpdateView()),
                    ),
                  ),
                  const SettingDivider(),
                  SettingToggleTile(
                    icon: MingCute.notification_fill,
                    title: l10n.updateAutoNotify,
                    subtitle: l10n.updateAutoNotifySubtitle,
                    value: state.autoUpdateNotify,
                    onChanged: (value) => context
                        .read<SettingsCubit>()
                        .setAutoUpdateNotify(value),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
          ],
          SettingSectionHeader(label: l10n.feedSection),
          BlocSelector<NotificationCubit, NotificationState, bool>(
            selector: (state) => state.showOnHome,
            builder: (context, showOnHome) => SettingCard(
              children: [
                SettingToggleTile(
                  icon: MingCute.news_fill,
                  title: l10n.feedOnHome,
                  subtitle: l10n.feedOnHomeSubtitle,
                  value: showOnHome,
                  onChanged: (value) =>
                      context.read<NotificationCubit>().setShowOnHome(value),
                ),
                const SettingDivider(),
                FutureBuilder<bool>(
                  future: PromoNotificationService.isEnabled(),
                  builder: (context, snapshot) => SettingToggleTile(
                    icon: MingCute.notification_fill,
                    title: 'Special messages',
                    subtitle:
                        'Special events, updates and gentle reminders',
                    value: snapshot.data ?? true,
                    onChanged: (value) async {
                      await PromoNotificationService.setEnabled(value);
                      if (context.mounted) {
                        (context as Element).markNeedsBuild();
                      }
                    },
                  ),
                ),
                const SettingDivider(),
                FutureBuilder<bool>(
                  future: LearningService.isEnabled(),
                  builder: (context, snapshot) => SettingToggleTile(
                    icon: MingCute.sparkles_fill,
                    title: 'Help improve search',
                    subtitle:
                        'Anonymous learning on this device only. Turn off anytime.',
                    value: snapshot.data ?? true,
                    onChanged: (value) async {
                      await LearningService.setEnabled(value);
                      if (context.mounted) {
                        (context as Element).markNeedsBuild();
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          const SettingSectionHeader(label: 'History'),
          SettingCard(children: [
            SettingNavTile(
              icon: MingCute.history_fill,
              title: 'History',
              subtitle: 'Every song you opened, in order',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const HistoryView()),
              ),
            ),
            FutureBuilder<List<VisitEntry>>(
              future: VisitHistoryService.load(),
              builder: (context, snapshot) {
                final entries = snapshot.data ?? const <VisitEntry>[];
                if (entries.isEmpty) {
                  return const ListTile(
                      title: Text('No visits recorded yet'));
                }
                return Column(children: [
                  for (final e in entries.take(20))
                    ListTile(
                      title: Text(e.title),
                      subtitle: Text(
                          '${e.artist} • from ${e.source} • ${e.at.day}/${e.at.month} ${e.at.hour}:${e.at.minute.toString().padLeft(2, '0')}'),
                    ),
                ]);
              },
            ),
          ]),
          const SizedBox(height: 28),
          const SettingSectionHeader(label: 'Hidden items'),
          FutureBuilder<NotInterestedStore>(
            future: NotInterestedService.load(),
            builder: (context, snapshot) {
              final items = snapshot.data?.items ?? const <HiddenItem>[];
              if (items.isEmpty) {
                return const SettingCard(children: [
                  ListTile(title: Text('Nothing hidden')),
                ]);
              }
              return SettingCard(children: [
                for (final item in items)
                  ListTile(
                    title: Text(item.label),
                    subtitle: Text(item.scope.name),
                    trailing: TextButton(
                      onPressed: () async {
                        await NotInterestedService.restore(item);
                        if (context.mounted) {
                          (context as Element).markNeedsBuild();
                        }
                      },
                      child: const Text('Restore'),
                    ),
                  ),
              ]);
            },
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }
}
