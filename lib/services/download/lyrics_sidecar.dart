import 'dart:io';

/// Save lyrics beside the downloaded song as .lrc so any other app
/// (and our app after reinstall) can read them. Song + lyrics travel together.
Future<void> saveLyricsSidecar(String songPath, String lyrics) async {
  if (lyrics.trim().isEmpty) return;
  final lrcPath = songPath.replaceAll(RegExp(r'\.[^.]+$'), '.lrc');
  await File(lrcPath).writeAsString(lyrics);
}

Future<String?> readLyricsSidecar(String songPath) async {
  final lrcPath = songPath.replaceAll(RegExp(r'\.[^.]+$'), '.lrc');
  final f = File(lrcPath);
  if (await f.exists()) return f.readAsString();
  return null;
}
