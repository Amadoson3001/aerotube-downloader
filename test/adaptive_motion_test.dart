import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:youtube_downloader/core/theme/app_motion.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/core/utils/platform_utils.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/mobile_download_provider.dart';
import 'package:youtube_downloader/providers/navigation_provider.dart';
import 'package:youtube_downloader/ui/components/aero_tab_stack.dart';
import 'package:youtube_downloader/ui/components/mini_download_tray.dart';
import 'package:youtube_downloader/ui/components/url_composer.dart';
import 'package:youtube_downloader/ui/screens/mobile_home_layout.dart';

class _Downloads extends ChangeNotifier implements MobileDownloadProvider {
  @override
  List<DownloadItem> activeDownloads = [
    DownloadItem(
      id: '1',
      title: 'Sample video',
      url: '',
      outputPath: '',
      progress: .4,
    ),
  ];

  @override
  DownloadItem? get firstActiveDownload => activeDownloads.firstOrNull;

  @override
  int get activeDownloadsCount => activeDownloads.length;

  void finish() {
    activeDownloads = [];
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('rapid tab reversal preserves the visible layer opacity', (
    tester,
  ) async {
    Widget tabs(int index) => MaterialApp(
      home: AeroTabTransitionStack(
        index: index,
        duration: AppMotion.medium,
        children: const [Text('Home'), Text('Library')],
      ),
    );
    double opacity() => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('Library'),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    await tester.pumpWidget(tabs(0));
    await tester.pumpWidget(tabs(1));
    await tester.pump(const Duration(milliseconds: 48));
    final before = opacity();
    expect(before, inExclusiveRange(0, 1));
    await tester.pumpWidget(tabs(0));
    expect(opacity(), closeTo(before, .001));
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsNothing);
  });

  testWidgets('phone composer offers paste then submit then clear', (
    tester,
  ) async {
    var submitted = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: UrlComposer(onFetch: () => submitted++),
          ),
        ),
      ),
    );
    expect(find.text('Paste'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField),
      'https://youtu.be/abcdefghijk',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Fetch'));
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(submitted, 1);
    expect(find.text('Paste'), findsOneWidget);
  });

  testWidgets(
    'Android retains input on rotation and scales the tray and navigation',
    (tester) async {
      PlatformUtils.isAndroidOverride = true;
      addTearDown(() => PlatformUtils.isAndroidOverride = null);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final downloads = _Downloads();
      addTearDown(downloads.dispose);
      tester.view.physicalSize = const Size(320, 680);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => NavigationProvider()),
            ChangeNotifierProvider<MobileDownloadProvider>.value(
              value: downloads,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme.copyWith(
              platform: TargetPlatform.android,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: MobileShell(
              screens: [
                Center(child: UrlComposer(onFetch: () {})),
                const Text('Find videos'),
                const SizedBox(),
                const SizedBox(),
              ],
            ),
          ),
        ),
      );
      expect(tester.getCenter(find.text('Home')).dy, greaterThan(540));
      expect(tester.getSize(find.byType(TextField)).height, greaterThan(0));
      await tester.enterText(
        find.byType(TextField),
        'https://youtu.be/abcdefghijk',
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final tray = find.byType(MiniDownloadTray);
      final height = tester.getSize(tray).height;
      downloads.finish();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 95));
      expect(tester.getSize(tray).height, inExclusiveRange(0, height));
      await tester.pumpAndSettle();
      expect(tester.getSize(tray).height, 0);
      for (final width in [680.0, 1060.0, 320.0]) {
        tester.view.physicalSize = Size(width, 640);
        await tester.pumpAndSettle();
        expect(find.text('https://youtu.be/abcdefghijk'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      expect(find.text('Find videos'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
    },
  );

  testWidgets(
    'Windows composer adapts to its panel and respects reduced motion',
    (tester) async {
      Widget panel(double width, {bool loading = false}) => MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.windows),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(1200, 700),
              disableAnimations: true,
            ),
            child: SizedBox(
              width: width,
              child: UrlComposer(onFetch: () {}, isLoading: loading),
            ),
          ),
        ),
      );
      await tester.pumpWidget(panel(600));
      expect(find.text('Get options'), findsOneWidget);
      await tester.pumpWidget(panel(230));
      expect(find.text('Get options'), findsNothing);
      await tester.pumpWidget(panel(230, loading: true));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );

  testWidgets('switching off motion finishes a tab change immediately', (
    tester,
  ) async {
    Widget tabs(int index, Duration duration) => MaterialApp(
      home: AeroTabTransitionStack(
        index: index,
        duration: duration,
        children: const [Text('First'), Text('Second')],
      ),
    );
    await tester.pumpWidget(tabs(0, AppMotion.medium));
    await tester.pumpWidget(tabs(1, AppMotion.medium));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(tabs(1, Duration.zero));
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
  });
}
