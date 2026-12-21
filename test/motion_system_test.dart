import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_downloader/core/motion/motion.dart';
import 'package:youtube_downloader/core/theme/app_motion.dart';
import 'package:youtube_downloader/core/theme/app_theme.dart';
import 'package:youtube_downloader/models/download_item.dart';
import 'package:youtube_downloader/providers/platform_settings_provider.dart';
import 'package:youtube_downloader/providers/tool_update_provider.dart';
import 'package:youtube_downloader/services/cookie/cookie_service.dart';
import 'package:youtube_downloader/services/core/settings_service.dart';
import 'package:youtube_downloader/services/ffmpeg/ffmpeg_tool_service.dart';
import 'package:youtube_downloader/services/ytdlp/ytdlp_tool_service.dart';
import 'package:youtube_downloader/ui/components/aero_segmented_control.dart';
import 'package:youtube_downloader/ui/screens/settings_screen.dart';
import 'package:youtube_downloader/ui/widgets/motion_effects.dart';

class _FakeYtdlp implements YtdlpToolService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFfmpeg implements FfmpegToolService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingSettingsService extends SettingsService {
  @override
  Future<void> setMotionStyle(
    AeroMotionStyle value, {
    bool updateInMemory = true,
  }) async {
    throw StateError('disk full');
  }

  @override
  Future<void> setEnableHaptics(
    bool value, {
    bool updateInMemory = true,
  }) async {
    throw StateError('disk full');
  }
}

Future<PlatformSettingsProvider> _makeProvider({
  Map<String, Object> prefs = const <String, Object>{},
  SettingsService? service,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final settingsService = service ?? SettingsService();
  await settingsService.init();
  return PlatformSettingsProvider(
    settingsService: settingsService,
    ytdlpService: _FakeYtdlp(),
    ffmpegService: _FakeFfmpeg(),
    cookieService: CookieService(),
  );
}

Widget _wrap(Widget home, {PlatformSettingsProvider? provider}) {
  final app = MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: Center(child: home)),
  );
  if (provider == null) return app;
  return ChangeNotifierProvider<PlatformSettingsProvider>.value(
    value: provider,
    child: app,
  );
}

List<MethodCall> _recordHaptics() {
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') {
      calls.add(call);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return calls;
}

double _scaleOf(WidgetTester tester, Type ancestor) {
  final transform = tester.widget<Transform>(
    find.descendant(
      of: find.byType(ancestor),
      matching: find.byType(Transform),
    ),
  );
  return transform.transform.storage[0];
}

class _PolicyProbe extends StatelessWidget {
  final void Function(AeroMotionPolicy policy, Duration scaled, bool enabled)
  onBuilt;

  const _PolicyProbe({required this.onBuilt});

