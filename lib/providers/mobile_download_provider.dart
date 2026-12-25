import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/downloaded_file_finder.dart';
import '../core/utils/error_helper.dart';
import '../models/download_item.dart';
import '../models/download_mode.dart';
import 'download_save_queue.dart';
import 'download_utils.dart';
import '../providers/platform_settings_provider.dart';
import '../services/core/android_storage_service.dart';
import '../services/cookie/cookie_service.dart';
import '../services/notification/download_foreground_service.dart';
import '../services/notification/notification_service.dart';
import '../services/core/logging_service.dart';
import '../services/ytdlp/native_ytdlp_android.dart';
import '../services/ytdlp/ytdlp_service_android.dart';

/// Mobile-optimized download provider with foreground service integration.
class MobileDownloadProvider extends ChangeNotifier
    with WidgetsBindingObserver {
  static const String _historyBoxName = AppConstants.mobileDownloadsHistoryBox;
  static const String _activeBoxName = AppConstants.mobileActiveDownloadsBox;
  final dynamic ytdlpService; // YtdlpServiceAndroid on mobile
  final DownloadForegroundService _foregroundService =
      DownloadForegroundService();
  final AndroidStorageService _storageService = AndroidStorageService();
  final LoggingService _logger = LoggingService();
  final PlatformSettingsProvider? _settingsProvider;
  final NotificationService? _notificationService;
  final Future<void>? _hiveReady;

  final List<DownloadItem> _downloads = [];
  // O(1) id -> index lookup so native progress ticks & UI slots never scan 200+ history items.
  final Map<String, int> _downloadIndexById = {};
  final Map<String, StreamController<double>> _progressControllers = {};
  final Map<String, String> _processToDownloadId = {};
  StreamSubscription<Map<String, dynamic>>? _nativeEventsSubscription;
  Box<DownloadItem>? _historyBox;
  Box<DownloadItem>? _activeBox;

  final Set<String> _currentlyProcessingIds = {};
  final Set<String> _hasSeenMediaProgress = {};

  // Precompiled regexes — eliminates 5+ RegExp compilations per native progress tick.
  static final RegExp _speedBytesRegex = RegExp(
    r'at\s+([0-9]*\.?[0-9]+)\s*([KMG]?i?)B/s',
    caseSensitive: false,
  );
  static final RegExp _aria2SpeedRegex = RegExp(
    r'DL:\s*([0-9]*\.?[0-9]+)\s*([KMG]?i?)B',
    caseSensitive: false,
  );
  static final RegExp _aria2LineRegex = RegExp(
    r'\[#[0-9a-fA-F]{6}\s+([^\s(]+)\((\d+(?:\.\d+)?)%\)(?:.*?DL:(\S+))?(?:.*?ETA:([^\s\]]+))?',
  );
  static final RegExp _aria2EtaPartRegex = RegExp(
    r'^(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$',
    caseSensitive: false,
  );
  static final RegExp _ytdlpEtaPartsRegex = RegExp(
    r'ETA\s+(?:(\d+):)?(\d+):(\d+)',
  );
  static final RegExp _passKeepSuffixRegex = RegExp(
    r'\s*\(pass\s+-k\s+to\s+keep\)\s*$',
    caseSensitive: false,
  );
  static final RegExp _deletingPrefixRegex = RegExp(
    r'^deleting original file\s+',
    caseSensitive: false,
  );
  static const List<String> _nonMediaExtensions = [
    '.info.json',
    '.annotations.xml',
    '.live_chat.json',
    '.description',
    '.webp',
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.bmp',
    '.vtt',
    '.srt',
    '.ass',
    '.ssa',
    '.ttml',
    '.lrc',
    '.srv1',
    '.srv2',
    '.srv3',
    '.json3',
  ];
  static const List<String> _tempSuffixes = [
    '.part',
    '.temp',
    '.ytdl',
    '.aria2',
  ];
  static final RegExp _percentRegex = RegExp(r'(\d+\.?\d*)%');
  static final RegExp _sizeRegex = RegExp(r'of\s+([0-9.]+\s*[KMG]i?B)');
  static final RegExp _speedTextRegex = RegExp(r'at\s+([0-9.]+\s*[KMG]?i?B/s)');
  static final RegExp _etaRegex = RegExp(r'ETA\s+(\S+)');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(0);

  // Per-download last foreground phase notification timestamp.
  final Map<String, DateTime> _lastFgNotifyAt = {};

  // Cached temp dir path & short-TTL disk-space cache.
  String? _cachedTempDirPath;
  final Map<String, ({int bytes, DateTime at})> _diskSpaceCache = {};
  static const Duration _diskSpaceCacheTtl = Duration(seconds: 30);

  bool _isDisposed = false;
  bool _isInitialized = false;
  // Default max concurrent downloads. Settings override still applies below.
  int _maxConcurrentDownloads = 2;
  // B20 fix: collision-free ID counter
  static int _idCounter = 0;
  // P7 fix: re-entrancy guard for concurrent initialize() calls
  Completer<void>? _initCompleter;

  // PF2 fix: cached unmodifiable/filtered views for select identity stability
  List<DownloadItem>? _cachedDownloads;
  List<DownloadItem>? _cachedActiveDownloads;
  List<String>? _cachedActiveDownloadIds;
  List<DownloadItem>? _cachedCompletedDownloads;
  List<DownloadItem>? _cachedFailedDownloads;
  List<DownloadItem>? _cachedCancelledDownloads;
  List<DownloadItem>? _cachedHistoryDownloads;
  bool _downloadsDirty = true;
  bool _activeDirty = true;
  bool _activeIdsDirty = true;
  bool _completedDirty = true;
  bool _failedDirty = true;
  bool _cancelledDirty = true;
  bool _historyDirty = true;

  // Progress events from yt-dlp arrive at native callback rate (~1-5/s per
  // download). Coalescing the UI notification to ~10 Hz cuts rebuild work
  // sharply; the cards' tweened progress bars smooth between ticks, so the
  // result is visually identical. Status changes bypass the throttle.
  static const Duration _progressNotifyThrottle = Duration(milliseconds: 100);
  Timer? _pendingProgressNotify;
  DateTime _lastProgressNotifyAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _throttledProgressNotify() {
    if (_isDisposed) return;
    final sinceLast = DateTime.now().difference(_lastProgressNotifyAt);
    if (sinceLast >= _progressNotifyThrottle) {
      _lastProgressNotifyAt = DateTime.now();
      notifyListeners();
      return;
    }
    _pendingProgressNotify ??= Timer(_progressNotifyThrottle - sinceLast, () {
      _pendingProgressNotify = null;
      _lastProgressNotifyAt = DateTime.now();
      notifyListeners();
    });
  }

  void _flushPendingProgressNotify() {
    _pendingProgressNotify?.cancel();
    _pendingProgressNotify = null;
    _lastProgressNotifyAt = DateTime.now();
    notifyListeners();
  }

  void _rebuildDownloadIndex() {
    _downloadIndexById.clear();
    for (int i = 0; i < _downloads.length; i++) {
      _downloadIndexById[_downloads[i].id] = i;
    }
  }

  // Structural edits rebuild the index. Late events for removed IDs are
  // ordinary misses and must not reindex the entire queue.
  int _indexOfDownload(String id) => _downloadIndexById[id] ?? -1;

  void _markDownloadsDirty() {
    _rebuildDownloadIndex();
    _markStatusDirty();
  }

  // Replacing an item in place leaves every ID at the same index.
  void _markStatusDirty() {
    _downloadsDirty = true;
    _activeDirty = true;
    _activeIdsDirty = true;
    _completedDirty = true;
    _failedDirty = true;
    _cancelledDirty = true;
    _historyDirty = true;
  }

  /// Marks active item fields dirty (progress/speed/statusText) without
  /// invalidating [activeDownloadIds] list identity or history views.
  void _markActiveOnlyDirty() {
    _downloadsDirty = true;
    _activeDirty = true;
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  MobileDownloadProvider({
    required this.ytdlpService,
    CookieService? cookieService, // kept for signature compatibility
    PlatformSettingsProvider? settingsProvider,
    NotificationService? notificationService,
    Future<void>? hiveReady,
  }) : _settingsProvider = settingsProvider,
       _notificationService = notificationService,
       _hiveReady = hiveReady {
    final settings = _settingsProvider;
    if (settings != null) {
      _maxConcurrentDownloads = settings.maxConcurrentDownloads;
      settings.addListener(_onSettingsChanged);
    }
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_saveActiveDownloads());
    }
  }

  void _onSettingsChanged() {
    final settings = _settingsProvider;
    if (settings != null &&
        _maxConcurrentDownloads != settings.maxConcurrentDownloads) {
      _maxConcurrentDownloads = settings.maxConcurrentDownloads;
      _processQueue();
    }
  }

  List<DownloadItem> get downloads {
    if (_downloadsDirty || _cachedDownloads == null) {
      _cachedDownloads = List.unmodifiable(_downloads);
      _downloadsDirty = false;
    }
    return _cachedDownloads!;
  }

  List<DownloadItem> get activeDownloads {
    if (_activeDirty || _cachedActiveDownloads == null) {
      _cachedActiveDownloads = List.unmodifiable(
        _downloads.where((d) => isActiveDownloadStatus(d.status)),
      );
      _activeDirty = false;
    }
    return _cachedActiveDownloads!;
  }

  /// Cached ordered list of active download IDs — identity-stable across
  /// 10 Hz progress ticks; only rebuilt when list membership/order changes.
  List<String> get activeDownloadIds {
    if (_activeIdsDirty || _cachedActiveDownloadIds == null) {
      _cachedActiveDownloadIds = List<String>.unmodifiable(
        _downloads
            .where((d) => isActiveDownloadStatus(d.status))
            .map((d) => d.id),
      );
      _activeIdsDirty = false;
    }
    return _cachedActiveDownloadIds!;
  }

  /// O(1) lookup of a single active download by [id] so card widgets can
  /// subscribe only to their own item updates.
  DownloadItem? activeDownloadById(String id) {
    final idx = _indexOfDownload(id);
    if (idx == -1) return null;
    final item = _downloads[idx];
    return isActiveDownloadStatus(item.status) ? item : null;
  }

  List<DownloadItem> get completedDownloads {
    if (_completedDirty || _cachedCompletedDownloads == null) {
      _cachedCompletedDownloads = List.unmodifiable(
        _downloads.where((d) => d.status == DownloadStatus.completed),
      );
      _completedDirty = false;
    }
    return _cachedCompletedDownloads!;
  }

  List<DownloadItem> get failedDownloads {
    if (_failedDirty || _cachedFailedDownloads == null) {
      _cachedFailedDownloads = List.unmodifiable(
        _downloads.where((d) => d.status == DownloadStatus.failed),
      );
      _failedDirty = false;
    }
    return _cachedFailedDownloads!;
  }

  List<DownloadItem> get cancelledDownloads {
    if (_cancelledDirty || _cachedCancelledDownloads == null) {
      _cachedCancelledDownloads = List.unmodifiable(
        _downloads.where((d) => d.status == DownloadStatus.cancelled),
      );
      _cancelledDirty = false;
    }
    return _cachedCancelledDownloads!;
  }

  List<DownloadItem> get historyDownloads {
    if (_historyDirty || _cachedHistoryDownloads == null) {
      _cachedHistoryDownloads = List.unmodifiable(
        _downloads.where((d) => isTerminalDownloadStatus(d.status)),
      );
      _historyDirty = false;
    }
    return _cachedHistoryDownloads!;
  }

  bool get isInitialized => _isInitialized;
  int get maxConcurrentDownloads => _maxConcurrentDownloads;
  int get activeDownloadsCount => activeDownloadIds.length;
  DownloadItem? get firstActiveDownload {
    final ids = activeDownloadIds;
    return ids.isEmpty ? null : activeDownloadById(ids.first);
  }
  int get runningDownloadsCount => _downloads
      .where((d) => isRunningDownloadStatus(d.status))
      .length;

  Future<void> initialize() async {
    if (_isInitialized) return;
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
      await _initHistoryStorage();
      await _initBackground();
      _isInitialized = true;
      _logger.info(
        'MobileDownloadProvider initialized',
        component: 'MobileDownloadProvider',
      );
      _initCompleter!.complete();
    } catch (e, stackTrace) {
      _logger.error(
        'Failed to initialize MobileDownloadProvider',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      if (!_initCompleter!.isCompleted) _initCompleter!.complete();
      _initCompleter = null;
    }
  }

  Future<Box<DownloadItem>?> _openBoxWithRecovery(String boxName) async {
    try {
      return await Hive.openBox<DownloadItem>(boxName);
    } catch (e, stackTrace) {
      LoggingService().warning(
        'Hive box "$boxName" open failed ($e). Attempting corruption recovery...',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      try {
        await Hive.deleteBoxFromDisk(boxName);
      } catch (_) {}
      try {
        return await Hive.openBox<DownloadItem>(boxName);
      } catch (retryErr, retrySt) {
        LoggingService().warning(
          'Reopening box "$boxName" failed ($retryErr). Falling back to recovery box...',
          component: 'MobileDownloadProvider',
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
            component: 'MobileDownloadProvider',
            error: fallbackErr,
            stackTrace: fallbackSt,
          );
          return null;
        }
      }
    }
  }

  Future<void> _initHistoryStorage() async {
    // Open history box and active downloads box in parallel with corruption recovery
    final needHistory = _historyBox == null || !_historyBox!.isOpen;
    final needActive = _activeBox == null || !_activeBox!.isOpen;
    if (needHistory && needActive) {
      final boxes = await Future.wait([
        _openBoxWithRecovery(_historyBoxName),
        _openBoxWithRecovery(_activeBoxName),
      ]);
      _historyBox = boxes[0];
      _activeBox = boxes[1];
    } else if (needHistory) {
      _historyBox = await _openBoxWithRecovery(_historyBoxName);
    } else if (needActive) {
      _activeBox = await _openBoxWithRecovery(_activeBoxName);
    }

    // Trim history box if it exceeds 200 entries – per-key safe read.
    if (_historyBox != null) {
      try {
        if (_historyBox!.length > 200) {
          final List<MapEntry<dynamic, DownloadItem>> entries = [];
          for (final k in _historyBox!.keys) {
            try {
              final v = _historyBox!.get(k);
              if (v != null) entries.add(MapEntry(k, v));
            } catch (e, st) {
              _logger.warning(
                'Skipping corrupted history entry "$k" during trim: $e',
                component: 'MobileDownloadProvider',
                error: e,
                stackTrace: st,
              );
              try {
                await _historyBox!.delete(k);
              } catch (_) {}
            }
          }
          entries.sort(
            (a, b) => compareHistoryOldestFirst(a.value, b.value),
          );
          final excess = entries.length - 200;
          for (int i = 0; i < excess; i++) {
            try {
              await _historyBox!.delete(entries[i].key);
            } catch (e, st) {
              _logger.warning(
                'Failed to delete excess history entry ${entries[i].key}: $e',
                component: 'MobileDownloadProvider',
                error: e,
                stackTrace: st,
              );
            }
          }
        }
      } catch (e, stackTrace) {
        _logger.warning(
          'Failed to trim history box (corrupted): $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: stackTrace,
        );
      }
    }

    // Read persisted history per-key to isolate corrupted entries.
    List<DownloadItem> persistedHistory = [];
    if (_historyBox != null) {
      try {
        for (final key in _historyBox!.keys.toList()) {
          try {
            final item = _historyBox!.get(key);
            if (item != null) persistedHistory.add(item);
          } catch (e, stackTrace) {
            _logger.warning(
              'Skipping corrupted history entry "$key": $e',
              component: 'MobileDownloadProvider',
              error: e,
              stackTrace: stackTrace,
            );
            try {
              await _historyBox!.delete(key);
            } catch (_) {}
          }
        }
        persistedHistory.sort(compareHistoryNewestFirst);
      } catch (e, stackTrace) {
        // Box-level corruption when reading keys/values.
        LoggingService().warning(
          'Failed to read history box values (corrupted): $e. Clearing and recreating box.',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: stackTrace,
        );
        LoggingService().showUserLog(
          'Corrupted download history was reset to recover the app',
          isWarning: true,
        );
        try {
          await _historyBox!.clear();
        } catch (_) {
          try {
            await Hive.deleteBoxFromDisk(_historyBoxName);
            _historyBox = await Hive.openBox<DownloadItem>(_historyBoxName);
          } catch (_) {}
        }
        persistedHistory = [];
      }
    }

    // Pre-existing active items if any were added before init completed
    final preInitActive = _downloads
        .where((d) => !_isTerminalStatus(d.status))
        .toList();

    _downloads
      ..clear()
      ..addAll(preInitActive)
      ..addAll(persistedHistory);

    _markDownloadsDirty();

    // Restore orphaned in-flight downloads from active box as paused
    await _restoreOrphanedDownloads(notify: false);
    notifyListeners();
  }

  final _activeSaves = DownloadSaveQueue();

  Future<void> _saveActiveDownloads() =>
      _activeSaves.schedule(_saveActiveDownloadsBody);

  Future<void> _saveActiveDownloadsBody() async {
    final box = _activeBox;
    if (box == null || !box.isOpen) return;

    try {
      final toPut = <String, DownloadItem>{};
      for (final d in _downloads) {
        if (!_isTerminalStatus(d.status)) {
          if (!identical(box.get(d.id), d)) {
            toPut[d.id] = d;
          }
        }
      }

      // Delete any items from active box that are no longer active
      final keysToDelete = <dynamic>[];
      for (final key in box.keys) {
        final index = _downloadIndexById[key];
        if (index == null || _isTerminalStatus(_downloads[index].status)) {
          keysToDelete.add(key);
        }
      }
      if (keysToDelete.isNotEmpty) {
        await box.deleteAll(keysToDelete);
      }

      // Batch-write only changed active items (eliminates O(N^2) Hive flushes)
      if (toPut.isNotEmpty) {
        await box.putAll(toPut);
      }
    } catch (e, stackTrace) {
      _logger.warning(
        'Failed to save active downloads: $e',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// Remove a single item from the active box upon becoming terminal or removed.
  Future<void> _removeActiveDownload(String downloadId) async {
    final box = _activeBox;
    if (box == null || !box.isOpen) return;
    try {
      await box.delete(downloadId);
    } catch (e, stackTrace) {
      _logger.warning(
        'Failed to remove active download $downloadId: $e',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// On startup, inspect items in _activeBox.
  /// Any item that was in-flight (downloadingVideo, downloadingAudio, merging, pending, queued)
  /// when the process was killed should be restored with status DownloadStatus.paused
  /// ('Interrupted by app close - tap to resume').
  /// Existing partial download files (.part / .ytdl) are retained on disk.
  Future<void> _restoreOrphanedDownloads({bool notify = true}) async {
    final box = _activeBox;
    if (box == null || !box.isOpen) return;

    final List<DownloadItem> orphans = [];
    for (final key in box.keys.toList()) {
      try {
        final item = box.get(key);
        if (item != null) orphans.add(item);
      } catch (e, stackTrace) {
        _logger.warning(
          'Skipping corrupted active download entry "$key": $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: stackTrace,
        );
        try {
          await box.delete(key);
        } catch (_) {}
      }
    }

    if (orphans.isEmpty) return;

    _logger.info(
      'Restoring ${orphans.length} active download(s) from previous session',
      component: 'MobileDownloadProvider',
    );

    const interruptedMsg = 'Interrupted by app close - tap to resume';
    final List<DownloadItem> restoredActive = [];
    final toPut = <String, DownloadItem>{};
    final toDelete = <dynamic>[];

    for (final item in orphans) {
      if (_isTerminalStatus(item.status)) {
        await _persistHistoryItem(item);
        toDelete.add(item.id);
        continue;
      }

      if (item.status == DownloadStatus.paused) {
        // Paused items are preserved as paused across restarts
        restoredActive.add(item);
      } else {
        // In-flight items (downloadingVideo, downloadingAudio, merging, pending, queued)
        // are transitioned to paused so user can tap to resume without losing partial downloads
        final restored = item.copyWith(
          status: DownloadStatus.paused,
          speed: 0.0,
          eta: 0,
          statusText: interruptedMsg,
          error: interruptedMsg,
        );
        restoredActive.add(restored);
        toPut[restored.id] = restored;
      }
    }
    if (toDelete.isNotEmpty) {
      await box.deleteAll(toDelete);
    }
    if (toPut.isNotEmpty) {
      await box.putAll(toPut);
    }

    final restoredIds = restoredActive.map((d) => d.id).toSet();
    final nonRestoredActive = _downloads
        .where(
          (d) => !_isTerminalStatus(d.status) && !restoredIds.contains(d.id),
        )
        .toList();
    final terminalHistory = _downloads
        .where((d) => _isTerminalStatus(d.status))
        .toList();

    _downloads
      ..clear()
      ..addAll(restoredActive)
      ..addAll(nonRestoredActive)
      ..addAll(terminalHistory);

    _markDownloadsDirty();
    if (notify) {
      notifyListeners();
    }
  }

  @visibleForTesting
  Box<DownloadItem>? get activeBox => _activeBox;

  @visibleForTesting
  Future<void> restoreOrphanedDownloads() => _restoreOrphanedDownloads();

  @visibleForTesting
  Future<void> saveActiveDownloads() => _saveActiveDownloads();

  Future<void> _persistHistoryItem(DownloadItem item) async {
    final box = _historyBox;
    if (box == null) return;
    await box.put(item.id, item);
    // P6 fix: trim history to max 200 entries to prevent unbounded growth
    if (box.length > 200) {
      final entries = <MapEntry<dynamic, DownloadItem>>[];
      for (final k in box.keys.toList()) {
        try {
          final v = box.get(k);
          if (v != null) {
            entries.add(MapEntry(k, v));
          } else {
            await box.delete(k);
          }
        } catch (_) {
          await box.delete(k).catchError((_) {});
        }
      }
      if (entries.length > 200) {
        entries.sort(
          (a, b) => (a.value.completedDate ?? _epoch).compareTo(
            b.value.completedDate ?? _epoch,
          ),
        );
        final excess = entries.length - 200;
        await box.deleteAll(entries.take(excess).map((e) => e.key));
      }
    }
  }

  Future<void> _removeHistoryItem(String downloadId) async {
    final box = _historyBox;
    if (box == null) return;
    await box.delete(downloadId);
  }

  Future<void> _removeHistoryByStatus(DownloadStatus status) async {
    final box = _historyBox;
    if (box == null) return;
    final keysToDelete = box.values
        .where((item) => item.status == status)
        .map((item) => item.id)
        .toList();
    if (keysToDelete.isNotEmpty) {
      await box.deleteAll(keysToDelete);
    }
  }

  Future<void> _initBackground() async {
    await _foregroundService.initialize();

    _nativeEventsSubscription ??= NativeYtdlpAndroid.downloadEvents
        .handleError(
          (error) {
            _logger.warning(
              'Native download events unavailable: $error',
              component: 'MobileDownloadProvider',
            );
          },
          test: (error) =>
              error is MissingPluginException || error is PlatformException,
        )
        .listen(
          _handleNativeDownloadEvent,
          onError: (error) {
            _logger.warning(
              'Native download events stream error: $error',
              component: 'MobileDownloadProvider',
            );
          },
        );
  }

  void setMaxConcurrentDownloads(int max) {
    _maxConcurrentDownloads = max.clamp(1, 10);
    notifyListeners();
    _processQueue();
  }

  /// Returns true when a new item was queued, false when it was a duplicate.
  Future<bool> addDownload({
    required String url,
    required String title,
    required DownloadMode mode,
    String? formatId,
    String? thumbnailUrl,
    String? outputPath,
    Map<String, dynamic>? options,
    int? estimatedFileSize,
  }) async {
    try {
      // B20 fix: URL dedupe (desktop parity) - avoid duplicate active downloads
      final alreadyExists = _downloads.any(
        (d) => d.url == url && !_isTerminalStatus(d.status),
      );
      if (alreadyExists) {
        _logger.info(
          'Download already in queue: $title',
          component: 'MobileDownloadProvider',
        );
        _logger.showUserLog('Already downloading: $title', isWarning: true);
        return false;
      }
      // B20 fix: collision-free ID using microseconds + counter
      final downloadId =
          '${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';

      String saveDir;
      if (outputPath != null) {
        saveDir = outputPath;
      } else if (_settingsProvider?.outputPath != null &&
          _settingsProvider!.outputPath!.isNotEmpty) {
        // Use user-configured output path from settings
        saveDir = _settingsProvider.outputPath!;
      } else {
        saveDir = mode == DownloadMode.audioOnly
            ? await _storageService.getAudioDirectory()
            : await _storageService.getVideoDirectory();
      }

      // Resolve estimatedFileSize: explicit param wins, then options map
      final resolvedEstimatedSize =
          estimatedFileSize ??
          (options?['estimatedFileSize'] as int?) ??
          (options?['totalBytes'] as int?);
      final normalizedSize =
          (resolvedEstimatedSize != null && resolvedEstimatedSize > 0)
          ? resolvedEstimatedSize
          : null;

      final downloadItem = DownloadItem(
        id: downloadId,
        title: title,
        url: url,
        outputPath: saveDir,
        thumbnailUrl: thumbnailUrl,
        status: runningDownloadsCount >= _maxConcurrentDownloads
            ? DownloadStatus.queued
            : DownloadStatus.pending,
        progress: 0.0,
        audioOnly: mode == DownloadMode.audioOnly,
        formatId: formatId,
        audioFormatId: options?['audioFormatId'] as String?,
        videoQuality: _formatVideoQuality(options?['targetHeight']),
        audioQuality: options?['audioQuality'] as String?,
        subtitleLanguages: (options?['subtitleLanguages'] as List?)
            ?.map((e) => e.toString())
            .toList(),
        embedSubtitles: options?['embedSubtitles'] as bool? ?? false,
        sponsorBlock: options?['sponsorBlock'] as bool? ??
            _settingsProvider?.sponsorBlockEnabled ??
            false,
        useDownloadArchive: options?['useDownloadArchive'] as bool? ??
            _settingsProvider?.useDownloadArchive ??
            false,
        mergeOutputFormat: options?['mergeOutputFormat'] as String?,
        totalBytes: normalizedSize,
      );

      _downloads.add(downloadItem);
      _markDownloadsDirty();
      await _saveActiveDownloads();
      notifyListeners();
      _processQueue();
      return true;
    } catch (e, stackTrace) {
      _logger.error(
        'Failed to add download',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// PF10 fix (mobile parity): batched enqueue — one Hive write, one
  /// notifyListeners, one queue pass instead of N addDownload calls
  /// (N Hive writes + N rebuilds) when queuing a playlist.
  /// Returns the number of items actually added (dedup applied).
  Future<int> startDownloadsBatch({
    required List<({String url, String title, String? thumbnailUrl})> items,
    required DownloadMode mode,
    String? formatId,
    String? outputPath,
    Map<String, dynamic>? options,
    int? estimatedFileSize,
  }) async {
    if (items.isEmpty) return 0;
    try {
      // Resolve the save dir once for the whole batch.
      String saveDir;
      if (outputPath != null) {
        saveDir = outputPath;
      } else if (_settingsProvider?.outputPath != null &&
          _settingsProvider!.outputPath!.isNotEmpty) {
        saveDir = _settingsProvider.outputPath!;
      } else {
        saveDir = mode == DownloadMode.audioOnly
            ? await _storageService.getAudioDirectory()
            : await _storageService.getVideoDirectory();
      }

      final resolvedEstimatedSize =
          estimatedFileSize ??
          (options?['estimatedFileSize'] as int?) ??
          (options?['totalBytes'] as int?);
      final normalizedSize =
          (resolvedEstimatedSize != null && resolvedEstimatedSize > 0)
          ? resolvedEstimatedSize
          : null;

      // O(1) dedup within the batch and against non-terminal active downloads.
      final activeUrls = <String>{
        for (final d in _downloads)
          if (!_isTerminalStatus(d.status)) d.url,
      };
  
      final nextStatus = runningDownloadsCount >= _maxConcurrentDownloads
          ? DownloadStatus.queued
          : DownloadStatus.pending;

      var added = 0;
      for (final entry in items) {
        if (entry.url.isEmpty || !activeUrls.add(entry.url)) {
          continue;
        }

        _downloads.add(
          DownloadItem(
            id: '${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}',
            title: entry.title,
            url: entry.url,
            outputPath: saveDir,
            thumbnailUrl: entry.thumbnailUrl,
            status: nextStatus,
            progress: 0.0,
            audioOnly: mode == DownloadMode.audioOnly,
            formatId: formatId,
            audioFormatId: options?['audioFormatId'] as String?,
            videoQuality: _formatVideoQuality(options?['targetHeight']),
            audioQuality: options?['audioQuality'] as String?,
            subtitleLanguages: (options?['subtitleLanguages'] as List?)
                ?.map((e) => e.toString())
                .toList(),
            embedSubtitles: options?['embedSubtitles'] as bool? ?? false,
            sponsorBlock: options?['sponsorBlock'] as bool? ??
                _settingsProvider?.sponsorBlockEnabled ??
                false,
            useDownloadArchive: options?['useDownloadArchive'] as bool? ??
                _settingsProvider?.useDownloadArchive ??
                false,
            mergeOutputFormat: options?['mergeOutputFormat'] as String?,
            totalBytes: normalizedSize,
          ),
        );
        added++;
      }

      if (added == 0) {
        _logger.info(
          'Batch queue: no new items to add (all duplicates/empty)',
          component: 'MobileDownloadProvider',
        );
        return 0;
      }

      _markDownloadsDirty();
      await _saveActiveDownloads();
      notifyListeners();
      _processQueue();

      _logger.info(
        'Batch queued $added/${items.length} downloads',
        component: 'MobileDownloadProvider',
      );
      return added;
    } catch (e, stackTrace) {
      _logger.error(
        'Failed to queue batch downloads',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  final Map<String, double> _lastNativeProgress = {};

  void _processQueue() {
    final occupiedSlots = _downloads
        .where(
          (d) =>
              d.status == DownloadStatus.downloadingVideo ||
              d.status == DownloadStatus.downloadingAudio ||
              d.status == DownloadStatus.merging ||
              _currentlyProcessingIds.contains(d.id),
        )
        .length;
    final availableSlots = _maxConcurrentDownloads - occupiedSlots;
    if (availableSlots <= 0) return;

    final queuedItems = _downloads
        .where(
          (d) =>
              (d.status == DownloadStatus.queued ||
                  d.status == DownloadStatus.pending) &&
              !_currentlyProcessingIds.contains(d.id),
        )
        .take(availableSlots)
        .toList();

    for (final item in queuedItems) {
      _startDownload(item);
    }
  }

  Future<void> _startDownload(DownloadItem requestedItem) async {
    var item = requestedItem;
    if (_currentlyProcessingIds.contains(item.id)) return;
    _currentlyProcessingIds.add(item.id);
    try {
      if (ytdlpService is! YtdlpServiceAndroid) {
        throw UnsupportedError(
          'Only YtdlpServiceAndroid is supported on mobile',
        );
      }

      final hasPermission = await _storageService.requestStoragePermission();
      // Always resolve a guaranteed-writable directory. requestStoragePermission
      // no longer fakes a grant, and getSafeDownloadDirectory falls back to
      // app-specific storage when public Downloads is blocked.
      if (!hasPermission) {
        _logger.warning(
          'External storage permission not granted, redirecting to app storage',
          component: 'MobileDownloadProvider',
        );
        final safePath = await _storageService.getSafeDownloadDirectory();
        if (safePath != item.outputPath) {
          final updated = item.copyWith(outputPath: safePath);
          item = updated;
          final idx = _indexOfDownload(item.id);
          if (idx != -1 && isQueuedDownloadStatus(_downloads[idx].status)) {
            _downloads[idx] = updated;
            _markActiveOnlyDirty();
            await _saveActiveDownloads();
          }
          _logger.showUserLog(
            'Saving to app storage because external storage access was not granted. Files will still appear in Downloads after saving.',
          );
        }
      } else if (_storageService.isAppPrivatePath(item.outputPath)) {
        // Previously saved path is app-private; move writes to a safe path.
        final safePath = await _storageService.getSafeDownloadDirectory();
        if (safePath != item.outputPath) {
          final updated = item.copyWith(outputPath: safePath);
          item = updated;
          final idx = _indexOfDownload(item.id);
          if (idx != -1 && isQueuedDownloadStatus(_downloads[idx].status)) {
            _downloads[idx] = updated;
            _markActiveOnlyDirty();
            await _saveActiveDownloads();
          }
        }
      }

      // Disk-space pre-flight (B10 fix): check available space before download
      if (item.totalBytes != null && item.totalBytes! > 0) {
        final available = await _getAvailableDiskSpaceMobile(item.outputPath);
        if (available != null) {
          const bufferBytes = 100 * 1024 * 1024;
          final required = item.totalBytes! + bufferBytes;
          // H30: estimates are heuristic — only hard-fail on critically low space.
          const criticalFloorBytes = 50 * 1024 * 1024;
          if (available < criticalFloorBytes) {
            _logger.warning(
              'Insufficient disk space for ${item.title}: need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'MobileDownloadProvider',
            );
            await _failDownload(
              item.id,
              'Insufficient disk space. Need ${_formatBytes(item.totalBytes!)}, available ${_formatBytes(available)}. Free up space and try again.',
            );
            return;
          } else if (available < required) {
            _logger.warning(
              'Disk space may be tight for ${item.title}: estimated need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'MobileDownloadProvider',
            );
            _logger.showUserLog(
              'Disk space may be tight — estimated ${_formatBytes(required)} needed, ${_formatBytes(available)} free',
              isWarning: true,
            );
          } else {
            _logger.debug(
              'Disk-space pre-flight passed for ${item.title}: need ${_formatBytes(required)}, available ${_formatBytes(available)}',
              component: 'MobileDownloadProvider',
            );
          }
        } else {
          _logger.debug(
            'Unable to determine available disk space for ${item.outputPath}, proceeding anyway',
            component: 'MobileDownloadProvider',
          );
        }
      } else {
        _logger.debug(
          'Skipping disk-space pre-flight: totalBytes unknown for ${item.title}',
          component: 'MobileDownloadProvider',
        );
      }

      final service = ytdlpService as YtdlpServiceAndroid;

      if (!_currentlyProcessingIds.contains(item.id)) return;
      final checkIndex = _indexOfDownload(item.id);
      if (checkIndex == -1 ||
          _isTerminalStatus(_downloads[checkIndex].status) ||
          _downloads[checkIndex].status == DownloadStatus.paused) {
        return;
      }

      _updateDownloadStatus(
        item.id,
        item.audioOnly
            ? DownloadStatus.downloadingAudio
            : DownloadStatus.downloadingVideo,
      );

      final statusIndex = _indexOfDownload(item.id);
      if (statusIndex != -1 &&
          !_isTerminalStatus(_downloads[statusIndex].status) &&
          _downloads[statusIndex].status != DownloadStatus.paused) {
        _downloads[statusIndex] = _downloads[statusIndex].copyWith(
          statusText: 'Preparing download...',
        );
        _markActiveOnlyDirty();
        notifyListeners();
      }

      // Build format string for foreground service
      String? format;
      if (item.audioOnly) {
        format = item.audioFormatId ?? 'bestaudio';
      } else if (item.formatId != null && item.audioFormatId != null) {
        format = '${item.formatId}+${item.audioFormatId}';
      } else if (item.formatId != null) {
        format = item.formatId;
      }

      try {
        await _foregroundService.startDownload(
          downloadId: item.id,
          url: item.url,
          outputPath: item.outputPath,
          title: item.title,
          format: format,
          cookiesPath: service.isUsingCookies ? service.cookiePath : null,
          userAgent: service.userAgent,
        );
      } catch (e) {
        _logger.warning(
          'Foreground service notification failed (non-fatal): $e',
          component: 'MobileDownloadProvider',
        );
      }

      // Cancel during startDownload used to fall through and still enqueue
      // yt-dlp. Stop here if the item was cancelled or paused in that gap.
      if (_downloadStartWasAbandoned(item.id)) return;

      _progressControllers[item.id]?.close();
      _progressControllers[item.id] = StreamController<double>.broadcast();

      _logger.info(
        'Enqueueing yt-dlp download: format=${item.formatId} -> dir=${item.outputPath}',
        component: 'MobileDownloadProvider',
      );

      // downloadVideo returns as soon as native work is enqueued.
      // Terminal outcomes (completed / error / cancelled) arrive ONLY via
      // _handleNativeDownloadEvent — never from this method return.
      final processId = await service.downloadVideo(
        url: item.url,
        outputPath: item.outputPath,
        processId: item.id,
        formatId: item.formatId,
        audioFormatId: item.audioFormatId,
        audioOnly: item.audioOnly,
        targetHeight: _parseTargetHeight(item.videoQuality),
        audioQuality: item.audioQuality,
        // Settings-gated embed flags — do NOT let the service default to true
        // when the user has turned them off in Settings.
        embedThumbnail: _settingsProvider?.embedThumbnail ?? true,
        embedMetadata: _settingsProvider?.embedMetadata ?? true,
        // Leave null so YtdlpServiceAndroid fills defaultConcurrentFragments (8).
        concurrentFragments: null,
        sponsorBlock: item.sponsorBlock,
        archivePath: item.useDownloadArchive
            ? p.join(item.outputPath, 'download_archive.txt')
            : null,
        embedSubtitles: item.embedSubtitles,
        subtitleLanguages: item.subtitleLanguages,
        mergeOutputFormat: item.mergeOutputFormat,
      );

      if (processId != null) {
        if (_isDisposed || _downloadStartWasAbandoned(item.id)) {
          await NativeYtdlpAndroid.cancelDownload(processId);
          await _foregroundService.cancelDownload(item.id);
          return;
        }
        _processToDownloadId[processId] = item.id;

        // Enqueue succeeded. Status is already downloadingVideo/Audio from
        // earlier in this method; refresh statusText so the UI is honest
        // that work is queued and completion waits on EventChannel.
        final latestIndex = _indexOfDownload(item.id);
        if (latestIndex != -1 &&
            !_isTerminalStatus(_downloads[latestIndex].status) &&
            _downloads[latestIndex].status != DownloadStatus.paused &&
            _downloads[latestIndex].progress == 0.0 &&
            (_downloads[latestIndex].statusText == null ||
                _downloads[latestIndex].statusText == 'Preparing download...')) {
          _downloads[latestIndex] = _downloads[latestIndex].copyWith(
            statusText: 'Download started...',
          );
          _markActiveOnlyDirty();
          notifyListeners();
        }
        // Do NOT call _completeDownload here — that is the EventChannel
        // terminal path only (_handleNativeDownloadEvent).
      } else {
        // Enqueue failed before any native work started.
        throw Exception('yt-dlp enqueue failed - check device logs');
      }
    } catch (e, stackTrace) {
      if (_isDisposed) return;
      final currentIndex = _indexOfDownload(item.id);
      if (currentIndex != -1 &&
          (_isTerminalStatus(_downloads[currentIndex].status) ||
              _downloads[currentIndex].status == DownloadStatus.paused)) {
        _progressControllers[item.id]?.close();
        _progressControllers.remove(item.id);
        _processToDownloadId.removeWhere((k, v) => v == item.id);
        _currentlyProcessingIds.remove(item.id);
        return;
      }
      _logger.error(
        'Download failed: ${item.title}',
        component: 'MobileDownloadProvider',
        error: e,
        stackTrace: stackTrace,
      );
      await _failDownload(item.id, e.toString());
    } finally {
      _currentlyProcessingIds.remove(item.id);
    }
  }

  @visibleForTesting
  void seedDownloadForTest(DownloadItem item) {
    _downloads.add(item);
    _markDownloadsDirty();
  }

  @visibleForTesting
  void handleNativeDownloadEventForTest(Map<String, dynamic> event) =>
      _handleNativeDownloadEvent(event);

  @visibleForTesting
  Future<bool> hasPartialFilesForTest(String dirPath) =>
      _hasPartialFiles(dirPath);

  void _handleNativeDownloadEvent(Map<String, dynamic> event) {
    final type = (event['event'] ?? '').toString();
    final processId = (event['process_id'] ?? '').toString();
    if (processId.isEmpty) return;

    final downloadId = _processToDownloadId[processId] ?? processId;
    final index = _indexOfDownload(downloadId);
    if (index == -1) return;

    final item = _downloads[index];

    if (type == 'started') {
      if (_isTerminalStatus(item.status) ||
          item.status == DownloadStatus.paused) {
        return;
      }
      _downloads[index] = item.copyWith(statusText: 'Downloading...');
      _markActiveOnlyDirty();
      notifyListeners();
      return;
    }

    if (type == 'progress') {
      if (_isTerminalStatus(item.status) ||
          item.status == DownloadStatus.paused) {
        return;
      }

      // Canonical path: native DownloadProgressTracker already computed phase,
      // overall dual-stream progress, speed, ETA, and statusText — and already
      // updated DownloadService directly in Kotlin.
      final canonicalPhase = event['phase'];
      final canonicalOverall = event['overall_progress'];
      if (canonicalPhase is String && canonicalOverall is num) {
        final isPreparing = canonicalPhase == 'preparing';
        final nextStatus = switch (canonicalPhase) {
          'preparing' =>
            item.audioOnly
                ? DownloadStatus.downloadingAudio
                : DownloadStatus.downloadingVideo,
          'downloading_video' => DownloadStatus.downloadingVideo,
          'downloading_audio' => DownloadStatus.downloadingAudio,
          'merging' => DownloadStatus.merging,
          _ => item.status,
        };
        if (canonicalPhase == 'downloading_video' ||
            canonicalPhase == 'downloading_audio') {
          _hasSeenMediaProgress.add(downloadId);
        }
        final rawOverall = canonicalOverall.toDouble().clamp(0.0, 0.99);
        final isRestarting = (item.statusText ?? '').contains('Restarting');
        final parsedProgress = isPreparing && item.progress == 0.0
            ? 0.0
            : (isRestarting ? rawOverall : max(item.progress, rawOverall))
                  .clamp(0.0, 0.99);
        final parsedSpeed = (nextStatus == DownloadStatus.merging || isPreparing)
            ? 0.0
            : ((event['speed_bytes'] as num?)?.toDouble() ?? item.speed);
        final rawEta = (event['eta'] as num?)?.toInt() ?? -1;
        final parsedEta = (nextStatus == DownloadStatus.merging || isPreparing)
            ? 0
            : (rawEta >= 0 ? rawEta : item.eta);
        final rawStatusText = event['status_text'];
        final readableStatus =
            (rawStatusText is String && rawStatusText.trim().isNotEmpty)
            ? rawStatusText.trim()
            : (item.statusText ?? '');
        final statusChanged = nextStatus != item.status;

        _downloads[index] = item.copyWith(
          progress: parsedProgress,
          speed: parsedSpeed,
          eta: parsedEta,
          status: nextStatus,
          statusText: readableStatus,
        );
        if (_isTerminalStatus(nextStatus)) {
          _markStatusDirty();
        } else {
          _markActiveOnlyDirty();
        }
        if (statusChanged) {
          unawaited(_saveActiveDownloads());
        }
        final controller = _progressControllers[downloadId];
        if (controller != null && !controller.isClosed) {
          controller.add(_downloads[index].progress);
        }
        if (statusChanged) {
          _flushPendingProgressNotify();
        } else {
          _throttledProgressNotify();
        }
        return;
      }

      // Fallback path for legacy / synthetic events without canonical fields.
      final rawProgress = (event['progress'] as num?)?.toDouble() ?? -1.0;
      final line = (event['line'] ?? '').toString();
      final lowerLine = line.toLowerCase();

      if ((lowerLine.contains('destination:') ||
              lowerLine.contains('has already been downloaded')) &&
          _isNonMediaPathLine(lowerLine)) {
        return;
      }

      final isAria2Line = _aria2LineRegex.hasMatch(line);
      final isYtdlpPercentLine =
          lowerLine.contains('[download]') && _percentRegex.hasMatch(line);
      if (isAria2Line ||
          isYtdlpPercentLine ||
          (lowerLine.contains('destination:') &&
              !_isNonMediaPathLine(lowerLine))) {
        _hasSeenMediaProgress.add(downloadId);
      }

      final hasMediaProgress =
          _hasSeenMediaProgress.contains(downloadId) || item.progress > 0;
      final rawEventEta = (event['eta'] as num?)?.toInt();
      final extractedEta = _extractEtaSeconds(line);
      final eta = extractedEta ??
          ((rawEventEta != null && rawEventEta >= 0) ? rawEventEta : item.eta);
      final status = _statusFromNativeLine(
        line,
        lowerLine,
        item,
        hasMediaProgress: hasMediaProgress,
      );
      var readableStatus = _humanReadableStatus(line, lowerLine, item);
      var nextStatus = status;

      final nativeProgress = rawProgress >= 0
          ? (rawProgress / 100.0).clamp(0.0, 1.0)
          : item.progress;
      final prevNative = _lastNativeProgress[downloadId] ?? 0.0;
      if (rawProgress >= 0) {
        _lastNativeProgress[downloadId] = nativeProgress;
      }

      // youtubedl-android only invokes the progress callback for `[download] X%`
      // / aria2c lines — Destination / Merger / ExtractAudio often never arrive.
      // Only apply the 0-70% / 70-95% dual-stream bands when merging two streams.
      final isDualStream = !item.audioOnly &&
          (item.audioFormatId != null ||
              item.formatId == null ||
              item.formatId!.contains('+'));
      final isRestarting = (item.statusText ?? '').contains('Restarting');
      final isSecondStream =
          isDualStream &&
          rawProgress >= 0 &&
          prevNative >= 0.95 &&
          nativeProgress < 0.50 &&
          nextStatus != DownloadStatus.merging;
      if (isSecondStream && nextStatus != DownloadStatus.downloadingAudio) {
        nextStatus = DownloadStatus.downloadingAudio;
        readableStatus = 'Downloading audio track...';
      }

      final statusChangedEarly = nextStatus != item.status;
      final isPhaseChange =
          statusChangedEarly &&
          (nextStatus == DownloadStatus.downloadingAudio ||
              nextStatus == DownloadStatus.downloadingVideo ||
              nextStatus == DownloadStatus.merging);

      // Overall dual-stream progress: video ≈ 0–70%, audio ≈ 70–95%,
      // merge/convert ≈ 95–100%. Single-stream tracks native progress 1:1.
      final acceptNativeProgress =
          isRestarting || isPhaseChange || isSecondStream;
      double parsedProgress;
      if (nextStatus == DownloadStatus.merging) {
        parsedProgress = max(item.progress, 0.95);
      } else if (isSecondStream) {
        // Map the audio file's 0–100% into the overall 70–95% band.
        parsedProgress = (0.70 + nativeProgress * 0.25).clamp(0.0, 0.95);
      } else if (isDualStream &&
          nextStatus == DownloadStatus.downloadingAudio &&
          item.status == DownloadStatus.downloadingAudio &&
          item.progress >= 0.70) {
        // Already in the audio band — keep mapping.
        parsedProgress = (0.70 + nativeProgress * 0.25).clamp(0.0, 0.95);
        if (nativeProgress >= 0.99 && !item.audioOnly) {
          nextStatus = DownloadStatus.merging;
          readableStatus = 'Merging video + audio...';
          parsedProgress = max(parsedProgress, 0.96);
        }
      } else if (isDualStream &&
          nextStatus != DownloadStatus.downloadingAudio) {
        if (rawProgress >= 0) {
          // Video half of a dual-stream download fills 0–70%. Mapping it 1:1
          // shows ~99%, then the audio phase snaps the bar back to 70%.
          final videoBand = (nativeProgress * 0.70).clamp(0.0, 0.70);
          parsedProgress = item.progress <= 0.70
              ? max(item.progress, videoBand)
              : videoBand;
        } else {
          parsedProgress = item.progress;
        }
      } else if (acceptNativeProgress) {
        parsedProgress = nativeProgress;
      } else {
        parsedProgress = rawProgress >= 0
            ? max(item.progress, nativeProgress)
            : item.progress;
        // Never present a finished bar while the job is still active.
        if (parsedProgress >= 1.0 &&
            nextStatus != DownloadStatus.completed &&
            nextStatus != DownloadStatus.merging) {
          parsedProgress = 0.99;
        }
      }

      // Recompute after possible synthetic merge flip.
      final statusChanged = nextStatus != item.status;

      // Zero out speed during merge/convert (no network throughput).
      final parsedSpeed = nextStatus == DownloadStatus.merging
          ? 0.0
          : (_extractSpeedBytesPerSecond(line) ?? item.speed);

      // Prefer an explicit phase label over a generic % line when we know
      // we're in a post-download phase.
      if (nextStatus == DownloadStatus.merging &&
          (readableStatus.isEmpty ||
              readableStatus.contains('%') ||
              readableStatus == 'Downloading...')) {
        readableStatus = item.audioOnly
            ? 'Converting audio...'
            : 'Merging video + audio...';
      }
      if (isSecondStream &&
          (readableStatus.isEmpty || readableStatus.contains('%'))) {
        readableStatus = 'Downloading audio track...';
      }

      _downloads[index] = item.copyWith(
        progress: parsedProgress,
        speed: parsedSpeed,
        eta: nextStatus == DownloadStatus.merging
            ? 0
            : (eta < 0 ? item.eta : eta),
        status: nextStatus,
        statusText: readableStatus,
      );
      if (_isTerminalStatus(nextStatus)) {
        _markStatusDirty();
      } else {
        _markActiveOnlyDirty();
      }
      if (statusChanged) {
        unawaited(_saveActiveDownloads());
      }

      final controller = _progressControllers[downloadId];
      if (controller != null && !controller.isClosed) {
        controller.add(_downloads[index].progress);
      }
      if (statusChanged) {
        _lastFgNotifyAt[downloadId] = DateTime.now();
        unawaited(
          _foregroundService
              .updateProgress(
                downloadId: downloadId,
                progress: _downloads[index].progress,
                speed: parsedSpeed,
                statusText: readableStatus,
              )
              .catchError((Object e, StackTrace st) {
                _logger.warning(
                  'Failed to update progress for $downloadId: $e',
                  component: 'MobileDownloadProvider',
                  error: e,
                  stackTrace: st,
                );
              }),
        );
      }
      if (statusChanged) {
        // Transitions (started, merging, completed) are meaningful — the UI
        // should react to them on the same frame, not on the next tick.
        _flushPendingProgressNotify();
      } else {
        _throttledProgressNotify();
      }
      return;
    }

    if (type == 'completed') {
      // Sole terminal-success path. Native reports whether the FFmpeg
      // post-merge step was skipped (e.g. progressive MP4 needs no merge)
      // and — when available — the exact absolute path of the finished file.
      final ffmpegSkipped = event['ffmpeg_skipped'] == true;
      final filepathRaw = event['filepath'];
      final filepath = (filepathRaw is String && filepathRaw.isNotEmpty)
          ? filepathRaw
          : null;
      if (ffmpegSkipped) {
        _logger.warning(
          'Download $downloadId completed with ffmpeg_skipped=true '
          '(merge/post-process was skipped by native)',
          component: 'MobileDownloadProvider',
        );
        // Surface on the item so UI can show a note if desired.
        final itemIndex = _indexOfDownload(downloadId);
        if (itemIndex != -1 && !_isTerminalStatus(_downloads[itemIndex].status)) {
          _downloads[itemIndex] = _downloads[itemIndex].copyWith(
            statusText: 'Completed (merge skipped)',
          );
          _markActiveOnlyDirty();
        }
      }
      unawaited(
        _completeDownload(downloadId, filepath: filepath).catchError((
          Object e,
          StackTrace st,
        ) {
          _logger.error(
            'Failed to complete download $downloadId: $e',
            component: 'MobileDownloadProvider',
            error: e,
            stackTrace: st,
          );
        }),
      );
      return;
    }

    if (type == 'error') {
      final error = (event['error'] ?? 'Native download failed').toString();
      unawaited(
        _failDownload(downloadId, error).catchError((Object e, StackTrace st) {
          _logger.error(
            'Failed to handle download error for $downloadId: $e',
            component: 'MobileDownloadProvider',
            error: e,
            stackTrace: st,
          );
        }),
      );
      return;
    }

    if (type == 'cancelled') {
      // Pause and fail both stop the native process, which emits "cancelled".
      // Re-entering cancelDownload() from that event overwrites paused/failed
      // and, with an unguarded native cancel, fans out 2^n events.
      if (_isTerminalStatus(item.status) ||
          item.status == DownloadStatus.paused) {
        return;
      }
      unawaited(
        cancelDownload(downloadId).catchError((Object e, StackTrace st) {
          _logger.error(
            'Failed to cancel download $downloadId: $e',
            component: 'MobileDownloadProvider',
            error: e,
            stackTrace: st,
          );
        }),
      );
    }
  }

  void _updateDownloadStatus(String downloadId, DownloadStatus status) {
    final index = _indexOfDownload(downloadId);
    if (index != -1) {
      _downloads[index] = _downloads[index].copyWith(
        status: status,
        progress: _downloads[index].progress,
      );
      _markStatusDirty();
      unawaited(_saveActiveDownloads());
      notifyListeners();
    }
  }

  Future<void> _completeDownload(
    String downloadId, {
    String? filepath,
  }) async {
    if (_isDisposed) return;
    final index = _indexOfDownload(downloadId);
    if (index != -1 && _isTerminalStatus(_downloads[index].status)) {
      _currentlyProcessingIds.remove(downloadId);
      return;
    }
    _currentlyProcessingIds.remove(downloadId);
    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _lastFgNotifyAt.remove(downloadId);
    _progressControllers[downloadId]?.close();
    _progressControllers.remove(downloadId);
    _processToDownloadId.remove(downloadId);
    _processToDownloadId.removeWhere((k, v) => v == downloadId);

    if (index != -1) {
      final item = _downloads[index];
      // Prefer the exact filepath reported by the native completed event —
      // the mtime scan races under concurrent downloads. Fall back to the
      // scanner only when filepath is missing or the file is gone.
      File? file;
      if (filepath != null && filepath.isNotEmpty) {
        final exact = File(filepath);
        if (await exact.exists()) {
          file = exact;
          _logger.debug(
            'Using exact filepath from completed event: $filepath',
            component: 'MobileDownloadProvider',
          );
        } else {
          _logger.warning(
            'Completed event filepath does not exist ($filepath); '
            'falling back to mtime scan',
            component: 'MobileDownloadProvider',
          );
        }
      }
      file ??= await _findDownloadedFile(item);
      if (file == null) {
        await _failDownload(
          downloadId,
          'Download finished but no output file was found in ${item.outputPath}',
        );
        return;
      }
      final thumbnailFile = await _findThumbnailFile(
        item.copyWith(savePath: file.path),
      );

      // If the file landed in app-private storage, publish a copy into the
      // public Downloads/AeroTube folder via MediaStore (works without
      // All-files-access on Android 10+). A failed copy must not be reported
      // as complete: private files disappear when the app is uninstalled.
      final inPrivate = _storageService.isAppPrivatePath(file.path);
      final publicWritable = await _storageService.canWritePublicDownloads();
      if (inPrivate || !publicWritable) {
        final published = await _storageService.publishToPublicDownloads(
          sourcePath: file.path,
          displayName: p.basename(file.path),
        );
        if (!published) {
          await _failDownload(
            downloadId,
            'Saved inside app storage, but copying to Downloads/AeroTube failed. '
            'That copy is removed if AeroTube is uninstalled.',
          );
          return;
        }
        _logger.showUserLog('Saved to Downloads/AeroTube');
      }

      // Trigger media scanner so Android MediaStore immediately indexes the media file
      try {
        await _storageService.scanMediaFile(file.path);
      } catch (e) {
        _logger.warning(
          'Failed to scan completed media file into MediaStore: $e',
          component: 'MobileDownloadProvider',
        );
      }

      final writeIndex = _indexOfDownload(downloadId);
      if (writeIndex == -1 ||
          _isTerminalStatus(_downloads[writeIndex].status)) {
        return;
      }
      _downloads[writeIndex] = _downloads[writeIndex].copyWith(
        status: DownloadStatus.completed,
        progress: 1.0,
        speed: 0.0,
        eta: 0,
        savePath: file.path,
        thumbnailPath: thumbnailFile?.path,
        totalBytes: await file.length(),
        completedDate: DateTime.now(),
        statusText: 'Completed',
      );
      _markStatusDirty();
      final completedItem = _downloads[writeIndex];
      await _removeActiveDownload(downloadId);
      await _persistHistoryItem(completedItem);
      notifyListeners();

      final title = completedItem.title;
      // Single in-app surface: SnackBar only.
      unawaited(
        _notificationService
            ?.show(
              title: item.audioOnly ? 'Audio Ready' : 'Download Complete',
              body: title,
              alsoSystemNotification: false,
            )
            .catchError((Object e, StackTrace st) {
              _logger.warning(
                'Completion notification failed: $e',
                component: 'MobileDownloadProvider',
                error: e,
                stackTrace: st,
              );
            }),
      );
    } else {
      await _removeActiveDownload(downloadId);
    }

    await _foregroundService.completeDownload(downloadId);
    _processQueue();

    _logger.info(
      'Download completed: $downloadId',
      component: 'MobileDownloadProvider',
    );
  }

  Future<void> _failDownload(String downloadId, String error) async {
    if (_isDisposed) return;
    final index = _indexOfDownload(downloadId);
    if (index != -1 && _isTerminalStatus(_downloads[index].status)) {
      _currentlyProcessingIds.remove(downloadId);
      return;
    }
    _currentlyProcessingIds.remove(downloadId);
    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _lastFgNotifyAt.remove(downloadId);
    _progressControllers[downloadId]?.close();
    _progressControllers.remove(downloadId);
    _processToDownloadId.remove(downloadId);
    _processToDownloadId.removeWhere((k, v) => v == downloadId);

    final formattedError = _formatDownloadError(error);
    String downloadTitle = downloadId;
    if (index != -1) {
      downloadTitle = _downloads[index].title;
      final updatedItem = _downloads[index].copyWith(
        status: DownloadStatus.failed,
        error: formattedError,
        completedDate: DateTime.now(),
        statusText: 'Failed',
      );
      _downloads[index] = updatedItem;
      _markStatusDirty();
      await _removeActiveDownload(downloadId);
      await _persistHistoryItem(updatedItem);
      notifyListeners();
      _logger.error(
        'Download failed: $downloadTitle',
        component: 'MobileDownloadProvider',
      );
      // Single in-app surface: SnackBar only. History already holds the error.
      unawaited(
        _notificationService
            ?.show(
              title: 'Download Failed',
              body: formattedError.length > 120
                  ? '${formattedError.substring(0, 117)}...'
                  : formattedError,
              isError: true,
              alsoSystemNotification: false,
            )
            .catchError((Object e, StackTrace st) {
              _logger.warning(
                'Failure notification failed: $e',
                component: 'MobileDownloadProvider',
                error: e,
                stackTrace: st,
              );
            }),
      );
    } else {
      await _removeActiveDownload(downloadId);
    }

    await _foregroundService.cancelDownload(downloadId);
    _processQueue();

    _logger.error(
      'Download failed: $downloadId - $formattedError',
      component: 'MobileDownloadProvider',
      error: error,
    );
  }

  Future<void> cancelDownload(String downloadId) async {
    final index = _indexOfDownload(downloadId);
    if (index != -1 &&
        _downloads[index].status == DownloadStatus.cancelled) {
      return;
    }
    final processId =
        _processToDownloadId.entries
            .where((e) => e.value == downloadId)
            .map((e) => e.key)
            .firstOrNull ??
        downloadId;

    _currentlyProcessingIds.remove(downloadId);
    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _lastFgNotifyAt.remove(downloadId);
    _progressControllers[downloadId]?.close();
    _progressControllers.remove(downloadId);
    _processToDownloadId.remove(processId);
    _processToDownloadId.removeWhere((k, v) => v == downloadId);

    if (index != -1) {
      final updatedItem = _downloads[index].copyWith(
        status: DownloadStatus.cancelled,
        completedDate: DateTime.now(),
      );
      _downloads[index] = updatedItem;
      _markStatusDirty();
      await _removeActiveDownload(downloadId);
      await _persistHistoryItem(updatedItem);
      notifyListeners();
    } else {
      await _removeActiveDownload(downloadId);
    }

    await NativeYtdlpAndroid.cancelDownload(processId);

    await _foregroundService.cancelDownload(downloadId);

    _processQueue();

    _logger.info(
      'Download cancelled: $downloadId',
      component: 'MobileDownloadProvider',
    );
  }

  /// Cancel only the downloads whose ids are in [downloadIds].
  ///
  /// Scoped bulk-cancel used by playlist cancel paths: never touches
  /// unrelated downloads that happen to be active at the same time.
  Future<void> cancelDownloads(List<String> downloadIds) async {
    if (downloadIds.isEmpty) return;
    for (final id in downloadIds) {
      await cancelDownload(id);
    }
  }

  Future<void> pauseDownload(String downloadId) async {
    final index = _indexOfDownload(downloadId);
    if (index == -1) return;
    if (_downloads[index].status == DownloadStatus.paused ||
        _isTerminalStatus(_downloads[index].status)) {
      return;
    }

    final processId =
        _processToDownloadId.entries
            .where((e) => e.value == downloadId)
            .map((e) => e.key)
            .firstOrNull ??
        downloadId;
    // Mark paused before the native cancel. That cancel emits "cancelled",
    // and the event handler must see paused so it does not call cancelDownload.
    _downloads[index] = _downloads[index].copyWith(
      status: DownloadStatus.paused,
      speed: 0.0,
      statusText: 'Paused — resumes from partial file if still present',
    );
    _currentlyProcessingIds.remove(downloadId);
    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _lastFgNotifyAt.remove(downloadId);
    _progressControllers[downloadId]?.close();
    _progressControllers.remove(downloadId);
    _processToDownloadId.remove(processId);
    _processToDownloadId.removeWhere((k, v) => v == downloadId);
    _markStatusDirty();
    notifyListeners();

    // Pause is implemented as cancel + later re-enqueue. Resume only avoids
    // re-downloading bytes when yt-dlp finds its partial (.part/.ytdl) files
    // still on disk (see resumeDownload). The status text says so explicitly.
    await NativeYtdlpAndroid.cancelDownload(processId);
    await _foregroundService.cancelDownload(downloadId);

    await _saveActiveDownloads();

    _processQueue();

    _logger.info(
      'Download paused: $downloadId',
      component: 'MobileDownloadProvider',
    );
  }

  Future<void> resumeDownload(String downloadId) async {
    final index = _indexOfDownload(downloadId);
    if (index == -1) return;

    final item = _downloads[index];
    if (item.status != DownloadStatus.paused) return;
    // If an OEM cleaner / user wiped the .part files while paused, yt-dlp
    // cannot resume — it restarts from zero. Detect that now so the UI does
    // not keep showing the stale pre-pause percentage (see progress handler
    // below, which otherwise pins progress with max()).
    final hasPartial = await _hasPartialFiles(item.outputPath);
    if (_isDisposed) return;
    final writeIdx = _indexOfDownload(downloadId);
    if (writeIdx == -1 || _downloads[writeIdx].status != DownloadStatus.paused) {
      return;
    }
    final latestItem = _downloads[writeIdx];
    final partialWiped = !hasPartial && latestItem.progress > 0.01;
    if (partialWiped) {
      _logger.warning(
        'Partial files missing for ${latestItem.title}; resume will restart from 0%',
        component: 'MobileDownloadProvider',
      );
      _logger.showUserLog(
        'Partial file was cleaned — "${latestItem.title}" restarts from 0%',
        isWarning: true,
      );
    }

    _downloads[writeIdx] = latestItem.copyWith(
      status: DownloadStatus.pending,
      progress: partialWiped ? 0.0 : latestItem.progress,
      statusText: partialWiped
          ? 'Restarting from beginning (partial file was cleaned)...'
          : 'Resuming...',
      error: null,
    );
    _markStatusDirty();
    await _saveActiveDownloads();
    notifyListeners();

    _processQueue();
  }

  /// True when the output dir or the isolated temp dir still holds yt-dlp
  /// resume state (.part, .ytdl, .temp, frag files). Best-effort: the exact
  /// filename is unknown until completion, so any such file counts as
  /// "resumable".
  ///
  /// New downloads write partials under the app cache aerotube_temp folder
  /// (native `--paths temp:...`); legacy partials may still sit in the
  /// output dir, so both are checked.
  Future<bool> _hasPartialFiles(String dirPath) async {
    if (await _directoryHasPartialFiles(dirPath)) return true;
    final sameFsTemp = p.join(dirPath, '.aerotube_tmp');
    if (sameFsTemp != dirPath &&
        await _directoryHasPartialFiles(sameFsTemp)) {
      return true;
    }
    final tempDir = await _tempDownloadDirPath();
    if (tempDir != null && tempDir != dirPath && tempDir != sameFsTemp) {
      if (await _directoryHasPartialFiles(tempDir)) return true;
    }
    return false;
  }

  Future<bool> _directoryHasPartialFiles(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return false;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name.endsWith('.part') ||
            name.endsWith('.ytdl') ||
            name.endsWith('.temp') ||
            name.endsWith('.aria2') ||
            name.contains('.part-') ||
            name.contains('frag')) {
          return true;
        }
      }
      return false;
    } catch (_) {
      // On error assume partials exist so we keep old progress (safe side).
      return true;
    }
  }

  /// App-cache subfolder used by the native factory for yt-dlp partials
  /// (`--paths temp:<cacheDir>/aerotube_temp`).
  Future<String?> _tempDownloadDirPath() async {
    if (_cachedTempDirPath != null) return _cachedTempDirPath;
    try {
      final cache = await getApplicationCacheDirectory();
      return _cachedTempDirPath = p.join(cache.path, 'aerotube_temp');
    } catch (_) {
      return null;
    }
  }

  /// History selections can become stale if an item was retried.
  /// Never cancel or delete a live download through a history action.
  Future<void> deleteHistoryItems(Iterable<String> ids) async {
    final selected = ids.toSet();
    final keys = {
      for (final item in historyDownloads)
        if (selected.contains(item.id)) item.id,
    };
    if (keys.isEmpty) return;
    await _historyBox?.deleteAll(keys);
    _downloads.removeWhere(
      (item) => _isTerminalStatus(item.status) && keys.contains(item.id),
    );
    _markDownloadsDirty();
    notifyListeners();
  }

  Future<void> removeDownload(String downloadId) async {
    final processId =
        _processToDownloadId.entries
            .where((e) => e.value == downloadId)
            .map((e) => e.key)
            .firstOrNull ??
        downloadId;
    await NativeYtdlpAndroid.cancelDownload(processId);

    _downloads.removeWhere((d) => d.id == downloadId);
    _markDownloadsDirty();
    _currentlyProcessingIds.remove(downloadId);
    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _lastFgNotifyAt.remove(downloadId);
    _progressControllers[downloadId]?.close();
    _progressControllers.remove(downloadId);
    _processToDownloadId.remove(processId);
    _processToDownloadId.removeWhere((k, v) => v == downloadId);
    await _removeActiveDownload(downloadId);
    await _removeHistoryItem(downloadId);
    notifyListeners();
  }

  Future<void> retryDownload(String downloadId) async {
    final index = _indexOfDownload(downloadId);
    if (index == -1) return;

    final oldItem = _downloads[index];
    if (!_isTerminalStatus(oldItem.status)) return;

    _lastNativeProgress.remove(downloadId);
    _hasSeenMediaProgress.remove(downloadId);
    _downloads[index] = oldItem.copyWith(
      status: DownloadStatus.pending,
      progress: 0.0,
      speed: 0.0,
      eta: 0,
      error: null,
      completedDate: null,
      statusText: null,
    );
    _markStatusDirty();
    await _removeHistoryItem(downloadId);
    await _saveActiveDownloads();
    notifyListeners();

    _processQueue();
  }

  Stream<double>? getProgressStream(String downloadId) {
    return _progressControllers[downloadId]?.stream;
  }

  /// Clears all terminal history (completed, failed, cancelled) in one pass:
  /// 1 list filter, 1 Hive batch delete, 1 notifyListeners().
  void clearFinished() {
    final before = _downloads.length;
    _downloads.removeWhere((d) => _isTerminalStatus(d.status));
    if (_downloads.length == before) return;
    _markDownloadsDirty();
    final box = _historyBox;
    if (box != null && box.isOpen) {
      unawaited(
        box.clear().catchError((Object e, StackTrace st) {
          _logger.warning(
            'Failed to clear finished history: $e',
            component: 'MobileDownloadProvider',
            error: e,
            stackTrace: st,
          );
          return 0;
        }),
      );
    }
    notifyListeners();
  }

  void clearCompleted() {
    _downloads.removeWhere((d) => d.status == DownloadStatus.completed);
    _markDownloadsDirty();
    unawaited(
      _removeHistoryByStatus(DownloadStatus.completed).catchError((
        Object e,
        StackTrace st,
      ) {
        _logger.warning(
          'Failed to clear completed history: $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: st,
        );
      }),
    );
    notifyListeners();
  }

  void clearFailed() {
    _downloads.removeWhere((d) => d.status == DownloadStatus.failed);
    _markDownloadsDirty();
    unawaited(
      _removeHistoryByStatus(DownloadStatus.failed).catchError((
        Object e,
        StackTrace st,
      ) {
        _logger.warning(
          'Failed to clear failed history: $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: st,
        );
      }),
    );
    notifyListeners();
  }

  void clearCancelled() {
    _downloads.removeWhere((d) => d.status == DownloadStatus.cancelled);
    _markDownloadsDirty();
    unawaited(
      _removeHistoryByStatus(DownloadStatus.cancelled).catchError((
        Object e,
        StackTrace st,
      ) {
        _logger.warning(
          'Failed to clear cancelled history: $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: st,
        );
      }),
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _settingsProvider?.removeListener(_onSettingsChanged);
    unawaited(
      (_nativeEventsSubscription?.cancel() ?? Future<void>.value()).catchError((
        Object e,
        StackTrace st,
      ) {
        _logger.warning(
          'Failed to cancel native events subscription: $e',
          component: 'MobileDownloadProvider',
          error: e,
          stackTrace: st,
        );
      }),
    );
    _nativeEventsSubscription = null;
    _pendingProgressNotify?.cancel();
    _pendingProgressNotify = null;

    for (final controller in _progressControllers.values) {
      try {
        controller.close();
      } catch (_) {}
    }
    _progressControllers.clear();
    _currentlyProcessingIds.clear();
    _lastNativeProgress.clear();
    _hasSeenMediaProgress.clear();
    _lastFgNotifyAt.clear();
    _downloadIndexById.clear();
    _diskSpaceCache.clear();

    unawaited(
      _foregroundService.cancelAll().catchError((Object e, StackTrace st) {
        _logger.warning(
          'Failed to cancel foreground service on dispose: $e',
          component: 'MobileDownloadProvider',
        );
      }),
    );

    // Also tear down any in-flight native yt-dlp jobs so dispose does not
    // leave orphan processes writing into the app sandbox.
    unawaited(
      NativeYtdlpAndroid.cancelAll(
        processIds: _processToDownloadId.keys.toList(),
      ).catchError((Object e, StackTrace st) {
        _logger.warning(
          'Failed to cancel native downloads on dispose: $e',
          component: 'MobileDownloadProvider',
        );
      }),
    );

    super.dispose();
  }

  String _formatDownloadError(String error) {
    return ErrorHelper.formatDownloadError(error);
  }

  bool _isTerminalStatus(DownloadStatus status) =>
      isTerminalDownloadStatus(status);

  /// True when a start that is still in flight should not enqueue yt-dlp.
  bool _downloadStartWasAbandoned(String downloadId) {
    final index = _indexOfDownload(downloadId);
    if (index == -1) return true;
    final status = _downloads[index].status;
    return _isTerminalStatus(status) || status == DownloadStatus.paused;
  }

  double? _extractSpeedBytesPerSecond(String line) {
    final trimmed = line.trim();
    final numericSpeed = double.tryParse(trimmed);
    if (numericSpeed != null && numericSpeed > 0) return numericSpeed;

    final speedMatch =
        _speedBytesRegex.firstMatch(line) ?? _aria2SpeedRegex.firstMatch(line);
    if (speedMatch == null) return null;

    final value = double.tryParse(speedMatch.group(1) ?? '');
    final unit = (speedMatch.group(2) ?? '').toLowerCase();
    if (value == null) return null;

    switch (unit) {
      case 'k':
      case 'ki':
        return value * 1024;
      case 'm':
      case 'mi':
        return value * 1024 * 1024;
      case 'g':
      case 'gi':
        return value * 1024 * 1024 * 1024;
      default:
        return value;
    }
  }

  bool _isNonMediaPathLine(String lower) {
    var cleaned = lower.trim();
    final destIdx = cleaned.indexOf('destination:');
    if (destIdx >= 0) {
      cleaned = cleaned.substring(destIdx + 'destination:'.length).trim();
    } else {
      final alreadyIdx = cleaned.indexOf('has already been downloaded');
      if (alreadyIdx >= 0 && cleaned.contains('[download]')) {
        final dlIdx = cleaned.indexOf('[download]');
        cleaned = cleaned
            .substring(dlIdx + '[download]'.length, alreadyIdx)
            .trim();
      }
    }
    cleaned = cleaned
        .replaceFirst(_deletingPrefixRegex, '')
        .replaceFirst(_passKeepSuffixRegex, '')
        .trim();
    while (cleaned.startsWith('"') || cleaned.startsWith("'")) {
      cleaned = cleaned.substring(1);
    }
    while (cleaned.endsWith('"') || cleaned.endsWith("'")) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    var stripped = true;
    while (stripped) {
      stripped = false;
      for (final suffix in _tempSuffixes) {
        if (cleaned.endsWith(suffix)) {
          cleaned = cleaned.substring(0, cleaned.length - suffix.length);
          stripped = true;
        }
      }
    }
    return _nonMediaExtensions.any(cleaned.endsWith);
  }

  int? _extractEtaSeconds(String line) {
    final ariaMatch = _aria2LineRegex.firstMatch(line);
    if (ariaMatch != null) {
      final raw = ariaMatch.group(4)?.trim() ?? '';
      if (raw.isNotEmpty) {
        final parts = _aria2EtaPartRegex.firstMatch(raw);
        if (parts != null) {
          final dStr = parts.group(1) ?? '';
          final hStr = parts.group(2) ?? '';
          final mStr = parts.group(3) ?? '';
          final sStr = parts.group(4) ?? '';
          if (dStr.isNotEmpty ||
              hStr.isNotEmpty ||
              mStr.isNotEmpty ||
              sStr.isNotEmpty) {
            final d = int.tryParse(dStr) ?? 0;
            final h = int.tryParse(hStr) ?? 0;
            final m = int.tryParse(mStr) ?? 0;
            final s = int.tryParse(sStr) ?? 0;
            return d * 86400 + h * 3600 + m * 60 + s;
          }
        }
      }
    }
    final ytMatch = _ytdlpEtaPartsRegex.firstMatch(line);
    if (ytMatch != null) {
      final h = int.tryParse(ytMatch.group(1) ?? '0') ?? 0;
      final m = int.tryParse(ytMatch.group(2) ?? '0') ?? 0;
      final s = int.tryParse(ytMatch.group(3) ?? '0') ?? 0;
      return h * 3600 + m * 60 + s;
    }
    return null;
  }

  DownloadStatus _statusFromNativeLine(
    String line,
    String lower,
    DownloadItem item, {
    required bool hasMediaProgress,
  }) {
    // Active download lines (aria2c or yt-dlp) must never remain stuck in merging.
    if (_aria2LineRegex.hasMatch(line) ||
        (lower.contains('[download]') && lower.contains('%'))) {
      if (item.status == DownloadStatus.downloadingAudio ||
          item.status == DownloadStatus.downloadingVideo) {
        return item.status;
      }
      return item.audioOnly
          ? DownloadStatus.downloadingAudio
          : DownloadStatus.downloadingVideo;
    }

    // Video+audio merge, or audio extract/conversion (post-download FFmpeg).
    if (lower.contains('merging formats') ||
        lower.contains('[merger]') ||
        lower.contains('[extractaudio]') ||
        lower.contains('[metadata]') ||
        lower.contains('[embedthumbnail]')) {
      return DownloadStatus.merging;
    }
    if (hasMediaProgress &&
        (lower.contains('[ffmpeg]') ||
            lower.contains('[embedsubtitle]') ||
            lower.contains('[videoremuxer]') ||
            lower.contains('[videoconvertor]') ||
            lower.contains('[fixup') ||
            lower.contains('[modifychapters]') ||
            lower.contains('[sponsorblock]'))) {
      return DownloadStatus.merging;
    }
    // Deleting the pre-convert original is only merging when it is a media file
    // after media download started — never before_dl thumbnail conversion.
    if (lower.contains('deleting original file')) {
      if (!_isNonMediaPathLine(lower) &&
          (hasMediaProgress || item.status == DownloadStatus.merging)) {
        return DownloadStatus.merging;
      }
      return item.status;
    }
    if (lower.contains('destination:')) {
      if (_isNonMediaPathLine(lower)) {
        return item.status;
      }
      // Dual-stream: audio track destinations use audio containers.
      // Do NOT treat .webm as audio — video-only Opus/VP9 is also .webm.
      if (item.audioOnly ||
          lower.contains('.m4a') ||
          lower.contains('.mp3') ||
          lower.contains('.opus') ||
          lower.contains('.aac') ||
          lower.contains('.flac') ||
          lower.contains('.wav')) {
        return DownloadStatus.downloadingAudio;
      }
      return DownloadStatus.downloadingVideo;
    }
    if (lower.contains('[download]')) {
      // Keep the current stream phase. Only Destination lines flip
      // video ↔ audio — otherwise every progress tick would reset the phase
      // and thrash the progress bar on dual-stream downloads.
      if (item.status == DownloadStatus.downloadingAudio ||
          item.status == DownloadStatus.downloadingVideo) {
        return item.status;
      }
      return item.audioOnly
          ? DownloadStatus.downloadingAudio
          : DownloadStatus.downloadingVideo;
    }
    return item.status;
  }

  String _humanReadableStatus(String line, String lower, DownloadItem item) {
    final trimmed = line.trim();
    if (double.tryParse(trimmed) != null) {
      // Bare progress number with no context — keep previous phase wording.
      return item.statusText?.isNotEmpty == true
          ? item.statusText!
          : 'Downloading...';
    }
    if (line.isEmpty) return '';

    if (lower.contains('merging formats') || lower.contains('[merger]')) {
      return 'Merging video + audio...';
    }
    if (lower.contains('[extractaudio]')) {
      return 'Converting audio...';
    }
    if (lower.contains('[ffmpeg]')) {
      return item.audioOnly ? 'Converting audio...' : 'Processing media...';
    }
    if (lower.contains('[metadata]')) {
      return 'Writing metadata...';
    }
    if (lower.contains('[embedthumbnail]')) {
      return 'Embedding thumbnail...';
    }
    if (lower.contains('writing thumbnail') ||
        lower.contains('downloading thumbnail') ||
        lower.contains('[thumbnailsconvertor]')) {
      return 'Preparing download...';
    }
    if (lower.contains('deleting original file')) {
      return _isNonMediaPathLine(lower)
          ? 'Preparing download...'
          : 'Finalizing...';
    }
    if (lower.contains('extracting url') ||
        lower.contains('downloading webpage')) {
      return 'Preparing download...';
    }
    if (lower.contains('downloading') && lower.contains('player')) {
      return 'Preparing download...';
    }
    if (lower.contains('downloading m3u8') ||
        lower.contains('downloading json')) {
      return 'Fetching stream info...';
    }
    if (lower.contains('[info]') && lower.contains('format')) {
      return 'Resolving formats...';
    }

    // Parse aria2c progress line: [#abc123 45MiB/100MiB(45%) CN:8 DL:6.2MiB ETA:9s]
    final ariaMatch = _aria2LineRegex.firstMatch(line);
    if (ariaMatch != null) {
      final percent = ariaMatch.group(2);
      final dl = ariaMatch.group(3);
      final eta = ariaMatch.group(4);
      final parts = <String>['$percent%'];
      if (dl != null && dl.isNotEmpty) parts.add('$dl/s');
      if (eta != null && eta.isNotEmpty) parts.add('ETA $eta');
      return parts.join(' · ');
    }

    // Parse actual download progress line: [download]  45.2% of 150.00MiB at  5.00MiB/s ETA 00:30
    final percentMatch = _percentRegex.firstMatch(line);
    if (percentMatch != null) {
      final sizeMatch = _sizeRegex.firstMatch(line);
      final speedMatch = _speedTextRegex.firstMatch(line);
      final etaMatch = _etaRegex.firstMatch(line);
      final percent = percentMatch.group(1);
      final parts = <String>['$percent%'];
      if (sizeMatch != null) parts.add('of ${sizeMatch.group(1)}');
      if (speedMatch != null) parts.add('at ${speedMatch.group(1)}');
      if (etaMatch != null) parts.add('ETA ${etaMatch.group(1)}');
      return parts.join(' ');
    }

    if (lower.contains('destination:')) {
      final fileName = line.split(':').last.trim().split('/').last;
      return 'Downloading $fileName';
    }

    return line;
  }

  Future<File?> _findDownloadedFile(DownloadItem item) async {
    try {
      for (var attempt = 0; attempt < 5; attempt++) {
        if (_isDisposed) return null;
        final file = await findDownloadedFile(item);
        if (file != null) return file;
        if (_isDisposed) return null;
        await Future.delayed(const Duration(milliseconds: 450));
      }
      return null;
    } catch (e) {
      _logger.warning(
        'Failed to resolve downloaded output file: $e',
        component: 'MobileDownloadProvider',
      );
      return null;
    }
  }

  Future<File?> _findThumbnailFile(DownloadItem item) async {
    try {
      final mediaFile = item.savePath != null ? File(item.savePath!) : null;
      final mediaDir = mediaFile?.parent ?? Directory(item.outputPath);
      if (!await mediaDir.exists()) return null;

      final titleWords = item.title
          .toLowerCase()
          .split(' ')
          .where((w) => w.trim().isNotEmpty)
          .take(4)
          .toList();

      final candidates = await mediaDir
          .list()
          .where((entity) => entity is File)
          .cast<File>()
          .where((file) {
            final lower = file.path.toLowerCase();
            return lower.endsWith('.jpg') ||
                lower.endsWith('.jpeg') ||
                lower.endsWith('.png') ||
                lower.endsWith('.webp');
          })
          .toList();

      if (candidates.isEmpty) return null;

      final titleMatches = candidates.where((file) {
        final name = file.uri.pathSegments.last.toLowerCase();
        return titleWords.isEmpty || titleWords.every(name.contains);
      }).toList();

      final pool = titleMatches.isNotEmpty ? titleMatches : candidates;
      // PF4 fix: avoid lastModifiedSync O(n log n) sync I/O; cache async modified times once
      final modTimes = <File, DateTime>{};
      await Future.wait(
        pool.map((f) async {
          try {
            modTimes[f] = await f.lastModified();
          } catch (_) {
            try {
              modTimes[f] = (await f.stat()).modified;
            } catch (_) {
              modTimes[f] = DateTime.fromMillisecondsSinceEpoch(0);
            }
          }
        }),
      );
      pool.sort(
        (a, b) => modTimes[b]!.millisecondsSinceEpoch.compareTo(
          modTimes[a]!.millisecondsSinceEpoch,
        ),
      );
      return pool.first;
    } catch (e) {
      _logger.warning(
        'Failed to resolve thumbnail file: $e',
        component: 'MobileDownloadProvider',
      );
      return null;
    }
  }

  int? _parseTargetHeight(String? videoQuality) {
    if (videoQuality == null || videoQuality.isEmpty) return null;
    return int.tryParse(videoQuality.replaceAll('p', ''));
  }

  String? _formatVideoQuality(dynamic targetHeight) {
    if (targetHeight == null) return null;
    return '${targetHeight.toString()}p';
  }

  Future<int?> _getAvailableDiskSpaceMobile(String dirPath) async {
    try {
      final cached = _diskSpaceCache[dirPath];
      if (cached != null &&
          DateTime.now().difference(cached.at) < _diskSpaceCacheTtl) {
        return cached.bytes;
      }

      const channel = MethodChannel(
        'com.aerotube.youtube_downloader/permissions',
      );
      try {
        final free = await channel
            .invokeMethod<int>('getFreeSpace', {'path': dirPath})
            .timeout(const Duration(seconds: 3));
        if (free != null && free > 0) {
          _diskSpaceCache[dirPath] = (bytes: free, at: DateTime.now());
          return free;
        }
      } catch (_) {}
      try {
        final dfResult = await Process.run('df', [
          dirPath,
        ]).timeout(const Duration(seconds: 3));
        if (dfResult.exitCode == 0) {
          final lines = dfResult.stdout.toString().split('\n');
          if (lines.length >= 2) {
            final parts = lines[1].trim().split(_whitespaceRegex);
            if (parts.length >= 4) {
              final availK = int.tryParse(parts[3]);
              if (availK != null) {
                final bytes = availK * 1024;
                _diskSpaceCache[dirPath] = (bytes: bytes, at: DateTime.now());
                return bytes;
              }
            }
          }
        }
      } catch (_) {}
      return null;
    } catch (_) {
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
}
