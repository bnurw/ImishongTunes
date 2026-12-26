import 'dart:convert';
import 'dart:developer';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/utils/app_distribution.dart';
import 'package:Bloomee/services/db/db_provider.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Application ID of builds up to v3.1.3+10. The rebrand changed it to
/// [currentPackageId]; Android treats a different application ID as a
/// different app, so the first install of the new ID shows "Install",
/// never "Update", and data does not carry over. That cannot be fixed
/// from inside the app — only detected and explained honestly. Future
/// releases keep [currentPackageId], so they update in place.
const legacyPackageId = 'ls.bloomee.musicplayer';
const currentPackageId = 'com.imishong.tunes';

const _packageChannel = MethodChannel('com.imishong.tunes/package');

/// True when the pre-rebrand app is still installed beside this one.
/// Fail-open: any platform/channel error reads as "not present".
Future<bool> isLegacyAppInstalled() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _packageChannel.invokeMethod<bool>(
          'isPackageInstalled',
          {'package': legacyPackageId},
        ) ??
        false;
  } catch (_) {
    return false;
  }
}

bool isUpdateAvailable(
    String currentVer, String currentBuild, String newVer, String newBuild,
    {bool checkBuild = true}) {
  // Normalize versions and builds and compare component-wise.
  List<int> parseVersion(String v) {
    v = v.replaceFirst(RegExp(r'^v'), '');
    final parts = v.split('.');
    return parts.map((p) {
      final m = RegExp(r'^(\d+)').firstMatch(p);
      return m != null ? int.parse(m.group(1)!) : 0;
    }).toList();
  }

  List<int> currentParts = parseVersion(currentVer);
  List<int> newParts = parseVersion(newVer);

  final maxLen = currentParts.length > newParts.length
      ? currentParts.length
      : newParts.length;
  for (int i = 0; i < maxLen; i++) {
    final cur = i < currentParts.length ? currentParts[i] : 0;
    final neu = i < newParts.length ? newParts[i] : 0;
    if (neu > cur) return true;
    if (neu < cur) return false;
  }

  if (checkBuild && !Platform.isLinux) {
    int parseBuild(String b) {
      try {
        final parsed = int.parse(b);
        return parsed > 1000 ? parsed % 1000 : parsed;
      } catch (_) {
        final m = RegExp(r'(\d+)').firstMatch(b);
        return m != null ? int.parse(m.group(1)!) : 0;
      }
    }

    final curBuild = parseBuild(currentBuild);
    final newBuildNum = parseBuild(newBuild);
    if (newBuildNum > curBuild) return true;
    if (newBuildNum < curBuild) return false;
  }

  return false;
}


Future<Map<String, dynamic>> githubUpdate(
    {Duration timeout = const Duration(seconds: 6)}) async {
  const url =
      'https://api.github.com/repos/bnurw/ImishongTunes/releases/latest';
  PackageInfo packageInfo = await PackageInfo.fromPlatform();
  try {
    final response = await http.get(Uri.parse(url)).timeout(timeout);
    log("GitHub response status code: ${response.statusCode}",
        name: 'UpdaterTools');
    if (response.statusCode == 200) {
      final Map<String, dynamic> data = json.decode(response.body);
      final tag = (data['tag_name'] as String?) ?? '';
      // tag might be like v2.7.11+12 or v2.7.11
      final tagParts = tag.split('+');
      final versionPart =
          tagParts.isNotEmpty ? tagParts[0].replaceFirst('v', '') : '';
      final buildPart = tagParts.length > 1 ? tagParts[1] : '';

      // Attempt to extract download url from assets if possible
      String? download = extractUpUrl(data);
      download ??= data['html_url'] ?? '';

      return {
        'source': 'github',
        'legacyAppInstalled': await isLegacyAppInstalled(),
        'newVer': versionPart,
        'newBuild': buildPart,
        'download_url': download,
        'currVer': packageInfo.version,
        'currBuild': (int.tryParse(packageInfo.buildNumber) ?? 0) > 1000
            ? ((int.tryParse(packageInfo.buildNumber) ?? 0) % 1000).toString()
            : packageInfo.buildNumber,
        'results': isUpdateAvailable(
          packageInfo.version,
          packageInfo.buildNumber,
          versionPart.isNotEmpty ? versionPart : '0.0.0',
          buildPart.isNotEmpty ? buildPart : '0',
          checkBuild: true,
        ),
      };
    } else {
      throw Exception('GitHub returned ${response.statusCode}');
    }
  } catch (e, st) {
    log('GitHub update check failed: $e\n$st', name: 'UpdaterTools');
    rethrow;
  }
}

