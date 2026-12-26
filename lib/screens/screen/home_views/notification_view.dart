import 'package:Bloomee/blocs/notification/notification_cubit.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/check_update_view.dart';
import 'package:Bloomee/screens/widgets/announcement_image.dart';
import 'package:Bloomee/screens/widgets/feed_card.dart';
import 'package:Bloomee/services/feed/feed_item.dart';
import 'package:Bloomee/services/server_announcements.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// The inbox, mail-style (Nur, 2026-12-26): a compact list of rows
/// (cover thumbnail or kind icon, kind, subject, snippet, date,
/// unread dot). Tapping a row — or its cover — opens the full entry
/// inside the app. Opening this tab marks NOTHING read — an entry
/// becomes read only when it is opened, like mail, and the bell's
/// red dot clears only when everything has been opened. Entries
/// stay until swiped away or they expire.
///
/// Server announcements come from [NotificationCubit] state (single
/// fetch through the delivery gate + latest-What's-New-only); this
/// view never fetches them itself, so list and dot cannot disagree.
class NotificationView extends StatefulWidget {
  const NotificationView({super.key});

  @override
  State<NotificationView> createState() => _NotificationViewState();
}

class _NotificationViewState extends State<NotificationView> {
  @override
  void initState() {
    super.initState();
    // Deliberately no markAllSeen here: tab open != read. Fetching
    // fresh announcements is all opening the tab does.
    context.read<NotificationCubit>().loadAnnouncements();
  }

