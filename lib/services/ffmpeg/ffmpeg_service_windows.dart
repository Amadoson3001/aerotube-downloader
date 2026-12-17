import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:archive/archive_io.dart';
import '../../core/constants/app_constants.dart';
import '../../core/utils/platform_utils.dart';
import '../../core/utils/version_utils.dart';
import '../core/logging_service.dart';
import '../core/download_helper.dart';
import 'ffmpeg_tool_service.dart';

class FfmpegService implements FfmpegToolService {
  String? _ffmpegPath;
  bool _isAvailable = false;
  bool _isInitialized = false;
  String? _currentVersion;
  Future<void>? _initInFlight;

  FfmpegUpdateInfo? _cachedUpdateInfo;
  DateTime? _updateCacheTime;
  DateTime? _lastUpdateFetchAttempt;
  static const Duration _updateCacheExpiry = Duration(minutes: 60);
  static const Duration _updateThrottleWindow = Duration(seconds: 60);

  static final HttpClient _sharedClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  static final RegExp _versionRegex = RegExp(r'version\s+(\S+)');
  static final RegExp _btbnVersionRegex = RegExp(r'N-\d+(?:-g[0-9a-fA-F]+)?');

  FfmpegService({String? ffmpegPath}) : _ffmpegPath = ffmpegPath;

  @override
  set ffmpegPath(String? path) {
    if (_ffmpegPath == path) return;
    _ffmpegPath = path;
    _isInitialized = false;
    _isAvailable = false;
    _currentVersion = null;
    _initInFlight = null;
  }

  @override
  String? get ffmpegPath => _ffmpegPath;
  String? get currentVersion => _currentVersion;

  @override
  bool get isAvailable => _isAvailable;

  @override
  Future<void> initialize({bool force = false}) {
    if (_isInitialized && !force) return Future<void>.value();
    if (!force && _initInFlight != null) return _initInFlight!;

    final future = _initializeImpl();
    _initInFlight = future;
    return future.whenComplete(() {
      if (identical(_initInFlight, future)) {
        _initInFlight = null;
      }
    });
  }

  Future<void> _initializeImpl() async {
    // If path is not set, check for local managed version first
    if (_ffmpegPath == null) {
      try {
        final appDir = await getApplicationSupportDirectory();
        final executableName = PlatformUtils.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
        final localPath = p.join(appDir.path, 'ffmpeg', executableName);
        if (await File(localPath).exists()) {
          _ffmpegPath = localPath;
        }
      } catch (e) {
        // Ignore errors during directory lookup
      }
    }
    
    // Check if ffmpeg is available at path or in system
    await _checkAvailability();
    _isInitialized = true;
  }

