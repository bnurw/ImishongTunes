/// Versioned remote knowledge config (Step 5, plan 2.7).
/// Strict validation: schema must be compatible, every known field must
/// have the right type and an in-range value, and ONE bad value rejects
/// the WHOLE config (no partial apply; previous good config stays).
/// Unknown fields are ignored for forward compatibility, but a known
/// field with a wrong type is never coerced. [killSwitch] stops learning
/// and remote application; [disabledModules] disables only named modules,
/// never the whole app or playback.
class GlobalConfig {
  static const int supportedSchemaVersion = 1;

  final int schemaVersion;
  final int version;
  final bool killSwitch;
  final Map<String, String> typoMap;
  final Map<String, String> artistAliases;
  final Map<String, double> weights;
  final List<String> trendingTerms;
  final Map<String, List<String>> coPlayEdges;
  final Map<String, List<String>> relatedArtists;
  final Map<String, String> smartReplaceOverrides;
  final Map<String, String> contentTypeOverrides;
  final List<String> nonMusicChannelIds;
  final Set<String> disabledModules;

  /// Feed-mix probe (Nur audit 2026-12-26): interleave weaker-match
  /// tracks into personalized shelves (see feed_composition.dart).
  /// DEFAULT OFF: leading a shelf with weaker matches is a visible UX
  /// change, so it stays off until Nur approves it on device; only a
  /// validated remote config (or a future in-app toggle he approves)
  /// may turn it on. A non-bool value rejects the whole config.
  final bool feedMixProbe;

  /// P0-1 active vs programmed play weights (audit 2026-12-26).
  /// Active is the reference (1.0); a programmed complete/repeat
  /// moves taste by [programmedPlayWeight] of an active one.
  /// Range-validated; programmed must not exceed active.
  final double activePlayWeight;
  final double programmedPlayWeight;

  /// P0-2 artist segments (Nur 2026-12-26: thresholds configurable,
  /// not hardcoded): moderate from [moderateListenerMin] active
  /// plays/30d, super above [superListenerThreshold] (Spotify's
  /// >15; defaults 3/15). Computed on device, never stored.
  /// The count compared against them is recency-weighted with
  /// [segmentRecencyHalfLifeDays] decay (see listener_signals.dart
  /// weightedActivePlays) so old interest fades instead of
  /// suppressing new interest at full strength. All three fields
  /// are validated whole-or-reject like every other known field:
  /// one bad value keeps the previous good config.
  final int moderateListenerMin;
  final int superListenerThreshold;
  final double segmentRecencyHalfLifeDays;

  /// P0-3 quality gate (spam-filter lite). Title-spam terms are
  /// remote-tunable; a title needs >=2 distinct terms to demote,
  /// so a lone legitimate "slowed" version is untouched.
  /// [qualityGateBurstThreshold]: tracks by one artist allowed in
  /// one section before the excess is demoted (never dropped).
  final List<String> qualityGateSpamTerms;
  final int qualityGateBurstThreshold;
  final double qualityGateDemotePenalty;
  final int qualityGateDuplicateToleranceSec;

  static const defaultQualityGateSpamTerms = [
    'slowed', 'reverb', '8d', 'bass boosted', 'sped up', 'nightcore',
    'slowed down', 'speed up',
  ];

  const GlobalConfig({
    this.schemaVersion = supportedSchemaVersion,
    this.version = 0,
    this.killSwitch = false,
    this.typoMap = const {},
    this.artistAliases = const {},
    this.weights = const {},
    this.trendingTerms = const [],
    this.coPlayEdges = const {},
    this.relatedArtists = const {},
    this.smartReplaceOverrides = const {},
    this.contentTypeOverrides = const {},
    this.nonMusicChannelIds = const [],
    this.disabledModules = const {},
    this.feedMixProbe = false,
    this.activePlayWeight = 1.0,
    this.programmedPlayWeight = 0.6,
    this.moderateListenerMin = 3,
    this.superListenerThreshold = 15,
    this.segmentRecencyHalfLifeDays = 14.0,
    this.qualityGateSpamTerms = defaultQualityGateSpamTerms,
    this.qualityGateBurstThreshold = 8,
    this.qualityGateDemotePenalty = 0.35,
    this.qualityGateDuplicateToleranceSec = 2,
  });

  static const safeDefault = GlobalConfig();

  bool get learningEnabled => !killSwitch;

  /// Module-level disable: only the named module stops. Playback is
  /// never a disableable module (playback isolation, plan 2.10).
  bool moduleEnabled(String module) =>
      module == 'playback' || !disabledModules.contains(module);

