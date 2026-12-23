import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_downloader/core/motion/motion.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/models/video_info.dart';
import 'package:youtube_downloader/providers/mobile_download_provider.dart';
import 'package:youtube_downloader/providers/platform_settings_provider.dart';
import 'package:youtube_downloader/providers/video_provider.dart';
import 'package:youtube_downloader/services/cookie/cookie_service.dart';
import 'package:youtube_downloader/services/core/settings_service.dart';
import 'package:youtube_downloader/services/ffmpeg/ffmpeg_tool_service.dart';
import 'package:youtube_downloader/services/ytdlp/ytdlp_service_windows.dart';
import 'package:youtube_downloader/services/ytdlp/ytdlp_tool_service.dart';
import 'package:youtube_downloader/ui/widgets/mobile_video_configuration_widget.dart';
import 'package:youtube_downloader/ui/widgets/video_configuration_controls.dart';

class _FakeYtdlpService implements YtdlpToolService {
  VideoInfo? videoToReturn;

  @override
  bool hasCachedVideoInfo(String url) => false;

  @override
  Future<VideoInfo> getVideoInfo(
    String url, {
    Function(String status)? onProgress,
  }) async {
    return videoToReturn!;
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> cancelFetch() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFfmpegService implements FfmpegToolService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMobileDownloads extends ChangeNotifier
    implements MobileDownloadProvider {
  @override
  List<DownloadItem> get activeDownloads => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LegacyMapReader implements BinaryReader {
  _LegacyMapReader(Map<int, dynamic> fields)
      : _count = fields.length,
        _entries = fields.entries.toList();

  final int _count;
  final List<MapEntry<int, dynamic>> _entries;
  bool _emittedCount = false;
  int _index = 0;

  @override
  int readByte() {
    if (!_emittedCount) {
      _emittedCount = true;
      return _count;
    }
    return _entries[_index].key;
  }

  @override
  dynamic read([int? typeId]) => _entries[_index++].value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VideoInfo _sampleVideo() {
  return VideoInfo.fromJson({
    'id': 'hbm123',
    'title': 'How does HBM [High Bandwidth Memory] Work and How is it Made?',
    'channel': 'Branch Education',
    'channel_url': 'https://youtube.com/@BranchEducation',
    'thumbnail': '',
    'duration': 570,
    'description': '',
    'view_count': 137500,
    'upload_date': '20261201',
    'webpage_url': 'https://www.youtube.com/watch?v=hbm123',
    'formats': [
      // HLS duplicates (no exact filesize, inflated tbr)
      {
        'format_id': '270',
        'ext': 'mp4',
        'width': 1920,
        'height': 1080,
        'fps': 30,
        'vcodec': 'avc1.640028',
        'acodec': 'none',
        'tbr': 5800.0,
        'protocol': 'm3u8_native',
      },
      {
        'format_id': '614',
        'ext': 'mp4',
        'width': 1920,
        'height': 1080,
        'fps': 30,
        'vcodec': 'vp09.00.40.08',
        'acodec': 'none',
        'tbr': 4400.0,
        'protocol': 'm3u8_native',
      },
      // Direct HTTPS DASH formats (exact filesize)
      {
        'format_id': '137',
        'ext': 'mp4',
        'width': 1920,
        'height': 1080,
        'fps': 30,
        'vcodec': 'avc1.640028',
        'acodec': 'none',
        'filesize': 254384537,
        'tbr': 3570.0,
        'protocol': 'https',
      },
      {
        'format_id': '248',
        'ext': 'webm',
        'width': 1920,
        'height': 1080,
        'fps': 30,
        'vcodec': 'vp9',
        'acodec': 'none',
        'filesize': 159802982,
        'tbr': 2243.0,
        'protocol': 'https',
      },
      {
        'format_id': '399',
        'ext': 'mp4',
        'width': 1920,
        'height': 1080,
        'fps': 30,
        'vcodec': 'av01.0.08M.08',
        'acodec': 'none',
        'filesize': 137468313,
        'tbr': 1929.0,
        'protocol': 'https',
      },
      // 4K HDR60 VP9 & AV1
      {
        'format_id': '337',
        'ext': 'webm',
        'width': 3840,
        'height': 2160,
        'fps': 60,
        'vcodec': 'vp09.02.51.10',
        'acodec': 'none',
        'dynamic_range': 'HDR10',
        'filesize': 1200000000,
        'tbr': 16800.0,
        'protocol': 'https',
      },
      {
        'format_id': '401',
        'ext': 'mp4',
        'width': 3840,
        'height': 2160,
        'fps': 60,
        'vcodec': 'av01.0.12M.08',
        'acodec': 'none',
        'filesize': 700000000,
        'tbr': 9800.0,
        'protocol': 'https',
      },
      // Audio formats (HLS duplicate, Opus 160k, AAC 128k)
      {
        'format_id': '234',
        'ext': 'mp4',
        'vcodec': 'none',
        'acodec': 'mp4a.40.2',
        'abr': 128,
        'protocol': 'm3u8_native',
      },
      {
        'format_id': '251',
        'ext': 'webm',
        'vcodec': 'none',
        'acodec': 'opus',
        'abr': 160,
        'filesize': 11400000,
        'protocol': 'https',
      },
      {
        'format_id': '140',
        'ext': 'm4a',
        'vcodec': 'none',
        'acodec': 'mp4a.40.2',
        'abr': 128,
        'filesize': 9200000,
        'protocol': 'https',
      },
    ],
    'subtitles': {},
    'automatic_captions': {},
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Format filtering, codec ranking & container resolution', () {
    test('filters HLS duplicates and selects H.264 + AAC MP4 at 1080p', () async {
      final service = _FakeYtdlpService()..videoToReturn = _sampleVideo();
      final provider = VideoProvider(service);
      addTearDown(provider.dispose);

      await provider.fetchVideoInfo('https://www.youtube.com/watch?v=hbm123');

      final res1080 = provider.availableResolutions.firstWhere((r) => r.height == 1080);
      expect(res1080.formats.map((f) => f.formatId).toList(), ['137', '248', '399']);
      expect(res1080.isApproximateSize, isFalse);

      expect(provider.selectedVideoFormatId, '137');
      expect(provider.selectedAudioFormatId, '140');
      expect(
        provider.resolvedMergeContainer(embedThumbnail: true, embedSubtitles: false),
        'mp4',
      );
    });

    test('4K defaults to VP9 + Opus and resolves mkv/webm safely', () async {
      final service = _FakeYtdlpService()..videoToReturn = _sampleVideo();
      final provider = VideoProvider(service);
      addTearDown(provider.dispose);

      await provider.fetchVideoInfo('https://www.youtube.com/watch?v=hbm123');
      final res4k = provider.availableResolutions.firstWhere((r) => r.height == 2160);
      provider.selectResolution(res4k);

      expect(provider.selectedVideoFormatId, '337');
      expect(provider.selectedAudioFormatId, '251');
      expect(
        provider.resolvedMergeContainer(embedThumbnail: true, embedSubtitles: false),
        'mkv',
      );
      expect(
        provider.resolvedMergeContainer(embedThumbnail: false, embedSubtitles: false),
        'webm',
      );
      expect(
        provider.resolvedMergeContainer(embedThumbnail: false, embedSubtitles: true),
        'mkv',
      );
    });

    test('switching codec auto-pairs compatible audio; manual Opus forces mkv', () async {
      final service = _FakeYtdlpService()..videoToReturn = _sampleVideo();
      final provider = VideoProvider(service);
      addTearDown(provider.dispose);

      await provider.fetchVideoInfo('https://www.youtube.com/watch?v=hbm123');
      final res1080 = provider.availableResolutions.firstWhere((r) => r.height == 1080);
      final vp9 = res1080.formats.firstWhere((f) => f.formatId == '248');
      final h264 = res1080.formats.firstWhere((f) => f.formatId == '137');

      provider.setSelectedVideoFormat(vp9);
      expect(provider.selectedAudioFormatId, '251');
      expect(provider.resolvedMergeContainer(embedThumbnail: false), 'webm');

      provider.setSelectedVideoFormat(h264);
      expect(provider.selectedAudioFormatId, '140');
      expect(provider.resolvedMergeContainer(embedThumbnail: true), 'mp4');

      // Manual Opus choice overrides auto-pairing and avoids Opus-in-MP4.
      final opus = provider.videoInfo!.audioOnlyFormats.firstWhere((f) => f.formatId == '251');
      provider.setSelectedAudioMergeStream(opus);
      expect(provider.selectedAudioFormatId, '251');
      expect(provider.resolvedMergeContainer(embedThumbnail: false), 'mkv');
    });
  });

  group('Hive compatibility & aria2c parsing', () {
    test('DownloadItem round-trips mergeOutputFormat and reads legacy 23-field records', () async {
      final tempDir = await Directory.systemTemp.createTemp('aerotube_hive_test');
      addTearDown(() async {
        await Hive.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      Hive.init(tempDir.path);
      if (!Hive.isAdapterRegistered(0)) Hive.registerAdapter(DownloadStatusAdapter());
      if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(DownloadItemAdapter());

      final box = await Hive.openBox<DownloadItem>('items');
      final item = DownloadItem(
        id: 'id_1',
        title: 'Test Video',
        url: 'https://www.youtube.com/watch?v=hbm123',
        outputPath: '/downloads',
        mergeOutputFormat: 'mkv',
      );
      await box.put(item.id, item);
      await box.close();

      final reopened = await Hive.openBox<DownloadItem>('items');
      expect(reopened.get('id_1')?.mergeOutputFormat, 'mkv');
      await reopened.close();

      // Verify legacy 23-field records (without field 23) deserialize safely.
      final legacyFields = <int, dynamic>{
        0: 'legacy_1',
        1: 'Legacy Video',
        2: null,
        3: 'https://www.youtube.com/watch?v=legacy1',
        4: '/downloads',
        5: 1.0,
        6: 0.0,
        7: 0,
        8: DownloadStatus.completed,
        9: null,
        10: '137',
        11: '140',
        12: false,
        13: null,
        14: 123456,
        15: '1080p',
        16: null,
        17: '/downloads/Legacy Video.mp4',
        18: null,
        19: null,
        20: false,
        21: false,
        22: false,
      };
      final decoded = DownloadItemAdapter().read(_LegacyMapReader(legacyFields));
      expect(decoded.id, 'legacy_1');
      expect(decoded.mergeOutputFormat, isNull);
    });

    test('YtdlpService.parseProgress parses aria2c stdout lines cleanly', () {
      final parsed = YtdlpService.parseProgress(
        '[#abc123 45MiB/100MiB(45%) CN:8 DL:6.2MiB ETA:9s]',
      );
      expect(parsed, isNotNull);
      expect(parsed!.progress, closeTo(0.45, 0.001));
      expect(parsed.speed, closeTo(6.2 * 1024 * 1024, 1.0));
      expect(parsed.eta, 9);
    });
  });

  group('Mobile config UI & lazy spring controller', () {
    testWidgets('MobileVideoConfigurationWidget avoids duplicate views and shows HDR · 60fps', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      final settingsService = SettingsService();
      await settingsService.init();
      final ytdlp = _FakeYtdlpService()..videoToReturn = _sampleVideo();
      final settings = PlatformSettingsProvider(
        settingsService: settingsService,
        ytdlpService: ytdlp,
        ffmpegService: _FakeFfmpegService(),
        cookieService: CookieService(),
      );
      final videoProvider = VideoProvider(ytdlp);
      final mobileDownloads = _FakeMobileDownloads();
      addTearDown(settings.dispose);
      addTearDown(videoProvider.dispose);
      addTearDown(mobileDownloads.dispose);

      await videoProvider.fetchVideoInfo('https://www.youtube.com/watch?v=hbm123');

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PlatformSettingsProvider>.value(value: settings),
            ChangeNotifierProvider<VideoProvider>.value(value: videoProvider),
            ChangeNotifierProvider<MobileDownloadProvider>.value(value: mobileDownloads),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: MobileVideoConfigurationWidget(onDownload: () async {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Branch Education · 137.5K views'), findsOneWidget);
      expect(find.textContaining('views views'), findsNothing);

      // Select 4K and verify combined HDR · 60fps badge.
      await tester.tap(find.text('4K'));
      await tester.pumpAndSettle();
      expect(find.text('HDR · 60fps'), findsOneWidget);
      expect(find.byType(VideoCodecVariantsSection), findsOneWidget);
    });

    testWidgets('AeroSpringBuilder keeps zero tickers at rest and animates changes', (
      tester,
    ) async {
      var target = 0.0;
      var latest = 0.0;
      late StateSetter update;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return AeroSpringBuilder(
                  value: target,
                  builder: (context, value, _) {
                    latest = value;
                    return SizedBox(width: 20 + value * 10, height: 20);
                  },
                );
              },
            ),
          ),
        ),
      );

      expect(latest, 0.0);
      expect(tester.binding.transientCallbackCount, 0);

      update(() => target = 1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expect(latest, inExclusiveRange(0.0, 1.3));
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      await tester.pumpAndSettle();
      expect(latest, 1.0);
      expect(tester.binding.transientCallbackCount, 0);
    });
  });
}
