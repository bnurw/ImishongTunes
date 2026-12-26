part of 'notification_cubit.dart';

class NotificationState extends Equatable {
  /// Announcements for this install, urgent first.
  final List<FeedItem> items;

  /// "3.2.0+90" when an app update is available.
  final String? update;

  /// The one announcement offered on Home, if any.
  final FeedItem? homeCard;

  /// Deliverable server announcements (What's New; delivery gate +
  /// latest-only applied in the cubit), minus the ones swiped away
  /// on this device.
  final List<ServerAnnouncement> announcements;

  /// Entries not opened yet (feed + update + announcements);
  /// [updateKey] stands for the update and
  /// server announcements carry a `server:` prefix (see
  /// [serverAnnouncementKey]) so ids can never collide with feed ids.
  final Set<String> newIds;

  /// The user's "Show on Home" choice.
  final bool showOnHome;

  /// Drafts and scheduled entries are shown, nothing is filtered.
  final bool preview;

  final bool refreshing;

  const NotificationState({
    this.items = const [],
    this.announcements = const [],
    this.update,
    this.homeCard,
    this.newIds = const {},
    this.showOnHome = true,
    this.preview = false,
    this.refreshing = false,
  });

  static const updateKey = 'app-update';

  static String serverAnnouncementKey(String id) => 'server:$id';

  /// Unread entries behind the bell; > 0 shows the red dot.
  int get unread => newIds.length;

  bool get hasUnread => unread > 0;

  bool get isEmpty =>
      items.isEmpty && announcements.isEmpty && update == null;

  NotificationState copyWith({
    List<FeedItem>? items,
    List<ServerAnnouncement>? announcements,
    String? Function()? update,
    FeedItem? Function()? homeCard,
    Set<String>? newIds,
    bool? showOnHome,
    bool? preview,
    bool? refreshing,
  }) =>
      NotificationState(
        items: items ?? this.items,
        announcements: announcements ?? this.announcements,
        update: update != null ? update() : this.update,
        homeCard: homeCard != null ? homeCard() : this.homeCard,
        newIds: newIds ?? this.newIds,
        showOnHome: showOnHome ?? this.showOnHome,
        preview: preview ?? this.preview,
        refreshing: refreshing ?? this.refreshing,
      );

  @override
  List<Object?> get props => [
        items,
        announcements,
        update,
        homeCard,
        newIds,
        showOnHome,
        preview,
        refreshing
      ];
}
