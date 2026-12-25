import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/download_provider.dart';
import 'package:youtube_downloader/providers/mobile_download_provider.dart';
import 'package:youtube_downloader/providers/navigation_provider.dart';
import 'package:youtube_downloader/services/ytdlp/ytdlp_service_windows.dart';
import 'package:youtube_downloader/ui/components/aero_progress.dart';
import 'package:youtube_downloader/ui/components/mini_download_tray.dart';
import 'package:youtube_downloader/ui/widgets/download_item_card.dart';

class _FakeDownloadProvider extends ChangeNotifier implements DownloadProvider {
  _FakeDownloadProvider(this._top);

  final DownloadItem? _top;

  @override
  DownloadItem? get firstActiveDownload => _top;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MobileDownloadProvider progress & partial files', () {
    test(
      'fallback event path ignores before_dl thumbnail delete and tracks aria2c 69%',
      () {
        final provider = MobileDownloadProvider(ytdlpService: null);
        addTearDown(provider.dispose);

        provider.seedDownloadForTest(
          DownloadItem(
            id: 'dl1',
            title: 'Hidden Force',
            url: 'https://youtu.be/abc',
            outputPath: '/tmp',
            status: DownloadStatus.downloadingVideo,
            formatId: '137+140',
          ),
        );

        provider.handleNativeDownloadEventForTest({
          'event': 'progress',
          'process_id': 'dl1',
          'progress': -1.0,
          'eta': -1,
          'line': 'Deleting original file /tmp/Video.webp (pass -k to keep)',
        });

        var item = provider.activeDownloadById('dl1')!;
        expect(item.status, DownloadStatus.downloadingVideo);
        expect(item.progress, 0.0);

        provider.handleNativeDownloadEventForTest({
          'event': 'progress',
          'process_id': 'dl1',
          'progress': 69.0,
          'eta': -1,
          'line': '[#abc123 69MiB/100MiB(69%) CN:8 DL:1.7MiB ETA:40s]',
        });

        item = provider.activeDownloadById('dl1')!;
        expect(item.status, DownloadStatus.downloadingVideo);
        expect(item.progress, closeTo(0.483, 0.002));
        expect(item.speed, greaterThan(1700000));
        expect(item.eta, 40);
      },
    );

    test('canonical native events drive phases cleanly and clear speed/ETA on merge', () {
      final provider = MobileDownloadProvider(ytdlpService: null);
      addTearDown(provider.dispose);

      provider.seedDownloadForTest(
        DownloadItem(
          id: 'dl2',
          title: 'Hidden Force',
          url: 'https://youtu.be/abc',
          outputPath: '/tmp',
          status: DownloadStatus.pending,
          formatId: '137+140',
        ),
      );

      provider.handleNativeDownloadEventForTest({
        'event': 'progress',
        'process_id': 'dl2',
        'phase': 'preparing',
        'overall_progress': 0.0,
        'speed_bytes': 0.0,
        'eta': 0,
        'status_text': 'Preparing download...',
      });
      var item = provider.activeDownloadById('dl2')!;
      expect(item.progress, 0.0);
      expect(item.speed, 0.0);
      expect(item.eta, 0);

      provider.handleNativeDownloadEventForTest({
        'event': 'progress',
        'process_id': 'dl2',
        'phase': 'downloading_video',
        'overall_progress': 0.483,
        'speed_bytes': 1782579.2,
        'eta': 40,
        'status_text': 'Downloading · 1.7MiB/s · ETA 40s',
      });
      item = provider.activeDownloadById('dl2')!;
      expect(item.status, DownloadStatus.downloadingVideo);
      expect(item.progress, closeTo(0.483, 0.001));
      expect(item.speed, closeTo(1782579.2, 0.1));
      expect(item.eta, 40);

      provider.handleNativeDownloadEventForTest({
        'event': 'progress',
        'process_id': 'dl2',
        'phase': 'downloading_audio',
        'overall_progress': 0.825,
        'speed_bytes': 2621440.0,
        'eta': 2,
        'status_text': 'Downloading audio · 2.5MiB/s · ETA 2s',
      });
      item = provider.activeDownloadById('dl2')!;
      expect(item.status, DownloadStatus.downloadingAudio);
      expect(item.progress, closeTo(0.825, 0.001));

      provider.handleNativeDownloadEventForTest({
        'event': 'progress',
        'process_id': 'dl2',
        'phase': 'merging',
        'overall_progress': 0.95,
        'speed_bytes': 0.0,
        'eta': 0,
        'status_text': 'Merging video & audio...',
      });
      item = provider.activeDownloadById('dl2')!;
      expect(item.status, DownloadStatus.merging);
      expect(item.speed, 0.0);
      expect(item.eta, 0);
      expect(item.statusText, 'Merging video & audio...');
    });