Future<Map<String, dynamic>>? _sessionCheck;

/// The update check, run once per session and shared by every caller (the
/// startup dialog, the inbox, the "Check for updates" page). [force] asks
/// again, e.g. when the user opens that page.
Future<Map<String, dynamic>> getAppUpdates({bool force = false}) {
  if (force || _sessionCheck == null) _sessionCheck = _checkForUpdates();
  return _sessionCheck!;
}

/// GitHub only; returns a consistent map.
Future<Map<String, dynamic>> _checkForUpdates() async {

  Map<String, dynamic> updates;
  if (AppDistribution.updatesManagedExternally) {
    // Store installs update through the Store; never point at other builds.
    final packageInfo = await PackageInfo.fromPlatform();
    updates = {
      'results': false,
      'currVer': packageInfo.version,
      'currBuild': packageInfo.buildNumber,
      'newVer': packageInfo.version,
      'newBuild': packageInfo.buildNumber,
      'source': 'store',
    };
  } else {
    try {
      updates = await githubUpdate();
    } catch (e) {
      log('GitHub check failed: $e', name: 'UpdaterTools');
      {
        // Final fallback: return structured failure map with current info
        try {
          final packageInfo = await PackageInfo.fromPlatform();
          updates = {
            'results': false,
            'error': 'Failed to check remote releases',
            'currVer': packageInfo.version,
            'currBuild': packageInfo.buildNumber,
            'source': 'none',
          };
        } catch (e3) {
          updates = {
            'results': false,
            'error':
                'Failed to check remote releases and failed to read local package info',
            'source': 'none',
          };
        }
      }
    }
  }

  try {
    // Contains the latest changelog read by the user. [eg. v2.11.6+171] (can be null)
    final readChangelogs = await SettingsDAO(DBProvider.db)
        .getSettingStr(SettingKeys.readChangelogs);
    final currVer = "v${updates['currVer']}";
    final newVer = "v${updates['newVer']}";

    log('Current version: $currVer, New version: $newVer, Read changelogs: $readChangelogs',
        name: 'UpdaterTools');

    if (currVer == newVer &&
        (readChangelogs == null || readChangelogs != currVer)) {
      final changelogText = await fetchChangelog();
      updates['changelogs'] = changelogText;
    } else {
      updates['changelogs'] = null;
    }
  } catch (e, st) {
    log('Attaching changelog failed: $e\n$st', name: 'UpdaterTools');
    updates['changelogs'] = null;
  }

  // log('Update check completed: $updates', name: 'UpdaterTools');

  return updates;
}

/// Fetch the project's CHANGELOG.md from the hosted GitHub Pages site.
/// Returns the changelog text on success, or null on any failure.
Future<String?> fetchChangelog(
    {Duration timeout = const Duration(seconds: 6)}) async {
  const changelogUrl =
      'https://raw.githubusercontent.com/bnurw/ImishongTunes/main/CHANGELOG.md';
  try {
    final response = await http.get(Uri.parse(changelogUrl)).timeout(timeout);
    if (response.statusCode == 200) {
      return response.body;
    } else {
      log('Changelog fetch returned status ${response.statusCode}',
          name: 'UpdaterTools');
      return null;
    }
  } catch (e, st) {
    log('Failed to fetch changelog: $e\n$st', name: 'UpdaterTools');
    return null;
  }
}

const _knownApkAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64', 'x86'];

/// ABI token used in release asset names for this device, or null when
/// unknown (then only the universal APK is safe to offer).
String? currentApkAbiToken() {
  return switch (Abi.current()) {
    Abi.androidArm64 => 'arm64-v8a',
    Abi.androidArm => 'armeabi-v7a',
    Abi.androidX64 => 'x86_64',
    Abi.androidIA32 => 'x86',
    _ => null,
  };
}

