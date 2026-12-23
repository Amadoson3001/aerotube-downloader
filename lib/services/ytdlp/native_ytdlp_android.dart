import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../models/playlist_info.dart';
import '../../models/video_info.dart';
import '../core/logging_service.dart';
import '../../core/utils/url_validator.dart';

Map<String, dynamic> _decodeJsonMap(String raw) =>
    jsonDecode(raw) as Map<String, dynamic>;

({bool cancelled, String? error, PlaylistInfo? info}) _decodeAndParsePlaylistInfo(
  String raw,
) {
  final parsed = jsonDecode(raw) as Map<String, dynamic>;
  if (parsed['cancelled'] == true) {
    return (
      cancelled: true,
      error: parsed['error']?.toString() ?? 'Fetch cancelled by user',
      info: null,
    );
  }
  if (parsed['success'] == false) {
    return (
      cancelled: false,
      error: parsed['error']?.toString() ?? 'Unknown error',
      info: null,
    );
  }
  final playlistData = parsed['playlist'];
  if (playlistData is! Map<String, dynamic>) {
    return (
      cancelled: false,
      error: 'No playlist object found in result',
      info: null,
    );
  }
  return (
    cancelled: false,
    error: null,
    info: PlaylistInfo.fromJson(playlistData),
  );
}

({bool cancelled, String? error, VideoInfo? info}) _decodeAndParseVideoInfo(
  String raw,
) {
  final parsed = jsonDecode(raw) as Map<String, dynamic>;
  if (parsed['cancelled'] == true) {
    return (
      cancelled: true,
      error: parsed['error']?.toString() ?? 'Fetch cancelled by user',
      info: null,
    );
  }
  if (parsed['success'] == false) {
    return (
      cancelled: false,
      error: parsed['error']?.toString() ?? 'Unknown error',
      info: null,
    );
  }
  final infoData = parsed['info'];
  if (infoData is! Map<String, dynamic>) {
    return (
      cancelled: false,
      error: 'No info object found in result',
      info: null,
    );
  }
  return (cancelled: false, error: null, info: VideoInfo.fromJson(infoData));
}

String _validateUrl(String url) {
  try {
    return UrlValidator.validate(url);
  } on UrlValidationException catch (e) {
    throw Exception(e.message);
  }
}

/// Native bridge to youtubedl-android library via MethodChannel
class NativeYtdlpAndroid {
  static const MethodChannel _channel = MethodChannel(
    'com.aerotube.youtube_downloader/ytdlp_android',
  );
  static const EventChannel _eventsChannel = EventChannel(
    'com.aerotube.youtube_downloader/ytdlp_android/events',
  );

  static StreamController<Map<String, dynamic>>? _downloadEventsController;
  static StreamSubscription<dynamic>? _rawEventsSub;

  /// Shared broadcast stream that maps each native event ONCE regardless of
  /// listener count (avoids per-subscriber LinkedHashMap allocation on every tick).
  static Stream<Map<String, dynamic>> get downloadEvents {
    _downloadEventsController ??=
        StreamController<Map<String, dynamic>>.broadcast(
          onListen: () {
            _rawEventsSub ??= _eventsChannel.receiveBroadcastStream().listen(
              (event) {
                final mapped = event is Map
                    ? event.map((key, value) => MapEntry(key.toString(), value))
                    : <String, dynamic>{};
                _downloadEventsController?.add(mapped);
              },
              onError: (Object error, StackTrace st) {
                _downloadEventsController?.addError(error, st);
              },
            );
          },
          onCancel: () {
            final sub = _rawEventsSub;
            _rawEventsSub = null;
            if (sub != null) {
              unawaited(sub.cancel());
            }
          },
        );
    return _downloadEventsController!.stream;
  }

  /// Get yt-dlp version from native library
  static Future<String?> getVersion() async {
    try {
      // B24 fix: timeout so Dart future never hangs forever if Activity destroyed before Kotlin replies
      final result = await _channel.invokeMethod<String>('getVersion').timeout(const Duration(seconds: 15));
      return result;
    } catch (e) {
      return null;
    }
  }

  /// Get the real FFmpeg version string from the bundled youtubedl-android
  /// library, or null when unavailable.
  static Future<String?> getFfmpegVersion() async {
    try {
      final result = await _channel
          .invokeMethod<String>('getFfmpegVersion')
          .timeout(const Duration(seconds: 10));
      return (result == null || result.isEmpty) ? null : result;
    } catch (e) {
      return null;
    }
  }