  /// Returns null when the payload must be rejected (keep lastKnownGood).
  /// Strict: wrong type / out-of-range anywhere rejects everything.
  static GlobalConfig? tryParse(Map<String, dynamic> json) {
    final schema = json['schemaVersion'];
    // Compatible = same major schema this build understands.
    if (schema is! int || schema != supportedSchemaVersion) return null;
    final version = json['version'];
    if (version != null && (version is! int || version < 0)) return null;
    final kill = json['killSwitch'];
    if (kill != null && kill is! bool) return null;
    final mixProbe = json['feedMixProbe'];
    if (mixProbe != null && mixProbe is! bool) return null;

    // P0 numeric fields: wrong type or out of range rejects the
    // WHOLE config (Step 5 rule), previous good config stays.
    double? numField(String key, double lo, double hi) {
      final v = json[key];
      if (v == null) return null;
      if (v is! num || !v.isFinite || v < lo || v > hi) return -1;
      return v.toDouble();
    }

    int? intField(String key, int lo, int hi) {
      final v = json[key];
      if (v == null) return null;
      if (v is! int || v < lo || v > hi) return -1;
      return v;
    }

    final activeW = numField('activePlayWeight', 0.5, 2.0);
    final programmedW = numField('programmedPlayWeight', 0.05, 1.0);
    final moderateMin = intField('moderateListenerMin', 2, 50);
    final superThreshold = intField('superListenerThreshold', 5, 100);
    // Decay half-life in days: at least a day (no cliff), at most
    // twice the 30-day segment window (decay must still bite).
    final segmentHalfLife =
        numField('segmentRecencyHalfLifeDays', 1.0, 60.0);
    final burst = intField('qualityGateBurstThreshold', 3, 100);
    final demote = numField('qualityGateDemotePenalty', 0.0, 2.0);
    final dupTolerance =
        intField('qualityGateDuplicateToleranceSec', 0, 10);
    if ([activeW, programmedW, demote, segmentHalfLife]
            .any((v) => v == -1) ||
        [moderateMin, superThreshold, burst, dupTolerance]
            .any((v) => v == -1)) {
      return null;
    }
    // Cross-field sanity: programmed never outweighs active, and
    // the moderate band must sit below the super threshold.
    if ((programmedW ?? 0.6) > (activeW ?? 1.0)) return null;
    if ((moderateMin ?? 3) > (superThreshold ?? 15)) return null;

    Map<String, String>? strMap(String key) {
      final v = json[key];
      if (v == null) return const {};
      if (v is! Map) return null;
      final out = <String, String>{};
      for (final e in v.entries) {
        if (e.key is! String || e.value is! String) return null;
        out[e.key as String] = e.value as String;
      }
      return out;
    }

    List<String>? strList(String key, {int max = 500}) {
      final v = json[key];
      if (v == null) return const [];
      if (v is! List || v.length > max) return null;
      if (v.any((e) => e is! String)) return null;
      return List<String>.from(v);
    }

    Map<String, List<String>>? listMap(String key) {
      final v = json[key];
      if (v == null) return const {};
      if (v is! Map) return null;
      final out = <String, List<String>>{};
      for (final e in v.entries) {
        if (e.key is! String || e.value is! List) return null;
        if ((e.value as List).any((x) => x is! String)) return null;
        out[e.key as String] = List<String>.from(e.value as List);
      }
      return out;
    }

    final weights = <String, double>{};
    final rawWeights = json['weights'];
    if (rawWeights != null) {
      if (rawWeights is! Map) return null;
      for (final e in rawWeights.entries) {
        final v = e.value;
        // Range: weights are bounded multipliers, never NaN/infinite.
        if (e.key is! String || v is! num || !v.isFinite) return null;
        if (v < -20 || v > 20) return null;
        weights[e.key as String] = v.toDouble();
      }
    }
    final typo = strMap('typoMap');
    final aliases = strMap('artistAliases');
    final smart = strMap('smartReplaceOverrides');
    final content = strMap('contentTypeOverrides');
    final trending = strList('trendingTerms');
    final nonMusic = strList('nonMusicChannelIds');
    final disabled = strList('disabledModules', max: 64);
    final coPlay = listMap('coPlayEdges');
    final related = listMap('relatedArtists');
    final spamTerms = strList('qualityGateSpamTerms', max: 64);
    if ([typo, aliases, smart, content, trending, nonMusic, disabled,
        coPlay, related, spamTerms].any((v) => v == null)) {
      return null; // one bad field rejects the whole config
    }
    // Spam terms must be usable match strings, not blanks/blobs.
    if (spamTerms!.any((t) => t.trim().isEmpty || t.length > 40)) {
      return null;
    }
    return GlobalConfig(
      schemaVersion: schema,
      version: (version as int?) ?? 0,
      killSwitch: kill == true,
      typoMap: typo!,
      artistAliases: aliases!,
      trendingTerms: trending!,
      coPlayEdges: coPlay!,
      relatedArtists: related!,
      smartReplaceOverrides: smart!,
      contentTypeOverrides: content!,
      nonMusicChannelIds: nonMusic!,
      disabledModules: disabled!.toSet(),
      weights: weights,
      feedMixProbe: mixProbe == true,
      activePlayWeight: activeW ?? 1.0,
      programmedPlayWeight: programmedW ?? 0.6,
      moderateListenerMin: moderateMin ?? 3,
      superListenerThreshold: superThreshold ?? 15,
      segmentRecencyHalfLifeDays: segmentHalfLife ?? 14.0,
      // Absent field keeps the built-in list; an explicit empty
      // list is a deliberate remote "no title-spam demotion".
      qualityGateSpamTerms: json['qualityGateSpamTerms'] == null
          ? defaultQualityGateSpamTerms
          : spamTerms!,
      qualityGateBurstThreshold: burst ?? 8,
      qualityGateDemotePenalty: demote ?? 0.35,
      qualityGateDuplicateToleranceSec: dupTolerance ?? 2,
    );
  }

  /// Apply a remote config over [lastKnownGood]: rejected or killed
  /// configs never replace safe behaviour.
  static GlobalConfig resolve(GlobalConfig? remote, GlobalConfig lastKnownGood) {
    if (remote == null) return lastKnownGood;
    if (remote.killSwitch) return safeDefault;
    // Never accept a stale/older version over a newer validated one.
    if (remote.version < lastKnownGood.version) return lastKnownGood;
    return remote;
  }
}
