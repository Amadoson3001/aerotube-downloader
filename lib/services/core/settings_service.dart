import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import '../../core/constants/app_constants.dart';
import '../../core/motion/motion_style.dart';
import '../../models/app_settings.dart';

class SettingsService {
  static const String keyYtdlpPath = AppConstants.prefYtdlpPath;
  static const String keyFfmpegPath = AppConstants.prefFfmpegPath;
  static const String keyIsYtdlpManaged = AppConstants.prefIsYtdlpManaged;
  static const String keyOutputPath = AppConstants.prefOutputPath;
  static const String keyMaxConcurrentDownloads =
      AppConstants.prefMaxConcurrentDownloads;
  static const String keyDefaultQuality = AppConstants.prefDefaultQuality;
  static const String keyEmbedThumbnail = AppConstants.prefEmbedThumbnail;
  static const String keyEmbedMetadata = AppConstants.prefEmbedMetadata;
  static const String keyAutoMergeStreams = AppConstants.prefAutoMergeStreams;
  static const String keyDefaultSubtitleLanguage =
      AppConstants.prefDefaultSubtitleLanguage;
  static const String keyThemeMode = AppConstants.prefThemeMode;
  static const String keyAmoledDark = AppConstants.prefAmoledDark;
  static const String keyAccentColor = AppConstants.prefAccentColor;
  static const String keyEnableAnimations = AppConstants.prefEnableAnimations;
  static const String keyMotionStyle = AppConstants.prefMotionStyle;
  static const String keyEnableHaptics = AppConstants.prefEnableHaptics;
  static const String keyEnableCookies = AppConstants.prefEnableCookies;
  static const String keyCookiePath = AppConstants.prefCookiePath;
  static const String keyCookieBrowser = AppConstants.prefCookieBrowser;
  static const String keyYoutubeProfileImageUrl =
      AppConstants.prefYoutubeProfileImageUrl;
  static const String keyEnableNotifications =
      AppConstants.prefEnableNotifications;
  static const String keyAutoCheckUpdates = AppConstants.prefAutoCheckUpdates;
  static const String keySponsorBlockEnabled =
      AppConstants.prefSponsorBlockEnabled;
  static const String keyUseDownloadArchive =
      AppConstants.prefUseDownloadArchive;
  static const String keyEnableLogging = AppConstants.prefEnableLogging;
  static const String keyOnboardingComplete =
      AppConstants.prefOnboardingComplete;
  static const String keyYtdlpAutoUpdated = AppConstants.prefYtdlpAutoUpdated;
  static const String keyIsSidebarExpanded =
      AppConstants.prefIsSidebarExpanded;

  late SharedPreferences _prefs;
  bool _isInitialized = false;
  Future<void>? _initFuture;
  AppSettings _settings = AppSettings();

  AppSettings get settings => _settings;
  SharedPreferences? get prefs => _isInitialized ? _prefs : null;

  /// Updates the in-memory settings snapshot immediately for optimistic UI
  /// feedback before asynchronous persistence completes.
  void applyInMemory(AppSettings next) {
    _settings = next;
  }

  // Individual getters for direct property access
  String? get ytdlpPath => _settings.ytdlpPath;
  String? get ffmpegPath => _settings.ffmpegPath;
  bool get isYtdlpManaged => _settings.isYtdlpManaged;
  String? get outputPath => _settings.outputPath;
  int get maxConcurrentDownloads => _settings.maxConcurrentDownloads;
  String get defaultQuality => _settings.defaultQuality;
  bool get embedThumbnail => _settings.embedThumbnail;
  bool get embedMetadata => _settings.embedMetadata;
  bool get autoMergeStreams => _settings.autoMergeStreams;
  String get defaultSubtitleLanguage => _settings.defaultSubtitleLanguage;
  ThemeMode get themeMode => _settings.themeMode;
  bool get amoledDark => _settings.amoledDark;
  int? get accentColorValue => _settings.accentColorValue;
  bool get enableAnimations => _settings.enableAnimations;
  AeroMotionStyle get motionStyle => _settings.motionStyle;
  bool get enableHaptics => _settings.enableHaptics;
  bool get enableCookies => _settings.enableCookies;
  String? get cookiePath => _settings.cookiePath;
  String? get cookieBrowser => _settings.cookieBrowser;
  String? get youtubeProfileImageUrl => _settings.youtubeProfileImageUrl;
  bool get enableNotifications => _settings.enableNotifications;
  bool get autoCheckUpdates => _settings.autoCheckUpdates;
  bool get sponsorBlockEnabled => _settings.sponsorBlockEnabled;
  bool get useDownloadArchive => _settings.useDownloadArchive;
  bool get enableLogging => _settings.enableLogging;
  bool get onboardingComplete => _settings.onboardingComplete;
  bool get ytdlpAutoUpdated => _settings.ytdlpAutoUpdated;
  bool get isSidebarExpanded => _settings.isSidebarExpanded;

