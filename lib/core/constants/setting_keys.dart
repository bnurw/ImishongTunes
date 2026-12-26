/// Keys for user-facing settings stored in the database (Isar SettingDB).
/// These replace settings-key constants previously mixed into [GlobalStrConsts].
///
/// Usage:
///   SettingsDAO.getSettingStr(SettingKeys.downQuality, defaultValue: "Medium");
class SettingKeys {
  SettingKeys._();

  // ── App behaviour ───────────────────────────────────────────────────────────
  static const String autoUpdateNotify = "auto_update_notify";
  static const String autoSlideCharts = "auto_slide_charts";

  // ── Playback ────────────────────────────────────────────────────────────────
  static const String strmQuality = "streamQuality";
  static const String autoPlay = "autoPlaySimilarItems";
  static const String autoResolveUnavailableTracks =
      "autoResolveUnavailableTracks";

  // ── Crossfade ───────────────────────────────────────────────────────────────
  /// Crossfade duration in seconds (0 = disabled). Stored as String.
  static const String crossfadeDuration = "crossfadeDuration";

  // ── Equalizer ───────────────────────────────────────────────────────────────
  /// Whether the 10-band EQ is enabled. Stored as bool.
  static const String eqEnabled = "eqEnabled";

  /// JSON-encoded list of 10 gain values (doubles, -15..+15 dB).
  static const String eqBandGains = "eqBandGains";

  /// Name of the currently selected EQ preset (e.g. "Flat", "Rock").
  static const String eqPreset = "eqPreset";

  /// EQ routing mode: 'builtin' (default) uses the in-app EQ.
  /// 'device' disables the in-app EQ so audio passes through unmodified,
  /// allowing the device's system equalizer (e.g. Dolby Atmos, OEM EQ) to
  /// process the audio. Note: switching to 'device' does NOT automatically
  /// activate the system EQ — the user configures it in device Settings.
  static const String eqSource = "eqSource";

  // ── Downloads ───────────────────────────────────────────────────────────────
  static const String downPathSetting = "downloadPath";

  /// Special playlist name for downloaded tracks.
  static const String downloadPlaylist = "_DOWNLOADS";
  static const String downQuality = "downloadQuality";

  // ── Backup ──────────────────────────────────────────────────────────────────
  static const String autoBackup = "autoBackup";

  /// ISO 8601 UTC timestamp of the most recent completed backup.
  /// Used to gate the once-per-24-hours auto-backup check.
  static const String lastBackupTimestamp = "lastBackupTimestamp";

  // ── History ─────────────────────────────────────────────────────────────────
  static const String historyClearTime = "autoHistoryCleanupTime";

  /// Special playlist name for recently played tracks.
  static const String recentlyPlayedPlaylist = "recently_played";

  /// JSON-encoded last queue state for session resume.
  static const String lastQueueState = 'lastQueueState';

  // ── Location / charts ───────────────────────────────────────────────────────
  static const String languageCode = "languageCode";
  static const String autoGetCountry = "autoGetCountry";
  static const String countryCode = "countryCode";
  // Country selection (JSON: code/source/updated_at), cached
  // server sector guidance (JSON), and the pending country
  // upload queue (JSON; guest = device-only pending).
  static const String countrySelection = "countrySelection";
  static const String countrySectorCache = "countrySectorCache";
  static const String countrySyncQueue = "countrySyncQueue";
  static const String chartShowMap = "chartShowMap";

  // ── Lyrics ──────────────────────────────────────────────────────────────────
  static const String autoSaveLyrics = "autoSaveLyrics";

  // ── Discord ─────────────────────────────────────────────────────────────────
  /// JSON-encoded DiscordPresenceSettings (desktop Rich Presence).
  static const String discordPresence = "discordPresence";
  static const String desktopCloseAction = "desktopCloseAction";

  // ── Onboarding / changelogs ─────────────────────────────────────────────────
  /// Tracks the last changelog version the user has read.
  /// Value format: e.g. "v2.11.6+171".
  static const String readChangelogs = "readChangelogs";

  /// The app update ("3.2.0+90") the update dialog was last shown for, so
  /// it appears once per new version instead of on every launch.
  static const String updatePrompted = "updatePrompted";

  // ── Announcements (feed.json) ──────────────────────────────────────────────
  /// JSON FeedMemory: seen / closed / dismissed announcement ids.
  static const String feedMemory = "feedMemory";

  /// Whether announcements may appear as a card on Home.
  static const String feedOnHome = "feedOnHome";

  /// JSON list of server announcement ids swiped away on this device.
  /// Hidden locally only; the announcement stays on the server.
  static const String hiddenServerAnnouncements = "hiddenServerAnnouncements";

