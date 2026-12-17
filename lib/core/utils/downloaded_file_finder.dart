import 'dart:io';
import 'package:path/path.dart' as p;

import '../../models/download_item.dart';

const _mediaExtensions = {
  '.mp4',
  '.mkv',
  '.webm',
  '.m4a',
  '.mp3',
  '.opus',
  '.aac',
  '.ogg',
  '.wav',
  '.flac',
};

final RegExp _downloadIdPattern = RegExp(r'^(.*)_(\d+)_(\d+)$');
final RegExp _forbiddenFilenameChars = RegExp(r'[<>:"/\\|?*]');

/// Download ids are `videoId_microseconds_counter`. The saved name only
/// contains `[videoId]`, so matching the full id never hits.
String? videoIdForFileMatch(DownloadItem item) {
  final parsed = Uri.tryParse(item.url);
  final queryId = parsed?.queryParameters['v'];
  if (queryId != null && queryId.isNotEmpty) return queryId;
  final host = parsed?.host.toLowerCase();
  if (parsed != null && (host == 'youtu.be' || host == 'www.youtu.be')) {
    final fromPath = parsed.pathSegments.isNotEmpty ? parsed.pathSegments.first : '';
    if (fromPath.isNotEmpty) return fromPath;
  }
  final match = _downloadIdPattern.firstMatch(item.id);
  final fromId = match?.group(1);
  if (fromId != null && fromId.isNotEmpty) return fromId;
  return item.id;
}

/// yt-dlp `--windows-filenames` replaces NTFS-forbidden characters with `_`.
String filenameToken(String value) {
  return value.toLowerCase().replaceAll(_forbiddenFilenameChars, '_');
}

Future<File?> findDownloadedFile(DownloadItem item) async {
  final dir = Directory(item.outputPath);
  if (!await dir.exists()) return null;

  final videoId = videoIdForFileMatch(item);
  final idToken = videoId == null ? '' : filenameToken(videoId);
  final bracketedIdToken = idToken.isEmpty ? '' : '[$idToken]';
  final titleWords = item.title
      .split(' ')
      .where((word) => word.trim().isNotEmpty)
      .take(4)
      .map(filenameToken)
      .where((word) => word.isNotEmpty)
      .toList(growable: false);

  final List<File> idMatches = [];
  final List<File> titleMatches = [];

  try {
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!_mediaExtensions.contains(ext)) continue;

      final filename = filenameToken(p.basename(entity.path));

      final idHit = idToken.isNotEmpty &&
          (filename.contains(bracketedIdToken) || filename.contains(idToken));
      if (idHit) {
        idMatches.add(entity);
        continue;
      }
      if (titleWords.isNotEmpty && titleWords.every(filename.contains)) {
        titleMatches.add(entity);
      }
    }
  } catch (e) {
    // ignore list errors
  }

  if (idMatches.isNotEmpty) return _newest(idMatches);
  if (titleMatches.isNotEmpty) return _newest(titleMatches);
  // An unmatched file is not this download, even when it is the only
  // media file in the folder.
  return null;
}

Future<File> _newest(List<File> files) async {
  if (files.length == 1) return files.first;
  File best = files.first;
  int bestMs = -1;
  // Batch stat calls to avoid flooding the OS thread pool on large match sets.
  const batchSize = 16;
  for (int i = 0; i < files.length; i += batchSize) {
    final end = (i + batchSize < files.length) ? i + batchSize : files.length;
    final batch = files.sublist(i, end);
    final times = await Future.wait(
      batch.map((f) async {
        try {
          return (await f.lastModified()).millisecondsSinceEpoch;
        } catch (_) {
          try {
            return (await f.stat()).modified.millisecondsSinceEpoch;
          } catch (_) {
            return 0;
          }
        }
      }),
    );
    for (int j = 0; j < batch.length; j++) {
      if (times[j] > bestMs) {
        bestMs = times[j];
        best = batch[j];
      }
    }
  }
  return best;
}
