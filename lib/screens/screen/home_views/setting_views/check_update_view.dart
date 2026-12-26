import 'package:Bloomee/services/bloomee_updater_tools.dart';
import 'package:flutter/material.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/utils/url_launcher.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:open_filex/open_filex.dart';

class CheckUpdateView extends StatefulWidget {
  const CheckUpdateView({super.key});

  @override
  State<CheckUpdateView> createState() => _CheckUpdateViewState();
}

class _CheckUpdateViewState extends State<CheckUpdateView> {
  double? _downloadProgress;

  // Created once: building the future in build() re-ran the update
  // check (and reset the result) on every download-progress rebuild.
  late final Future<Map<String, dynamic>> _updates =
      getAppUpdates(force: true);

  Widget _legacyNotice(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
      child: Text(
        l10n.updateLegacyInstallNotice,
        textAlign: TextAlign.center,
        style: TextStyle(
                color: Default_Theme.primaryColor2.withValues(alpha: 0.75),
                fontSize: 13)
            .merge(Default_Theme.tertiaryTextStyle),
      ),
    );
  }

  Future<void> _downloadAndInstall(
    String url, {
    required String version,
    required String build,
  }) async {
    // Reuse a cached APK only when it provably belongs to this exact
    // release; a stale/partial file is deleted and downloaded fresh.
    final cached = await validCachedUpdateApk(
      url: url,
      version: version,
      build: build,
    );
    if (cached != null) {
      await OpenFilex.open(cached);
      return;
    }
    if (!mounted) return;
    setState(() => _downloadProgress = 0);
    try {
      final path = await downloadUpdateApk(
        url,
        version: version,
        build: build,
        onProgress: (progress) {
          if (mounted) setState(() => _downloadProgress = progress);
        },
      );
      if (mounted) setState(() => _downloadProgress = null);
      await OpenFilex.open(path);
    } catch (_) {
      if (mounted) setState(() => _downloadProgress = null);
      launchExternalUrl(Uri.parse(url));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(
          l10n.updateCheckTitle,
          style: const TextStyle(
                  color: Default_Theme.primaryColor1,
                  fontSize: 20,
                  fontWeight: FontWeight.bold)
              .merge(Default_Theme.secondoryTextStyle),
        ),
      ),
      body: Center(
        child: FutureBuilder(
          future: _updates,
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              if (!snapshot.data?["results"]) {
                return Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Spacer(),
                    Text(
                      l10n.updateUpToDate,
                      style: const TextStyle(
                              color: Colors.white, fontSize: 20)
                          .merge(Default_Theme.secondoryTextStyleMedium),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(5.0),
                      child: FilledButton(
                        onPressed: () {
                          launchExternalUrl(Uri.parse(
                              "https://github.com/bnurw/ImishongTunes/releases"));
                        },
                        child: SizedBox(
                          // width: 150,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                FontAwesome.github_alt_brand,
                                size: 25,
                              ),
                              Padding(
                                padding: const EdgeInsets.only(left: 5),
                                child: Text(
                                  l10n.updateViewPreRelease,
                                  style: const TextStyle(fontSize: 17).merge(
                                      Default_Theme.secondoryTextStyleMedium),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (snapshot.data?["legacyAppInstalled"] == true)
                      _legacyNotice(l10n),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.only(top: 20),
                      child: Text(
                        l10n.updateCurrentVersion(
                            snapshot.data?["currVer"] ?? '',
                            snapshot.data?["currBuild"] ?? ''),
                        style: TextStyle(
                                color: Default_Theme.primaryColor2
                                    .withValues(alpha: 0.5),
                                fontSize: 12)
                            .merge(Default_Theme.tertiaryTextStyle),
                      ),
                    ),
                  ],
                );
              } else {
                return Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Spacer(),
                    Text(
                      l10n.updateNewVersionAvailable,
                      style: const TextStyle(
                              color: Colors.white, fontSize: 20)
                          .merge(Default_Theme.tertiaryTextStyle),
                      textAlign: TextAlign.center,
                    ),
                    Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Text(
                        l10n.updateVersion(snapshot.data?["newVer"] ?? '',
                            snapshot.data?["newBuild"] ?? ''),
                        style: TextStyle(
                                color: Default_Theme.primaryColor1
                                    .withValues(alpha: 0.8),
                                fontSize: 16)
                            .merge(Default_Theme.tertiaryTextStyle),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: FilledButton(
                        onPressed: _downloadProgress != null
                            ? null
                            : () => _downloadAndInstall(
                                  snapshot.data?["download_url"] ?? '',
                                  version:
                                      snapshot.data?["newVer"]?.toString() ??
                                          '',
                                  build:
                                      snapshot.data?["newBuild"]?.toString() ??
                                          '',
                                ),
                        child: SizedBox(
                          width: 150,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                  _downloadProgress != null
                                      ? Icons.downloading_rounded
                                      : Icons.system_update_rounded,
                                  size: 25),
                              Text(
                                l10n.updateDownloadNow,
                                style: const TextStyle(fontSize: 17).merge(
                                    Default_Theme.secondoryTextStyleMedium),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_downloadProgress != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 32, vertical: 8),
                        child: Column(
                          children: [
                            LinearProgressIndicator(
                              value: _downloadProgress! > 0
                                  ? _downloadProgress
                                  : null,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${(_downloadProgress! * 100).round()}%',
                              style: TextStyle(
                                      color: Default_Theme.primaryColor1
                                          .withValues(alpha: 0.8),
                                      fontSize: 13)
                                  .merge(Default_Theme.tertiaryTextStyle),
                            ),
                          ],
                        ),
                      ),
                    if (snapshot.data?["legacyAppInstalled"] == true)
                      _legacyNotice(l10n),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.only(top: 20),
                      child: Text(
                        l10n.updateCurrentVersion(
                            snapshot.data?["currVer"] ?? '',
                            snapshot.data?["currBuild"] ?? ''),
                        style: TextStyle(
                                color: Default_Theme.primaryColor2
                                    .withValues(alpha: 0.5),
                                fontSize: 12)
                            .merge(Default_Theme.tertiaryTextStyle),
                      ),
                    ),
                  ],
                );
              }
            } else {
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Padding(
                    padding: EdgeInsets.all(15.0),
                    child: SizedBox(
                        height: 50,
                        width: 50,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                        )),
                  ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      return SizedBox(
                        width: constraints.maxWidth * 0.6,
                        child: Text(l10n.updateChecking,
                            style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 20)
                                .merge(Default_Theme.tertiaryTextStyle),
                            textAlign: TextAlign.center),
                      );
                    },
                  )
                ],
              );
            }
          },
        ),
      ),
    );
  }
}
