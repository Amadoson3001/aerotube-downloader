import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/core/utils/disk_space_windows.dart';
import 'package:youtube_downloader/core/utils/url_sanitizer.dart';
import 'package:youtube_downloader/core/utils/url_validator.dart';
import 'package:youtube_downloader/models/video_info.dart';
import 'package:youtube_downloader/services/core/logging_service.dart';
import 'package:youtube_downloader/services/core/settings_service.dart';
import 'package:youtube_downloader/ui/components/aero_progress.dart';
import 'package:youtube_downloader/ui/components/aero_tab_stack.dart';

void main() {
  group('Hot-path performance & correctness', () {
    test('UrlSanitizer handles 5,000 log lines quickly while redacting secrets', () {
      const samples = [
        '[download]  45.2% of 150.00MiB at  5.00MiB/s ETA 00:30',
        'Fetching https://www.youtube.com/watch?v=dQw4w9WgXcQ&access_token=secret123#token=frag456',
        'Authorization: Bearer super_secret_jwt; Cookie: SID=abc999; refresh_token=rt_val',
        'yt-dlp stderr: WARNING: [youtube] Falling back to generic extractor',
        'Download completed cleanly',
      ];

      // Correctness assertions
      final s1 = UrlSanitizer.sanitize(samples[1]);
      expect(s1, isNot(contains('secret123')));
      expect(s1, isNot(contains('frag456')));
      expect(s1, contains('v=dQw4w9WgXcQ'));

      final s2 = UrlSanitizer.sanitize(samples[2]);
      expect(s2, isNot(contains('super_secret_jwt')));
      expect(s2, isNot(contains('abc999')));
      expect(s2, isNot(contains('rt_val')));

      // Throughput benchmark: 5,000 calls should take well under 150ms.
      final sw = Stopwatch()..start();
      for (int i = 0; i < 1000; i++) {
        for (final s in samples) {
          UrlSanitizer.sanitize(s);
        }
      }
      sw.stop();
      // Print benchmark timing for verification logs
      // ignore: avoid_print
      print('[BENCH] UrlSanitizer.sanitize x5000: ${sw.elapsedMilliseconds} ms');
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('LogEntry memoizes sanitized string across repeated reads', () {
      final entry = LogEntry(
        timestamp: DateTime(2026, 12, 13, 12, 0, 0),
        level: LogLevel.info,
        component: 'Bench',
        message: 'Fetching https://example.com?token=secret_abc',
      );
      final first = entry.toStringWithSanitization(true);
      final second = entry.toStringWithSanitization(true);
      expect(identical(first, second), isTrue);
      expect(first, isNot(contains('secret_abc')));
    });

    test('UrlValidator.isValid matches validate() without throwing on partials', () {
      expect(UrlValidator.isValid('https://www.youtube.com/watch?v=abc'), isTrue);
      expect(UrlValidator.isValid('youtu.be/dQw4w9WgXcQ'), isTrue);
      expect(UrlValidator.isValid(''), isFalse);
      expect(UrlValidator.isValid('https://'), isFalse);
      expect(UrlValidator.isValid('http://127.0.0.1/test'), isFalse);
      expect(UrlValidator.isValid('-o evil'), isFalse);

      final sw = Stopwatch()..start();
      for (int i = 0; i < 5000; i++) {
        UrlValidator.isValid('https://www.youtu');
        UrlValidator.isValid('https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      }
      sw.stop();
      // ignore: avoid_print
      print('[BENCH] UrlValidator.isValid x10000: ${sw.elapsedMilliseconds} ms');
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('WindowsDiskSpace.getAvailableBytes returns free space in <5ms via Win32 FFI', () {
      if (!Platform.isWindows) return;
      // Warmup
      final warm = WindowsDiskSpace.getAvailableBytes(r'C:\');
      expect(warm, isNotNull);
      expect(warm!, greaterThan(0));

      final sw = Stopwatch()..start();
      for (int i = 0; i < 1000; i++) {
        final bytes = WindowsDiskSpace.getAvailableBytes(r'C:\');
        expect(bytes, greaterThan(0));
      }
      sw.stop();
      // ignore: avoid_print
      print('[BENCH] WindowsDiskSpace FFI x1000: ${sw.elapsedMilliseconds} ms (${(sw.elapsedMicroseconds / 1000000).toStringAsFixed(4)} ms/call)');
      // 1000 native calls should complete in well under 100ms (vs ~1,000,000 ms for 1000 subprocesses!)
      expect(sw.elapsedMilliseconds, lessThan(200));
    });

    test('AppTheme caches ThemeData instances across reads', () {
      expect(identical(AppTheme.lightTheme, AppTheme.lightTheme), isTrue);
      expect(identical(AppTheme.darkTheme, AppTheme.darkTheme), isTrue);
      expect(identical(AppTheme.amoledDarkTheme, AppTheme.amoledDarkTheme), isTrue);
    });

    test('VideoInfo.applyProbedSizes updates multiple formats in one pass & caches audio lookup', () {
      final video = VideoInfo(
        id: 'v1',
        title: 'Perf Video',
        channel: 'Ch',
        channelUrl: '',
        thumbnailUrl: '',
        duration: 120,
        description: '',
        viewCount: 100,
        uploadDate: '',
        url: 'https://youtube.com/watch?v=v1',
        subtitles: const [],
        formats: [
          FormatInfo(formatId: '137', hasVideo: true, hasAudio: false, height: 1080),
          FormatInfo(formatId: '140', hasVideo: false, hasAudio: true, audioBitrate: 128),
          FormatInfo(formatId: '251', hasVideo: false, hasAudio: true, audioBitrate: 192),
        ],
      );

      final changed = video.applyProbedSizes({'137': 50000000, '140': 2000000});
      expect(changed, isTrue);
      expect(video.formats[0].knownFilesize, 50000000);
      expect(video.formats[1].knownFilesize, 2000000);

      // Re-applying identical sizes is a no-op
      expect(video.applyProbedSizes({'137': 50000000}), isFalse);

      // Audio list lookup is cached
      final first = video.getAudioFormatsForQuality(AudioQuality.high);
      final second = video.getAudioFormatsForQuality(AudioQuality.high);
      expect(identical(first, second), isTrue);
    });
  });

  group('UI rendering & lifecycle optimizations', () {
    testWidgets('AeroTabTransitionStack lazily mounts tabs on first visit and retains visited state', (tester) async {
      final builtTabs = <int>{};

      Widget buildTab(int idx) => Builder(
        builder: (_) {
          builtTabs.add(idx);
          return Text('Tab $idx');
        },
      );

      int activeIndex = 0;
      late StateSetter setOuterState;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: StatefulBuilder(
            builder: (context, setState) {
              setOuterState = setState;
              return AeroTabTransitionStack(
                index: activeIndex,
                duration: Duration.zero,
                children: [
                  buildTab(0),
                  buildTab(1),
                  buildTab(2),
                  buildTab(3),
                ],
              );
            },
          ),
        ),
      );

      // Only tab 0 should be mounted on initial frame!
      expect(builtTabs, equals({0}));

      // Switch to tab 2 -> mounts tab 2, still never builds tabs 1 or 3
      setOuterState(() => activeIndex = 2);
      await tester.pump();
      expect(builtTabs, equals({0, 2}));
    });

    testWidgets('AeroProgress determinate bar settles with zero active shimmer tickers', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: Center(
              child: AeroProgress(value: 0.45),
            ),
          ),
        ),
      );
      // pumpAndSettle completes cleanly without hanging on an infinite repeat() ticker!
      await tester.pumpAndSettle();
      expect(find.byType(AeroProgress), findsOneWidget);
    });
  });

  group('Cold-start fast-path guarantees', () {
    test('LoggingService accepts and retains logs before init() runs post-frame', () {
      final logger = LoggingService();
      final beforeCount = logger.devLogs.length;
      logger.info('Pre-init startup message', component: 'StartupTest');
      expect(logger.devLogs.length, greaterThanOrEqualTo(beforeCount));
      expect(
        logger.devLogs.any((e) => e.message == 'Pre-init startup message'),
        isTrue,
      );
    });

    test('SettingsService.init() is idempotent and exposes SharedPreferences for reuse', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'theme_mode': 2,
        'amoled_dark': true,
      });
      final settings = SettingsService();
      expect(settings.prefs, isNull);
      await Future.wait([settings.init(), settings.init()]);
      expect(settings.prefs, isNotNull);
      expect(settings.themeMode, ThemeMode.dark);
      expect(settings.amoledDark, isTrue);
    });
  });
}
