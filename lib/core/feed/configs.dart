import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Two separate configs. Notification config never alters taste.
class MusicIntelligenceConfig {
  int version = 1;
  double exploration = 0.25;
  double decayHalfLifeDays = 14;
  Map<String, dynamic> toJson() => {
        'version': version, 'exploration': exploration,
        'decayHalfLifeDays': decayHalfLifeDays,
      };
}

class NotificationConfig {
  int version = 1;
  bool master = true;
  final Map<String, bool> categories = {
    'discovery': true, 'releases': true, 'artistUpdates': true,
    'trending': true, 'reminders': true, 'inactivity': true,
    'weeklySummary': true, 'system': true,
  };
  int quietStartHour = 23, quietEndHour = 7;
  int promoMaxPerDay = 1, promoMaxPerWeek = 3;
  double minRelevance = 0.35;
  Map<String, dynamic> toJson() => {
        'version': version, 'master': master, 'categories': categories,
        'quietStartHour': quietStartHour, 'quietEndHour': quietEndHour,
        'promoMaxPerDay': promoMaxPerDay,
        'promoMaxPerWeek': promoMaxPerWeek, 'minRelevance': minRelevance,
      };
  bool validate() =>
      promoMaxPerDay >= 0 && promoMaxPerWeek >= promoMaxPerDay &&
      minRelevance >= 0 && minRelevance <= 1;
}

class ConfigStore {
  static Future<void> save(String name, Map<String, dynamic> json) async {
    final dir = await getApplicationDocumentsDirectory();
    await File('${dir.path}/$name.json').writeAsString(jsonEncode(json));
  }
  static Future<Map<String, dynamic>?> load(String name) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/$name.json');
      if (!await f.exists()) return null;
      return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}

/// Local-device analytics only. Never global stats.
class LocalAnalytics {
  int created = 0, scheduled = 0, displayed = 0, opened = 0;
  int dismissed = 0, skipped = 0, expired = 0, attributedPlays = 0;
  double? get openRate => displayed == 0 ? null : opened / displayed;
  double? get playbackRate =>
      opened == 0 ? null : attributedPlays / opened;
}
