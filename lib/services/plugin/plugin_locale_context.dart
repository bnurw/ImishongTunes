/// Country/language context carried to the plugin boundary.
///
/// Pure value object, no I/O. Unknown is explicit: a null field
/// means "we do not know", never a guessed default. In
/// particular a Bangladeshi user whose geo lookup failed stays
/// unknown (null) instead of silently becoming India, and a
/// stored BD stays BD.
///
/// At HEAD caa3f67 the generated plugin protocol has no
/// country/language field (see PluginService.execute), so this
/// context currently drives cache keys and is ready to forward
/// from that one boundary when Rust/.bex supports it. It must
/// never be faked into a search query or section title.
class PluginLocaleContext {
  /// Effective country for the plugin boundary: the server
  /// sector country when present (server priority governs),
  /// else the user's stored selection, else device, else null
  /// (unknown). Soft context only — never a feed filter.
  final String? countryCode;

  /// Server-decided sector country, or null when the server has
  /// not placed this user in a sector (guest/unknown/offline).
  final String? sectorCountryCode;

  /// BCP-47-ish language tag as stored (e.g. 'bn', 'en'), or
  /// null when unknown. This is the app/UI language the user
  /// chose; it is NOT a music-language taste signal and must
  /// not feed taste ranking/trending titles.
  final String? languageCode;

  const PluginLocaleContext(
      {this.countryCode, this.sectorCountryCode, this.languageCode});

  static const unknown = PluginLocaleContext();

  bool get hasAny => countryCode != null || languageCode != null;

  /// Stable cache-key fragment. Unknown is its own bucket, so
  /// unknown-sector cached home sections are never served as
  /// BD (or any known country), and vice versa.
  String get cacheKeyPart =>
      '${countryCode ?? 'unknown-country'}:${sectorCountryCode ?? 'no-sector'}:${languageCode ?? 'unknown-language'}';

  /// Build from stored settings values (''/null = unknown).
  /// [deviceCountryCode] is only a fallback when nothing is
  /// stored; a stored code always wins and is never replaced
  /// by a guess.
  factory PluginLocaleContext.resolve({
    String? storedCountryCode,
    String? storedLanguageCode,
    String? deviceCountryCode,
    String? sectorCountryCode,
  }) {
    final sector = normalizeCountryCode(sectorCountryCode);
    return PluginLocaleContext(
      // Server sector first; selection is the fallback input,
      // not the primary authority. Unknown stays unknown.
      countryCode: sector ??
          normalizeCountryCode(storedCountryCode) ??
          normalizeCountryCode(deviceCountryCode),
      sectorCountryCode: sector,
      languageCode: normalizeLanguageCode(storedLanguageCode),
    );
  }

  /// 'bd'/' BD ' -> 'BD'; '', null, 'Bangladesh', 'B1' -> null.
  static String? normalizeCountryCode(String? value) {
    final cleaned =
        (value ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    // Reject anything that was not already a 2-letter code
    // (e.g. 'Bangladesh' cleans to 10 letters, not 'BD').
    return cleaned.length == 2 &&
            (value ?? '').trim().length == 2
        ? cleaned
        : null;
  }

  /// ' BN ' -> 'bn', 'en-US' -> 'en-us'; ''/null/garbage -> null.
  static String? normalizeLanguageCode(String? value) {
    final cleaned = (value ?? '').trim().toLowerCase();
    if (cleaned.isEmpty) return null;
    if (!RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})*$').hasMatch(cleaned)) {
      return null;
    }
    return cleaned;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginLocaleContext &&
          countryCode == other.countryCode &&
          sectorCountryCode == other.sectorCountryCode &&
          languageCode == other.languageCode;

  @override
  int get hashCode =>
      Object.hash(countryCode, sectorCountryCode, languageCode);

  @override
  String toString() =>
      'PluginLocaleContext(country: ${countryCode ?? 'unknown'}, '
      'sector: ${sectorCountryCode ?? 'none'}, '
      'language: ${languageCode ?? 'unknown'})';
}
