import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/core/theme/theme_transition.dart';
import 'package:youtube_downloader/ui/components/aero_tab_stack.dart';

void main() {
  testWidgets('inactive tabs pick up the new palette only when shown', (
    tester,
  ) async {
    final seen = <Color>[];
    final home = Builder(
      builder: (context) {
        seen.add(Theme.of(context).scaffoldBackgroundColor);
        return const SizedBox.expand();
      },
    );
    Widget tabs(int index, ThemeData theme) => MaterialApp(
      themeAnimationStyle: AnimationStyle.noAnimation,
      theme: theme,
      home: AeroTabTransitionStack(
        index: index,
        duration: Duration.zero,
        children: [home, const SizedBox.expand()],
      ),
    );
    await tester.pumpWidget(tabs(0, AppTheme.lightTheme));
    await tester.pumpWidget(tabs(1, AppTheme.lightTheme));
    final builds = seen.length;
    await tester.pumpWidget(tabs(1, AppTheme.darkTheme));
    await tester.pumpWidget(tabs(1, AppTheme.amoledDarkTheme));
    expect(seen.length, builds);
    await tester.pumpWidget(tabs(0, AppTheme.amoledDarkTheme));
    expect(seen.last, Colors.black);
  });

  testWidgets(
    'rapid theme changes replace one fade without rebuilding each tick',
    (tester) async {
      int builds = 0;
      Widget app(ThemeData theme, {bool reduced = false}) => MaterialApp(
        theme: theme,
        themeAnimationStyle: AnimationStyle.noAnimation,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: AeroThemeTransition(child: child!),
        ),
        home: Builder(
          builder: (context) {
            builds++;
            return ColoredBox(color: Theme.of(context).scaffoldBackgroundColor);
          },
        ),
      );
      final image = find.byType(RawImage);
      await tester.pumpWidget(app(AppTheme.lightTheme));
      expect(image, findsNothing);
      for (final theme in [
        AppTheme.darkTheme,
        AppTheme.amoledDarkTheme,
        AppTheme.lightTheme,
        AppTheme.darkTheme,
      ]) {
        await tester.pumpWidget(app(theme));
        expect(image, findsOneWidget);
        final count = builds;
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.widget<RawImage>(image).opacity!.value,
          inExclusiveRange(0, 1),
        );
        expect(builds, count);
      }
      await tester.pumpAndSettle();
      expect(image, findsNothing);
      await tester.pumpWidget(app(AppTheme.lightTheme));
      await tester.pumpWidget(app(AppTheme.lightTheme, reduced: true));
      expect(image, findsNothing);
      await tester.pumpWidget(app(AppTheme.darkTheme, reduced: true));
      expect(image, findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
}