  /// JSON list of server announcement ids the user has opened.
  /// Drives the unread red dot on the notification icon; an
  /// announcement counts as seen only when it is opened, not
  /// merely when the inbox is opened.
  static const String seenServerAnnouncements = "seenServerAnnouncements";

  /// ISO 8601 UTC of first launch on this device (install proxy).
  /// Gates announcement delivery timing for brand-new users.
  static const String firstSeenAt = "firstSeenAt";

  /// 'true'/'false': last observed connectivity, so an offline →
  /// online transition while the app was closed still counts.
  static const String lastConnectivityOnline = "lastConnectivityOnline";

  /// ISO 8601 UTC of the last observed offline → online transition.
  static const String lastReconnectAt = "lastReconnectAt";

  /// Whether special-event / win-back system messages are enabled.
  static const String promoNotifications = "promoNotifications";

  /// JSON list of announcement ids already shown as system messages.
  static const String promoNotificationSeenIds = "promoNotificationSeenIds";

  /// Opt-out for local anonymous learning events (default on).
  static const String helpImproveSearch = "helpImproveSearch";

  /// JSON local learning event queue (90-day, FIFO-capped, never sent yet).
  static const String learningEventQueue = "learningEventQueue";

  /// JSON Not-Interested hidden items (video/song/artist scopes).
  static const String hiddenItems = "hiddenItems";

  /// Last feedback prompt time (cooldown).
  static const String feedbackPromptAt = "feedbackPromptAt";

  /// JSON ordered visit history (song, source, time).
  static const String visitHistory = "visitHistory";

  /// JSON map songId -> mood name (user mood votes, offline-safe).
  static const String moodVotes = "moodVotes";

  /// JSON FIFO offline sync queue (Step 7, capped; signed-in only —
  /// guest data never leaves the device).
  static const String syncQueue = "syncQueue";

  /// JSON map songId -> winning mood name, last server read (Step 7;
  /// shown offline / when the server is down).
  static const String moodWinnersCache = "moodWinnersCache";

  /// JSON health counters for self-healing (Step 7, counts only,
  /// no user data).
  static const String healthCounters = "healthCounters";

  /// Whether the first-run plugin repository bootstrap has been completed.
  /// Once true, the bootstrap is never run again even if the user uninstalls plugins.
  static const String repositoriesBootstrapped = "repositoriesBootstrapped";
  static const String appSetupCompleted = "appSetupCompleted";

  /// Whether the first-interface login page has been answered
  /// (signed in, or Continue as Guest). Once true the login gate
  /// never shows again; Settings keeps the sign-in entry.
  static const String loginGateCompleted = "loginGateCompleted";

  // ── Plugins ────────────────────────────────────────────────────────────────
  /// JSON-encoded list of plugin IDs that should auto-load on app startup.
  static const String autoLoadPluginIds = "autoLoadPluginIds";

  /// ID of the content resolver plugin used for home page sections.
  /// Empty string or null = use the first available content resolver.
  static const String homePluginId = "homePluginId";

  /// ID of the content resolver plugin last used for search.
  /// Empty string = use the first available content resolver.
  static const String searchPluginId = "searchPluginId";

  /// JSON-encoded list of content resolver plugin IDs in priority order
  /// for the cross-plugin metadata resolver.
  static const String resolverPriority = "resolverPriority";

  /// JSON-encoded list of lyrics provider plugin IDs in priority order.
  static const String lyricsPriority = "lyricsPriority";

  /// ID of the search suggestion provider plugin.
  /// Empty string = no plugin-based suggestions.
  static const String suggestionPluginId = "suggestionPluginId";

  /// ISO 8601 UTC timestamp of the last repository sync cycle.
  static const String pluginRepositoryLastSync = "pluginRepositoryLastSync";

  // ── Local music ─────────────────────────────────────────────────────────────
  /// JSON-encoded list of directory paths to scan for local audio files.
  static const String localMusicFolders = "localMusicFolders";

  /// Whether to auto-scan local music folders on app startup.
  static const String localMusicAutoScan = "localMusicAutoScan";

  /// ISO 8601 timestamp of the last local music scan.
  static const String localMusicLastScan = "localMusicLastScan";

  /// Special playlist name for locally discovered tracks.
  static const String localMusicPlaylist = "_LOCAL_MUSIC";

  /// Whether to confirm before deleting a local track.
  static const String localMusicConfirmDelete = 'localMusicConfirmDelete';
}

/// Valid values for [SettingKeys.eqSource].
class EqSourceValues {
  EqSourceValues._();

  /// In-app 10-band FFmpeg equalizer (default).
  static const String builtin = 'builtin';

  /// Pass audio through without in-app EQ so the device system EQ can apply.
  static const String device = 'device';
}