  void _openAnnouncement(ServerAnnouncement item) {
    // Only this entry becomes read, because it was opened.
    context.read<NotificationCubit>().markAnnouncementSeen(item);
    Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => _AnnouncementDetailPage(
              key: ValueKey('announcement-detail-${item.id}'), item: item)),
    );
  }

  void _hideAnnouncement(ServerAnnouncement item) {
    final cubit = context.read<NotificationCubit>();
    cubit.hideAnnouncement(item);
    _showUndo(() => cubit.restoreAnnouncement(item));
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
    final locale = Localizations.localeOf(context);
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
          final rows = <Widget>[
            // Hidden announcements are already excluded by the cubit.
            for (final item in state.announcements)
              _SwipeToDelete(
                key: ValueKey('swipe-announcement-${item.id}'),
                onDeleted: () => _hideAnnouncement(item),
                child: _MailRow(
                  style: FeedStyle.of(FeedKind.announcement, l10n),
                  imageUrl: item.imageUrl,
                  thumbnailKey: ValueKey('mail-thumb-announcement-${item.id}'),
                  title: item.title,
                  snippet: announcementSnippet(item.body),
                  date: item.createdAt,
                  unread: state.newIds
                      .contains(NotificationState.serverAnnouncementKey(item.id)),
                  urgent: item.urgent,
                  onTap: () => _openAnnouncement(item),
                ),
              ),
            if (state.update case final version?)
              _MailRow(
                key: const ValueKey(NotificationState.updateKey),
                style: FeedStyle.update(l10n),
                title: l10n.feedUpdateTitle(version),
                snippet: l10n.feedUpdateBody,
                unread: state.newIds.contains(NotificationState.updateKey),
                onTap: () {
                  cubit.markUpdateSeen();
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const CheckUpdateView()),
                  );
                },
              ),
            for (final item in state.items)
              _SwipeToDelete(
                key: ValueKey('swipe-feed-${item.id}'),
                onDeleted: () {
                  cubit.dismiss(item);
                  _showUndo(() => cubit.restore(item));
                },
                child: _MailRow(
                  style: FeedStyle.of(item.kind, l10n),
                  imageUrl: item.image,
                  iconUrl: item.icon,
                  thumbnailKey: ValueKey('mail-thumb-feed-${item.id}'),
                  title: item.title.resolve(locale),
                  snippet: item.body?.resolve(locale),
                  date: item.start,
                  unread: state.newIds.contains(item.id),
                  urgent: item.urgent,
                  draft: item.draft,
                  onTap: () {
                    cubit.markItemSeen(item);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => _FeedDetailPage(
                              key: ValueKey('feed-detail-${item.id}'),
                              item: item)),
                    );
                  },
                ),
              ),
          ];
          return RefreshIndicator(
            color: Default_Theme.accentColor2,
            backgroundColor: Default_Theme.themeColor,
            // Pull-to-refresh refetches feed + announcements (gated)
            // through the cubit; it marks nothing read.
            onRefresh: () => cubit.refresh(force: true),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  itemCount: rows.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => rows[i],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One mail-style inbox row: cover thumbnail (or kind icon when the
/// entry has no image), subject, snippet, date and an unread dot.
/// The full body/image/action live in the detail page, not in the
/// list. Tapping the cover goes straight inside the detail, exactly
/// like tapping the row — same callback, so it also marks that one
/// entry read.
class _MailRow extends StatelessWidget {
  final FeedStyle style;

  /// Cover image, shown as a cached thumbnail when present.
  final String? imageUrl;
  final String? iconUrl;
  final Key? thumbnailKey;
  final String title;
  final String? snippet;
  final DateTime? date;
  final bool unread;
  final bool urgent;
  final bool draft;
  final VoidCallback onTap;
  const _MailRow({
    super.key,
    required this.style,
    this.imageUrl,
    this.iconUrl,
    this.thumbnailKey,
    required this.title,
    this.snippet,
    this.date,
    this.unread = false,
    this.urgent = false,
    this.draft = false,
    required this.onTap,
  });

  /// Cover thumbnail when the entry has an image (download-once
  /// disk cache via [AnnouncementImage]); otherwise the kind icon
  /// (or the entry's own logo). The cover is tappable and opens the
  /// detail directly, same as the row.
  Widget _thumbnail() {
    final cover = imageUrl;
    if (cover == null || cover.isEmpty) {
      return FeedIcon(style: style, size: 56, url: iconUrl);
    }
    return GestureDetector(
      key: thumbnailKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 56,
        child: AnnouncementImage(
          url: cover,
          aspect: 1,
          borderRadius: 12,
          placeholderIcon: style.icon,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Material(
      color: urgent
          ? style.color.withValues(alpha: 0.08)
          : Default_Theme.primaryColor1.withValues(alpha: unread ? 0.07 : 0.035),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _thumbnail(),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            style.label.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: style.color,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                            ),
                          ),
                        ),
                        if (draft) ...[
                          const SizedBox(width: 6),
                          Text(l10n.feedDraft,
                              style: TextStyle(
                                  color: Default_Theme.primaryColor2
                                      .withValues(alpha: 0.7),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700)),
                        ],
                        const Spacer(),
                        if (date != null)
                          Text(
                            '${date!.day}/${date!.month}/${date!.year}',
                            style: TextStyle(
                              color: Default_Theme.primaryColor2
                                  .withValues(alpha: 0.55),
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Default_Theme.primaryColor1,
                        fontSize: 15.5,
                        fontWeight: unread ? FontWeight.w800 : FontWeight.w500,
                        height: 1.25,
                      ),
                    ),
                    if (snippet != null && snippet!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        snippet!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Default_Theme.primaryColor2
                              .withValues(alpha: unread ? 0.85 : 0.6),
                          fontSize: 13.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                children: [
                  // Unread dot, mail-style; gone once the entry is opened.
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: unread
                          ? const Color(0xFFFF3B5C)
                          : Colors.transparent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Icon(MingCute.right_line,
                      size: 16,
                      color:
                          Default_Theme.primaryColor2.withValues(alpha: 0.45)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full feed entry, opened by tapping its mail row. Everything that
/// used to be crammed into the list card lives here.
class _FeedDetailPage extends StatelessWidget {
  final FeedItem item;
  const _FeedDetailPage({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context);
    final cubit = context.read<NotificationCubit>();
    final style = FeedStyle.of(item.kind, l10n);
    final body = item.body?.resolve(locale);
    final hasLink = cubit.actionUrl(item) != null;
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      appBar: AppBar(
        backgroundColor: Default_Theme.themeColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Default_Theme.primaryColor1),
        title: Text(
          style.label,
          style: const TextStyle(
            color: Default_Theme.primaryColor1,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (item.image != null && item.image!.isNotEmpty) ...[
            // Same download-once disk cache as the row thumbnail, so
            // opening the entry does not download the cover again.
            AnnouncementImage(
              url: item.image!,
              aspect: 2,
              borderRadius: 16,
              placeholderIcon: style.icon,
            ),
            const SizedBox(height: 20),
          ],
          Text(
            item.title.resolve(locale),
            style: const TextStyle(
              color: Default_Theme.primaryColor1,
              fontSize: 24,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
          if (item.start != null) ...[
            const SizedBox(height: 8),
            Text(
              '${item.start!.day}/${item.start!.month}/${item.start!.year}',
              style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.6),
                fontSize: 13,
              ),
            ),
          ],
          if (body != null && body.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              body,
              style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.9),
                fontSize: 16,
                height: 1.6,
              ),
            ),
          ],
          if (hasLink) ...[
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: FeedActionButton(
                label: item.actionLabel?.resolve(locale) ?? l10n.feedOpen,
                color: style.color,
                onTap: () => openFeedAction(context, item),
              ),
            ),
          ],
        ],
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

/// Full announcement, opened by tapping its card in the inbox.
class _AnnouncementDetailPage extends StatelessWidget {
  final ServerAnnouncement item;
  const _AnnouncementDetailPage({super.key, required this.item});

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
            // Same download-once disk cache as the inbox row cover,
            // so opening the announcement does not download it again.
            AnnouncementImage(
              url: item.imageUrl!,
              aspect: 2,
              borderRadius: 16,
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
          if (item.body != null && item.body!.trim().isNotEmpty) ...[
            const SizedBox(height: 20),
            // Sections one by one: heading, then its text under it
            // (e.g. "Notification updated", "Swipe updated").
            for (final section in parseAnnouncementSections(item.body!)) ...[
              if (section.heading != null) ...[
                Text(
                  section.heading!,
                  style: const TextStyle(
                    color: Default_Theme.primaryColor1,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              if (section.text.isNotEmpty)
                Text(
                  section.text,
                  style: TextStyle(
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.9),
                    fontSize: 16,
                    height: 1.6,
                  ),
                ),
              const SizedBox(height: 20),
            ],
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