    test('hasPartialFilesForTest detects .part and .aria2 inside .aerotube_tmp', () async {
      final provider = MobileDownloadProvider(ytdlpService: null);
      addTearDown(provider.dispose);

      final dir = Directory.systemTemp.createTempSync('aerotube_partial_test_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      expect(await provider.hasPartialFilesForTest(dir.path), isFalse);

      final tmpDir = Directory('${dir.path}${Platform.pathSeparator}.aerotube_tmp');
      tmpDir.createSync(recursive: true);
      final partFile = File('${tmpDir.path}${Platform.pathSeparator}video.f137.mp4.part');
      partFile.writeAsStringSync('partial');
      expect(await provider.hasPartialFilesForTest(dir.path), isTrue);

      partFile.deleteSync();
      final aria2File = File('${tmpDir.path}${Platform.pathSeparator}video.f137.mp4.aria2');
      aria2File.writeAsStringSync('aria2-meta');
      expect(await provider.hasPartialFilesForTest(dir.path), isTrue);
    });
  });

  group('YtdlpService.parseProgress (desktop)', () {
    test('filters non-media lines and gates before_dl deletions', () {
      expect(
        YtdlpService.parseProgress(
          'Deleting original file /tmp/Video.webp (pass -k to keep)',
          hasStartedDownload: false,
        ),
        isNull,
      );
      expect(
        YtdlpService.parseProgress(
          'Deleting original file /tmp/Video.webp (pass -k to keep)',
          hasStartedDownload: true,
        ),
        isNull,
      );
      expect(
        YtdlpService.parseProgress('[download] Destination: /tmp/Video.en.vtt'),
        isNull,
      );
      expect(
        YtdlpService.parseProgress('[download] Destination: /tmp/Video.webp'),
        isNull,
      );
      expect(
        YtdlpService.parseProgress(
          'Deleting original file /tmp/Video.f137.mp4 (pass -k to keep)',
          hasStartedDownload: false,
        ),
        isNull,
      );
      final postDelete = YtdlpService.parseProgress(
        'Deleting original file /tmp/Video.f137.mp4 (pass -k to keep)',
        hasStartedDownload: true,
      );
      expect(postDelete, isNotNull);
      expect(postDelete!.status, DownloadStatus.merging);

      expect(
        YtdlpService.parseProgress(
          '[ffmpeg] Converting thumbnail "/tmp/Video.webp" to jpg',
          hasStartedDownload: false,
        ),
        isNull,
      );
      final ffmpegPost = YtdlpService.parseProgress(
        '[ffmpeg] Converting video',
        hasStartedDownload: true,
      );
      expect(ffmpegPost, isNotNull);
      expect(ffmpegPost!.status, DownloadStatus.merging);

      final embed = YtdlpService.parseProgress(
        '[EmbedThumbnail] ffmpeg: Adding thumbnail to "/tmp/Video.mp4"',
        hasStartedDownload: true,
      );
      expect(embed, isNotNull);
      expect(embed!.status, DownloadStatus.merging);
    });

    test('parses multi-hour and multi-day aria2c ETAs and speed', () {
      final hms = YtdlpService.parseProgress(
        '[#abc123 10MiB/100MiB(10%) CN:4 DL:512KiB ETA:1h2m3s]',
      );
      expect(hms, isNotNull);
      expect(hms!.progress, closeTo(0.10, 0.001));
      expect(hms.eta, 3723);
      expect(hms.speed, closeTo(512 * 1024, 1.0));

      final dh = YtdlpService.parseProgress(
        '[#abc123 10MiB/100MiB(10%) CN:4 DL:1.0MiB ETA:1d2h]',
      );
      expect(dh, isNotNull);
      expect(dh!.eta, 93600);
    });
  });

  group('MiniDownloadTray & DownloadItemCard UI alignment', () {
    Widget wrapTray(DownloadItem item) {
      final downloads = _FakeDownloadProvider(item);
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<DownloadProvider>.value(value: downloads),
          ChangeNotifierProvider(create: (_) => NavigationProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(body: MiniDownloadTray()),
        ),
      );
    }

    testWidgets('MiniDownloadTray hides Pause, omits 95%, and uses indeterminate bar while merging', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrapTray(
          DownloadItem(
            id: 'm1',
            title: 'Hidden Force',
            url: 'https://youtu.be/abc',
            outputPath: '/tmp',
            status: DownloadStatus.merging,
            progress: 0.95,
            videoQuality: '1080p',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('1080p · Merging…'), findsOneWidget);
      expect(find.textContaining('95%'), findsNothing);
      expect(find.byTooltip('Pause'), findsNothing);
      expect(find.byTooltip('Cancel'), findsOneWidget);
      expect(tester.widget<AeroProgress>(find.byType(AeroProgress)).value, isNull);
    });

    testWidgets('MiniDownloadTray formats KB/s speed and shows Pause while downloading', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrapTray(
          DownloadItem(
            id: 'm2',
            title: 'Hidden Force',
            url: 'https://youtu.be/abc',
            outputPath: '/tmp',
            status: DownloadStatus.downloadingVideo,
            progress: 0.48,
            speed: 512 * 1024,
            videoQuality: '1080p',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('1080p · 512.0 KB/s · 48%'), findsOneWidget);
      expect(find.byTooltip('Pause'), findsOneWidget);
      expect(
        tester.widget<AeroProgress>(find.byType(AeroProgress)).value,
        closeTo(0.48, 0.001),
      );
    });

    testWidgets('DownloadItemCard shows Converting for audio-only merging and M4A instead of 0', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Column(
              children: [
                DownloadItemCard(
                  item: DownloadItem(
                    id: 'c1',
                    title: 'Audio Track Merging',
                    url: 'https://youtu.be/abc',
                    outputPath: '/tmp',
                    audioOnly: true,
                    audioQuality: '0',
                    status: DownloadStatus.merging,
                    progress: 0.95,
                    statusText: null,
                  ),
                ),
                DownloadItemCard(
                  item: DownloadItem(
                    id: 'c1b',
                    title: 'Audio Track Queued',
                    url: 'https://youtu.be/def',
                    outputPath: '/tmp',
                    audioOnly: true,
                    audioQuality: '0',
                    status: DownloadStatus.queued,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Converting'), findsOneWidget);
      expect(find.text('Merging'), findsNothing);
      expect(find.textContaining('Converting audio...'), findsOneWidget);
      expect(find.text('M4A · Queued'), findsOneWidget);
      expect(find.text('0 · Queued'), findsNothing);
    });

    testWidgets('DownloadItemCard respects mergeOutputFormat mkv and displays Queued', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: DownloadItemCard(
              item: DownloadItem(
                id: 'c2',
                title: '4K Clip',
                url: 'https://youtu.be/abc',
                outputPath: '/tmp',
                videoQuality: '2160p',
                mergeOutputFormat: 'mkv',
                status: DownloadStatus.queued,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('2160p MKV · Queued'), findsOneWidget);
    });
  });
}
