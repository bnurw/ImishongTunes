import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/check_update_view.dart';
import 'package:Bloomee/screens/widgets/feed_card.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// The inbox: an available update, then news, new apps, sign-ups and
/// notices from `feed.json`. Opening it marks everything as seen; entries
/// stay until the user dismisses them or they expire.
class NotificationView extends StatefulWidget {
  const NotificationView({super.key});

  @override
  State<NotificationView> createState() => _NotificationViewState();
}

class _NotificationViewState extends State<NotificationView> {
  /// What was new when the inbox opened; it keeps its "New" tag this visit.
  late final Set<String> _newOnOpen;
  late Future<List<ServerAnnouncement>> _announcements;

  @override
  void initState() {
    super.initState();
    final cubit = context.read<NotificationCubit>();
    _newOnOpen = {...cubit.state.newIds};
    cubit.markAllSeen();
    _announcements = fetchServerAnnouncements();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cubit = context.read<NotificationCubit>();
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      appBar: AppBar(
        backgroundColor: Default_Theme.themeColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          l10n.notificationsTitle,
          style: Default_Theme.secondoryTextStyleMedium.copyWith(
            color: Default_Theme.primaryColor1,
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        actions: [
          if (cubit.canPreview)
            BlocSelector<NotificationCubit, NotificationState, bool>(
              selector: (s) => s.preview,
              builder: (context, preview) => IconButton(
                tooltip: l10n.feedPreview,
                isSelected: preview,
                onPressed: () => cubit.setPreview(!preview),
                icon: Icon(
                  MingCute.eye_2_fill,
                  color: preview
                      ? Default_Theme.accentColor2
                      : Default_Theme.primaryColor2.withValues(alpha: 0.5),
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: BlocBuilder<NotificationCubit, NotificationState>(
        builder: (context, state) {
          final cards = <Widget>[
            FutureBuilder<List<ServerAnnouncement>>(
              future: _announcements,
              builder: (context, snapshot) {
                final items = snapshot.data ?? const [];
                if (items.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(bottom: 10),
                      child: Text(
                        'Announcements',
                        style: TextStyle(
                          color: Default_Theme.primaryColor1,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (final item in items) ...[
                      _AnnouncementCard(item: item),
                      const SizedBox(height: 10),
                    ],
                  ],
                );
              },
            ),
            if (state.update case final version?)
              FeedCard(
                key: const ValueKey(NotificationState.updateKey),
                style: FeedStyle.update(l10n),
                title: l10n.feedUpdateTitle(version),
                body: l10n.feedUpdateBody,
                actionLabel: l10n.feedUpdateAction,
                external: false,
                onAction: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CheckUpdateView()),
                ),
                isNew: _newOnOpen.contains(NotificationState.updateKey),
              ),
            for (final item in state.items)
              FeedCard.item(context, item,
                  isNew: _newOnOpen.contains(item.id)),
          ];
          return RefreshIndicator(
            color: Default_Theme.accentColor2,
            backgroundColor: Default_Theme.themeColor,
            onRefresh: () async {
              setState(() {
                _announcements = fetchServerAnnouncements();
              });
              await cubit.refresh(force: true);
            },
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                        itemCount: cards.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (_, i) => cards[i],
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EmptyInbox extends StatelessWidget {
  const _EmptyInbox();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // Scrollable, so pull-to-refresh works on an empty inbox too.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: SizedBox(
          height: constraints.maxHeight,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Default_Theme.primaryColor1.withValues(alpha: 0.06),
                  shape: BoxShape.circle,
                ),
                child: Icon(MingCute.notification_line,
                    size: 28,
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.5)),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.feedEmpty,
                style: Default_Theme.secondoryTextStyleMedium.copyWith(
                  color: Default_Theme.primaryColor1,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  l10n.feedEmptySubtitle,
                  textAlign: TextAlign.center,
                  style: Default_Theme.secondoryTextStyle.copyWith(
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.55),
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// One server announcement in the inbox: image card, title, body.
class _AnnouncementCard extends StatelessWidget {
  final ServerAnnouncement item;
  const _AnnouncementCard({required this.item});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => _AnnouncementDetailPage(item: item)),
      ),
      child: Container(
      decoration: BoxDecoration(
        color: Default_Theme.primaryColor1.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.imageUrl != null && item.imageUrl!.isNotEmpty)
            Image.network(
              item.imageUrl!,
              height: 160,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: const TextStyle(
                    color: Default_Theme.primaryColor1,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (item.body != null && item.body!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    item.body!,
                    style: TextStyle(
                      color:
                          Default_Theme.primaryColor2.withValues(alpha: 0.8),
                      fontSize: 14,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}


/// Full announcement, opened by tapping its card in the inbox.
class _AnnouncementDetailPage extends StatelessWidget {
  final ServerAnnouncement item;
  const _AnnouncementDetailPage({required this.item});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      appBar: AppBar(
        backgroundColor: Default_Theme.themeColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Default_Theme.primaryColor1),
        title: const Text(
          'Announcement',
          style: TextStyle(
            color: Default_Theme.primaryColor1,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (item.imageUrl != null && item.imageUrl!.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.network(
                item.imageUrl!,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          const SizedBox(height: 20),
          Text(
            item.title,
            style: const TextStyle(
              color: Default_Theme.primaryColor1,
              fontSize: 24,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
          if (item.createdAt != null) ...[
            const SizedBox(height: 8),
            Text(
              '${item.createdAt!.day}/${item.createdAt!.month}/${item.createdAt!.year}',
              style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.6),
                fontSize: 13,
              ),
            ),
          ],
          if (item.body != null && item.body!.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              item.body!,
              style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.9),
                fontSize: 16,
                height: 1.6,
              ),
            ),
          ],
          if (item.linkUrl != null && item.linkUrl!.isNotEmpty) ...[
            const SizedBox(height: 24),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFFF3B5C),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: () => launchUrl(
                Uri.parse(item.linkUrl!),
                mode: LaunchMode.externalApplication,
              ),
              child: Text(
                item.linkLabel ?? 'Open link',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              item.linkUrl!,
              style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.7),
                fontSize: 13,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