  /// Cancel an in-flight native info/playlist/search fetch by [requestId] (or all).
  static Future<bool> cancelFetch({String? requestId}) async {
    try {
      final result = await _channel
          .invokeMethod<bool>('cancelFetch', {
            if (requestId != null) 'request_id': requestId,
          })
          .timeout(const Duration(seconds: 5));
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Get video information using youtubedl-android
  static Future<Map<String, dynamic>> getVideoInfo(
    String url, {
    String? cookiesPath,
    String? userAgent,
    String? requestId,
  }) async {
    try {
      final validatedUrl = _validateUrl(url);
      // B24 fix: add 90s timeout matching provider budget
      final result = await _channel.invokeMethod<String>('getVideoInfo', {
        'url': validatedUrl,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        if (requestId != null) 'request_id': requestId,
      }).timeout(const Duration(seconds: 90));

      if (result == null) {
        throw Exception('Failed to get video info: null response');
      }

      final parsed = await compute(_decodeJsonMap, result);

      if (parsed['cancelled'] == true) {
        throw NativeFetchCancelledException(
          parsed['error']?.toString() ?? 'Fetch cancelled by user',
        );
      }

      if (parsed['success'] == false) {
        LoggingService().error(
          'Error: ${parsed['error']}',
          component: 'NativeYtdlpAndroid',
        );
        throw Exception(parsed['error'] ?? 'Unknown error');
      }

      LoggingService().info(
        'Successfully got video info',
        component: 'NativeYtdlpAndroid',
      );
      return parsed;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    } catch (e) {
      rethrow;
    }
  }

  /// Get and parse [VideoInfo] in a single background isolate pass, avoiding
  /// transferring a large raw Map across isolates or running `fromJson` on UI.
  static Future<VideoInfo> getVideoInfoParsed(
    String url, {
    String? cookiesPath,
    String? userAgent,
    String? requestId,
  }) async {
    try {
      final validatedUrl = _validateUrl(url);
      final result = await _channel.invokeMethod<String>('getVideoInfo', {
        'url': validatedUrl,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        if (requestId != null) 'request_id': requestId,
      }).timeout(const Duration(seconds: 90));

      if (result == null) {
        throw Exception('Failed to get video info: null response');
      }

      final outcome = await compute(_decodeAndParseVideoInfo, result);
      if (outcome.cancelled) {
        throw NativeFetchCancelledException(
          outcome.error ?? 'Fetch cancelled by user',
        );
      }
      if (outcome.info == null) {
        LoggingService().error(
          'Error: ${outcome.error}',
          component: 'NativeYtdlpAndroid',
        );
        throw Exception(outcome.error ?? 'Unknown error');
      }
      LoggingService().info(
        'Successfully got video info',
        component: 'NativeYtdlpAndroid',
      );
      return outcome.info!;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    }
  }

  /// Get playlist information using youtubedl-android
  static Future<Map<String, dynamic>> getPlaylistInfo(
    String url, {
    String? cookiesPath,
    String? userAgent,
    String? playlistItems,
    String? requestId,
  }) async {
    try {
      final validatedUrl = _validateUrl(url);
      // B24 fix: 90s timeout matching provider budget
      final result = await _channel.invokeMethod<String>('getPlaylistInfo', {
        'url': validatedUrl,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        'playlist_items': playlistItems,
        if (requestId != null) 'request_id': requestId,
      }).timeout(const Duration(seconds: 90));

      if (result == null) {
        throw Exception('Failed to get playlist info: null response');
      }

      final parsed = await compute(_decodeJsonMap, result);

      if (parsed['cancelled'] == true) {
        throw NativeFetchCancelledException(
          parsed['error']?.toString() ?? 'Fetch cancelled by user',
        );
      }

      if (parsed['success'] == false) {
        throw Exception(parsed['error'] ?? 'Unknown error');
      }

      return parsed;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    } catch (e) {
      rethrow;
    }
  }

  /// Get and parse [PlaylistInfo] inside a single background isolate pass,
  /// avoiding deep-copying a multi-MB raw Map across isolate boundaries.
  static Future<PlaylistInfo> getPlaylistInfoParsed(
    String url, {
    String? cookiesPath,
    String? userAgent,
    String? playlistItems,
    String? requestId,
  }) async {
    try {
      final validatedUrl = _validateUrl(url);
      final result = await _channel.invokeMethod<String>('getPlaylistInfo', {
        'url': validatedUrl,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        'playlist_items': playlistItems,
        if (requestId != null) 'request_id': requestId,
      }).timeout(const Duration(seconds: 90));

      if (result == null) {
        throw Exception('Failed to get playlist info: null response');
      }

      final outcome = await compute(_decodeAndParsePlaylistInfo, result);
      if (outcome.cancelled) {
        throw NativeFetchCancelledException(
          outcome.error ?? 'Fetch cancelled by user',
        );
      }
      if (outcome.info == null) {
        throw Exception(outcome.error ?? 'Unknown error');
      }
      return outcome.info!;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    }
  }

  /// yt-dlp `ytsearchN:query` fallback when youtube_explode search fails.
  static Future<Map<String, dynamic>> searchVideos(
    String query, {
    int limit = 10,
    String? cookiesPath,
    String? userAgent,
    String? requestId,
  }) async {
    try {
      // Search query is not a URL — validate non-empty only.
      final trimmed = query.trim();
      if (trimmed.isEmpty) {
        throw Exception('Search query is empty');
      }
      final result = await _channel.invokeMethod<String>('searchVideos', {
        'query': trimmed,
        'limit': limit,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        if (requestId != null) 'request_id': requestId,
      }).timeout(const Duration(seconds: 60));

      if (result == null) {
        throw Exception('Failed to search videos: null response');
      }

      final parsed = await compute(_decodeJsonMap, result);
      if (parsed['cancelled'] == true) {
        throw NativeFetchCancelledException(
          parsed['error']?.toString() ?? 'Fetch cancelled by user',
        );
      }
      if (parsed['success'] == false) {
        throw Exception(parsed['error'] ?? 'Unknown error');
      }
      return parsed;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    } catch (e) {
      rethrow;
    }
  }

  /// Enqueue a download on the native side and return once the work is
  /// queued — NOT when the download finishes.
  ///
  /// Completes with `{success:true, process_id}` after native accepts the job.
  /// Terminal outcomes (completed / error / cancelled) arrive only via
  /// [downloadEvents]; callers must not treat the method return as success.
  static Future<Map<String, dynamic>> downloadVideo({
    required String url,
    required String outputPath,
    String? format,
    String? cookiesPath,
    String? userAgent,
    String? processId,
    String? archivePath,
    List<String>? subtitleLanguages,
    bool embedSubtitles = false,
    bool sponsorBlock = false,
    bool embedThumbnail = true,
    bool embedMetadata = true,
    bool audioOnly = false,
    int? targetHeight,
    String? audioQuality,
    int? concurrentFragments,
    String? mergeOutputFormat,
  }) async {
    try {
      final validatedUrl = _validateUrl(url);
      // B24 defense: short call that only enqueues, so a 30s timeout is safe.
      final result = await _channel.invokeMethod<String>('downloadVideo', {
        'url': validatedUrl,
        'output_path': outputPath,
        'format': format,
        'cookies_path': cookiesPath,
        'user_agent': userAgent,
        'process_id': processId,
        'archive_path': archivePath,
        'subtitle_languages': subtitleLanguages,
        'embed_subtitles': embedSubtitles,
        'sponsor_block': sponsorBlock,
        'embed_thumbnail': embedThumbnail,
        'embed_metadata': embedMetadata,
        'audio_only': audioOnly,
        'target_height': targetHeight,
        'audio_quality': audioQuality,
        'concurrent_fragments': concurrentFragments,
        'merge_output_format': mergeOutputFormat,
      }).timeout(const Duration(seconds: 30));

      if (result == null) {
        throw Exception('Failed to enqueue download: null response');
      }

      // Tiny ~50-byte enqueue ack — decode directly without spawning an isolate.
      return jsonDecode(result) as Map<String, dynamic>;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    } catch (e) {
      rethrow;
    }
  }

  /// Cancel an active download
  static Future<bool> cancelDownload(String processId) async {
    try {
      final result = await _channel.invokeMethod<bool>('cancelDownload', {
        'process_id': processId,
      }).timeout(const Duration(seconds: 10));
      return result ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Cancel every active native download.
  ///
  /// Prefers a native `cancelAll` method when the Kotlin side exposes it.
  /// Falls back to cancelling each known [processIds] individually via
  /// [cancelDownload] when cancelAll is unavailable or fails.
  static Future<void> cancelAll({Iterable<String>? processIds}) async {
    var cancelledViaNative = false;
    try {
      final result = await _channel
          .invokeMethod<bool>('cancelAll')
          .timeout(const Duration(seconds: 10));
      cancelledViaNative = result == true;
    } catch (_) {
      // cancelAll not implemented on this native build — fall through.
    }
    if (cancelledViaNative) return;
    if (processIds == null) return;
    for (final id in processIds) {
      if (id.isEmpty) continue;
      await cancelDownload(id);
    }
  }

  /// Update yt-dlp binary
  static Future<Map<String, dynamic>> updateYoutubeDL({
    String updateChannel = 'stable',
  }) async {
    try {
      final result = await _channel.invokeMethod<String>('updateYoutubeDL', {
        'update_channel': updateChannel,
      }).timeout(const Duration(minutes: 5));

      if (result == null) {
        throw Exception('Failed to update yt-dlp: null response');
      }

      // Small JSON status ack — decode directly without spawning an isolate.
      return jsonDecode(result) as Map<String, dynamic>;
    } on PlatformException catch (e) {
      throw Exception('Platform error: ${e.message}');
    } catch (e) {
      rethrow;
    }
  }

  /// Filter download events for a specific process ID
  static Stream<Map<String, dynamic>> progressForProcess(String processId) {
    return downloadEvents.where((event) => event['process_id'] == processId);
  }
}

class NativeFetchCancelledException implements Exception {
  final String message;
  NativeFetchCancelledException(this.message);
  @override
  String toString() => 'NativeFetchCancelledException: $message';
}