  @override
  Widget build(BuildContext context) {
    final policy = resolveAeroMotionPolicy(context);
    onBuilt(
      policy,
      appMotionDuration(context, const Duration(milliseconds: 200)),
      appMotionEnabled(context),
    );
    return const SizedBox.shrink();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'theme selections publish once and persist the last rapid choice',
    () async {
      final provider = await _makeProvider(prefs: const {'theme_mode': 1});
      addTearDown(provider.dispose);
      final changes = <(ThemeMode, bool)>[];
      provider.addListener(
        () => changes.add((provider.themeMode, provider.amoledDark)),
      );
      await Future.wait([
        provider.setThemeMode(ThemeMode.dark, amoledDark: true),
        provider.setThemeMode(ThemeMode.light, amoledDark: false),
        provider.setThemeMode(ThemeMode.dark, amoledDark: false),
        provider.setThemeMode(ThemeMode.dark, amoledDark: true),
        provider.setThemeMode(ThemeMode.dark, amoledDark: true),
      ]);
      expect(changes, [
        (ThemeMode.dark, true),
        (ThemeMode.light, false),
        (ThemeMode.dark, false),
        (ThemeMode.dark, true),
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('theme_mode'), ThemeMode.dark.index);
      expect(prefs.getBool('amoled_dark'), isTrue);
    },
  );

  testWidgets('settings search keeps all four theme choices in one row', (
    tester,
  ) async {
    final provider = await _makeProvider();
    addTearDown(provider.dispose);
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        ChangeNotifierProvider(
          create: (_) => ToolUpdateProvider(
            ytdlpService: _FakeYtdlp(),
            ffmpegService: _FakeFfmpeg(),
            settingsProvider: provider,
          ),
          child: const SettingsScreen(),
        ),
        provider: provider,
      ),
    );
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('Clear download history'), findsNothing);
    expect(find.text('Animations'), findsNothing);
    await tester.tap(find.text('Motion & feedback'));
    await tester.pumpAndSettle();
    expect(find.text('Animations'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'thumbnail');
    await tester.pumpAndSettle();
    expect(find.text('Embed thumbnail'), findsOneWidget);
    expect(find.text('Animations'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'Appearance');
    await tester.pumpAndSettle();
    expect(find.text('Downloads'), findsNothing);
    expect(find.text('Animations'), findsOneWidget);
    final y = tester.getCenter(find.text('Auto')).dy;
    for (final label in ['Light', 'Dark', 'AMOLED', 'Auto']) {
      final cell = find.text(label);
      expect(tester.getCenter(cell).dy, closeTo(y, 1));
      await tester.tap(cell);
      await tester.pump(const Duration(milliseconds: 65));
      expect(provider.amoledDark, label == 'AMOLED');
      expect(provider.themeMode, switch (label) {
        'Light' => ThemeMode.light,
        'Auto' => ThemeMode.system,
        _ => ThemeMode.dark,
      });
    }
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(980, 700));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('Theme')).dx,
      lessThan(tester.getCenter(find.text('Animations')).dx),
    );
    await tester.enterText(find.byType(TextField).first, 'nonexistentXYZ');
    await tester.pumpAndSettle();
    expect(find.text('No settings found'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('Downloads'), findsOneWidget);
  });

  group('AeroSpringController', () {
    testWidgets('settles exactly at target and reports one settle', (
      tester,
    ) async {
      var settled = 0;
      final controller = AeroSpringController(
        vsync: const TestVSync(),
        value: 0,
        spring: AeroMotionStyle.bouncy.spring.description,
        onSettled: () => settled++,
      );
      addTearDown(controller.dispose);

      expect(controller.value, 0);
      expect(controller.isAnimating, isFalse);

      controller.animateTo(1.0);
      expect(controller.isAnimating, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(controller.value, inExclusiveRange(0, 1.2));
      expect(controller.isAnimating, isTrue);

      await tester.pumpAndSettle();
      expect(controller.isAnimating, isFalse);
      expect(controller.value, 1.0);
      expect(controller.velocity, 0);
      expect(controller.target, 1.0);
      expect(settled, 1);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('mid-flight reversal preserves velocity without snapping', (
      tester,
    ) async {
      final controller = AeroSpringController(
        vsync: const TestVSync(),
        value: 0,
        spring: AeroMotionStyle.bouncy.spring.description,
      );
      addTearDown(controller.dispose);

      controller.animateTo(1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      final valueBefore = controller.value;
      final velocityBefore = controller.velocity;
      expect(valueBefore, greaterThan(0));
      expect(valueBefore, lessThan(1.0));
      expect(velocityBefore, greaterThan(0));

      controller.animateTo(0.0);
      // Retargeting continues from the current position and velocity.
      expect(controller.value, closeTo(valueBefore, 1e-9));
      expect(controller.velocity, closeTo(velocityBefore, 0.05));
      expect(controller.isAnimating, isTrue);

      await tester.pumpAndSettle();
      expect(controller.value, 0.0);
      expect(controller.isAnimating, isFalse);
      expect(controller.velocity, 0);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('setSpring retargets in flight while keeping momentum', (
      tester,
    ) async {
      final controller = AeroSpringController(
        vsync: const TestVSync(),
        value: 0,
        spring: AeroMotionStyle.bouncy.spring.description,
      );
      addTearDown(controller.dispose);

      controller.animateTo(1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      final valueBefore = controller.value;
      final velocityBefore = controller.velocity;

      controller.setSpring(AeroMotionStyle.subtle.spring.description);
      expect(controller.value, closeTo(valueBefore, 1e-9));
      expect(controller.velocity, closeTo(velocityBefore, 0.05));
      expect(controller.target, 1.0);
      expect(controller.isAnimating, isTrue);

      await tester.pumpAndSettle();
      expect(controller.value, 1.0);
      expect(controller.isAnimating, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('snapTo and dispose stop tickers immediately', (tester) async {
      var settled = 0;
      final controller = AeroSpringController(
        vsync: const TestVSync(),
        value: 0,
        spring: AeroMotionStyle.bouncy.spring.description,
        onSettled: () => settled++,
      );

      controller.animateTo(1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      controller.snapTo(0.75);
      expect(controller.value, 0.75);
      expect(controller.target, 0.75);
      expect(controller.isAnimating, isFalse);
      expect(controller.velocity, 0);
      expect(settled, 0);

      controller.animateTo(1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      controller.dispose();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(settled, 0);
      expect(tester.binding.transientCallbackCount, 0);
    });
  });

  group('AeroMotionStyle and policy', () {
    test('profiles expose stable keys, labels and ordering', () {
      expect(AeroMotionStyle.defaultStyle, AeroMotionStyle.bouncy);
      expect(AeroMotionStyle.values.map((s) => s.label).toList(), [
        'Subtle',
        'Bouncy',
        'Extra bouncy',
        'Reduced motion',
        'Disabled',
      ]);
      expect(AeroMotionStyle.values.map((s) => s.storageKey).toList(), [
        'subtle',
        'bouncy',
        'extra_bouncy',
        'reduced',
        'disabled',
      ]);
      expect(AeroMotionStyle.activeStyles, [
        AeroMotionStyle.subtle,
        AeroMotionStyle.bouncy,
        AeroMotionStyle.extraBouncy,
      ]);
      for (final style in AeroMotionStyle.activeStyles) {
        expect(style.allowsMotion, isTrue);
        expect(style.isReduced, isFalse);
      }
      for (final style in [AeroMotionStyle.reduced, AeroMotionStyle.disabled]) {
        expect(style.allowsMotion, isFalse);
        expect(style.isReduced, isTrue);
      }
    });

    test('storage and index parsing round-trip with safe fallback', () {
      for (final style in AeroMotionStyle.values) {
        expect(AeroMotionStyle.fromStorage(style.storageKey), style);
        expect(AeroMotionStyle.fromIndex(style.index), style);
      }
      expect(AeroMotionStyle.fromStorage(null), AeroMotionStyle.bouncy);
      expect(AeroMotionStyle.fromStorage('unknown'), AeroMotionStyle.bouncy);
      expect(AeroMotionStyle.fromIndex(null), AeroMotionStyle.bouncy);
      expect(AeroMotionStyle.fromIndex(-1), AeroMotionStyle.bouncy);
      expect(AeroMotionStyle.fromIndex(99), AeroMotionStyle.bouncy);
    });

    test('duration scaling follows profile intensity', () {
      const base = Duration(milliseconds: 200);
      expect(AeroMotionStyle.subtle.scaleDuration(base).inMicroseconds, 164000);
      expect(AeroMotionStyle.bouncy.scaleDuration(base), base);
      expect(
        AeroMotionStyle.extraBouncy.scaleDuration(base).inMicroseconds,
        224000,
      );
      expect(AeroMotionStyle.reduced.scaleDuration(base), Duration.zero);
      expect(AeroMotionStyle.disabled.scaleDuration(base), Duration.zero);
      expect(
        AeroMotionStyle.bouncy.scaleDuration(Duration.zero),
        Duration.zero,
      );
      expect(
        AeroMotionStyle.extraBouncy.scaleDuration(
          const Duration(milliseconds: -5),
        ),
        Duration.zero,
      );
    });

    test('spring specs get bouncier across active profiles', () {
      final subtle = AeroMotionStyle.subtle.spring;
      final bouncy = AeroMotionStyle.bouncy.spring;
      final extra = AeroMotionStyle.extraBouncy.spring;
      expect(subtle.dampingRatio, greaterThan(bouncy.dampingRatio));
      expect(bouncy.dampingRatio, greaterThan(extra.dampingRatio));
      expect(extra.stiffness, lessThan(subtle.stiffness));

      final critical = bouncy.criticallyDamped;
      expect(critical.damping, closeTo(_criticalDamping(bouncy), 1e-6));
      expect(bouncy.withDampingRatio(0.5).dampingRatio, 0.5);
      expect(bouncy.scaled(stiffnessScale: 2).stiffness, bouncy.stiffness * 2);
    });

    test('policy precedence: OS reduce motion > profile > app toggle', () {
      const base = Duration(milliseconds: 200);
      const bouncy = AeroMotionPolicy();
      expect(bouncy.enabled, isTrue);
      expect(bouncy.instant, isFalse);
      expect(bouncy.scale(base), base);
      expect(bouncy.pressIntensity, 1.0);
      expect(bouncy.hapticsEnabled, isTrue);

      const subtle = AeroMotionPolicy(style: AeroMotionStyle.subtle);
      expect(subtle.scale(base).inMicroseconds, 164000);
      expect(subtle.pressIntensity, AeroMotionStyle.subtle.pressIntensity);

      const extra = AeroMotionPolicy(style: AeroMotionStyle.extraBouncy);
      expect(extra.scale(base).inMicroseconds, 224000);

      const profileDisabled = AeroMotionPolicy(style: AeroMotionStyle.disabled);
      expect(profileDisabled.enabled, isFalse);
      expect(profileDisabled.scale(base), Duration.zero);
      expect(profileDisabled.pressIntensity, 0);

      const reducedProfile = AeroMotionPolicy(style: AeroMotionStyle.reduced);
      expect(reducedProfile.enabled, isFalse);
      expect(reducedProfile.scale(base), Duration.zero);

      const appOff = AeroMotionPolicy(
        style: AeroMotionStyle.extraBouncy,
        appAnimationsEnabled: false,
      );
      expect(appOff.enabled, isFalse);
      expect(appOff.scale(base), Duration.zero);
      expect(appOff.pressIntensity, 0);

      const osOff = AeroMotionPolicy(
        style: AeroMotionStyle.extraBouncy,
        osReduceMotion: true,
      );
      expect(osOff.enabled, isFalse);
      expect(osOff.scale(base), Duration.zero);
      expect(osOff.pressIntensity, 0);
    });

    test('spring selection falls back to critically damped', () {
      const bouncy = AeroMotionPolicy(style: AeroMotionStyle.bouncy);
      final bouncySpring = bouncy.spring();
      final noBounceSpring = bouncy.spring(noBounce: true);
      expect(bouncySpring.stiffness, AeroMotionStyle.bouncy.spring.stiffness);
      expect(
        bouncySpring.damping,
        closeTo(AeroMotionStyle.bouncy.spring.description.damping, 1e-9),
      );
      expect(
        noBounceSpring.damping,
        closeTo(_criticalDamping(AeroMotionStyle.bouncy.spring), 1e-6),
      );

      const disabled = AeroMotionPolicy(
        style: AeroMotionStyle.extraBouncy,
        osReduceMotion: true,
      );
      expect(
        disabled.spring().damping,
        closeTo(_criticalDamping(AeroMotionStyle.extraBouncy.spring), 1e-6),
      );
      expect(
        disabled.spring(noBounce: true).damping,
        disabled.spring().damping,
      );
    });
  });

  group('Resolved context policy', () {
    testWidgets('contexts without provider default to bouncy and animated', (
      tester,
    ) async {
      late AeroMotionPolicy policy;
      late Duration scaled;
      late bool enabled;
      await tester.pumpWidget(
        _wrap(
          _PolicyProbe(
            onBuilt: (p, s, e) {
              policy = p;
              scaled = s;
              enabled = e;
            },
          ),
        ),
      );
      expect(policy.style, AeroMotionStyle.bouncy);
      expect(policy.enabled, isTrue);
      expect(policy.hapticsEnabled, isTrue);
      expect(scaled, const Duration(milliseconds: 200));
      expect(enabled, isTrue);
    });

    testWidgets(
      'provider profile scales AppMotion durations and reads toggles',
      (tester) async {
        final provider = await _makeProvider(
          prefs: const {'motion_style': 'subtle', 'enable_haptics': false},
        );
        addTearDown(provider.dispose);
        late AeroMotionPolicy policy;
        late Duration scaled;
        late bool enabled;
        await tester.pumpWidget(
          _wrap(
            _PolicyProbe(
              onBuilt: (p, s, e) {
                policy = p;
                scaled = s;
                enabled = e;
              },
            ),
            provider: provider,
          ),
        );
        expect(policy.style, AeroMotionStyle.subtle);
        expect(policy.enabled, isTrue);
        expect(policy.hapticsEnabled, isFalse);
        expect(scaled, const Duration(microseconds: 164000));
        expect(enabled, isTrue);

        await provider.setMotionStyle(AeroMotionStyle.extraBouncy);
        await tester.pump();
        expect(policy.style, AeroMotionStyle.extraBouncy);
        expect(scaled, const Duration(microseconds: 224000));

        await provider.setEnableAnimations(false);
        await tester.pump();
        expect(scaled, Duration.zero);
        expect(enabled, isFalse);

        await provider.setEnableAnimations(true);
        await provider.setMotionStyle(AeroMotionStyle.reduced);
        await tester.pump();
        expect(scaled, Duration.zero);
        expect(enabled, isFalse);
      },
    );

    testWidgets('OS reduce motion wins over active profile and app toggle', (
      tester,
    ) async {
      final provider = await _makeProvider(
        prefs: const {'motion_style': 'extra_bouncy'},
      );
      addTearDown(provider.dispose);
      late AeroMotionPolicy policy;
      late Duration scaled;
      late bool enabled;
      await tester.pumpWidget(
        ChangeNotifierProvider<PlatformSettingsProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(800, 600),
                disableAnimations: true,
              ),
              child: _PolicyProbe(
                onBuilt: (p, s, e) {
                  policy = p;
                  scaled = s;
                  enabled = e;
                },
              ),
            ),
          ),
        ),
      );
      expect(policy.style, AeroMotionStyle.extraBouncy);
      expect(policy.osReduceMotion, isTrue);
      expect(policy.enabled, isFalse);
      expect(scaled, Duration.zero);
      expect(enabled, isFalse);
    });

    testWidgets('readAppMotionDuration scales without listening', (
      tester,
    ) async {
      final provider = await _makeProvider(
        prefs: const {'motion_style': 'extra_bouncy'},
      );
      addTearDown(provider.dispose);
      late Duration duration;
      await tester.pumpWidget(
        ChangeNotifierProvider<PlatformSettingsProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: Builder(
              builder: (context) {
                duration = readAppMotionDuration(context, AppMotion.medium);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(AppMotion.fast, const Duration(milliseconds: 90));
      expect(AppMotion.short, const Duration(milliseconds: 120));
      expect(AppMotion.medium, const Duration(milliseconds: 190));
      expect(AppMotion.long, const Duration(milliseconds: 260));
      expect(duration, const Duration(microseconds: 212800));
    });
  });

  group('Settings persistence', () {
    test('defaults to bouncy motion, haptics on', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = SettingsService();
      await service.init();
      expect(service.motionStyle, AeroMotionStyle.bouncy);
      expect(service.enableHaptics, isTrue);
      expect(service.enableAnimations, isTrue);
    });

    test('loads persisted motion and haptics preferences', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'motion_style': 'extra_bouncy',
        'enable_haptics': false,
      });
      final service = SettingsService();
      await service.init();
      expect(service.motionStyle, AeroMotionStyle.extraBouncy);
      expect(service.enableHaptics, isFalse);
    });

    test('unknown stored style falls back to bouncy', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'motion_style': 'wobbly',
      });
      final service = SettingsService();
      await service.init();
      expect(service.motionStyle, AeroMotionStyle.bouncy);
    });

    test('writes and reloads motion style and haptics', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = SettingsService();
      await service.init();
      await service.setMotionStyle(AeroMotionStyle.reduced);
      await service.setEnableHaptics(false);

      expect(service.motionStyle, AeroMotionStyle.reduced);
      expect(service.enableHaptics, isFalse);
      expect(service.prefs!.getString('motion_style'), 'reduced');
      expect(service.prefs!.getBool('enable_haptics'), false);

      final reloaded = SettingsService();
      await reloaded.init();
      expect(reloaded.motionStyle, AeroMotionStyle.reduced);
      expect(reloaded.enableHaptics, isFalse);
    });

    test('provider updates optimistically and persists to storage', () async {
      final provider = await _makeProvider();
      addTearDown(provider.dispose);
      final settingsService = provider.settings;
      expect(settingsService.motionStyle, AeroMotionStyle.bouncy);

      final future = provider.setMotionStyle(AeroMotionStyle.extraBouncy);
      // Optimistic value is visible synchronously before persistence completes.
      expect(provider.motionStyle, AeroMotionStyle.extraBouncy);
      await future;
      expect(provider.motionStyle, AeroMotionStyle.extraBouncy);

      final stored = SettingsService();
      await stored.init();
      expect(stored.motionStyle, AeroMotionStyle.extraBouncy);

      final hapticsFuture = provider.setEnableHaptics(false);
      expect(provider.enableHaptics, isFalse);
      await hapticsFuture;
      final storedAgain = SettingsService();
      await storedAgain.init();
      expect(storedAgain.enableHaptics, isFalse);
    });

    test('provider rolls back field when persistence fails', () async {
      final failing = _FailingSettingsService();
      final provider = await _makeProvider(service: failing);
      addTearDown(provider.dispose);
      expect(provider.motionStyle, AeroMotionStyle.bouncy);
      expect(provider.enableHaptics, isTrue);

      final motionFuture = provider.setMotionStyle(AeroMotionStyle.extraBouncy);
      expect(provider.motionStyle, AeroMotionStyle.extraBouncy);
      await expectLater(motionFuture, throwsA(isA<StateError>()));
      expect(provider.motionStyle, AeroMotionStyle.bouncy);
      expect(provider.lastSettingsError, contains('disk full'));

      final hapticsFuture = provider.setEnableHaptics(false);
      expect(provider.enableHaptics, isFalse);
      await expectLater(hapticsFuture, throwsA(isA<StateError>()));
      expect(provider.enableHaptics, isTrue);
    });
  });

  group('AeroHaptics', () {
    testWidgets('fires platform haptic and honors enableHaptics', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      final provider = await _makeProvider();
      addTearDown(provider.dispose);
      late BuildContext context;
      await tester.pumpWidget(
        ChangeNotifierProvider<PlatformSettingsProvider>.value(
          value: provider,
          child: MaterialApp(
            home: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      AeroHaptics.selection(context);
      expect(calls.map((c) => c.arguments).toList(), [
        'HapticFeedbackType.selectionClick',
      ]);

      calls.clear();
      await provider.setEnableHaptics(false);
      AeroHaptics.tap(context);
      AeroHaptics.success(context);
      expect(calls, isEmpty);

      // Haptics are not suppressed by the reduced-motion profile.
      await provider.setEnableHaptics(true);
      await provider.setMotionStyle(AeroMotionStyle.reduced);
      calls.clear();
      AeroHaptics.tap(context);
      expect(calls.map((c) => c.arguments).toList(), [
        'HapticFeedbackType.lightImpact',
      ]);

      // Desktop/web never emit haptics.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      calls.clear();
      AeroHaptics.tap(context);
      expect(calls, isEmpty);
    });

    testWidgets('defaults to enabled without a settings provider', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      AeroHaptics.selection(context);
      expect(calls, hasLength(1));
    });
  });

  group('Motion primitives', () {
    testWidgets('AeroSpringBuilder applies policy changes mid-flight', (
      tester,
    ) async {
      final provider = await _makeProvider(
        prefs: const {'motion_style': 'bouncy'},
      );
      addTearDown(provider.dispose);
      var value = 0.0;
      var latest = 0.0;
      late StateSetter update;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return AeroSpringBuilder(
                value: value,
                initialValue: 0.0,
                builder: (context, animated, _) {
                  latest = animated;
                  return SizedBox(width: 20, height: 20 + animated);
                },
              );
            },
          ),
          provider: provider,
        ),
      );
      expect(latest, 0.0);
      expect(tester.binding.transientCallbackCount, 0);

      update(() => value = 1.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expect(latest, inExclusiveRange(0, 1.2));
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      // Switching to reduced motion snaps any running spring to its target.
      await provider.setMotionStyle(AeroMotionStyle.reduced);
      await tester.pump();
      expect(latest, 1.0);
      expect(tester.binding.transientCallbackCount, 0);

      // Updates under reduced motion jump directly.
      update(() => value = 0.0);
      await tester.pump();
      expect(latest, 0.0);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('SpringScale follows profile intensity and settles', (
      tester,
    ) async {
      Widget scaleApp(
        PlatformSettingsProvider? provider, {
        required bool pressed,
      }) => _wrap(
        SpringScale(
          pressed: pressed,
          child: const SizedBox(width: 80, height: 40),
        ),
        provider: provider,
      );

      await tester.pumpWidget(scaleApp(null, pressed: false));
      expect(_scaleOf(tester, SpringScale), closeTo(1.0, 1e-6));
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(scaleApp(null, pressed: true));
      await tester.pump(const Duration(milliseconds: 30));
      expect(_scaleOf(tester, SpringScale), lessThan(1.0));
      await tester.pumpAndSettle();
      expect(_scaleOf(tester, SpringScale), closeTo(0.96, 1e-4));
      expect(tester.binding.transientCallbackCount, 0);

      final subtleProvider = await _makeProvider(
        prefs: const {'motion_style': 'subtle'},
      );
      addTearDown(subtleProvider.dispose);
      await tester.pumpWidget(scaleApp(subtleProvider, pressed: true));
      await tester.pumpAndSettle();
      final subtleScale = _scaleOf(tester, SpringScale);
      expect(subtleScale, closeTo(1 - 0.04 * 0.6, 1e-4));

      final extraProvider = await _makeProvider(
        prefs: const {'motion_style': 'extra_bouncy'},
      );
      addTearDown(extraProvider.dispose);
      await tester.pumpWidget(scaleApp(extraProvider, pressed: true));
      await tester.pumpAndSettle();
      final extraScale = _scaleOf(tester, SpringScale);
      expect(extraScale, lessThan(subtleScale));
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets(
      'SpringScale removes feedback under reduced and disabled motion',
      (tester) async {
        final reducedProvider = await _makeProvider(
          prefs: const {'motion_style': 'reduced'},
        );
        addTearDown(reducedProvider.dispose);

        await tester.pumpWidget(
          _wrap(
            const SpringScale(
              pressed: true,
              child: SizedBox(width: 80, height: 40),
            ),
            provider: reducedProvider,
          ),
        );
        expect(_scaleOf(tester, SpringScale), 1.0);
        expect(tester.binding.transientCallbackCount, 0);

        final disabledProvider = await _makeProvider(
          prefs: const {'motion_style': 'disabled'},
        );
        addTearDown(disabledProvider.dispose);
        await tester.pumpWidget(
          _wrap(
            const SpringScale(
              pressed: true,
              child: SizedBox(width: 80, height: 40),
            ),
            provider: disabledProvider,
          ),
        );
        expect(_scaleOf(tester, SpringScale), 1.0);
        expect(tester.binding.transientCallbackCount, 0);

        // OS reduce motion has the same effect without any provider.
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(800, 600),
                disableAnimations: true,
              ),
              child: const Scaffold(
                body: Center(
                  child: SpringScale(
                    pressed: true,
                    child: SizedBox(width: 80, height: 40),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(_scaleOf(tester, SpringScale), 1.0);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets('SpringPress fires one haptic and one tap', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      var taps = 0;
      await tester.pumpWidget(
        _wrap(
          SpringPress(
            onTap: () => taps++,
            pressedScale: 0.96,
            child: const SizedBox(width: 100, height: 44),
          ),
        ),
      );
      await tester.tap(find.byType(SpringPress));
      expect(calls, hasLength(1));
      expect(taps, 1);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets(
      'AeroMotionSwitcher uses scaled durations and plain child when off',
      (tester) async {
        const switcher = AeroMotionSwitcher(child: Text('Status'));
        await tester.pumpWidget(_wrap(switcher));
        var animated = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher),
        );
        expect(animated.duration, AppMotion.medium);

        final subtleProvider = await _makeProvider(
          prefs: const {'motion_style': 'subtle'},
        );
        addTearDown(subtleProvider.dispose);
        await tester.pumpWidget(_wrap(switcher, provider: subtleProvider));
        animated = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher),
        );
        expect(animated.duration, const Duration(microseconds: 155800));

        final reducedProvider = await _makeProvider(
          prefs: const {'motion_style': 'reduced'},
        );
        addTearDown(reducedProvider.dispose);
        await tester.pumpWidget(_wrap(switcher, provider: reducedProvider));
        expect(find.byType(AnimatedSwitcher), findsNothing);
        expect(find.text('Status'), findsOneWidget);
      },
    );

    testWidgets('MotionReveal settles and stops; reduced motion jumps to end', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const MotionReveal(child: Text('Revealed'))),
      );
      expect(
        find.descendant(
          of: find.byType(MotionReveal),
          matching: find.byType(Opacity),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MotionReveal),
          matching: find.byType(Transform),
        ),
        findsOneWidget,
      );
      final originalChild = tester.element(find.text('Revealed'));
      await tester.pumpAndSettle();
      expect(tester.element(find.text('Revealed')), same(originalChild));
      void expectAtRest() {
        final reveal = find.byType(MotionReveal);
        final opacity = tester.widget<Opacity>(
          find.descendant(of: reveal, matching: find.byType(Opacity)),
        );
        final transform = tester.widget<Transform>(
          find.descendant(of: reveal, matching: find.byType(Transform)),
        );
        expect(opacity.opacity, 1);
        expect(transform.transform.isIdentity(), isTrue);
      }

      expectAtRest();
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 600),
              disableAnimations: true,
            ),
            child: const Scaffold(body: MotionReveal(child: Text('Instant'))),
          ),
        ),
      );
      expectAtRest();
      expect(tester.binding.transientCallbackCount, 0);

      final reducedProvider = await _makeProvider(
        prefs: const {'motion_style': 'reduced'},
      );
      addTearDown(reducedProvider.dispose);
      await tester.pumpWidget(
        _wrap(
          const MotionReveal(child: Text('Instant')),
          provider: reducedProvider,
        ),
      );
      expectAtRest();
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('stagger delays are bounded', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const MotionStaggerScope(
            step: Duration(milliseconds: 40),
            initialDelay: Duration(milliseconds: 10),
            child: MotionStaggerItem(
              index: 25,
              child: SizedBox(width: 20, height: 20),
            ),
          ),
        ),
      );
      final reveal = tester.widget<MotionReveal>(find.byType(MotionReveal));
      expect(reveal.delay, const Duration(milliseconds: 330));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('MotionNumber starts at current value and animates updates', (
      tester,
    ) async {
      var value = 42.0;
      late StateSetter update;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return MotionNumber(
                value: value,
                formatter: (v) => v.round().toString(),
              );
            },
          ),
        ),
      );
      // Mounts at the current value without counting up from zero or ticking.
      expect(find.text('42'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);

      update(() => value = 100);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => int.tryParse(t.data ?? ''))
          .whereType<int>()
          .toList();
      expect(texts, isNotEmpty);
      expect(texts.first, inExclusiveRange(42, 100));
      await tester.pumpAndSettle();
      expect(find.text('100'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);

      final reducedProvider = await _makeProvider(
        prefs: const {'motion_style': 'reduced'},
      );
      addTearDown(reducedProvider.dispose);
      value = 42;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return MotionNumber(
                value: value,
                formatter: (v) => v.round().toString(),
              );
            },
          ),
          provider: reducedProvider,
        ),
      );
      expect(find.text('42'), findsOneWidget);
      update(() => value = 100);
      await tester.pump();
      expect(find.text('100'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets(
      'AeroSegmentedControl switches tabs with spring and RTL aware pill',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final calls = _recordHaptics();
        var isAudio = false;

        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setter) {
                return SizedBox(
                  width: 260,
                  child: AeroSegmentedControl(
                    isAudio: isAudio,
                    onChanged: (value) => setter(() => isAudio = value),
                  ),
                );
              },
            ),
          ),
        );
        FractionalTranslation indicator() =>
            tester.widget<FractionalTranslation>(
              find.descendant(
                of: find.byType(AeroSpringBuilder),
                matching: find.byType(FractionalTranslation),
              ),
            );
        expect(indicator().translation, Offset.zero);

        await tester.tap(find.text('Audio'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(calls, hasLength(1));
        expect(indicator().translation.dx, inExclusiveRange(0, 1.1));
        await tester.pumpAndSettle();
        expect(indicator().translation.dx, closeTo(1.0, 1e-6));
        expect(tester.binding.transientCallbackCount, 0);

        // Rapid reversals preserve momentum and settle without lingering tickers.
        await tester.tap(find.text('Video'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.tap(find.text('Audio'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pumpAndSettle();
        expect(indicator().translation.dx, closeTo(1.0, 1e-6));
        expect(calls, hasLength(3));
        expect(tester.binding.transientCallbackCount, 0);

        // Right-to-left flips the slide direction while keeping the selection.
        await tester.pumpWidget(
          _wrap(
            Directionality(
              textDirection: TextDirection.rtl,
              child: StatefulBuilder(
                builder: (context, setter) {
                  return SizedBox(
                    width: 260,
                    child: AeroSegmentedControl(
                      isAudio: isAudio,
                      onChanged: (value) => setter(() => isAudio = value),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(indicator().translation.dx, closeTo(-1.0, 1e-6));

        await tester.tap(find.text('Video'));
        await tester.pumpAndSettle();
        expect(indicator().translation.dx, closeTo(0.0, 1e-6));
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  });

  group('CompletionPop', () {
    testWidgets('pops once on real completion without replaying', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      var completed = false;
      var tick = 0;
      late StateSetter update;

      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return CompletionPop(
                completed: completed,
                child: SizedBox(width: 100 + tick * 0.0, height: 60),
              );
            },
          ),
        ),
      );
      double scale() => _scaleOf(tester, CompletionPop);
      expect(scale(), 1.0);
      expect(calls, isEmpty);
      expect(tester.binding.transientCallbackCount, 0);

      update(() => completed = true);
      await tester.pump();
      expect(calls, hasLength(1));
      expect(calls.single.arguments, 'HapticFeedbackType.mediumImpact');
      expect(scale(), closeTo(0.94, 1e-6));
      await tester.pump(const Duration(milliseconds: 24));
      expect(scale(), inExclusiveRange(0.94, 1.0));
      await tester.pumpAndSettle();
      expect(scale(), 1.0);
      expect(calls, hasLength(1));
      expect(tester.binding.transientCallbackCount, 0);

      // Unrelated rebuilds with completed still true must not replay.
      update(() => tick++);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expect(scale(), 1.0);
      expect(calls, hasLength(1));
      expect(tester.binding.transientCallbackCount, 0);

      // Reset to incomplete, then complete again: one new pop.
      update(() => completed = false);
      await tester.pump();
      expect(scale(), 1.0);
      expect(calls, hasLength(1));
      update(() => completed = true);
      await tester.pump();
      expect(calls, hasLength(2));
      expect(scale(), closeTo(0.94, 1e-6));
      await tester.pumpAndSettle();
      expect(scale(), 1.0);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('never overshoots past 1.0 while settling', (tester) async {
      var completed = false;
      late StateSetter update;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return CompletionPop(
                completed: completed,
                child: const SizedBox(width: 100, height: 60),
              );
            },
          ),
        ),
      );
      update(() => completed = true);
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_scaleOf(tester, CompletionPop), lessThanOrEqualTo(1.0 + 1e-6));
      }
      await tester.pumpAndSettle();
      expect(_scaleOf(tester, CompletionPop), 1.0);
    });

    testWidgets('playOnMount pops once for already completed children', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      await tester.pumpWidget(
        _wrap(
          const CompletionPop(
            completed: true,
            playOnMount: true,
            child: SizedBox(width: 100, height: 60),
          ),
        ),
      );
      expect(calls, hasLength(1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_scaleOf(tester, CompletionPop), lessThan(1.0));
      await tester.pumpAndSettle();
      expect(_scaleOf(tester, CompletionPop), 1.0);
      expect(calls, hasLength(1));
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('policy change to reduced snaps an active pop immediately', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      final provider = await _makeProvider(
        prefs: const {'motion_style': 'bouncy'},
      );
      addTearDown(provider.dispose);
      var completed = false;
      late StateSetter update;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return CompletionPop(
                completed: completed,
                child: const SizedBox(width: 100, height: 60),
              );
            },
          ),
          provider: provider,
        ),
      );
      update(() => completed = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_scaleOf(tester, CompletionPop), lessThan(1.0));
      expect(calls, hasLength(1));

      await provider.setMotionStyle(AeroMotionStyle.reduced);
      await tester.pump();
      expect(_scaleOf(tester, CompletionPop), 1.0);
      expect(tester.binding.transientCallbackCount, 0);
      expect(calls, hasLength(1));
    });

    testWidgets('reduced motion keeps haptic but snaps scale with no ticker', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _recordHaptics();
      final provider = await _makeProvider(
        prefs: const {'motion_style': 'reduced'},
      );
      addTearDown(provider.dispose);
      var completed = false;
      late StateSetter update;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return CompletionPop(
                completed: completed,
                child: const SizedBox(width: 100, height: 60),
              );
            },
          ),
          provider: provider,
        ),
      );
      update(() => completed = true);
      await tester.pump();
      expect(calls, hasLength(1));
      expect(_scaleOf(tester, CompletionPop), 1.0);
      await tester.pump(const Duration(milliseconds: 24));
      expect(_scaleOf(tester, CompletionPop), 1.0);
      expect(tester.binding.transientCallbackCount, 0);
    });

    test('recent factory only requests mount pop for fresh completions', () {
      DownloadItem item({required DownloadStatus status, DateTime? date}) =>
          DownloadItem(
            id: '1',
            title: 'Video',
            url: 'https://youtu.be/abcdefghijk',
            outputPath: '',
            status: status,
            completedDate: date,
          );

      CompletionPop pop(DownloadItem item) =>
          CompletionPop.recent(item, child: const SizedBox());

      final fresh = pop(
        item(status: DownloadStatus.completed, date: DateTime.now()),
      );
      expect(fresh.completed, isTrue);
      expect(fresh.playOnMount, isTrue);

      final old = pop(
        item(
          status: DownloadStatus.completed,
          date: DateTime.now().subtract(const Duration(seconds: 30)),
        ),
      );
      expect(old.completed, isTrue);
      expect(old.playOnMount, isFalse);

      final incomplete = pop(
        item(status: DownloadStatus.downloadingVideo, date: DateTime.now()),
      );
      expect(incomplete.completed, isFalse);
      expect(incomplete.playOnMount, isFalse);
    });
  });
}

double _criticalDamping(AeroSpringSpec spec) {
  return 2 * math.sqrt(spec.mass * spec.stiffness);
}