  Future<void> init() {
    if (_isInitialized) return Future<void>.value();
    return _initFuture ??= () async {
      _prefs = await SharedPreferences.getInstance();
      await loadSettings();
      _isInitialized = true;
    }();
  }

  Future<void> loadSettings() async {
    _settings = AppSettings(
      ytdlpPath: _readString(keyYtdlpPath),
      ffmpegPath: _readString(keyFfmpegPath),
      isYtdlpManaged: _readBool(keyIsYtdlpManaged) ?? true,

      outputPath: _readString(keyOutputPath),
      maxConcurrentDownloads: _readInt(keyMaxConcurrentDownloads) ?? 3,
      defaultQuality: _readString(keyDefaultQuality) ?? 'Best',
      embedThumbnail: _readBool(keyEmbedThumbnail) ?? true,
      embedMetadata: _readBool(keyEmbedMetadata) ?? true,
      autoMergeStreams: _readBool(keyAutoMergeStreams) ?? true,
      defaultSubtitleLanguage:
          _readString(keyDefaultSubtitleLanguage) ?? 'auto',

      themeMode:
          ThemeMode.values[(_readInt(keyThemeMode) ?? ThemeMode.system.index)
              .clamp(0, ThemeMode.values.length - 1)],
      amoledDark: _readBool(keyAmoledDark) ?? false,
      accentColorValue: _readInt(keyAccentColor),
      enableAnimations: _readBool(keyEnableAnimations) ?? true,
      motionStyle: AeroMotionStyle.fromStorage(_readString(keyMotionStyle)),
      enableHaptics: _readBool(keyEnableHaptics) ?? true,

      enableCookies: _readBool(keyEnableCookies) ?? false,
      cookiePath: _readString(keyCookiePath),
      cookieBrowser: _readString(keyCookieBrowser),
      youtubeProfileImageUrl: _readString(keyYoutubeProfileImageUrl),

      enableNotifications: _readBool(keyEnableNotifications) ?? false,
      autoCheckUpdates: _readBool(keyAutoCheckUpdates) ?? true,
      sponsorBlockEnabled: _readBool(keySponsorBlockEnabled) ?? false,
      useDownloadArchive: _readBool(keyUseDownloadArchive) ?? false,
      enableLogging: _readBool(keyEnableLogging) ?? true,
      onboardingComplete: _readBool(keyOnboardingComplete) ?? false,
      ytdlpAutoUpdated: _readBool(keyYtdlpAutoUpdated) ?? false,
      isSidebarExpanded: _readBool(keyIsSidebarExpanded) ?? true,
    );
  }

  String? _readString(String key) {
    final val = _prefs.get(key);
    if (val is String && val.isEmpty) return null;
    return val is String ? val : null;
  }

  bool? _readBool(String key) {
    final val = _prefs.get(key);
    return val is bool ? val : null;
  }

  int? _readInt(String key) {
    final val = _prefs.get(key);
    if (val is int) return val;
    if (val is double) return val.toInt();
    return null;
  }

  Future<void> _writeBoolIfChanged(String key, bool value) {
    if (_prefs.get(key) == value) return Future<void>.value();
    return _prefs.setBool(key, value);
  }

  Future<void> _writeIntIfChanged(String key, int value) {
    if (_prefs.get(key) == value) return Future<void>.value();
    return _prefs.setInt(key, value);
  }

  Future<void> _writeNullableIntIfChanged(String key, int? value) {
    if (value == null) {
      if (!_prefs.containsKey(key)) return Future<void>.value();
      return _prefs.remove(key);
    }
    if (_prefs.get(key) == value) return Future<void>.value();
    return _prefs.setInt(key, value);
  }

  Future<void> _writeStringIfChanged(String key, String value) {
    if (_prefs.get(key) == value) return Future<void>.value();
    return _prefs.setString(key, value);
  }

