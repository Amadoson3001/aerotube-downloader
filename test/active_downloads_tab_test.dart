import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/download_provider.dart';
import 'package:youtube_downloader/ui/widgets/download_item_card.dart';
import 'package:youtube_downloader/ui/widgets/downloads/active_downloads_tab.dart';

class _Queue extends ChangeNotifier implements DownloadProvider {
  final items = {
    for (var i = 0; i < 30; i++)
      '$i': DownloadItem(
        id: '$i',
        title: 'Video $i',
        url: 'https://example.org/$i',
        outputPath: 'test',
        status: DownloadStatus.downloadingVideo,
      ),
  };
  @override
  late List<String> activeDownloadIds = items.keys.toList();
  @override
  List<DownloadItem> get activeDownloads => items.values.toList();
  @override
  DownloadItem? activeDownloadById(String id) => items[id];
  void tick() {
    items['0'] = items['0']!.copyWith(progress: 0.5);
    notifyListeners();
  }

  void removeFirst() {
    items.remove('0');
    activeDownloadIds = items.keys.toList();
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('progress updates only the affected download card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final queue = _Queue();
    await tester.pumpWidget(
      ChangeNotifierProvider<DownloadProvider>(
        create: (_) => queue,
        child: const MaterialApp(home: Scaffold(body: ActiveDownloadsTab())),
      ),
    );
    List<DownloadItemCard> cards() => tester
        .widgetList<DownloadItemCard>(find.byType(DownloadItemCard))
        .toList();
    final before = cards();
    expect(before.length, greaterThan(1));
    queue.tick();
    await tester.pump();
    final after = cards();
    expect(after.first.item.progress, 0.5);
    final changed = after.where((card) => !before.contains(card)).length;
    // ignore: avoid_print
    print('Updated $changed of ${before.length} mounted cards');
    expect(changed, 1);
    queue.removeFirst();
    await tester.pump();
    expect(cards().first.item.id, '1');
  });
}
