/// Versioned remote knowledge config. Schema first: unknown fields are
/// ignored, a schema mismatch rejects the config, killSwitch stops all
/// learning and remote application in favour of safe defaults.
class GlobalConfig {
  static const int supportedSchemaVersion = 1;

  final int schemaVersion;
  final int version;
  final bool killSwitch;
  final Map<String, String> typoMap;
  final Map<String, String> artistAliases;
  final Map<String, double> weights;

  const GlobalConfig({
    this.schemaVersion = supportedSchemaVersion,
    this.version = 0,
    this.killSwitch = false,
    this.typoMap = const {},
    this.artistAliases = const {},
    this.weights = const {},
  });

  static const safeDefault = GlobalConfig();

  bool get learningEnabled => !killSwitch;

  /// Returns null when the payload must be rejected (keep lastKnownGood).
  static GlobalConfig? tryParse(Map<String, dynamic> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != supportedSchemaVersion) return null;
    Map<String, String> strMap(dynamic v) => v is Map
        ? v.map((k, val) => MapEntry(k.toString(), val.toString()))
        : const {};
    final rawWeights = json['weights'];
    return GlobalConfig(
      schemaVersion: schema,
      version: json['version'] is int ? json['version'] as int : 0,
      killSwitch: json['killSwitch'] == true,
      typoMap: strMap(json['typoMap']),
      artistAliases: strMap(json['artistAliases']),
      weights: rawWeights is Map
          ? rawWeights.map(
              (k, v) => MapEntry(k.toString(), (v as num?)?.toDouble() ?? 0))
          : const {},
    );
  }

  /// Apply a remote config over [lastKnownGood]: rejected or killed
  /// configs never replace safe behaviour.
  static GlobalConfig resolve(GlobalConfig? remote, GlobalConfig lastKnownGood) {
    if (remote == null) return lastKnownGood;
    if (remote.killSwitch) return safeDefault;
    return remote;
  }
}