  Future<void> _writeNullableStringIfChanged(String key, String? value) {
    if (value == null || value.isEmpty) {
      if (!_prefs.containsKey(key)) return Future<void>.value();
      return _prefs.remove(key);
    }
    if (_prefs.get(key) == value) return Future<void>.value();
    return _prefs.setString(key, value);
  }

  /// Bulk save settings to SharedPreferences and update in-memory state.
  /// Only writes keys whose value actually changed, in parallel.
  Future<void> saveSettings([AppSettings? settingsToSave]) async {
    if (settingsToSave != null) {
      _settings = settingsToSave;
    }

    await Future.wait([
      _writeNullableStringIfChanged(keyYtdlpPath, _settings.ytdlpPath),
      _writeNullableStringIfChanged(keyFfmpegPath, _settings.ffmpegPath),
      _writeBoolIfChanged(keyIsYtdlpManaged, _settings.isYtdlpManaged),
      _writeNullableStringIfChanged(keyOutputPath, _settings.outputPath),
      _writeIntIfChanged(
        keyMaxConcurrentDownloads,
        _settings.maxConcurrentDownloads,
      ),
      _writeStringIfChanged(keyDefaultQuality, _settings.defaultQuality),
      _writeBoolIfChanged(keyEmbedThumbnail, _settings.embedThumbnail),
      _writeBoolIfChanged(keyEmbedMetadata, _settings.embedMetadata),
      _writeBoolIfChanged(keyAutoMergeStreams, _settings.autoMergeStreams),
      _writeStringIfChanged(
        keyDefaultSubtitleLanguage,
        _settings.defaultSubtitleLanguage,
      ),
      _writeIntIfChanged(keyThemeMode, _settings.themeMode.index),
      _writeBoolIfChanged(keyAmoledDark, _settings.amoledDark),
      _writeNullableIntIfChanged(keyAccentColor, _settings.accentColorValue),
      _writeBoolIfChanged(keyEnableAnimations, _settings.enableAnimations),
      _writeStringIfChanged(keyMotionStyle, _settings.motionStyle.storageKey),
      _writeBoolIfChanged(keyEnableHaptics, _settings.enableHaptics),
      _writeBoolIfChanged(keyEnableCookies, _settings.enableCookies),
      _writeNullableStringIfChanged(keyCookiePath, _settings.cookiePath),
      _writeNullableStringIfChanged(keyCookieBrowser, _settings.cookieBrowser),
      _writeNullableStringIfChanged(
        keyYoutubeProfileImageUrl,
        _settings.youtubeProfileImageUrl,
      ),
      _writeBoolIfChanged(
        keyEnableNotifications,
        _settings.enableNotifications,
      ),
      _writeBoolIfChanged(keyAutoCheckUpdates, _settings.autoCheckUpdates),
      _writeBoolIfChanged(
        keySponsorBlockEnabled,
        _settings.sponsorBlockEnabled,
      ),
      _writeBoolIfChanged(keyUseDownloadArchive, _settings.useDownloadArchive),
      _writeBoolIfChanged(keyEnableLogging, _settings.enableLogging),
      _writeBoolIfChanged(keyOnboardingComplete, _settings.onboardingComplete),
      _writeBoolIfChanged(keyYtdlpAutoUpdated, _settings.ytdlpAutoUpdated),
      _writeBoolIfChanged(keyIsSidebarExpanded, _settings.isSidebarExpanded),
    ]);
  }

  // Setters that update state and persist only when the value actually changed
  Future<void> setSidebarExpanded(bool value) async {
    _settings = _settings.copyWith(isSidebarExpanded: value);
    await _writeBoolIfChanged(keyIsSidebarExpanded, value);
  }

  Future<void> setYtdlpPath(String? path) async {
    _settings = _settings.copyWith(ytdlpPath: path);
    await _writeNullableStringIfChanged(keyYtdlpPath, path);
  }

  Future<void> setFfmpegPath(String? path) async {
    _settings = _settings.copyWith(ffmpegPath: path);
    await _writeNullableStringIfChanged(keyFfmpegPath, path);
  }

  Future<void> setIsYtdlpManaged(bool value) async {
    _settings = _settings.copyWith(isYtdlpManaged: value);
    await _writeBoolIfChanged(keyIsYtdlpManaged, value);
  }

