import 'dart:convert' show utf8;

import 'package:Bloomee/plugins/utils/media_id.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

/// Pure helpers for reconciling completed downloads with the library.
///
/// The Rust downloader names every finished file
/// `"{title} - {artist} [{8-hex hash of track id}].{ext}"`
/// (see `build_download_file_name` in rust/src/api/downloader/utils.rs).
/// That suffix is the only on-disk evidence that a file in a shared folder
/// (public Download, a SAF-picked folder, MediaStore) was produced by this
/// app's downloader, so reconciliation keys off it — never off title alone,
/// which would adopt the user's own music.
final RegExp _appDownloadFileName = RegExp(r' \[[0-9a-f]{8}\]\.[^.]+$');

bool isAppDownloadFileName(String fileName) =>
    _appDownloadFileName.hasMatch(p.basename(fileName));

/// Stable media id for a download adopted from disk when the original
/// plugin track id is unknown (record lost / never persisted). Deliberately
/// NOT a `local::` id: those are excluded from the Offline list.
String adoptedDownloadMediaId(String absoluteFilePath) {
  final hash = sha256.convert(utf8.encode(absoluteFilePath)).toString();
  return buildMediaId('downloaded', hash);
}

/// Whether a scanned local file is already a recorded download and must
/// therefore not also appear under Local.
///
/// Exact-path matching alone is not enough: for SAF downloads the record
/// stores a `content://` document URI, so `join(record.filePath, fileName)`
/// never equals the MediaStore asset path, and the file name carries only
/// an 8-hex hash of the track id, never the id itself. Matching the
/// recorded file name closes both gaps.
bool isRecordedDownloadFile(
  String filePath, {
  required Set<String> downloadedPaths,
  required Set<String> downloadedFileNames,
}) {
  if (downloadedPaths.contains(filePath)) return true;
  return downloadedFileNames.contains(p.basename(filePath));
}
