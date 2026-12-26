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
    if ([typo, aliases, smart, content, trending, nonMusic, disabled,
        coPlay, related].any((v) => v == null)) {
      return null; // one bad field rejects the whole config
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
