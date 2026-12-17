import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:youtube_downloader/core/constants/app_constants.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/download_provider.dart';
import 'package:youtube_downloader/providers/download_save_queue.dart';
import 'package:youtube_downloader/providers/mobile_download_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    Hive.registerAdapter(DownloadStatusAdapter());
    Hive.registerAdapter(DownloadItemAdapter());
  });
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('download-performance-');
    Hive.init(dir.path);
    const notifications = MethodChannel(
      'dexterous.com/flutter/local_notifications',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notifications, (call) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(notifications, null));
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
  });

  DownloadItem item(int i, DownloadStatus status) => DownloadItem(
    id: 'id$i',
    title: 'Video $i',
    url: 'https://example.org/$i',
    outputPath: 'test',
    status: status,
  );

  test('remove 180 selected history entries and retain the rest', () async {
    final box = await Hive.openBox<DownloadItem>(
      AppConstants.downloadsHistoryBox,
    );
    await Hive.openBox<DownloadItem>(AppConstants.activeDownloadsBox);
    final ids = List.generate(180, (i) => 'id$i');
    final times = <int>[];
    for (var run = 0; run < 8; run++) {
      await box.putAll({
        for (var i = 0; i < 200; i++) 'id$i': item(i, DownloadStatus.completed),
      });
      final provider = DownloadProvider(null, null, null);
      await provider.retryDownload('absent');
      var notifications = 0;
      provider.addListener(() {
        notifications++;
        if (provider.historyDownloads.isEmpty) fail("lost retained rows");
      });
      final timer = Stopwatch()..start();
      await provider.deleteHistoryItems(ids);
      timer.stop();
      if (run > 0) times.add(timer.elapsedMicroseconds);
      expect(provider.historyDownloads.length, 20);
      expect(
        box.keys,
        unorderedEquals(List.generate(20, (i) => 'id${180 + i}')),
      );
      expect(notifications, 1);
      provider.dispose();
    }
    times.sort();

    // ignore: avoid_print
    print('History median ${times[3]} us $times');
  });

  test('mobile queue saves and missing card lookups', () async {
    final box = await Hive.openBox<DownloadItem>(
      AppConstants.mobileActiveDownloadsBox,
    );
    await box.putAll({
      for (var i = 0; i < 1000; i++) 'id$i': item(i, DownloadStatus.paused),
    });
    final provider = MobileDownloadProvider(ytdlpService: null);
    await provider.initialize();
    addTearDown(provider.dispose);
    expect(provider.activeDownloadsCount, 1000);
    final times = <int>[];
    final misses = <int>[];
    for (var run = 0; run < 8; run++) {
      final timer = Stopwatch()..start();
      await Future.wait(
        List.generate(20, (_) => provider.saveActiveDownloads()),
      );
      timer.stop();
      if (run > 0) times.add(timer.elapsedMicroseconds);
      timer
        ..reset()
        ..start();
      for (var i = 0; i < 500; i++) {
        if (provider.activeDownloadById('removed$i') != null) {
          fail('stale entry');
        }
      }
      timer.stop();
      if (run > 0) misses.add(timer.elapsedMicroseconds);
    }
    expect(box.length, 1000);
    times.sort();
    misses.sort();
    // ignore: avoid_print
    print('Saves median ${times[3]} us $times, misses ${misses[3]} us $misses');
  });

  test('saves during a failed write share one subsequent snapshot', () async {
    final queue = DownloadSaveQueue();
    final started = Completer<void>();
    final release = Completer<void>();
    var calls = 0;
    Future<void> save() async {
      if (++calls == 1) {
        started.complete();
        await release.future;
        throw StateError('failed write');
      }
    }

    final first = queue.schedule(save);
    expect(queue.schedule(save), same(first));
    final failure = expectLater(first, throwsStateError);
    await started.future;
    final second = queue.schedule(save);
    expect(queue.schedule(save), same(second));
    expect(calls, 1);
    release.complete();
    await failure;
    await second;
    expect(calls, 2);
  });

  test(
    'mobile history deletion skips active IDs and preserves their index',
    () async {
      final history = await Hive.openBox<DownloadItem>(
        AppConstants.mobileDownloadsHistoryBox,
      );
      final active = await Hive.openBox<DownloadItem>(
        AppConstants.mobileActiveDownloadsBox,
      );
      await active.put('id1', item(1, DownloadStatus.paused));
      await history.put('id2', item(2, DownloadStatus.completed));
      await history.put('id3', item(3, DownloadStatus.failed));
      final provider = MobileDownloadProvider(ytdlpService: null);
      await provider.initialize();
      addTearDown(provider.dispose);
      var notifications = 0;
      provider.addListener(() => notifications++);
      await provider.deleteHistoryItems(['id1', 'id2', 'id2', 'missing']);
      expect(notifications, 1);
      expect(provider.activeDownloadById('id1')?.status, DownloadStatus.paused);
      expect(provider.historyDownloads.single.id, 'id3');
      expect(history.keys, ['id3']);
      await active.put('stale', item(4, DownloadStatus.paused));
      await provider.saveActiveDownloads();
      expect(active.keys, ['id1']);
    },
  );
}
