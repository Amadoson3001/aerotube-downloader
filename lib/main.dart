import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'app.dart';
import 'services/ytdlp/ytdlp_service_windows.dart';
import 'services/ytdlp/ytdlp_service_android.dart';
import 'services/ytdlp/ytdlp_tool_service.dart';
import 'services/ffmpeg/ffmpeg_service_windows.dart';
import 'services/ffmpeg/ffmpeg_service_android.dart';
import 'services/ffmpeg/ffmpeg_tool_service.dart';
import 'services/core/settings_service.dart';
import 'services/cookie/cookie_service.dart';
import 'services/core/auth_service.dart';
import 'services/notification/notification_service.dart';
import 'services/core/logging_service.dart';
import 'services/service_factory.dart';

import 'providers/platform_settings_provider.dart';
import 'providers/video_provider.dart';
import 'providers/download_provider.dart';
import 'providers/mobile_download_provider.dart';
import 'providers/playlist_provider.dart';
import 'providers/update_provider.dart';
import 'providers/tool_update_provider.dart';
import 'providers/search_provider.dart';
import 'providers/navigation_provider.dart';
import 'core/utils/platform_utils.dart';

import 'package:hive_flutter/hive_flutter.dart';
import 'models/download_item.dart';
import 'models/video_info.dart';

