import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:path/path.dart' as p;

import '../services/ytdlp/ytdlp_service_windows.dart';
import '../services/notification/notification_service.dart';
import '../services/core/logging_service.dart';
import '../models/video_info.dart';
import '../models/download_item.dart';
import '../models/download_mode.dart';
import '../core/constants/app_constants.dart';
import '../core/utils/disk_space_windows.dart';
import '../core/utils/downloaded_file_finder.dart';
import '../core/utils/error_helper.dart';
import 'download_save_queue.dart';
import 'download_utils.dart';

class DownloadProvider extends ChangeNotifier with WidgetsBindingObserver {
  final dynamic _ytdlpService;
  final NotificationService? _notificationService;
  final dynamic
  _settingsProvider; // Can be SettingsProvider or PlatformSettingsProvider

  // Active downloads (in memory only while active)
  final List<DownloadItem> _activeDownloads = [];
  // O(1) id -> index lookup so 10 Hz progress ticks & UI slots never scan linearly.
  final Map<String, int> _activeIndexById = {};

  // PF2 fix: cached unmodifiable views for select identity stability
  List<DownloadItem>? _cachedActiveDownloads;
  List<String>? _cachedActiveDownloadIds;
  List<DownloadItem>? _cachedHistoryDownloads;
  List<DownloadItem>? _cachedDownloads;
  bool _activeDirty = true;
  bool _activeIdsDirty = true;
  bool _historyDirty = true;
  bool _downloadsDirty = true;

