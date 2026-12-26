import 'package:Bloomee/blocs/settings_cubit/cubit/settings_cubit.dart';
import 'package:Bloomee/l10n/language_options.dart';
import 'package:Bloomee/screens/screen/home_views/setting_views/setting_shared_widgets.dart';
import 'package:Bloomee/services/auth_service.dart';
import 'package:flutter/material.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:icons_plus/icons_plus.dart';

/// Language & Country settings.
///
/// Country is OPTIONAL (owner rule): unknown/skip is always
/// allowed, this screen never gates feed, onboarding, or
/// playback, and a set country can be cleared back to unknown
/// from the picker ("Skip for now — no country").
///
/// Layout: two dedicated sections with real breathing room —
/// Language first, then its own Country section (auto-detect,
/// searchable country picker, honest sync-state line) — instead
/// of one combined card where Country was just a third row.
///
/// Sync-state honesty: the line under the country row says only
/// what this UI actually knows.
///  * Guest (not signed in): the choice stays on this device.
///  * Signed in: the choice is saved to the account (the
///    SettingsCubit/server part owns that save; this UI must not
///    ship ahead of it claiming a server save that does not
///    happen yet).
///  * Pending: shown from the moment a country is picked until
///    SettingsState confirms that exact code. If the cubit part
///    later exposes a real sync status (queued / failed /
///    confirmed), drive this line from that instead of the local
///    pending flag — see PART-UI.md.
class CountrySettings extends StatefulWidget {
  const CountrySettings({super.key});

  @override
  State<CountrySettings> createState() => _CountrySettingsState();
}

class _CountrySettingsState extends State<CountrySettings> {
  /// Country code picked in the sheet that SettingsState has not
  /// confirmed yet. Null when nothing is in flight.
  String? _pendingCountryCode;

  String _countryNameFor(String code) {
    if (code.isEmpty) return '';
    for (final entry in countries.entries) {
      if (entry.value == code) return entry.key;
    }
    // A stored code with no name in the map: show the code itself,
    // never a guessed country.
    return code;
  }

