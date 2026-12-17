import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:youtube_downloader/core/constants/app_constants.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/download_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('restore paused queues with existing Hive boxes', () async {
    final dir = await Directory.systemTemp.createTemp('queue-bench-');
    Hive.init(dir.path);
    Hive.registerAdapter(DownloadStatusAdapter());
    Hive.registerAdapter(DownloadItemAdapter());
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final box = await Hive.openBox<DownloadItem>(
      AppConstants.activeDownloadsBox,
    );
    await Hive.openBox<DownloadItem>(AppConstants.downloadsHistoryBox);
    for (final size in [100, 500, 2000]) {
      await box.putAll({
        for (var i = 0; i < size; i++)
          'id$i': DownloadItem(
            id: 'id$i',
            title: 'Video $i',
            url: 'https://example.org/$i',
            outputPath: dir.path,
            status: DownloadStatus.paused,
          ),
      });
      final times = <int>[];
      for (var run = 0; run < 6; run++) {
        final provider = DownloadProvider(null, null, null);
        final watch = Stopwatch()..start();
        // A missing history ID waits for deferred initialization without starting a job.
        await provider.retryDownload('absent');
        watch.stop();
        if (run > 0) times.add(watch.elapsedMicroseconds);
        expect(provider.activeCount, size);
        expect(box.length, size);
        for (final id in provider.activeDownloadIds) {
          expect(
            provider.activeDownloadById(id)?.status,
            DownloadStatus.paused,
          );
        }
        provider.dispose();
      }
      times.sort();
      // ignore: avoid_print
      print('Paused queue $size median ${times[2]} us, samples $times');
    }
    final original = box.get('id0')!;
    await box.put(
      'id0',
      original.copyWith(status: DownloadStatus.downloadingVideo),
    );
    final restored = DownloadProvider(null, null, null);
    addTearDown(restored.dispose);
    await restored.retryDownload('absent');
    expect(restored.activeCount, 1999);
    expect(restored.historyDownloads.single.status, DownloadStatus.failed);
    expect(restored.historyDownloads.single.id, 'id0');
    expect(box.containsKey('id0'), isFalse);
    expect(box.get('id1')?.status, DownloadStatus.paused);
  });
}