/// Pick the APK this device can actually install as an update.
///
/// The old code returned the FIRST .apk asset, whatever its ABI: an
/// arm64 phone could be handed the armeabi/x86_64 split (install fails)
/// or the universal APK, whose versionCode is lower than an installed
/// split APK's, so Android refuses it as a downgrade instead of
/// updating. Exact-ABI split first, universal second, a token-less
/// generic APK last — never another ABI's split.
String? selectAndroidApkUrl(List<String> urls, String? abiToken) {
  final apks = urls.where((u) => u.toLowerCase().endsWith('.apk')).toList();
  bool hasToken(String url, String token) {
    final name = url.toLowerCase();
    return name.contains('_$token.apk') || name.contains('-$token.apk');
  }

  if (abiToken != null) {
    for (final url in apks) {
      if (hasToken(url, abiToken)) return url;
    }
  }
  for (final url in apks) {
    if (hasToken(url, 'universal')) return url;
  }
  for (final url in apks) {
    if (!_knownApkAbis.any((token) => hasToken(url, token))) return url;
  }
  return null;
}

String? extractUpUrl(Map<String, dynamic> data, {String? abiToken}) {
  final urls = <String>[
    for (final element in (data['assets'] as List? ?? const []))
      if (element is Map && element['browser_download_url'] != null)
        element['browser_download_url'].toString(),
  ];
  if (Platform.isWindows) {
    for (final url in urls) {
      if (url.contains('windows')) return url;
    }
    return null;
  }
  if (Platform.isAndroid) {
    return selectAndroidApkUrl(urls, abiToken ?? currentApkAbiToken());
  }
  return null;
}


const _updateApkName = 'imishong-tunes-update.apk';

/// Pure check used by the cache validator and tests: a cached APK may
/// only be reused for the exact release it was downloaded for. The old
/// code reused ANY non-empty file at the cache path, so a stale or
/// partial APK from an older release was offered as "the update" and
/// Android showed Install/downgrade instead of Update.
bool cachedUpdateMatches(
  Map<String, dynamic>? metadata, {
  required String url,
  required String version,
  required String build,
}) {
  if (metadata == null) return false;
  return metadata['url'] == url &&
      metadata['version'] == version &&
      metadata['build'] == build;
}

/// Path of a previously downloaded APK when it provably belongs to
/// [url]/[version]/[build]; otherwise the stale file is removed and
/// null is returned so the caller downloads fresh.
Future<String?> validCachedUpdateApk({
  required String url,
  required String version,
  required String build,
}) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$_updateApkName');
  final sidecar = File('${file.path}.json');
  try {
    if (!await file.exists() || await file.length() == 0) return null;
    Map<String, dynamic>? metadata;
    if (await sidecar.exists()) {
      final decoded = json.decode(await sidecar.readAsString());
      if (decoded is Map<String, dynamic>) metadata = decoded;
    }
    if (cachedUpdateMatches(metadata,
        url: url, version: version, build: build)) {
      return file.path;
    }
  } catch (_) {
    // Unreadable cache is treated as no cache, below.
  }
  try {
    if (await file.exists()) await file.delete();
    if (await sidecar.exists()) await sidecar.delete();
  } catch (_) {}
  return null;
}

/// Downloads the update APK inside the app and returns its file path.
/// [onProgress] receives 0..1 while downloading.
///
/// Written to a `.part` file first and renamed only on success, so a
/// failed/interrupted download never leaves a partial APK at the cache
/// path. A JSON sidecar records which release the file belongs to.
Future<String> downloadUpdateApk(
  String url, {
  void Function(double progress)? onProgress,
  String version = '',
  String build = '',
}) async {
  final request = http.Request('GET', Uri.parse(url));
  final client = http.Client();
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$_updateApkName');
  final part = File('${file.path}.part');
  try {
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw Exception('Download failed: ${response.statusCode}');
    }
    final sink = part.openWrite();
    var received = 0;
    final total = response.contentLength ?? 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(received / total);
      }
    } finally {
      await sink.close();
    }
    if (total > 0 && received != total) {
      throw Exception('Download incomplete: $received of $total bytes');
    }
    if (await file.exists()) await file.delete();
    await part.rename(file.path);
    await File('${file.path}.json').writeAsString(json.encode({
      'url': url,
      'version': version,
      'build': build,
      'bytes': received,
    }));
    return file.path;
  } catch (_) {
    try {
      if (await part.exists()) await part.delete();
    } catch (_) {}
    rethrow;
  } finally {
    client.close();
  }
}