  @override
  Future<bool> update({
    Function(double progress)? onProgress,
    Function(String status)? onStatus,
    bool Function()? isCancelled,
  }) async {
    final logger = LoggingService();
    logger.info('Updating FFmpeg...', component: 'FfmpegService');

    try {
      // Check for updates first
      final updateInfo = await checkForUpdate();
      
      if (updateInfo == null || updateInfo.latestVersion == null) {
        logger.info('No FFmpeg updates available', component: 'FfmpegService');
        return false;
      }

      // If we have a latest version and it's newer than current, download it
      if (updateInfo.latestVersion != null &&
          VersionUtils.isNewerVersion(currentVersion, updateInfo.latestVersion)) {
        
        logger.info('Downloading FFmpeg update from ${updateInfo.latestVersion}', component: 'FfmpegService');
        
        // Use the existing download method
        final success = await downloadAndInstall(
          onProgress: onProgress ?? (progress) {
            logger.info('FFmpeg download progress: ${(progress * 100).toStringAsFixed(1)}%', component: 'FfmpegService');
          },
          onStatus: onStatus ?? (status) {
            logger.info('FFmpeg status: $status', component: 'FfmpegService');
          },
          isCancelled: isCancelled,
        );
        
        return success;
      }
      
      return false;
    } catch (e, stackTrace) {
      logger.error(
        'Failed to update FFmpeg',
        component: 'FfmpegService',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<void> _checkAvailability() async {
    try {
      final path = _ffmpegPath ?? 'ffmpeg';
      var result = await Process.run(path, ['-version'])
          .timeout(const Duration(seconds: 10));
      
      if (result.exitCode != 0 && PlatformUtils.isWindows && !path.toLowerCase().endsWith('.exe')) {
        result = await Process.run('$path.exe', ['-version'])
            .timeout(const Duration(seconds: 10));
        if (result.exitCode == 0) {
          _isAvailable = true;
          if (_ffmpegPath != null) _ffmpegPath = '$_ffmpegPath.exe';
        } else {
          _isAvailable = false;
        }
      } else {
        _isAvailable = result.exitCode == 0;
      }

      if (_isAvailable) {
        // Parse version from first line
        final output = result.stdout.toString();
        final firstLine = output.split('\n').firstOrNull;
        if (firstLine != null) {
          // Extract version number (e.g., "ffmpeg version 6.0-full_build-www.gyan.dev" -> "6.0-full_build-www.gyan.dev")
          final versionMatch = _versionRegex.firstMatch(firstLine);
          _currentVersion = versionMatch?.group(1) ?? firstLine;
        }
      }
    } catch (e) {
      // If error is "file not found" and we are on Windows, try with .exe
      if (PlatformUtils.isWindows) {
        final path = _ffmpegPath ?? 'ffmpeg';
        if (!path.toLowerCase().endsWith('.exe')) {
          try {
            final result = await Process.run('$path.exe', ['-version'])
                .timeout(const Duration(seconds: 10));
            if (result.exitCode == 0) {
              _isAvailable = true;
              if (_ffmpegPath != null) _ffmpegPath = '$_ffmpegPath.exe';
              
              final output = result.stdout.toString();
              final firstLine = output.split('\n').firstOrNull;
              if (firstLine != null) {
                final versionMatch = _versionRegex.firstMatch(firstLine);
                _currentVersion = versionMatch?.group(1) ?? firstLine;
              }
              return;
            }
          } catch (e) {
            LoggingService().warning('ffmpeg .exe fallback check failed: $e', component: 'FfmpegService');
          }
        }
      }
      _isAvailable = false;
    }
  }

  @override
  Future<String?> getVersion() async {
    if (!isAvailable) return null;
    return _currentVersion;
  }

  /// Check for FFmpeg updates (pooled keep-alive HttpClient, 60m cache, 60s throttle,
  /// off-main-isolate JSON parse for 150-300 KB BtbN release payload).
  @override
  Future<FfmpegUpdateInfo?> checkForUpdate() async {
    final logger = LoggingService();
    final now = DateTime.now();

    if (_cachedUpdateInfo != null &&
        _updateCacheTime != null &&
        now.difference(_updateCacheTime!) < _updateCacheExpiry) {
      return FfmpegUpdateInfo(
        currentVersion: _currentVersion ?? 'Unknown',
        latestVersion: _cachedUpdateInfo!.latestVersion,
        downloadUrl: _cachedUpdateInfo!.downloadUrl,
        publishedAt: _cachedUpdateInfo!.publishedAt,
        releaseNotes: _cachedUpdateInfo!.releaseNotes,
      );
    }

    if (_lastUpdateFetchAttempt != null &&
        now.difference(_lastUpdateFetchAttempt!) < _updateThrottleWindow) {
      return _cachedUpdateInfo;
    }
    _lastUpdateFetchAttempt = now;

    logger.info('Checking for FFmpeg updates...', component: 'FfmpegService');

    try {
      final req = await _sharedClient
          .getUrl(
            Uri.parse(
              'https://api.github.com/repos/BtbN/FFmpeg-Builds/releases/tags/latest',
            ),
          )
          .timeout(const Duration(seconds: 15));
      req.headers.set('Accept', 'application/vnd.github.v3+json');
      req.headers.set('User-Agent', 'AeroTube-Updater');
      final token = Platform.environment['GITHUB_TOKEN'];
      if (token != null && token.isNotEmpty) {
        req.headers.set('Authorization', 'Bearer $token');
      }

      final resp = await req.close().timeout(const Duration(seconds: 15));
      final body = await resp.transform(utf8.decoder).join();

      if (resp.statusCode == 200) {
        final parsed = await Isolate.run(() {
          final data = json.decode(body) as Map<String, dynamic>;
          return (
            name: data['name'] as String? ?? '',
            body: data['body'] as String? ?? '',
            publishedAt: data['published_at'] as String?,
          );
        });
        final blob = '${parsed.name}\n${parsed.body}';
        final latestVersion = _btbnVersionRegex.firstMatch(blob)?.group(0);
        final publishedAt = parsed.publishedAt != null
            ? DateTime.tryParse(parsed.publishedAt!)
            : null;

        final downloadUrl = AppConstants.ffmpegBtbnDownloadUrl;

        logger.info(
          'FFmpeg update check completed: current=$currentVersion, latest=$latestVersion',
          component: 'FfmpegService',
        );

        final info = FfmpegUpdateInfo(
          currentVersion: _currentVersion ?? 'Unknown',
          latestVersion: latestVersion,
          downloadUrl: downloadUrl,
          publishedAt: publishedAt,
          releaseNotes: parsed.body.isNotEmpty
              ? parsed.body
              : 'New FFmpeg release available',
        );
        _cachedUpdateInfo = info;
        _updateCacheTime = DateTime.now();
        return info;
      }

      return _cachedUpdateInfo;
    } catch (e, stackTrace) {
      logger.error(
        'Failed to check for FFmpeg updates',
        component: 'FfmpegService',
        error: e,
        stackTrace: stackTrace,
      );
      return _cachedUpdateInfo;
    }
  }

  /// Download and install FFmpeg with progress.
  /// The download runs in a background isolate for full network throughput.
  /// Note: FFmpeg is distributed as a ZIP file that needs extraction.
  @override
  Future<bool> downloadAndInstall({
    required Function(double progress) onProgress,
    required Function(String status) onStatus,
    bool Function()? isCancelled,
  }) async {
    final logger = LoggingService();
    File? tempZipFile;
    Directory? tempDirRef;

    try {
      onStatus('Downloading FFmpeg...');

      // BtbN GitHub CDN — fast global CDN, much faster than gyan.dev
      const downloadUrl = AppConstants.ffmpegBtbnDownloadUrl;

      // Use system temp with random suffix to avoid concurrent-install collisions (B11)
      tempDirRef = await Directory.systemTemp.createTemp('ffmpeg-update-');
      final randSuffix = Random().nextInt(0xFFFFFFFF).toRadixString(16);
      tempZipFile = File(
        p.join(tempDirRef.path, 'ffmpeg-update-${DateTime.now().millisecondsSinceEpoch}-$pid-$randSuffix.zip'),
      );

      await downloadInBackground(
        url: downloadUrl,
        destPath: tempZipFile.path,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      logger.info(
        'FFmpeg download complete',
        component: 'FfmpegService',
      );

      if (isCancelled?.call() == true) {
        onStatus('Installation cancelled');
        return false;
      }

      onStatus('Extracting FFmpeg...');
      logger.info('Download complete, extracting FFmpeg', component: 'FfmpegService');

      final appDir = await getApplicationSupportDirectory();
      final ffmpegDir = Directory(p.join(appDir.path, 'ffmpeg'));

      if (!await ffmpegDir.exists()) {
        await ffmpegDir.create(recursive: true);
      }

      if (isCancelled?.call() == true) {
        throw Exception('Cancelled');
      }
      // Fast path on Windows: built-in native bsdtar (`tar.exe`) extracts only
      // ffmpeg.exe & ffprobe.exe 5-10x faster than pure-Dart ZipDecoder.
      final zipPath = tempZipFile.path;
      final destDir = ffmpegDir.path;
      bool extractedNatively = false;
      if (PlatformUtils.isWindows) {
        try {
          final tarResult = await Process.run('tar.exe', [
            '-xf',
            zipPath,
            '-C',
            destDir,
            '--strip-components=2',
            '*/bin/ffmpeg.exe',
            '*/bin/ffprobe.exe',
          ]).timeout(const Duration(seconds: 60));
          extractedNatively = tarResult.exitCode == 0 &&
              await File(p.join(destDir, 'ffmpeg.exe')).exists();
        } catch (_) {}
      }
      if (!extractedNatively) {
        await Isolate.run(() => extractFfmpegBinariesSync(zipPath, destDir));
      }

      final ffmpegExe = File(p.join(ffmpegDir.path, 'ffmpeg.exe'));
      if (await ffmpegExe.exists()) {
        _ffmpegPath = ffmpegExe.path;
        await _checkAvailability();

        onStatus('FFmpeg installed successfully!');
        logger.info(
          'FFmpeg installed successfully at $_ffmpegPath',
          component: 'FfmpegService',
        );
        return true;
      } else {
        throw Exception('FFmpeg executable not found after extraction');
      }
    } catch (e, stackTrace) {
      if (e.toString().contains('Cancelled')) {
        onStatus('Installation cancelled');
        return false;
      }
      logger.error(
        'FFmpeg download/install failed',
        component: 'FfmpegService',
        error: e,
        stackTrace: stackTrace,
      );
      onStatus('Installation failed: $e');
      return false;
    } finally {
      if (tempZipFile != null && await tempZipFile.exists()) {
        try {
          await tempZipFile.delete();
        } catch (e) {
          LoggingService().debug('Failed to delete temp FFmpeg zip: $e', component: 'FfmpegService');
        }
      }
      if (tempDirRef != null && await tempDirRef.exists()) {
        try {
          await tempDirRef.delete(recursive: true);
        } catch (e) {
          LoggingService().debug('Failed to delete temp FFmpeg dir: $e', component: 'FfmpegService');
        }
      }
    }
  }
}

/// Runs in a background isolate. Closes the zip stream even when extraction throws
/// so the temp file can be deleted on Windows.
void extractFfmpegBinariesSync(String zipPath, String destDir) {
  final inputStream = InputFileStream(zipPath);
  try {
    final archive = ZipDecoder().decodeStream(inputStream);
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final filename = entry.name.replaceAll('\\', '/');
      if (!filename.endsWith('/bin/ffmpeg.exe') &&
          !filename.endsWith('/bin/ffprobe.exe')) {
        continue;
      }
      final outFile = File(p.join(destDir, p.basename(filename)));
      if (outFile.existsSync()) {
        outFile.deleteSync();
      }
      final output = OutputFileStream(outFile.path);
      try {
        entry.writeContent(output);
      } finally {
        output.close();
      }
    }
  } finally {
    inputStream.close();
  }
}