  Future<void> _pickCountry(String currentCode) async {
    final cubit = context.read<SettingsCubit>();
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _CountryPickerSheet(selectedCode: currentCode),
    );
    if (!mounted || picked == null) return;
    if (picked == currentCode) return; // no change, nothing pending
    setState(() => _pendingCountryCode = picked);
    cubit.setCountryCode(picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final languageItems = <SettingDropdownItem<String>>[
      SettingDropdownItem<String>(
          value: '', label: l10n.countrySettingSystemDefault),
      ...buildLanguageOptions().map(
        (option) => SettingDropdownItem<String>(
          value: option.code,
          label: option.label,
        ),
      ),
    ];
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      appBar: AppBar(
        backgroundColor: Default_Theme.themeColor,
        surfaceTintColor: Colors.transparent,
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded,
              color: Default_Theme.primaryColor1),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          l10n.countrySettingTitle,
          style: const TextStyle(
            color: Default_Theme.primaryColor1,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ).merge(Default_Theme.secondoryTextStyle),
        ),
      ),
      body: BlocConsumer<SettingsCubit, SettingsState>(
        listenWhen: (prev, curr) => prev.countryCode != curr.countryCode,
        listener: (context, state) {
          if (_pendingCountryCode != null &&
              state.countryCode == _pendingCountryCode) {
            setState(() => _pendingCountryCode = null);
          }
        },
        buildWhen: (prev, curr) =>
            prev.countryCode != curr.countryCode ||
            prev.autoGetCountry != curr.autoGetCountry ||
            prev.languageCode != curr.languageCode,
        builder: (context, state) {
          final currentLanguageCode =
              localeForLanguageCode(state.languageCode)?.toString() ?? '';
          final currentLanguageLabel = languageItems
              .firstWhere(
                (item) => item.value == currentLanguageCode,
                orElse: () => languageItems.first,
              )
              .label;

          final hasCountry = state.countryCode.isNotEmpty;
          final currentCountryName = _countryNameFor(state.countryCode);
          final isPending = _pendingCountryCode != null;
          // Read at build time; re-read on every settings rebuild.
          // AuthService has no stream, so a sign-in/out while this
          // screen is open refreshes on the next settings change.
          final signedIn = AuthService.isSignedIn;

          return ListView(
            padding:
                settingsPagePadding(context, minHorizontal: 16, vertical: 16),
            children: [
              // ── Language ──────────────────────────────────────
              SettingSectionHeader(label: l10n.countrySettingLanguageLabel),
              SettingCard(
                children: [
                  SettingDropdownTile<String>(
                    icon: MingCute.translate_2_line,
                    title: l10n.countrySettingLanguageLabel,
                    subtitle: currentLanguageLabel,
                    value: currentLanguageCode,
                    items: languageItems,
                    onChanged: (newValue) {
                      if (newValue != null) {
                        context.read<SettingsCubit>().setLanguageCode(newValue);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 24),
              // ── Country (dedicated section) ───────────────────
              SettingSectionHeader(label: l10n.countrySettingCountryLabel),
              SettingCard(
                children: [
                  SettingToggleTile(
                    icon: MingCute.location_line,
                    title: l10n.countrySettingAutoDetect,
                    subtitle: l10n.countrySettingAutoDetectSubtitle,
                    value: state.autoGetCountry,
                    onChanged: (value) {
                      // Toggling auto-detect supersedes a manual
                      // pick still in flight.
                      if (_pendingCountryCode != null) {
                        setState(() => _pendingCountryCode = null);
                      }
                      context.read<SettingsCubit>().setAutoGetCountry(value);
                    },
                  ),
                  const SettingDivider(),
                  SettingNavTile(
                    icon: MingCute.globe_line,
                    title: l10n.countrySettingCountryLabel,
                    subtitle: hasCountry
                        ? currentCountryName
                        : 'Optional — not set. Tap to choose, or skip it',
                    badge: hasCountry ? state.countryCode : null,
                    onTap: () => _pickCountry(state.countryCode),
                  ),
                  const SettingDivider(),
                  _CountrySyncStatusRow(
                    signedIn: signedIn,
                    hasCountry: hasCountry,
                    isPending: isPending,
                    pendingCountryName:
                        _countryNameFor(_pendingCountryCode ?? ''),
                    pendingIsClear: _pendingCountryCode == '',
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }
}

/// One honest line about where the country choice lives.
/// No server claim for guests, no "saved" claim before a country
/// is chosen or while a pick is still unconfirmed.
class _CountrySyncStatusRow extends StatelessWidget {
  final bool signedIn;
  final bool hasCountry;
  final bool isPending;
  final String pendingCountryName;

  /// True while a pick of "no country" (clear back to unknown)
  /// is unconfirmed, so the line does not say "saving".
  final bool pendingIsClear;

  const _CountrySyncStatusRow({
    required this.signedIn,
    required this.hasCountry,
    required this.isPending,
    required this.pendingCountryName,
    required this.pendingIsClear,
  });

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final String text;
    if (isPending) {
      icon = Icons.cloud_upload_outlined;
      text = pendingIsClear
          ? 'Clearing your country…'
          : pendingCountryName.isEmpty
              ? 'Saving your country…'
              : 'Saving $pendingCountryName…';
    } else if (!hasCountry) {
      icon = Icons.info_outline_rounded;
      text = signedIn
          ? 'No country set — that is fine. Country is optional '
              'and never blocks listening. Pick one anytime and '
              'it will be saved to your account.'
          : 'No country set — that is fine. Country is optional '
              'and never blocks listening. As a guest, a choice '
              'stays on this device only.';
    } else if (signedIn) {
      icon = Icons.cloud_done_outlined;
      text = 'Saved to your account — it follows you when you sign '
          'in on another device.';
    } else {
      icon = Icons.smartphone_outlined;
      text = 'Guest mode: saved on this device only. Sign in to '
          'save it to your account.';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 18,
            color: Default_Theme.primaryColor2.withValues(alpha: 0.55),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: Default_Theme.secondoryTextStyle.copyWith(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.55),
                fontSize: 13,
                height: 1.45,
              ),
            ),
          ),
          if (isPending) ...[
            const SizedBox(width: 10),
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Default_Theme.primaryColor2.withValues(alpha: 0.55),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Searchable country picker: type to filter by country name or
/// ISO code, tap to select. Reuses the [countries] map below —
/// no second country list to drift out of sync.
class _CountryPickerSheet extends StatefulWidget {
  final String selectedCode;
  const _CountryPickerSheet({required this.selectedCode});

  @override
  State<_CountryPickerSheet> createState() => _CountryPickerSheetState();
}

class _CountryPickerSheetState extends State<_CountryPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<MapEntry<String, String>> get _filtered {
    final q = _query.trim().toLowerCase();
    final entries = countries.entries.toList();
    if (q.isEmpty) return entries;
    return entries
        .where((e) =>
            e.key.toLowerCase().contains(q) || e.value.toLowerCase() == q)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final results = _filtered;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 24),
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: const Color(0xFF141414),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: Default_Theme.primaryColor2.withValues(alpha: 0.08),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 30,
              offset: const Offset(0, -8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'COUNTRY',
                  style: Default_Theme.secondoryTextStyleMedium.copyWith(
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.45),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                style: Default_Theme.secondoryTextStyle.copyWith(
                  color: Default_Theme.primaryColor2,
                  fontSize: 15,
                ),
                decoration: InputDecoration(
                  hintText: 'Search country or code (e.g. Bangladesh, BD)',
                  hintStyle: Default_Theme.secondoryTextStyle.copyWith(
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.4),
                    fontSize: 14,
                  ),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    color: Default_Theme.primaryColor2.withValues(alpha: 0.5),
                    size: 20,
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(
                            Icons.close_rounded,
                            color: Default_Theme.primaryColor2
                                .withValues(alpha: 0.5),
                            size: 18,
                          ),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  filled: true,
                  fillColor:
                      Default_Theme.primaryColor2.withValues(alpha: 0.05),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: Default_Theme.primaryColor2.withValues(alpha: 0.08),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: Default_Theme.primaryColor2.withValues(alpha: 0.35),
                    ),
                  ),
                ),
              ),
            ),
            if (_query.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    // '' = unknown. Distinct from dismissing the
                    // sheet (null = no change): skipping is a
                    // real, allowed choice, never a barrier.
                    onTap: () => Navigator.of(context).pop(''),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      decoration: BoxDecoration(
                        color: widget.selectedCode.isEmpty
                            ? Default_Theme.primaryColor2
                                .withValues(alpha: 0.10)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Default_Theme.primaryColor2
                              .withValues(alpha: 0.08),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.skip_next_rounded,
                            size: 20,
                            color: Default_Theme.primaryColor2
                                .withValues(alpha: 0.7),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Skip for now — no country',
                                  style: Default_Theme
                                      .secondoryTextStyleMedium
                                      .copyWith(
                                    color: Default_Theme.primaryColor2,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Optional. Listening works without '
                                  'it; choose anytime later.',
                                  style: Default_Theme.secondoryTextStyle
                                      .copyWith(
                                    color: Default_Theme.primaryColor2
                                        .withValues(alpha: 0.5),
                                    fontSize: 12,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (widget.selectedCode.isEmpty) ...[
                            const SizedBox(width: 10),
                            const Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: Default_Theme.primaryColor2,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Flexible(
              child: results.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
                      child: Text(
                        'No country matches "${_query.trim()}". '
                        'Try another name or a two-letter code.',
                        textAlign: TextAlign.center,
                        style: Default_Theme.secondoryTextStyle.copyWith(
                          color:
                              Default_Theme.primaryColor2.withValues(alpha: 0.5),
                          fontSize: 14,
                          height: 1.5,
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                      itemCount: results.length,
                      itemBuilder: (context, index) {
                        final entry = results[index];
                        final isSelected = entry.value == widget.selectedCode;
                        return Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: () => Navigator.of(context).pop(entry.value),
                            borderRadius: BorderRadius.circular(16),
                            highlightColor: Default_Theme.primaryColor2
                                .withValues(alpha: 0.05),
                            splashColor: Default_Theme.primaryColor2
                                .withValues(alpha: 0.05),
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 14),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? Default_Theme.primaryColor2
                                        .withValues(alpha: 0.10)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: isSelected
                                      ? Default_Theme.primaryColor2
                                          .withValues(alpha: 0.30)
                                      : Default_Theme.primaryColor2
                                          .withValues(alpha: 0.04),
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      entry.key,
                                      style: Default_Theme
                                          .secondoryTextStyleMedium
                                          .copyWith(
                                        color: isSelected
                                            ? Default_Theme.primaryColor2
                                            : Default_Theme.primaryColor2
                                                .withValues(alpha: 0.75),
                                        fontSize: 15,
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    entry.value,
                                    style: Default_Theme.secondoryTextStyle
                                        .copyWith(
                                      color: Default_Theme.primaryColor2
                                          .withValues(alpha: 0.45),
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (isSelected) ...[
                                    const SizedBox(width: 10),
                                    const Icon(
                                      Icons.check_rounded,
                                      size: 18,
                                      color: Default_Theme.primaryColor2,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

final Map<String, String> countries = {
  'Afghanistan': 'AF',
  'Albania': 'AL',
  'Algeria': 'DZ',
  'Andorra': 'AD',
  'Angola': 'AO',
  'Antigua and Barbuda': 'AG',
  'Argentina': 'AR',
  'Armenia': 'AM',
  'Australia': 'AU',
  'Austria': 'AT',
  'Azerbaijan': 'AZ',
  'Bahamas': 'BS',
  'Bahrain': 'BH',
  'Bangladesh': 'BD',
  'Barbados': 'BB',
  'Belarus': 'BY',
  'Belgium': 'BE',
  'Belize': 'BZ',
  'Benin': 'BJ',
  'Bhutan': 'BT',
  'Bolivia': 'BO',
  'Bosnia and Herzegovina': 'BA',
  'Botswana': 'BW',
  'Brazil': 'BR',
  'Brunei': 'BN',
  'Bulgaria': 'BG',
  'Burkina Faso': 'BF',
  'Burundi': 'BI',
  'Cabo Verde': 'CV',
  'Cambodia': 'KH',
  'Cameroon': 'CM',
  'Canada': 'CA',
  'Central African Republic': 'CF',
  'Chad': 'TD',
  'Chile': 'CL',
  'China': 'CN',
  'Colombia': 'CO',
  'Comoros': 'KM',
  'Congo': 'CG',
  'Costa Rica': 'CR',
  'Croatia': 'HR',
  'Cuba': 'CU',
  'Cyprus': 'CY',
  'Czechia': 'CZ',
  'Denmark': 'DK',
  'Djibouti': 'DJ',
  'Dominica': 'DM',
  'Dominican Republic': 'DO',
  'Ecuador': 'EC',
  'Egypt': 'EG',
  'El Salvador': 'SV',
  'Equatorial Guinea': 'GQ',
  'Eritrea': 'ER',
  'Estonia': 'EE',
  'Eswatini': 'SZ',
  'Ethiopia': 'ET',
  'Fiji': 'FJ',
  'Finland': 'FI',
  'France': 'FR',
  'Gabon': 'GA',
  'Gambia': 'GM',
  'Georgia': 'GE',
  'Germany': 'DE',
  'Ghana': 'GH',
  'Greece': 'GR',
  'Grenada': 'GD',
  'Guatemala': 'GT',
  'Guinea': 'GN',
  'Guinea-Bissau': 'GW',
  'Guyana': 'GY',
  'Haiti': 'HT',
  'Honduras': 'HN',
  'Hungary': 'HU',
  'Iceland': 'IS',
  'India': 'IN',
  'Indonesia': 'ID',
  'Iran': 'IR',
  'Iraq': 'IQ',
  'Ireland': 'IE',
  'Israel': 'IL',
  'Italy': 'IT',
  'Jamaica': 'JM',
  'Japan': 'JP',
  'Jordan': 'JO',
  'Kazakhstan': 'KZ',
  'Kenya': 'KE',
  'Kiribati': 'KI',
  'Korea, North': 'KP',
  'Korea, South': 'KR',
  'Kosovo': 'XK',
  'Kuwait': 'KW',
  'Kyrgyzstan': 'KG',
  'Laos': 'LA',
  'Latvia': 'LV',
  'Lebanon': 'LB',
  'Lesotho': 'LS',
  'Liberia': 'LR',
  'Libya': 'LY',
  'Liechtenstein': 'LI',
  'Lithuania': 'LT',
  'Luxembourg': 'LU',
  'Madagascar': 'MG',
  'Malawi': 'MW',
  'Malaysia': 'MY',
  'Maldives': 'MV',
  'Mali': 'ML',
  'Malta': 'MT',
  'Marshall Islands': 'MH',
  'Mauritania': 'MR',
  'Mauritius': 'MU',
  'Mexico': 'MX',
  'Micronesia': 'FM',
  'Moldova': 'MD',
  'Monaco': 'MC',
  'Mongolia': 'MN',
  'Montenegro': 'ME',
  'Morocco': 'MA',
  'Mozambique': 'MZ',
  'Myanmar': 'MM',
  'Namibia': 'NA',
  'Nauru': 'NR',
  'Nepal': 'NP',
  'Netherlands': 'NL',
  'New Zealand': 'NZ',
  'Nicaragua': 'NI',
  'Niger': 'NE',
  'Nigeria': 'NG',
  'North Macedonia': 'MK',
  'Norway': 'NO',
  'Oman': 'OM',
  'Pakistan': 'PK',
  'Palau': 'PW',
  'Palestine': 'PS',
  'Panama': 'PA',
  'Papua New Guinea': 'PG',
  'Paraguay': 'PY',
  'Peru': 'PE',
  'Philippines': 'PH',
  'Poland': 'PL',
  'Portugal': 'PT',
  'Qatar': 'QA',
  'Romania': 'RO',
  'Russia': 'RU',
  'Rwanda': 'RW',
  'Saint Kitts and Nevis': 'KN',
  'Saint Lucia': 'LC',
  'Saint Vincent and the Grenadines': 'VC',
  'Samoa': 'WS',
  'San Marino': 'SM',
  'Sao Tome and Principe': 'ST',
  'Saudi Arabia': 'SA',
  'Senegal': 'SN',
  'Serbia': 'RS',
  'Seychelles': 'SC',
  'Sierra Leone': 'SL',
  'Singapore': 'SG',
  'Slovakia': 'SK',
  'Slovenia': 'SI',
  'Solomon Islands': 'SB',
  'Somalia': 'SO',
  'South Africa': 'ZA',
  'South Sudan': 'SS',
  'Spain': 'ES',
  'Sri Lanka': 'LK',
  'Sudan': 'SD',
  'Suriname': 'SR',
  'Sweden': 'SE',
  'Switzerland': 'CH',
  'Syria': 'SY',
  'Taiwan': 'TW',
  'Tajikistan': 'TJ',
  'Tanzania': 'TZ',
  'Thailand': 'TH',
  'Timor-Leste': 'TL',
  'Togo': 'TG',
  'Tonga': 'TO',
  'Trinidad and Tobago': 'TT',
  'Tunisia': 'TN',
  'Turkey': 'TR',
  'Turkmenistan': 'TM',
  'Tuvalu': 'TV',
  'Uganda': 'UG',
  'Ukraine': 'UA',
  'United Arab Emirates': 'AE',
  'United Kingdom': 'GB',
  'United States': 'US',
  'Uruguay': 'UY',
  'Uzbekistan': 'UZ',
  'Vanuatu': 'VU',
  'Vatican City': 'VA',
  'Venezuela': 'VE',
  'Vietnam': 'VN',
  'Yemen': 'YE',
  'Zambia': 'ZM',
  'Zimbabwe': 'ZW',
  // Add more countries and their ISO alpha-2 codes here
};