  // Precompiled regexes (avoids recompiling on every match/download start).
  static final RegExp _thumbnailPathRegex = RegExp(
    r'Writing.*thumbnail.*to: (.+)',
  );
  static final RegExp _fsutilAvailRegex = RegExp(
    r'avail free bytes\s*:\s*(\d+)',
    caseSensitive: false,
  );
  static final RegExp _fsutilTotalFreeRegex = RegExp(
    r'Total # of free bytes\s*:\s*(\d+)',
    caseSensitive: false,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _infoFormatsRegex = RegExp(
    r'\[info\]\s+\S+:\s+Downloading\s+\d+\s+format\(s\):\s+(.+)',
    caseSensitive: false,
  );
  static const int _maxStderrBufferChars = 32768;

  // Short-TTL cache for disk space per root drive so batch starts don't
  // re-query the OS/filesystem for every item in a playlist.
  final Map<String, ({int bytes, DateTime at})> _diskSpaceCache = {};
  static const Duration _diskSpaceCacheTtl = Duration(seconds: 30);

  void _rebuildActiveIndex() {
    _activeIndexById.clear();
    for (int i = 0; i < _activeDownloads.length; i++) {
      _activeIndexById[_activeDownloads[i].id] = i;
    }
  }

  /// Marks active item fields dirty (e.g. progress/speed/status update) without
  /// invalidating [activeDownloadIds] list identity or the O(1) index map.
  void _markActiveProgressDirty() {
    _activeDirty = true;
    _downloadsDirty = true;
  }

  /// Marks active list membership/order dirty (add/remove/reorder).
  void _markActiveDirty() {
    _rebuildActiveIndex();
    _activeDirty = true;
    _activeIdsDirty = true;
    _downloadsDirty = true;
  }

  void _markHistoryDirty() {
    _historyDirty = true;
    _downloadsDirty = true;
  }

  // Shutdown state
  bool _isShuttingDown = false;
  bool get isShuttingDown => _isShuttingDown;

  // History downloads (persisted)
  List<DownloadItem> _historyDownloads = [];

  final Map<String, Process> _activeProcesses = {};
  final Map<String, int> _startGeneration = {};
  // C1/C2: ids currently inside _startDownloadInternal (including pre-flight).
  // Prevents double-start while status is still queued and prevents
  // cancel-during-pre-flight from spawning an orphan process.
  final Set<String> _currentlyProcessingIds = {};

  Box<DownloadItem>? _downloadsBox;
  Box<DownloadItem>? _activeDownloadsBox;
  final Future<void>? _hiveReady;
  bool _isInit = false;

  // B21/B27 fix: collision-free ID counter for unique history keys
  static int _idCounter = 0;
  // P5 fix: idle timer must be cancelled in dispose
  Timer? _activeBoxIdleTimer;

  // PF1 fix: throttle stdout progress notifications to max 10/sec (100 ms)
  // Mirrors ToolUpdateProvider throttling (tool_update_provider:87-90)
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  static const int _throttleMs = 100;
  // Trailing-edge flush so the last progress tick in a burst is never dropped.
  Timer? _pendingProgressNotify;
  // Compat aliases for existing code/tests expecting _lastProgressNotify naming
  // ignore: unused_element, unnecessary_getters_setters
  DateTime get _lastProgressNotify => _lastNotify;
  // ignore: unused_element, unnecessary_getters_setters
  set _lastProgressNotify(DateTime v) => _lastNotify = v;
  // ignore: unused_field
  static const int _progressThrottleMs = _throttleMs;

  void _throttledNotify() {
    if (_isDisposed) return;
    final now = DateTime.now();
    final sinceLast = now.difference(_lastNotify).inMilliseconds;
    if (sinceLast >= _throttleMs) {
      _lastNotify = now;
      // PF2 cache invalidation: progress mutates item fields, not active ID list
      _markActiveProgressDirty();
      notifyListeners();
      return;
    }
    // Schedule trailing flush so a burst that stops still delivers the last update.
    _pendingProgressNotify ??= Timer(
      Duration(milliseconds: _throttleMs - sinceLast),
      () {
        _pendingProgressNotify = null;
        if (_isDisposed) return;
        _lastNotify = DateTime.now();
        _markActiveProgressDirty();
        notifyListeners();
      },
    );
  }

  DownloadProvider(
    this._ytdlpService,
    this._notificationService,
    this._settingsProvider, {
    Future<void>? hiveReady,
  }) : _hiveReady = hiveReady {
    WidgetsBinding.instance.addObserver(this);
    // Defer Hive box open until after the first frame paints so cold-start
    // time-to-first-frame isn't contended by disk I/O and deserialization.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isDisposed) {
        unawaited(_initHive());
      }
    });
  }

  /// Safely open a Hive box, deleting and recreating it if it is corrupted
  /// (e.g. unknown typeId 33). Recovery is logged and surfaced gracefully.
  Future<Box<DownloadItem>> _openBoxWithRecovery(String boxName) async {
    try {
      return await Hive.openBox<DownloadItem>(boxName);
    } catch (e, stackTrace) {
      LoggingService().warning(
        'Hive box "$boxName" open failed ($e). Attempting corruption recovery...',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );

      try {
        await Hive.deleteBoxFromDisk(boxName);
      } catch (delErr) {
        LoggingService().warning(
          'Hive.deleteBoxFromDisk for "$boxName" failed ($delErr)',
          component: 'DownloadProvider',
        );
      }

      try {
        return await Hive.openBox<DownloadItem>(boxName);
      } catch (retryErr, retrySt) {
        LoggingService().warning(
          'Reopening box "$boxName" failed ($retryErr). Falling back to recovery box...',
          component: 'DownloadProvider',
          error: retryErr,
          stackTrace: retrySt,
        );
        try {
          final recovered = await Hive.openBox<DownloadItem>(
            '${boxName}_recovered',
          );
          // M10: surface the silent box switch so users know history was
          // recovered into a fallback box and may be incomplete.
          LoggingService().showUserLog(
            'Download history was recovered into a fallback storage box. '
            'Some past entries may be missing.',
            isWarning: true,
          );
          return recovered;
        } catch (fallbackErr, fallbackSt) {
          LoggingService().error(
            'Failed to open fallback box for "$boxName": $fallbackErr',
            component: 'DownloadProvider',
            error: fallbackErr,
            stackTrace: fallbackSt,
          );
          rethrow;
        }
      }
    }
  }

  Completer<void>? _initCompleter;

  Future<void> _initHive() async {
    if (_isInit) return;
    if (_initCompleter != null) return _initCompleter!.future;
    _initCompleter = Completer<void>();
    try {
      if (_hiveReady != null) {
        await _hiveReady;
      }
      if (_isDisposed) {
        if (!_initCompleter!.isCompleted) _initCompleter!.complete();
        return;
      }
      final boxes = await Future.wait([
        _openBoxWithRecovery(AppConstants.downloadsHistoryBox),
        _openBoxWithRecovery(AppConstants.activeDownloadsBox),
      ]);
      _downloadsBox = boxes[0];
      _activeDownloadsBox = boxes[1];
      await _restoreOrphanedDownloads();
      _loadHistory(notify: false);
      if (!_initCompleter!.isCompleted) {
        _initCompleter!.complete();
      }
    } catch (e, stackTrace) {
      LoggingService().error(
        'Failed to initialize Hive boxes: $e',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      // Ensure boxes are at least openable as empty fallback
      try {
        if (Hive.isBoxOpen(AppConstants.downloadsHistoryBox)) {
          _downloadsBox = Hive.box<DownloadItem>(AppConstants.downloadsHistoryBox);
        } else {
          _downloadsBox = await Hive.openBox<DownloadItem>(
            '${AppConstants.downloadsHistoryBox}_fallback',
          );
        }
      } catch (_) {}
      try {
        if (Hive.isBoxOpen(AppConstants.activeDownloadsBox)) {
          _activeDownloadsBox = Hive.box<DownloadItem>(AppConstants.activeDownloadsBox);
        } else {
          _activeDownloadsBox = await Hive.openBox<DownloadItem>(
            '${AppConstants.activeDownloadsBox}_fallback',
          );
        }
      } catch (_) {}
      if (!_initCompleter!.isCompleted) {
        _initCompleter!.complete();
      }
    } finally {
      _isInit = _downloadsBox != null && _activeDownloadsBox != null;
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // C6: On Windows, AppLifecycleState.hidden fires on minimize/occlusion —
    // only detached means the app is actually exiting. Never shut down on hidden.
    if (state == AppLifecycleState.detached) {
      _initiateGracefulShutdown();
    }
  }

  Future<void> _initiateGracefulShutdown() async {
    if (_isShuttingDown) return;
    _isShuttingDown = true;

    LoggingService().info(
      'Initiating graceful shutdown - pausing active downloads',
      component: 'DownloadProvider',
    );

    final activeItems = _activeDownloads
        .where(
          (item) =>
              item.status == DownloadStatus.downloadingVideo ||
              item.status == DownloadStatus.downloadingAudio ||
              item.status == DownloadStatus.merging,
        )
        .toList();

    for (final item in activeItems) {
      await _pauseDownloadGracefully(item.id);
    }

    await _saveActiveDownloads();

    LoggingService().info(
      'Graceful shutdown completed - ${activeItems.length} downloads paused',
      component: 'DownloadProvider',
    );
  }

  Future<void> _pauseDownloadGracefully(String id) async {
    // Status first. The stdout/exit handler runs as soon as yt-dlp dies and
    // would otherwise record a failure before this method marks the item paused.
    _markPaused(id);
    _bumpStartGeneration(id);
    final process = _activeProcesses.remove(id);
    if (process != null) {
      try {
        await _killProcessTree(process);
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          try {
            await process.exitCode.timeout(const Duration(seconds: 1));
          } catch (_) {}
        }
      } catch (e) {
        LoggingService().warning(
          'Failed to stop download $id: $e',
          component: 'DownloadProvider',
        );
      }
    }
  }

  void _markPaused(String id) {
    final index = _activeIndexById[id];
    if (index == null) return;
    final item = _activeDownloads[index];
    if (item.status == DownloadStatus.downloadingVideo ||
        item.status == DownloadStatus.downloadingAudio ||
        item.status == DownloadStatus.merging ||
        item.status == DownloadStatus.queued ||
        item.status == DownloadStatus.pending) {
      _activeDownloads[index] = item.copyWith(status: DownloadStatus.paused);
      _markActiveProgressDirty();
    }
  }

  void _bumpStartGeneration(String id) {
    _startGeneration[id] = (_startGeneration[id] ?? 0) + 1;
  }

  int _claimStartGeneration(String id) {
    final next = (_startGeneration[id] ?? 0) + 1;
    _startGeneration[id] = next;
    return next;
  }

  /// True before the download transitions out of queued/pending.
  bool _preStartStillCurrent(String id, int generation) {
    return _startGeneration[id] == generation && _isQueuedById(id);
  }

  /// True while the download owns [generation] (including while running).
  bool _startStillCurrent(String id, int generation) {
    return _startGeneration[id] == generation;
  }

  bool _isQueuedById(String id) {
    final idx = _activeIndexById[id];
    if (idx == null) return false;
    final status = _activeDownloads[idx].status;
    return status == DownloadStatus.queued || status == DownloadStatus.pending;
  }

  bool _statusIgnoresProgress(DownloadStatus status) {
    return status == DownloadStatus.paused ||
        status == DownloadStatus.cancelled ||
        status == DownloadStatus.failed ||
        status == DownloadStatus.completed;
  }

  /// process.kill() on Windows stops only the yt-dlp wrapper and leaves ffmpeg.exe.
  Future<void> _killProcessTree(Process? process) async {
    if (process == null) return;
    if (Platform.isWindows) {
      try {
        await Process.run('taskkill', ['/F', '/T', '/PID', '${process.pid}']);
        return;
      } catch (_) {}
    }
    try {
      process.kill(ProcessSignal.sigterm);
    } catch (_) {}
    try {
      process.kill();
    } catch (_) {}
  }

  void _loadHistory({bool notify = true}) {
    final box = _downloadsBox;
    if (box == null) return;
    try {
      final List<DownloadItem> loaded = [];
      // Read per-key to isolate corrupted entries (e.g. unknown typeId 33).
      for (final key in box.keys.toList()) {
        try {
          final item = box.get(key);
          if (item != null) loaded.add(item);
        } catch (e, stackTrace) {
          LoggingService().warning(
            'Skipping corrupted history entry "$key": $e',
            component: 'DownloadProvider',
            error: e,
            stackTrace: stackTrace,
          );
          // Remove the corrupted entry so next startup succeeds.
          // Fire-and-forget: _loadHistory is sync.
          unawaited(box.delete(key).catchError((Object _, StackTrace __) {}));
        }
      }
      loaded.sort(compareHistoryNewestFirst);
      _historyDownloads = loaded;
    } catch (e, stackTrace) {
      // Reading keys/values itself threw (box-level corruption).
      LoggingService().warning(
        'Failed to load download history (corrupted box): $e. Resetting history.',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      LoggingService().showUserLog(
        'Corrupted download history was reset to recover the app',
        isWarning: true,
      );
      _historyDownloads = [];
      unawaited(box.clear().catchError((Object _, StackTrace __) => 0));
    }
    _markHistoryDirty();
    if (notify) {
      notifyListeners();
    }
  }

  List<DownloadItem> get activeDownloads {
    if (_activeDirty || _cachedActiveDownloads == null) {
      _cachedActiveDownloads = List.unmodifiable(_activeDownloads);
      _activeDirty = false;
    }
    return _cachedActiveDownloads!;
  }

  /// Cached ordered list of active download IDs — identity-stable across
  /// 10 Hz progress ticks; only rebuilt when items are added/removed/reordered.
  List<String> get activeDownloadIds {
    if (_activeIdsDirty || _cachedActiveDownloadIds == null) {
      _cachedActiveDownloadIds = List<String>.unmodifiable(
        _activeDownloads.map((d) => d.id),
      );
      _activeIdsDirty = false;
    }
    return _cachedActiveDownloadIds!;
  }

  /// O(1) lookup of a single active download by [id] so card widgets can
  /// subscribe only to their own item updates.
  DownloadItem? activeDownloadById(String id) {
    final idx = _activeIndexById[id];
    if (idx == null || idx >= _activeDownloads.length) return null;
    final item = _activeDownloads[idx];
    return item.id == id ? item : null;
  }

  List<DownloadItem> get historyDownloads {
    if (_historyDirty || _cachedHistoryDownloads == null) {
      _cachedHistoryDownloads = List.unmodifiable(_historyDownloads);
      _historyDirty = false;
    }
    return _cachedHistoryDownloads!;
  }

  // Backwards compatibility getter if needed, or migration getter
  List<DownloadItem> get downloads {
    if (_downloadsDirty || _cachedDownloads == null) {
      _cachedDownloads = List.unmodifiable([
        ..._activeDownloads,
        ..._historyDownloads,
      ]);
      _downloadsDirty = false;
    }
    return _cachedDownloads!;
  }

  DownloadItem? get firstActiveDownload => _activeDownloads.firstOrNull;
  int get activeCount => _activeDownloads.length;
  int get activeRunningCount => _activeDownloads
      .where((i) => isRunningDownloadStatus(i.status))
      .length;

  int get pendingCount => _activeDownloads
      .where((i) => isQueuedDownloadStatus(i.status))
      .length;

  int get pausedCount =>
      _activeDownloads.where((i) => i.status == DownloadStatus.paused).length;

  int get completedCount => _historyDownloads
      .length; // Approximate, assuming history is completed/failed

  /// Returns true when a new item was queued, false when it was a duplicate.
  Future<bool> startDownload({
    required VideoInfo video,
    required String outputPath,
    required DownloadMode mode,
    String? formatId,
    String? audioFormatId,
    int? targetHeight,
    String? audioQuality,
    bool embedThumbnail = true,
    bool embedMetadata = true,
    List<String>? subtitleLanguages,
    bool embedSubtitles = false,
    bool sponsorBlock = false,
    bool useDownloadArchive = false,
    int? estimatedFileSize,
    String? mergeOutputFormat,
  }) async {
    LoggingService().info(
      'Queued download: ${video.title} (${mode.name})',
      component: 'DownloadProvider',
    );

    // Prevent duplicate active downloads of the same URL
    final existing = _activeDownloads.where(
      (d) =>
          d.url == video.url &&
          d.status != DownloadStatus.completed &&
          d.status != DownloadStatus.failed &&
          d.status != DownloadStatus.cancelled,
    );
    if (existing.isNotEmpty) {
      LoggingService().info(
        'Download already in queue: ${video.title}',
        component: 'DownloadProvider',
      );
      LoggingService().showUserLog(
        'Already downloading: ${video.title}',
        isWarning: true,
      );
      return false;
    }

    // Normalize estimatedFileSize: treat 0 or negative as unknown (null)
    final normalizedSize = (estimatedFileSize != null && estimatedFileSize > 0)
        ? estimatedFileSize
        : null;

    // B21/B27 fix: use unique ID to avoid history overwrite on re-download
    final uniqueId = '${video.id}_${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';
    final item = DownloadItem(
      id: uniqueId,
      title: video.title,
      thumbnailUrl: video.thumbnailUrl,
      url: video.url,
      outputPath: outputPath,
      status: DownloadStatus.queued,
      audioOnly: mode == DownloadMode.audioOnly,
      formatId: formatId,
      audioFormatId: audioFormatId,
      videoQuality: targetHeight != null ? '${targetHeight}p' : null,
      audioQuality: audioQuality,
      subtitleLanguages: subtitleLanguages,
      embedSubtitles: embedSubtitles,
      sponsorBlock: sponsorBlock,
      useDownloadArchive: useDownloadArchive,
      mergeOutputFormat: mergeOutputFormat,
      totalBytes: normalizedSize,
    );

    _activeDownloads.add(item);
    _markActiveDirty();
    _saveActiveDownloads();
    notifyListeners();

    _processQueue();
    return true;
  }

  /// PF10 fix: batched enqueue — single Hive write + single notify + single queue processing.
  /// Avoids N rebuilds / N Hive clear+put loops when queuing a playlist.
  Future<void> startDownloadsBatch({
    required List<VideoInfo> videos,
    required String outputPath,
    required DownloadMode mode,
    String? formatId,
    String? audioFormatId,
    int? targetHeight,
    String? audioQuality,
    bool embedThumbnail = true,
    bool embedMetadata = true,
    List<String>? subtitleLanguages,
    bool embedSubtitles = false,
    bool sponsorBlock = false,
    bool useDownloadArchive = false,
    int? estimatedFileSize,
    String? mergeOutputFormat,
  }) async {
    if (videos.isEmpty) return;

    // PF10: normalize estimatedFileSize once for the batch.
    final normalizedBatchSize =
        (estimatedFileSize != null && estimatedFileSize > 0)
            ? estimatedFileSize
            : null;

    LoggingService().info(
      'Queuing batch of ${videos.length} downloads (${mode.name})',
      component: 'DownloadProvider',
    );

    // Build set of active URLs (non-terminal) for O(1) dedup, matching startDownload filter.
    final activeUrls = <String>{};
    for (final d in _activeDownloads) {
      if (d.status != DownloadStatus.completed &&
          d.status != DownloadStatus.failed &&
          d.status != DownloadStatus.cancelled) {
        activeUrls.add(d.url);
      }
    }
    var added = 0;

    for (final video in videos) {
      if (video.url.isEmpty) continue;
      // Dedup within batch and against already-active downloads.
      if (!activeUrls.add(video.url)) {
        LoggingService().info(
          'Batch skip duplicate: ${video.title}',
          component: 'DownloadProvider',
        );
        continue;
      }

      final uniqueId =
          '${video.id}_${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';
      final item = DownloadItem(
        id: uniqueId,
        title: video.title,
        thumbnailUrl: video.thumbnailUrl,
        url: video.url,
        outputPath: outputPath,
        status: DownloadStatus.queued,
        audioOnly: mode == DownloadMode.audioOnly,
        formatId: formatId,
        audioFormatId: audioFormatId,
        videoQuality: targetHeight != null ? '${targetHeight}p' : null,
        audioQuality: audioQuality,
        subtitleLanguages: subtitleLanguages,
        embedSubtitles: embedSubtitles,
        sponsorBlock: sponsorBlock,
        useDownloadArchive: useDownloadArchive,
        mergeOutputFormat: mergeOutputFormat,
        totalBytes: normalizedBatchSize,
      );

      _activeDownloads.add(item);
      added++;
    }

    if (added == 0) {
      LoggingService().info(
        'Batch queue: no new items to add (all duplicates/empty)',
        component: 'DownloadProvider',
      );
      return;
    }

    _markActiveDirty();
    await _saveActiveDownloads();
    notifyListeners();
    _processQueue();

    LoggingService().info(
      'Batch queued $added/${videos.length} downloads',
      component: 'DownloadProvider',
    );
  }

  /// Process the download queue, starting as many downloads as allowed by maxConcurrentDownloads
  void _processQueue() {
    final maxConcurrent = _settingsProvider.maxConcurrentDownloads;
    final occupiedSlots = _activeDownloads
        .where(
          (item) =>
              item.status == DownloadStatus.downloadingVideo ||
              item.status == DownloadStatus.downloadingAudio ||
              item.status == DownloadStatus.merging ||
              _currentlyProcessingIds.contains(item.id),
        )
        .length;

    final availableSlots = maxConcurrent - occupiedSlots;
    if (availableSlots <= 0) return;

    // C1: skip items already inside _startDownloadInternal (still marked queued
    // during pre-flight) so a second _processQueue cannot double-start them.
    final queuedItems = _activeDownloads
        .where(
          (item) =>
              item.status == DownloadStatus.queued &&
              !_currentlyProcessingIds.contains(item.id),
        )
        .take(availableSlots)
        .toList();

    for (final item in queuedItems) {
      _startDownloadInternal(item);
    }
  }

  /// Internal method to actually start a download process
  Future<void> _startDownloadInternal(DownloadItem item) async {
    // C1/C2: claim the item synchronously before any await.
    if (_currentlyProcessingIds.contains(item.id)) return;
    _currentlyProcessingIds.add(item.id);
    final generation = _claimStartGeneration(item.id);
    try {
      // Disk-space pre-flight (B10 fix): check available space before spawning yt-dlp
      if (item.totalBytes != null && item.totalBytes! > 0) {
        final available = await _getAvailableDiskSpace(item.outputPath);
        // C2: re-validate after await — user may have cancelled/paused.
        if (!_isActiveAndStillQueued(item)) return;
        if (available != null) {
          const bufferBytes = 100 * 1024 * 1024; // 100 MiB safety margin
          final required = item.totalBytes! + bufferBytes;
          // H30: totalBytes is often a bitrate-table estimate. Only hard-fail
          // when free space is critically low; otherwise warn and proceed —
          // yt-dlp reports a real ENOSPC if the download actually fills the disk.
          const criticalFloorBytes = 50 * 1024 * 1024;
          if (available < criticalFloorBytes) {
            LoggingService().warning(
              'Insufficient disk space for ${item.title}: need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'DownloadProvider',
            );
            final idx = _activeIndexById[item.id];
            if (idx != null) {
              final failedItem = _activeDownloads[idx].copyWith(
                status: DownloadStatus.failed,
                error:
                    'Insufficient disk space. Need ${_formatBytes(item.totalBytes!)}, available ${_formatBytes(available)}. Free up space and try again.',
                completedDate: DateTime.now(),
              );
              _activeDownloads.removeAt(idx);
              _startGeneration.remove(item.id);
              _markActiveDirty();
              _saveActiveDownloads();
              await _addToHistory(failedItem, notify: false);
              // Single in-app surface: SnackBar only.
              _notificationService?.show(
                title: 'Download Failed',
                body: 'Insufficient disk space for ${item.title}',
                isError: true,
                alsoSystemNotification: false,
              );
              notifyListeners();
              _processQueue();
              return;
            }
          } else if (available < required) {
            LoggingService().warning(
              'Disk space may be tight for ${item.title}: estimated need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'DownloadProvider',
            );
            LoggingService().showUserLog(
              'Disk space may be tight — estimated ${_formatBytes(required)} needed, ${_formatBytes(available)} free',
              isWarning: true,
            );
          } else {
            LoggingService().debug(
              'Disk-space pre-flight passed for ${item.title}: need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'DownloadProvider',
            );
          }
        } else {
          LoggingService().debug(
            'Unable to determine available disk space for ${item.outputPath}, proceeding anyway',
            component: 'DownloadProvider',
          );
        }
      } else {
        LoggingService().debug(
          'Skipping disk-space pre-flight: totalBytes unknown for ${item.title}',
          component: 'DownloadProvider',
        );
      }

      // C2: final re-check before spawning the process.
      if (!_isActiveAndStillQueued(item)) return;

      // Platform-aware output template. --windows-filenames (set in
      // _buildCommonArgs) strips | : * ? " < > \ so titles like "A | B" don't
      // fail on NTFS. Include %(id)s so same-title videos never collide (C5).
      final templatePath = p.join(
        item.outputPath,
        '%(title)s [%(id)s].%(ext)s',
      );

      // Build archive path if enabled
      // PF4 fix: async dir check/create to avoid blocking main isolate
      String? archivePath;
      if (item.useDownloadArchive) {
        final dir = Directory(item.outputPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        archivePath = p.join(item.outputPath, 'download_archive.txt');
      }
      // C2: re-check once more after the optional directory create.
      if (!_isActiveAndStillQueued(item)) return;

      final process = await _ytdlpService.downloadVideo(
        url: item.url,
        outputPath: templatePath,
        formatId: item.formatId,
        audioFormatId: item.audioFormatId,
        audioOnly: item.audioOnly,
        targetHeight: item.videoQuality != null
            ? int.tryParse(item.videoQuality!.replaceAll('p', ''))
            : null,
        audioQuality: item.audioQuality,
        embedThumbnail: _settingsProvider.embedThumbnail,
        embedMetadata: _settingsProvider.embedMetadata,
        subtitleLanguages: item.subtitleLanguages,
        embedSubtitles: item.embedSubtitles,
        sponsorBlock: item.sponsorBlock,
        archivePath: archivePath,
        mergeOutputFormat: item.mergeOutputFormat,
      );

      if (!_preStartStillCurrent(item.id, generation)) {
        await _killProcessTree(process);
        return;
      }

      _activeProcesses[item.id] = process;

      final index = _activeIndexById[item.id];
      if (index != null) {
        _activeDownloads[index] = item.copyWith(
          status: DownloadStatus.downloadingVideo,
        );
        _markActiveProgressDirty();
        notifyListeners();
      }

      // Handle Output - B5 fix: retain subscriptions to await done.
      // LineSplitter keeps a trailing partial line instead of splitting raw chunks.
      bool hasStartedMediaDownload = false;
      bool isDualStream = !item.audioOnly &&
          (item.audioFormatId != null ||
              item.formatId == null ||
              item.formatId!.contains('+'));
      int mediaStreamIndex = 0;

      final stdoutSub = process.stdout
          .transform(const SystemEncoding().decoder)
          .transform(const LineSplitter())
          .listen((line) {
          if (!_startStillCurrent(item.id, generation)) return;
          if (line.trim().isEmpty) return;

          final fmtMatch = _infoFormatsRegex.firstMatch(line);
          if (fmtMatch != null && !item.audioOnly) {
            isDualStream = fmtMatch.group(1)!.contains('+');
          }

          // Check for thumbnail path
          if (line.contains('Writing video thumbnail') ||
              line.contains('Writing thumbnail')) {
            final match = _thumbnailPathRegex.firstMatch(line);
            if (match != null) {
              final thumbPath = match.group(1)?.trim();
              if (thumbPath != null) {
                final idx = _activeIndexById[item.id];
                if (idx != null) {
                  _activeDownloads[idx] = _activeDownloads[idx].copyWith(
                    thumbnailPath: thumbPath,
                  );
                  _markActiveProgressDirty();
                  _throttledNotify();
                }
              }
            }
          }

          final progress = YtdlpService.parseProgress(
            line,
            audioOnly: item.audioOnly,
            hasStartedDownload: hasStartedMediaDownload,
          );
          if (progress != null) {
            final idx = _activeIndexById[item.id];
            if (idx != null &&
                !_statusIgnoresProgress(_activeDownloads[idx].status)) {
              // B8 fix: clear stale speed during merge, ensure monotonic.
              // Lines buffered after pause/cancel must not flip the item
              // back to downloading, or the killed process is stored as failed.
              final current = _activeDownloads[idx];
              final isMerging = progress.status == DownloadStatus.merging;
              if (progress.status == DownloadStatus.downloadingVideo ||
                  progress.status == DownloadStatus.downloadingAudio) {
                hasStartedMediaDownload = true;
                if (line.contains('[download] Destination:')) {
                  mediaStreamIndex = isDualStream
                      ? (mediaStreamIndex + 1).clamp(1, 2)
                      : 1;
                }
              } else if (progress.status == null) {
                hasStartedMediaDownload = true;
                if (mediaStreamIndex == 0) {
                  mediaStreamIndex = 1;
                }
              }

              final DownloadStatus nextStatus;
              if (progress.status != null) {
                nextStatus = progress.status!;
              } else if (current.status == DownloadStatus.downloadingAudio ||
                  current.status == DownloadStatus.downloadingVideo) {
                nextStatus = current.status;
              } else {
                nextStatus = (item.audioOnly || mediaStreamIndex >= 2)
                    ? DownloadStatus.downloadingAudio
                    : DownloadStatus.downloadingVideo;
              }

              final double mappedProgress;
              if (isMerging) {
                final floor = current.progress > 0.95 ? current.progress : 0.95;
                mappedProgress = floor.clamp(0.0, 0.97).toDouble();
              } else if (isDualStream) {
                final rawBand =
                    (mediaStreamIndex >= 2 ||
                        nextStatus == DownloadStatus.downloadingAudio)
                    ? (0.70 + progress.progress * 0.25).clamp(0.70, 0.95)
                    : (progress.progress * 0.70).clamp(0.0, 0.70);
                mappedProgress = current.progress > rawBand
                    ? current.progress
                    : rawBand.toDouble();
              } else {
                final clamped = progress.progress.clamp(0.0, 0.99).toDouble();
                mappedProgress =
                    current.progress > clamped ? current.progress : clamped;
              }

              final nextSpeed = isMerging ? 0.0 : (progress.speed ?? current.speed);
              final nextEta = isMerging ? 0 : (progress.eta ?? current.eta);
              // Skip copyWith allocation if nothing visible changed.
              if (current.progress != mappedProgress ||
                  current.speed != nextSpeed ||
                  current.eta != nextEta ||
                  current.status != nextStatus) {
                _activeDownloads[idx] = current.copyWith(
                  progress: mappedProgress,
                  speed: nextSpeed,
                  eta: nextEta,
                  status: nextStatus,
                );
                _markActiveProgressDirty();
                _throttledNotify();
              }
            }
          }
      });

      final stderrBuffer = StringBuffer();
      final stderrSub = process.stderr.transform(const SystemEncoding().decoder).listen((data) {
        if (stderrBuffer.length < _maxStderrBufferChars) {
          final remaining = _maxStderrBufferChars - stderrBuffer.length;
          stderrBuffer.write(
            data.length <= remaining ? data : data.substring(0, remaining),
          );
        }
        final trimmed = data.trim();
        if (trimmed.isNotEmpty) {
          LoggingService().debug(
            'yt-dlp stderr: $trimmed',
            component: 'DownloadProvider',
          );
        }
      });

      // B4 watchdog: do not await indefinitely; kill process on prolonged hang
      int exitCode;
      try {
        exitCode = await process.exitCode.timeout(const Duration(hours: 6), onTimeout: () async {
          await _killProcessTree(process);
          throw TimeoutException('yt-dlp download timed out after 6h');
        });
      } on TimeoutException catch (e) {
        if (identical(_activeProcesses[item.id], process)) {
          _activeProcesses.remove(item.id);
        }
        try { await stdoutSub.cancel(); } catch (_) {}
        try { await stderrSub.cancel(); } catch (_) {}
        throw YtdlpException(e.message ?? 'Download timed out');
      }
      // B5 fix: await stream completion to avoid truncated error messages
      try {
        await Future.wait<void>([
          stdoutSub.asFuture<void>(),
          stderrSub.asFuture<void>(),
        ]).timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => [],
        );
      } catch (_) {}
      if (identical(_activeProcesses[item.id], process)) {
        _activeProcesses.remove(item.id);
      }
      if (!_startStillCurrent(item.id, generation)) {
        return;
      }

      // Look up the saved file before touching the queue. Another download
      // can finish during this await and shift list indexes.
      String? resolvedSavePath;
      if (exitCode == 0) {
        try {
          final found = await _findDownloadedFile(item);
          if (found != null &&
              await found.exists() &&
              await found.length() > 0) {
            resolvedSavePath = found.path;
          }
        } catch (e) {
          LoggingService().error(
            'Failed to resolve downloaded file path: $e',
            component: 'DownloadProvider',
            error: e,
          );
        }
      }

      if (!_startStillCurrent(item.id, generation)) {
        return;
      }
      final idx = _activeIndexById[item.id];
      if (idx != null) {
        DownloadItem finalItem = _activeDownloads[idx];

        if (exitCode == 0 &&
            finalItem.status != DownloadStatus.paused &&
            finalItem.status != DownloadStatus.cancelled) {
          if (resolvedSavePath == null) {
            finalItem = finalItem.copyWith(
              status: DownloadStatus.failed,
              error:
                  'yt-dlp exited successfully but no output file matching this download was found in ${item.outputPath}',
              completedDate: DateTime.now(),
            );
            _activeDownloads.removeAt(idx);
            _startGeneration.remove(item.id);
            _markActiveDirty();
            _saveActiveDownloads();
            await _addToHistory(finalItem, notify: false);
            LoggingService().error(
              'Download produced no verified file: ${finalItem.title}',
              component: 'DownloadProvider',
            );
            _notificationService?.show(
              title: 'Download Failed',
              body: 'Finished, but the output file could not be verified',
              isError: true,
              alsoSystemNotification: false,
            );
          } else {
            finalItem = finalItem.copyWith(
              status: DownloadStatus.completed,
              progress: 1.0,
              eta: 0,
              savePath: resolvedSavePath,
              completedDate: DateTime.now(),
            );

            _activeDownloads.removeAt(idx);
            _startGeneration.remove(item.id);
            _markActiveDirty();
            _saveActiveDownloads();
            await _addToHistory(finalItem, notify: false);

            LoggingService().info(
              'Download completed: ${finalItem.title}',
              component: 'DownloadProvider',
            );

            // Single in-app surface: SnackBar only. History already holds the record.
            _notificationService?.show(
              title: 'Download Complete',
              body: finalItem.title,
              alsoSystemNotification: false,
              onTap: () {
                final openPath = finalItem.savePath ?? finalItem.outputPath;
                if (Platform.isWindows) {
                  Process.run('explorer.exe', [openPath]);
                } else if (Platform.isMacOS) {
                  Process.run('open', [openPath]);
                } else {
                  Process.run('xdg-open', [openPath]);
                }
              },
            );
          }
        } else if (exitCode != 0) {
          if (finalItem.status == DownloadStatus.paused) {
            // Special-case paused: leave in active downloads so it stays resumable
            _saveActiveDownloads();
            _markActiveProgressDirty();
          } else if (finalItem.status != DownloadStatus.cancelled) {
            final rawError = stderrBuffer.toString().trim();
            final errorMsg = ErrorHelper.formatDownloadError(
              rawError,
              exitCode,
            );
            finalItem = finalItem.copyWith(
              status: DownloadStatus.failed,
              error: errorMsg,
              completedDate: DateTime.now(),
            );
            _activeDownloads.removeAt(idx);
            _startGeneration.remove(item.id);
            _markActiveDirty();
            _saveActiveDownloads();
            await _addToHistory(finalItem, notify: false);

            LoggingService().error(
              'Download failed for ${finalItem.title}: $errorMsg',
              component: 'DownloadProvider',
            );

            // Single in-app surface: SnackBar only. History already holds the error.
            _notificationService?.show(
              title: 'Download Failed',
              body: errorMsg.length > 120
                  ? '${errorMsg.substring(0, 117)}...'
                  : errorMsg,
              isError: true,
              alsoSystemNotification: false,
            );
          } else {
            _activeDownloads.removeAt(idx);
            _startGeneration.remove(item.id);
            _markActiveDirty();
            _saveActiveDownloads();
            finalItem = finalItem.copyWith(completedDate: DateTime.now());
            await _addToHistory(finalItem, notify: false);
          }
        } else if (finalItem.status == DownloadStatus.cancelled) {
          _activeDownloads.removeAt(idx);
          _startGeneration.remove(item.id);
          _markActiveDirty();
          _saveActiveDownloads();
          await _addToHistory(
            finalItem.copyWith(completedDate: DateTime.now()),
            notify: false,
          );
        }
        notifyListeners();
      }

      // Process queue after completion
      _processQueue();
    } catch (e, stackTrace) {
      if (!_startStillCurrent(item.id, generation)) {
        return;
      }
      final logger = LoggingService();
      logger.error(
        'Download failed for ${item.title}',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );

      final idx = _activeIndexById[item.id];
      if (idx != null) {
        if (_activeDownloads[idx].status == DownloadStatus.paused) {
          _saveActiveDownloads();
          _markActiveProgressDirty();
        } else if (_activeDownloads[idx].status == DownloadStatus.cancelled) {
          final finalItem = _activeDownloads[idx].copyWith(completedDate: DateTime.now());
          _activeDownloads.removeAt(idx);
          _startGeneration.remove(item.id);
          _markActiveDirty();
          _saveActiveDownloads();
          await _addToHistory(finalItem, notify: false);
        } else {
          final formattedError = ErrorHelper.formatDownloadError(e.toString());
          final finalItem = _activeDownloads[idx].copyWith(
            status: DownloadStatus.failed,
            error: formattedError,
            completedDate: DateTime.now(),
          );
          _activeDownloads.removeAt(idx);
          _startGeneration.remove(item.id);
          _markActiveDirty();
          _saveActiveDownloads();
          await _addToHistory(finalItem, notify: false);

          // Single in-app surface: SnackBar only.
          _notificationService?.show(
            title: 'Download Failed',
            body: 'Failed to download ${finalItem.title}',
            isError: true,
            alsoSystemNotification: false,
          );
        }
      }
      _activeProcesses.remove(item.id);
      notifyListeners();

      // Process queue after failure
      _processQueue();
    } finally {
      if (_startGeneration[item.id] == generation ||
          !_activeIndexById.containsKey(item.id)) {
        _currentlyProcessingIds.remove(item.id);
      }
    }
  }

  /// C2: true when [item] is still in _activeDownloads and still queued/pending.
  /// Used after awaits in _startDownloadInternal so cancel/pause during
  /// pre-flight does not spawn an orphan yt-dlp process.
  bool _isActiveAndStillQueued(DownloadItem item) {
    final idx = _activeIndexById[item.id];
    if (idx == null) return false;
    final status = _activeDownloads[idx].status;
    return status == DownloadStatus.queued ||
        status == DownloadStatus.pending;
  }

  void cancelDownload(String id) {
    _currentlyProcessingIds.remove(id);
    _bumpStartGeneration(id);
    final process = _activeProcesses.remove(id);

    final index = _activeIndexById[id];
    if (index != null) {
      final item = _activeDownloads[index];
      final cancelledItem = item.copyWith(
        status: DownloadStatus.cancelled,
        completedDate: DateTime.now(),
      );
      // Since _bumpStartGeneration already invalidates any dying process's
      // exit handler, remove from active immediately and persist to history.
      _activeDownloads.removeAt(index);
      _startGeneration.remove(id);
      _markActiveDirty();
      _saveActiveDownloads();
      unawaited(_addToHistory(cancelledItem).catchError((Object e, StackTrace st) {
        LoggingService().warning(
          'Failed to persist cancelled download to history: $e',
          component: 'DownloadProvider',
        );
      }));
      notifyListeners();
      if (process != null) unawaited(_killProcessTree(process));
      _processQueue();
    } else if (process != null) {
      unawaited(_killProcessTree(process));
    }
  }

  void pauseDownload(String id) {
    _currentlyProcessingIds.remove(id);
    _bumpStartGeneration(id);
    // Mark paused before the process dies so buffered stdout and the exit
    // handler cannot record the download as failed.
    _markPaused(id);
    final process = _activeProcesses.remove(id);
    if (process != null) unawaited(_killProcessTree(process));

    final index = _activeIndexById[id];
    if (index != null &&
        _activeDownloads[index].status == DownloadStatus.paused) {
      _saveActiveDownloads();
      notifyListeners();
      _processQueue();
    }
  }

  void resumeDownload(String id) {
    final index = _activeIndexById[id];
    if (index != null) {
      final item = _activeDownloads[index];
      if (item.status == DownloadStatus.paused) {
        _activeDownloads[index] = item.copyWith(status: DownloadStatus.queued);
        _markActiveProgressDirty();
        _saveActiveDownloads();
        notifyListeners();
        _processQueue();
      }
    }
  }

  Future<void> _addToHistory(DownloadItem item, {bool notify = true}) async {
    if (!_isInit) await _initHive();
    final box = _downloadsBox;
    if (box == null) return;
    // B21/B27 fix: avoid overwriting history on re-download; use unique key if collision
    DownloadItem itemToStore = item;
    String key = item.id;
    if (box.containsKey(key)) {
      final newId = '${item.id}_${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';
      itemToStore = item.copyWith(id: newId);
      key = newId;
    }
    await box.put(key, itemToStore);

    // Update in-memory sorted history directly instead of re-reading & re-sorting
    // all 200 Hive records on every completion.
    _historyDownloads.insert(0, itemToStore);
    if (_historyDownloads.length > 200) {
      _historyDownloads.sort(compareHistoryNewestFirst);
      final removed = _historyDownloads.sublist(200);
      _historyDownloads = _historyDownloads.sublist(0, 200);
      await box.deleteAll(removed.map((e) => e.id));
    }
    _markHistoryDirty();
    if (notify) {
      notifyListeners();
    }
  }

  Future<void> deleteFromHistory(String id) => deleteHistoryItems([id]);

  Future<void> deleteHistoryItems(Iterable<String> ids) async {
    final box = _downloadsBox;
    if (!_isInit || box == null) return;
    final keys = ids.toSet();
    if (keys.isEmpty) return;
    await box.deleteAll(keys);
    _historyDownloads.removeWhere((item) => keys.contains(item.id));
    _markHistoryDirty();
    notifyListeners();
  }

  Future<void> clearHistory() async {
    final box = _downloadsBox;
    if (!_isInit || box == null) return;
    await box.clear();
    _historyDownloads = [];
    _markHistoryDirty();
    notifyListeners();
  }

  Future<void> clearCompleted() async {
    final box = _downloadsBox;
    if (!_isInit || box == null) return;

    // M12: unify with mobile Clear Finished — removes completed, failed,
    // and cancelled history entries.
    final keysToDelete = <String>[];
    final remaining = <DownloadItem>[];
    for (final item in _historyDownloads) {
      if (item.status == DownloadStatus.completed ||
          item.status == DownloadStatus.failed ||
          item.status == DownloadStatus.cancelled) {
        keysToDelete.add(item.id);
      } else {
        remaining.add(item);
      }
    }
    if (keysToDelete.isEmpty) return;

    await box.deleteAll(keysToDelete);
    _historyDownloads = remaining;
    _markHistoryDirty();
    notifyListeners();
  }

  Future<void> retryDownload(String id) async {
    if (!_isInit) await _initHive();
    // Find the item in history
    final historyIndex = _historyDownloads.indexWhere((d) => d.id == id);
    if (historyIndex == -1) return;

    final item = _historyDownloads[historyIndex];

    // Remove from history
    final box = _downloadsBox;
    if (box != null) {
      await box.delete(id);
    }
    _historyDownloads.removeAt(historyIndex);
    _markHistoryDirty();

    // Re-add to active downloads with reset state
    final retryItem = item.copyWith(
      status: DownloadStatus.queued,
      progress: 0.0,
      speed: 0.0,
      eta: 0,
      error: null,
      completedDate: null,
    );
    _activeDownloads.add(retryItem);
    _markActiveDirty();
    _saveActiveDownloads();
    notifyListeners();

    _processQueue();
  }

  /// Find the downloaded file in the output directory by scanning for
  /// media files matching the item's title, sorted by last-modified descending.
  Future<File?> _findDownloadedFile(DownloadItem item) async {
    try {
      return await findDownloadedFile(item);
    } catch (e) {
      LoggingService().warning(
        'Failed to find downloaded file: $e',
        component: 'DownloadProvider',
      );
      return null;
    }
  }

  final _activeSaves = DownloadSaveQueue();

  Future<void> _saveActiveDownloads() =>
      _activeSaves.schedule(_saveActiveDownloadsBody);

  Future<void> _saveActiveDownloadsBody() async {
    final activeBox = _activeDownloadsBox;
    if (!_isInit || activeBox == null) return;
    // Snapshot before the awaits. Only write changed entries via a single
    // putAll() batch (eliminates O(N^2) sequential Hive flushes on playlists).
    final toPut = <String, DownloadItem>{};
    for (final item in _activeDownloads) {
      if (!identical(activeBox.get(item.id), item)) {
        toPut[item.id] = item;
      }
    }
    final keysToDelete = <dynamic>[];
    for (final key in activeBox.keys) {
      if (!_activeIndexById.containsKey(key)) {
        keysToDelete.add(key);
      }
    }
    if (keysToDelete.isNotEmpty) {
      await activeBox.deleteAll(keysToDelete);
    }
    if (toPut.isNotEmpty) {
      await activeBox.putAll(toPut);
    }
  }

  /// On startup, check for orphaned active downloads from a previous session
  /// that were interrupted (e.g. by app crash or restart) and move them to history as failed.
  /// Paused items are preserved as paused so they can be resumed across restarts.
  /// Robust against corrupted entries (unknown typeId 33 etc.) — skips bad entries.
  Future<void> _restoreOrphanedDownloads() async {
    final activeBox = _activeDownloadsBox;
    final historyBox = _downloadsBox;
    if (activeBox == null) return;
    final interrupted = <dynamic, DownloadItem>{};
    final paused = <DownloadItem>[];
    // Read box values per-key to isolate corrupted entries.
    try {
      for (final key in activeBox.keys.toList()) {
        try {
          final item = activeBox.get(key);
          if (item == null) continue;
          if (item.status == DownloadStatus.paused) {
            paused.add(item);
          } else {
            interrupted[key] = item.copyWith(
              status: DownloadStatus.failed,
              error: 'App was restarted, download interrupted',
              completedDate: DateTime.now(),
            );
          }
        } catch (e, stackTrace) {
          LoggingService().warning(
            'Skipping corrupted orphaned entry "$key": $e',
            component: 'DownloadProvider',
            error: e,
            stackTrace: stackTrace,
          );
          try {
            await activeBox.delete(key);
          } catch (_) {}
        }
      }
    } catch (e, stackTrace) {
      LoggingService().warning(
        'Failed to read active downloads box (corrupted): $e. Clearing box.',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      LoggingService().showUserLog(
        'Corrupted active downloads were reset to recover the app',
        isWarning: true,
      );
      try {
        await activeBox.clear();
      } catch (_) {}
      return;
    }

    // Paused records are already durable. Build their index once and avoid
    // clearing and rewriting the active box on every launch.
    if (paused.isNotEmpty) {
      _activeDownloads.addAll(paused);
      _markActiveDirty();
      LoggingService().info(
        'Preserved ${paused.length} paused download(s) for resume',
        component: 'DownloadProvider',
      );
    }

    if (interrupted.isEmpty || historyBox == null) return;
    // Only remove records after history has been written successfully.
    try {
      await historyBox.putAll({
        for (final item in interrupted.values) item.id: item,
      });
      await activeBox.deleteAll(interrupted.keys);
    } catch (e, stackTrace) {
      LoggingService().warning(
        'Failed to move interrupted downloads to history: $e',
        component: 'DownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// Resume downloads that were paused during graceful shutdown
  Future<void> resumeInterruptedDownloads() async {
    int resumed = 0;
    for (int i = 0; i < _activeDownloads.length; i++) {
      final item = _activeDownloads[i];
      if (item.status == DownloadStatus.paused) {
        _activeDownloads[i] = item.copyWith(status: DownloadStatus.queued);
        resumed++;
      }
    }
    if (resumed > 0) {
      LoggingService().info(
        'Resuming $resumed interrupted download(s)',
        component: 'DownloadProvider',
      );
      _markActiveProgressDirty();
      _saveActiveDownloads();
      notifyListeners();
      _processQueue();
    }
  }

  Future<int?> _getAvailableDiskSpace(String dirPath) async {
    try {
      final normalized = p.normalize(dirPath);
      String drive = p.rootPrefix(normalized);
      if (drive.isEmpty) {
        try {
          final current = Directory.current.path;
          drive = p.rootPrefix(p.normalize(current));
        } catch (_) {}
      }
      if (drive.isEmpty && Platform.isWindows) {
        drive = r'C:\';
      }
      if (Platform.isWindows && drive.isNotEmpty && !drive.endsWith('\\')) {
        if (drive.length == 2 && drive.endsWith(':')) drive = '$drive\\';
      }

      final cacheKey = Platform.isWindows ? drive.toUpperCase() : normalized;
      final cached = _diskSpaceCache[cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.at) < _diskSpaceCacheTtl) {
        return cached.bytes;
      }

      int? resultBytes;
      if (Platform.isWindows) {
        // Fast zero-subprocess Win32 FFI call (<0.05 ms, locale-independent).
        resultBytes = WindowsDiskSpace.getAvailableBytes(drive);
        if (resultBytes == null) {
          try {
            final result = await _runProcessWithTimeout(
              'fsutil',
              ['volume', 'diskfree', drive],
              const Duration(seconds: 5),
            );
            if (result != null && result.exitCode == 0) {
              final out = result.stdout.toString();
              final match = _fsutilAvailRegex.firstMatch(out);
              if (match != null) {
                resultBytes = int.tryParse(match.group(1)!);
              } else {
                final match2 = _fsutilTotalFreeRegex.firstMatch(out);
                if (match2 != null) {
                  resultBytes = int.tryParse(match2.group(1)!);
                }
              }
            }
          } catch (_) {}
        }
      } else {
        try {
          final dfResult = await _runProcessWithTimeout(
            'df',
            ['-k', dirPath],
            const Duration(seconds: 5),
          );
          if (dfResult != null && dfResult.exitCode == 0) {
            final lines = dfResult.stdout.toString().split('\n');
            if (lines.length >= 2) {
              final parts = lines[1].trim().split(_whitespaceRegex);
              if (parts.length >= 4) {
                final availK = int.tryParse(parts[3]);
                if (availK != null) resultBytes = availK * 1024;
              }
            }
          }
        } catch (_) {}
      }

      if (resultBytes != null) {
        _diskSpaceCache[cacheKey] = (bytes: resultBytes, at: DateTime.now());
      }
      return resultBytes;
    } catch (_) {
      return null;
    }
  }

  Future<ProcessResult?> _runProcessWithTimeout(String exe, List<String> args, Duration timeout) async {
    Process? proc;
    try {
      proc = await Process.start(exe, args, runInShell: true);
      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      final outSub = proc.stdout.transform(const SystemEncoding().decoder).listen(stdoutBuf.write);
      final errSub = proc.stderr.transform(const SystemEncoding().decoder).listen(stderrBuf.write);
      int exitCode;
      try {
        exitCode = await proc.exitCode.timeout(timeout, onTimeout: () async {
          await _killProcessTree(proc);
          throw TimeoutException('Process $exe timed out after ${timeout.inSeconds}s');
        });
      } on TimeoutException {
        try { await outSub.cancel(); } catch (_) {}
        try { await errSub.cancel(); } catch (_) {}
        return null;
      }
      try {
        await Future.wait<void>([
          outSub.asFuture<void>(),
          errSub.asFuture<void>(),
        ]).timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => [],
        );
      } catch (_) {}
      return ProcessResult(proc.pid, exitCode, stdoutBuf.toString(), stderrBuf.toString());
    } catch (_) {
      if (proc != null) unawaited(_killProcessTree(proc));
      return null;
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  bool _isDisposed = false;

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    // P5 fix: cancel idle timer to prevent post-dispose box access
    _activeBoxIdleTimer?.cancel();
    _activeBoxIdleTimer = null;
    _pendingProgressNotify?.cancel();
    _pendingProgressNotify = null;
    for (final process in _activeProcesses.values) {
      unawaited(_killProcessTree(process));
    }
    _activeProcesses.clear();
    _currentlyProcessingIds.clear();
    _startGeneration.clear();
    _activeIndexById.clear();
    _diskSpaceCache.clear();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
