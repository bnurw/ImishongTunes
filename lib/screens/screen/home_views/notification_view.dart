import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/check_update_view.dart';
import 'package:Bloomee/screens/widgets/feed_card.dart';
import 'package:Bloomee/services/feed/feed_item.dart';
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

  /// Server announcements swiped away on this device (persisted
  /// locally; the server copy is untouched).
  Set<String> _hiddenAnnouncements = {};

  @override
  void initState() {
    super.initState();
    final cubit = context.read<NotificationCubit>();
    _newOnOpen = {...cubit.state.newIds};
    cubit.markAllSeen();
    _announcements = fetchServerAnnouncements();
    loadHiddenAnnouncementIds().then((ids) {
      if (mounted && ids.isNotEmpty) {
        setState(() => _hiddenAnnouncements = ids);
      }
    });
  }

  void _hideAnnouncement(ServerAnnouncement item) {
    setState(() => _hiddenAnnouncements = {..._hiddenAnnouncements, item.id});
    saveHiddenAnnouncementIds(_hiddenAnnouncements);
    _showUndo(() {
      setState(
          () => _hiddenAnnouncements = {..._hiddenAnnouncements}..remove(item.id));
      saveHiddenAnnouncementIds(_hiddenAnnouncements);
    });
  }

  void _showUndo(VoidCallback onUndo) {
    final l10n = AppLocalizations.of(context)!;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(l10n.feedDeleted),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        action: SnackBarAction(label: l10n.feedUndo, onPressed: onUndo),
      ));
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
                final items = (snapshot.data ?? const [])
                    .where((i) => !_hiddenAnnouncements.contains(i.id))
                    .toList();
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
                      _SwipeToDelete(
                        key: ValueKey('swipe-announcement-${item.id}'),
                        onDeleted: () => _hideAnnouncement(item),
                        child: _AnnouncementCard(item: item),
                      ),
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
              _SwipeToDelete(
                key: ValueKey('swipe-feed-${item.id}'),
                onDeleted: () {
                  cubit.dismiss(item);
                  _showUndo(() => cubit.restore(item));
                },
                child: FeedCard.item(context, item,
                    isNew: _newOnOpen.contains(item.id)),
              ),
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

/// Gmail-style swipe-to-delete: dragging either way reveals a red
/// background with a trash icon; releasing past the threshold slides
/// the card out and collapses its height smoothly. No X button
/// (Nur, 2026-12-26) — swipe is the delete gesture, undo is offered
/// by the caller through a snackbar.
class _SwipeToDelete extends StatelessWidget {
  final Widget child;
  final VoidCallback onDeleted;
  const _SwipeToDelete({super.key, required this.child, required this.onDeleted});

  Widget _background(BuildContext context, Alignment alignment) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFE53935),
        borderRadius: BorderRadius.circular(16),
      ),
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(MingCute.delete_2_line, color: Colors.white, size: 22),
          const SizedBox(width: 8),
          Text(
            l10n.feedDeleted,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dismissible(
      key: key!,
      direction: DismissDirection.horizontal,
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.35,
        DismissDirection.endToStart: 0.35,
      },
      movementDuration: const Duration(milliseconds: 250),
      resizeDuration: const Duration(milliseconds: 300),
      background: _background(context, Alignment.centerLeft),
      secondaryBackground: _background(context, Alignment.centerRight),
      onDismissed: (_) => onDeleted(),
      child: child,
    );
  }
}

/// One server announcement in the inbox. Rendered with the same
/// [FeedCard] as local news entries, so it carries the same NEWS badge
/// (icon + label, localized) in the same style. No X button: swipe
/// hides it on this device only (Nur, 2026-12-26).
/// Tapping the card opens the full announcement.
class _AnnouncementCard extends StatelessWidget {
  final ServerAnnouncement item;
  const _AnnouncementCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => _AnnouncementDetailPage(item: item)),
      ),
      child: FeedCard(
        key: ValueKey('server-announcement-${item.id}'),
        style: FeedStyle.of(FeedKind.announcement, l10n),
        title: item.title,
        body: (item.body != null && item.body!.isNotEmpty) ? item.body : null,
        image: (item.imageUrl != null && item.imageUrl!.isNotEmpty)
            ? item.imageUrl
            : null,
        urgent: item.urgent,
        // onDismiss deliberately null: no X; swipe-to-delete instead.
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