  Future<void> setOutputPath(String? path) async {
    _settings = _settings.copyWith(outputPath: path);
    await _writeNullableStringIfChanged(keyOutputPath, path);
  }

  Future<void> setMaxConcurrentDownloads(
    int value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(maxConcurrentDownloads: value);
    }
    await _writeIntIfChanged(keyMaxConcurrentDownloads, value);
  }

  Future<void> setDefaultQuality(
    String value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(defaultQuality: value);
    }
    await _writeStringIfChanged(keyDefaultQuality, value);
  }

  Future<void> setEmbedThumbnail(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(embedThumbnail: value);
    }
    await _writeBoolIfChanged(keyEmbedThumbnail, value);
  }

  Future<void> setEmbedMetadata(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(embedMetadata: value);
    }
    await _writeBoolIfChanged(keyEmbedMetadata, value);
  }

  Future<void> setAutoMergeStreams(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(autoMergeStreams: value);
    }
    await _writeBoolIfChanged(keyAutoMergeStreams, value);
  }

  Future<void> setDefaultSubtitleLanguage(
    String value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(defaultSubtitleLanguage: value);
    }
    await _writeStringIfChanged(keyDefaultSubtitleLanguage, value);
  }

  Future<void> setThemeMode(
    ThemeMode mode, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(themeMode: mode);
    }
    await _writeIntIfChanged(keyThemeMode, mode.index);
  }

  Future<void> setAmoledDark(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(amoledDark: value);
    }
    await _writeBoolIfChanged(keyAmoledDark, value);
  }

  Future<void> setAccentColor(
    int? colorValue, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(accentColorValue: colorValue);
    }
    await _writeNullableIntIfChanged(keyAccentColor, colorValue);
  }

  Future<void> setEnableAnimations(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(enableAnimations: value);
    }
    await _writeBoolIfChanged(keyEnableAnimations, value);
  }

  Future<void> setMotionStyle(
    AeroMotionStyle value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(motionStyle: value);
    }
    await _writeStringIfChanged(keyMotionStyle, value.storageKey);
  }

  Future<void> setEnableHaptics(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(enableHaptics: value);
    }
    await _writeBoolIfChanged(keyEnableHaptics, value);
  }

  Future<void> setEnableCookies(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(enableCookies: value);
    }
    await _writeBoolIfChanged(keyEnableCookies, value);
  }

  Future<void> setCookiePath(String? path) async {
    _settings = _settings.copyWith(cookiePath: path);
    await _writeNullableStringIfChanged(keyCookiePath, path);
  }

  Future<void> setCookieBrowser(String? browser) async {
    _settings = _settings.copyWith(cookieBrowser: browser);
    await _writeNullableStringIfChanged(keyCookieBrowser, browser);
  }

  Future<void> setYoutubeProfileImageUrl(String? url) async {
    _settings = _settings.copyWith(youtubeProfileImageUrl: url);
    await _writeNullableStringIfChanged(keyYoutubeProfileImageUrl, url);
  }

  Future<void> setEnableNotifications(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(enableNotifications: value);
    }
    await _writeBoolIfChanged(keyEnableNotifications, value);
  }

  Future<void> setAutoCheckUpdates(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(autoCheckUpdates: value);
    }
    await _writeBoolIfChanged(keyAutoCheckUpdates, value);
  }

  Future<void> setSponsorBlockEnabled(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(sponsorBlockEnabled: value);
    }
    await _writeBoolIfChanged(keySponsorBlockEnabled, value);
  }

  Future<void> setUseDownloadArchive(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(useDownloadArchive: value);
    }
    await _writeBoolIfChanged(keyUseDownloadArchive, value);
  }

  Future<void> setEnableLogging(
    bool value, {
    bool updateInMemory = true,
  }) async {
    if (updateInMemory) {
      _settings = _settings.copyWith(enableLogging: value);
    }
    await _writeBoolIfChanged(keyEnableLogging, value);
  }

  Future<void> setOnboardingComplete(bool value) async {
    _settings = _settings.copyWith(onboardingComplete: value);
    await _writeBoolIfChanged(keyOnboardingComplete, value);
  }

  Future<void> setYtdlpAutoUpdated(bool value) async {
    _settings = _settings.copyWith(ytdlpAutoUpdated: value);
    await _writeBoolIfChanged(keyYtdlpAutoUpdated, value);
  }
}