void main() {
  Animate.defaultCurve = Curves.easeOutCubic;
  final loggingService = LoggingService();

  // Run app in a guarded zone to catch all async errors
  runZonedGuarded<Future<void>>(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (details) {
        loggingService.error(
          'Flutter framework error: ${details.exception}',
          error: details.exception,
          stackTrace: details.stack,
        );
        FlutterError.presentError(details);
      };

      // Initialize services
      final settingsService = SettingsService();
      final authService = services.authService;

      // Register Hive adapters synchronously BEFORE any box is opened (fix
      // typeId 33 crash). Guarded so hot-restart / re-init does not throw.
      if (!Hive.isAdapterRegistered(0)) {
        Hive.registerAdapter(DownloadStatusAdapter());
      }
      if (!Hive.isAdapterRegistered(1)) {
        Hive.registerAdapter(DownloadItemAdapter());
      }
      if (!Hive.isAdapterRegistered(3)) {
        Hive.registerAdapter(AudioQualityAdapter());
      }

      // Limit image cache synchronously to reduce memory usage
      PaintingBinding.instance.imageCache.maximumSize = 200;
      PaintingBinding.instance.imageCache.maximumSizeBytes =
          50 * 1024 * 1024; // 50MB

      // Kick off Hive path initialization in parallel WITHOUT blocking runApp();
      // DownloadProvider / MobileDownloadProvider await [hiveReady] post-frame.
      final Future<void> hiveReady = Hive.initFlutter();

      // Only await settingsService.init() before runApp() so frame 1 paints
      // immediately with the user's exact theme, AMOLED, sidebar, and
      // onboarding preferences — eliminating notification/COM/Keystore/Hive/
      // filesystem stalls before the window becomes visible.
      await settingsService.init();

      // Pre-init log lines are buffered in memory by LoggingService and flushed
      // once post-frame loggingService.init() completes.
      loggingService.info('Application starting...', component: 'Main');
      loggingService.info(
        'Session ${loggingService.sessionId}',
        component: 'Main',
      );

      // Platform-specific service construction (purely synchronous)
      final isAndroid = PlatformUtils.isAndroid;
      loggingService.info(
        'Platform detected: ${PlatformUtils.platformName}',
        component: 'Main',
      );

      final cookieService = services.cookieService;
      final notificationService = services.notificationService;

      // Create platform-specific yt-dlp and FFmpeg services.
      // WebView login path & userAgent are resolved post-frame by
      // PlatformSettingsProvider._checkYouTubeLoginSilent().
      final YtdlpToolService ytdlpService;
      final FfmpegToolService ffmpegService;

      if (isAndroid) {
        ytdlpService = YtdlpServiceAndroid(
          cookiePath: settingsService.settings.cookiePath,
          webViewPath: null,
          notificationService: notificationService,
        );
        ffmpegService = FfmpegServiceAndroid();
      } else {
        ytdlpService = YtdlpService(
          ytdlpPath: settingsService.settings.ytdlpPath,
          cookiePath: settingsService.settings.cookiePath,
          cookieBrowser: settingsService.settings.cookieBrowser,
          webViewPath: null,
          notificationService: notificationService,
        );
        ffmpegService = FfmpegService(
          ffmpegPath: settingsService.settings.ffmpegPath,
        );
      }

      runApp(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => PlatformSettingsProvider(
                settingsService: settingsService,
                ytdlpService: ytdlpService,
                ffmpegService: ffmpegService,
                cookieService: cookieService,
              )..init(),
            ),
            ChangeNotifierProvider(create: (_) => VideoProvider(ytdlpService)),
            if (PlatformUtils.isMobile)
              ChangeNotifierProvider<MobileDownloadProvider>(
                create: (context) {
                  final provider = MobileDownloadProvider(
                    ytdlpService: ytdlpService,
                    cookieService: cookieService,
                    settingsProvider: context.read<PlatformSettingsProvider>(),
                    notificationService: notificationService,
                    hiveReady: hiveReady,
                  );
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    unawaited(provider.initialize());
                  });
                  return provider;
                },
              ),
            if (!PlatformUtils.isMobile)
              ChangeNotifierProvider<DownloadProvider>(
                create: (context) => DownloadProvider(
                  ytdlpService,
                  notificationService,
                  context.read<PlatformSettingsProvider>(),
                  hiveReady: hiveReady,
                ),
              ),
            ChangeNotifierProvider(
              create: (_) => PlaylistProvider(ytdlpService: ytdlpService),
            ),
            ChangeNotifierProvider(
              create: (_) => UpdateProvider(settingsService: settingsService),
            ),
            ChangeNotifierProvider(
              create: (context) => ToolUpdateProvider(
                ytdlpService: ytdlpService,
                ffmpegService: ffmpegService,
                settingsProvider: context.read<PlatformSettingsProvider>(),
              )..init(),
            ),
            ChangeNotifierProvider(
              create: (_) => SearchProvider(ytdlpService: ytdlpService),
            ),
            ChangeNotifierProvider(create: (_) => NavigationProvider()),
            Provider<CookieService>.value(value: cookieService),
            Provider<NotificationService>.value(value: notificationService),
            Provider<LoggingService>.value(value: loggingService),
            Provider<AuthService>.value(value: authService),
          ],
          child: const App(),
        ),
      );

      // Defer logging file setup, OS notification registration, cookie probes,
      // and environment dump until AFTER the first usable frame is painted.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final prefs = settingsService.prefs;
        unawaited(
          Future.wait([
            loggingService.init(prefs: prefs),
            services.initializeAll(prefs: prefs),
          ]),
        );

        Future<void>.delayed(const Duration(milliseconds: 500), () async {
          String appVersion = 'unknown';
          String buildNumber = '0';
          try {
            final info = await PackageInfo.fromPlatform();
            appVersion = info.version;
            buildNumber = info.buildNumber;
          } catch (_) {}
          unawaited(
            loggingService.logEnvironment(
              appVersion: appVersion,
              buildNumber: buildNumber,
              platform: PlatformUtils.platformName,
              ytdlpVersion: null,
              ffmpegVersion: null,
              locale: Platform.localeName,
              extra: {
                'ytdlp path': ytdlpService.ytdlpPath,
                'cookies on': '${settingsService.settings.enableCookies}',
              },
            ),
          );
        });
      });
    },
    (error, stackTrace) {
      // Global error handler for all uncaught async errors
      loggingService.error(
        'Uncaught async error: $error',
        error: error,
        stackTrace: stackTrace,
      );
    },
  );
}
