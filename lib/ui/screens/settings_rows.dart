part of 'settings_screen.dart';

/// Lightweight metadata descriptor for a single setting row.
/// [matches] filters on title, description, and keywords before [builder] runs.
class _SettingItemSpec {
  final String id;
  final String title;
  final String? description;
  final List<String> keywords;
  final WidgetBuilder builder;

  const _SettingItemSpec({
    required this.id,
    required this.title,
    this.description,
    this.keywords = const [],
    required this.builder,
  });

  bool matches(String query) {
    if (query.isEmpty) return true;
    final q = query.toLowerCase();
    if (title.toLowerCase().contains(q)) return true;
    if (description != null && description!.toLowerCase().contains(q)) {
      return true;
    }
    for (final kw in keywords) {
      if (kw.toLowerCase().contains(q)) return true;
    }
    return false;
  }
}

class _SettingsSearchField extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const _SettingsSearchField({
    required this.controller,
    required this.onChanged,
    required this.onClear,
  });

  @override
  State<_SettingsSearchField> createState() => _SettingsSearchFieldState();
}

class _SettingsSearchFieldState extends State<_SettingsSearchField> {
  final FocusNode _focusNode = FocusNode();
  bool _isFocused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    if (mounted && _isFocused != _focusNode.hasFocus) {
      setState(() => _isFocused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;

    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: colors.surface1,
        borderRadius: BorderRadius.circular(14),
        border: _isFocused
            ? Border.all(
                color: colors.primary.withValues(alpha: 0.45),
                width: 1.0,
              )
            : null,
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 14, right: 10),
            child: Icon(
              Symbols.search_rounded,
              size: 18,
              color: _isFocused ? colors.primary : colors.onSurfaceFaint,
            ),
          ),
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.search,
              onChanged: widget.onChanged,
              style: AeroText.body.copyWith(
                fontSize: 14.5,
                color: colors.onSurface,
              ),
              cursorColor: colors.primary,
              decoration: InputDecoration(
                filled: false,
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                hintText: 'Search settings',
                hintStyle: AeroText.body.copyWith(
                  fontSize: 14.5,
                  color: colors.onSurfaceFaint,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: widget.controller,
            builder: (context, value, _) {
              if (value.text.isEmpty) return const SizedBox(width: 8);
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Tooltip(
                  message: 'Clear search',
                  child: InkWell(
                    onTap: widget.onClear,
                    borderRadius: AeroRadius.fullBorderRadius,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        Symbols.close_rounded,
                        size: 17,
                        color: colors.onSurfaceMuted,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// The surrounding sliver already isolates each section in a repaint boundary.
class _SettingsSectionGroup extends StatelessWidget {
  const _SettingsSectionGroup({
    super.key,
    required this.title,
    required this.icon,
    required this.items,
    required this.collapsible,
    this.footer,
  });

  final String title;
  final IconData icon;
  final List<_SettingItemSpec> items;
  final bool collapsible;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
    );
    final rows = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final item in items) ...[
          if (item != items.first || collapsible)
            Divider(
              height: 1,
              thickness: 0.7,
              indent: SettingsRow.dividerIndent(PlatformUtils.isMobile),
              endIndent: 16,
              color: colors.outline,
            ),
          Builder(
            key: ValueKey('setting_row_${item.id}'),
            builder: item.builder,
          ),
        ],
        if (footer != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: footer,
          ),
      ],
    );
    final duration = appMotionDuration(context, AppMotion.medium);
    return Padding(
      padding: EdgeInsets.only(top: collapsible ? 10 : 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!collapsible)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                title,
                style: AeroText.titleSm.copyWith(color: colors.onSurface),
              ),
            ),
          Material(
            color: colors.surface1,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            animationDuration: Duration.zero,
            child: collapsible
                ? ExpansionTile(
                    key: PageStorageKey(title),
                    shape: shape,
                    collapsedShape: shape,
                    tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                    expansionAnimationStyle: AnimationStyle(
                      duration: duration,
                      reverseDuration: duration,
                      curve: AppMotion.emphasized,
                    ),
                    leading: Icon(icon, size: 21),
                    collapsedIconColor: colors.onSurfaceMuted,
                    iconColor: colors.primary,
                    title: Text(
                      title,
                      style: AeroText.body.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    children: [rows],
                  )
                : rows,
          ),
        ],
      ),
    );
  }
}

/// Reusable switch row subscribing only to its own boolean setting.
class _SettingsSwitchRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final bool Function(PlatformSettingsProvider p) selector;
  final Future<void> Function(PlatformSettingsProvider p, bool value) onChanged;

  const _SettingsSwitchRow({
    required this.title,
    this.subtitle,
    required this.icon,
    required this.selector,
    required this.onChanged,
  });

  Future<void> _handleChange(BuildContext context, bool next) async {
    final provider = context.read<PlatformSettingsProvider>();
    try {
      await onChanged(provider, next);
    } catch (_) {
      if (context.mounted) {
        AeroSnack.error(context, message: 'Could not save "$title". Reverted.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = context.select<PlatformSettingsProvider, bool>(selector);
    return SettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      trailing: AeroToggle(
        value: value,
        onChanged: (v) => _handleChange(context, v),
      ),
      onTap: () => _handleChange(context, !value),
    );
  }
}

/// Motion profile selector row + bottom sheet / dialog.
class _MotionStyleRow extends StatelessWidget {
  const _MotionStyleRow();

  IconData _iconFor(AeroMotionStyle style) {
    switch (style) {
      case AeroMotionStyle.subtle:
        return Symbols.blur_on_rounded;
      case AeroMotionStyle.bouncy:
        return Symbols.auto_awesome_rounded;
      case AeroMotionStyle.extraBouncy:
        return Symbols.celebration_rounded;
      case AeroMotionStyle.reduced:
        return Symbols.motion_photos_off_rounded;
      case AeroMotionStyle.disabled:
        return Symbols.do_not_disturb_on_rounded;
    }
  }

  void _openSheet(BuildContext context) {
    final provider = context.read<PlatformSettingsProvider>();
    showAeroSheet(
      context: context,
      titleText: 'Motion style',
      builder: (sheetContext) {
        final colors = sheetContext.aero;
        final selected = sheetContext
            .select<PlatformSettingsProvider, AeroMotionStyle>(
              (p) => p.motionStyle,
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: AeroMotionStyle.values.map((style) {
            final isSelected = selected == style;
            return SettingsRow(
              title: style.label,
              subtitle: style.description,
              icon: _iconFor(style),
              iconColor: isSelected ? colors.primary : null,
              trailing: isSelected
                  ? Icon(Symbols.check_rounded, color: colors.primary, size: 20)
                  : null,
              onTap: () async {
                AeroHaptics.selection(sheetContext);
                Navigator.pop(sheetContext);
                try {
                  await provider.setMotionStyle(style);
                } catch (_) {
                  if (context.mounted) {
                    AeroSnack.error(
                      context,
                      message: 'Could not save "Motion style". Reverted.',
                    );
                  }
                }
              },
            );
          }).toList(),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = context.select<PlatformSettingsProvider, AeroMotionStyle>(
      (p) => p.motionStyle,
    );
    return SettingsRow(
      title: 'Motion style',
      icon: Symbols.tune_rounded,
      trailing: SettingsValue(style.label),
      onTap: () => _openSheet(context),
    );
  }
}

/// Unified YouTube account status & sign-in row.
class _YouTubeAccountRow extends StatelessWidget {
  const _YouTubeAccountRow();

  @override
  Widget build(BuildContext context) {
    final state = context
        .select<
          PlatformSettingsProvider,
          ({bool isSignedIn, bool cookiesReady, bool enableCookies})
        >(
          (p) => (
            isSignedIn: p.isYouTubeLoggedIn,
            cookiesReady: p.isCookieActive,
            enableCookies: p.enableCookies,
          ),
        );

    final colors = context.aero;
    final active = state.isSignedIn || state.cookiesReady;
    final statusLabel = state.isSignedIn
        ? 'Signed in'
        : state.cookiesReady
        ? 'Cookies'
        : 'Guest';
    final String? subtitle = state.isSignedIn && !state.enableCookies
        ? 'Cookies are off'
        : state.cookiesReady && !state.isSignedIn
        ? 'Cookie source ready'
        : null;

    return SettingsRow(
      title: 'YouTube account',
      subtitle: subtitle,
      icon: Symbols.person_rounded,
      iconColor: active ? colors.success : null,
      trailing: SettingsStatusDot(
        label: statusLabel,
        color: active ? colors.success : colors.onSurfaceMuted,
        showChevron: true,
      ),
      onTap: () async {
        final result = await Navigator.pushNamed(context, '/youtube_login');
        if (result == true && context.mounted) {
          await context
              .read<PlatformSettingsProvider>()
              .onYouTubeLoginComplete();
        }
      },
    );
  }
}

class _BrowserCookiesRow extends StatelessWidget {
  final _SettingsScreenState host;
  const _BrowserCookiesRow({required this.host});

  @override
  Widget build(BuildContext context) {
    final browser = context.select<PlatformSettingsProvider, String?>(
      (p) => p.settings.cookieBrowser,
    );
    return SettingsRow(
      title: 'Browser cookies',
      icon: Symbols.cookie_rounded,
      trailing: SettingsValue(host._getBrowserLabel(browser)),
      onTap: () => host._showBrowserSheet(
        context,
        context.read<PlatformSettingsProvider>(),
      ),
    );
  }
}

class _ImportCookiesRow extends StatelessWidget {
  const _ImportCookiesRow();

  @override
  Widget build(BuildContext context) {
    final fileName = context.select<PlatformSettingsProvider, String?>(
      (p) => p.cookieFileName,
    );
    return SettingsRow(
      title: 'Import cookies.txt',
      subtitle: fileName ?? 'No file selected',
      icon: Symbols.upload_file_rounded,
      onTap: () async {
        final result = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: ['txt'],
        );
        if (result?.path != null && context.mounted) {
          await context.read<PlatformSettingsProvider>().setCookiePath(
            result!.path,
          );
        }
      },
    );
  }
}

class _DownloadLocationRow extends StatelessWidget {
  const _DownloadLocationRow();

  String _formatPath(String? path) {
    if (path == null || path.isEmpty) return 'Default folder';
    const androidPrefix = '/storage/emulated/0/';
    if (path.startsWith(androidPrefix)) {
      return path.substring(androidPrefix.length);
    }
    return path;
  }

  @override
  Widget build(BuildContext context) {
    final outputPath = context.select<PlatformSettingsProvider, String?>(
      (p) => p.outputPath,
    );
    return SettingsRow(
      title: 'Download folder',
      subtitle: _formatPath(outputPath),
      icon: Symbols.folder_rounded,
      onTap: () async {
        // ignore: deprecated_member_use
        final result = await FilePicker.getDirectoryPath();
        if (result == null || !context.mounted) return;
        final provider = context.read<PlatformSettingsProvider>();

        if (provider.isAndroid) {
          final validation = await AndroidStorageService()
              .validateCustomDirectory(result);
          if (!context.mounted) return;
          if (!validation.ok) {
            AeroSnack.warning(
              context,
              message: validation.reason ?? 'Folder not usable.',
            );
            return;
          }
        }

        await provider.setOutputPath(result);
        if (context.mounted) {
          AeroSnack.success(context, message: 'Download folder updated');
        }
      },
    );
  }
}

class _DefaultQualityRow extends StatelessWidget {
  final _SettingsScreenState host;
  const _DefaultQualityRow({required this.host});

  @override
  Widget build(BuildContext context) {
    final quality = context.select<PlatformSettingsProvider, String>(
      (p) => p.defaultQuality,
    );
    return SettingsRow(
      title: 'Default quality',
      icon: Symbols.high_quality_rounded,
      trailing: SettingsValue(quality),
      onTap: () => host._showQualitySheet(
        context,
        context.read<PlatformSettingsProvider>(),
      ),
    );
  }
}

class _DefaultSubtitleRow extends StatelessWidget {
  final _SettingsScreenState host;
  const _DefaultSubtitleRow({required this.host});

  @override
  Widget build(BuildContext context) {
    final code = context.select<PlatformSettingsProvider, String>(
      (p) => p.defaultSubtitleLanguage,
    );
    return SettingsRow(
      title: 'Default subtitles',
      icon: Symbols.subtitles_rounded,
      trailing: SettingsValue(host._shortSubtitleLanguageLabel(code)),
      onTap: () => host._showDefaultSubtitleLanguageSheet(
        context,
        context.read<PlatformSettingsProvider>(),
      ),
    );
  }
}

enum _ThemeOption {
  automatic('Auto', ThemeMode.system, AeroColors.light),
  light('Light', ThemeMode.light, AeroColors.light),
  dark('Dark', ThemeMode.dark, AeroColors.dark),
  amoled('AMOLED', ThemeMode.dark, AeroColors.amoled);

  const _ThemeOption(this.label, this.mode, this.palette);
  final String label;
  final ThemeMode mode;
  final AeroColors palette;

  static _ThemeOption fromSettings(PlatformSettingsProvider settings) =>
      switch (settings.themeMode) {
        ThemeMode.system => automatic,
        ThemeMode.light => light,
        ThemeMode.dark => settings.amoledDark ? amoled : dark,
      };
}

class _ThemePicker extends StatelessWidget {
  const _ThemePicker();

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final selected = context.select<PlatformSettingsProvider, _ThemeOption>(
      _ThemeOption.fromSettings,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 22),
        Text(
          'Theme',
          style: AeroText.titleSm.copyWith(color: colors.onSurface),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            for (final option in _ThemeOption.values) ...[
              if (option.index > 0) const SizedBox(width: 8),
              Expanded(
                child: _ThemePreview(
                  option: option,
                  selected: option == selected,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _ThemePreview extends StatelessWidget {
  const _ThemePreview({required this.option, required this.selected});
  final _ThemeOption option;
  final bool selected;

  Future<void> _select(BuildContext context) async {
    if (selected) return;
    AeroHaptics.selection(context);
    try {
      await context.read<PlatformSettingsProvider>().setThemeMode(
        option.mode,
        amoledDark: option == _ThemeOption.amoled,
      );
    } catch (_) {
      if (context.mounted) {
        AeroSnack.error(context, message: 'Could not save the theme.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Theme ${option.label}',
      excludeSemantics: true,
      onTap: () => _select(context),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _select(context),
          child: Column(
            children: [
              Container(
                width: double.infinity,
                height: 76,
                padding: EdgeInsets.all(selected ? 3 : 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: selected ? colors.primary : colors.outlineStrong,
                    width: selected ? 2 : 1,
                    strokeAlign: BorderSide.strokeAlignInside,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(painter: _PreviewPainter(option)),
                      if (selected)
                        PositionedDirectional(
                          top: 4,
                          end: 4,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.primary,
                            ),
                            child: Icon(
                              Symbols.check_rounded,
                              weight: 700,
                              size: 17,
                              color: colors.onPrimary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  option.label,
                  style: AeroText.label.copyWith(
                    fontSize: 13,
                    color: selected ? colors.primary : colors.onSurfaceMuted,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A tiny video landscape and playback track in each real palette. Auto
/// splits the same illustration between day and night.
class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.option);
  final _ThemeOption option;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final brush = Paint();
    void scene(AeroColors palette) {
      final day = palette == AeroColors.light;
      final black = palette == AeroColors.amoled;
      canvas.drawRect(Offset.zero & size, brush..color = palette.bg);
      final sky = Rect.fromLTWH(0, 0, w, h * .73);
      canvas.drawRect(
        sky,
        brush
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: day
                ? const [Color(0xFFB5C7FD), Color(0xFFFFE1BF)]
                : black
                ? const [Colors.black, Color(0xFF191626)]
                : const [Color(0xFF202648), Color(0xFF796DA9)],
          ).createShader(sky),
      );
      brush.shader = null;
      if (!day) {
        for (final point in const [
          Offset(.14, .17),
          Offset(.56, .12),
          Offset(.47, .29),
          Offset(.84, .21),
        ]) {
          canvas.drawCircle(
            Offset(w * point.dx, h * point.dy),
            .8,
            brush..color = Colors.white70,
          );
        }
      }
      canvas.drawCircle(
        Offset(w * .31, h * .26),
        h * .097,
        brush..color = day ? const Color(0xFFFFF5D3) : const Color(0xFFEEE8FF),
      );
      final ridge = Path()
        ..moveTo(0, h * .51)
        ..lineTo(w * .24, h * .36)
        ..lineTo(w * .42, h * .48)
        ..lineTo(w * .69, h * .27)
        ..lineTo(w, h * .49)
        ..lineTo(w, h * .73)
        ..lineTo(0, h * .73)
        ..close();
      canvas.drawPath(
        ridge,
        brush
          ..color = day
              ? const Color(0xFF9793CF)
              : black
              ? const Color(0xFF36314A)
              : const Color(0xFF494370),
      );
      final hill = Path()
        ..moveTo(0, h * .45)
        ..quadraticBezierTo(w * .35, h * .68, w * .62, h * .53)
        ..lineTo(w, h * .39)
        ..lineTo(w, h * .74)
        ..lineTo(0, h * .74)
        ..close();
      canvas.drawPath(
        hill,
        brush..color = day ? const Color(0xFF655DAB) : palette.surface1,
      );
      final y = h * .87;
      canvas.drawPath(
        Path()
          ..moveTo(6, y - 3)
          ..lineTo(11, y)
          ..lineTo(6, y + 3)
          ..close(),
        brush..color = palette.onSurface,
      );
      brush
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(16, y),
        Offset(w - 6, y),
        brush..color = palette.outlineStrong,
      );
      final thumb = Offset(16 + (w - 22) * .4, y);
      canvas.drawLine(Offset(16, y), thumb, brush..color = palette.primary);
      canvas.drawCircle(thumb, 2.2, brush);
    }

    scene(option.palette);
    if (option == _ThemeOption.automatic) {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(w / 2, 0, w, h));
      scene(AeroColors.dark);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_PreviewPainter oldDelegate) =>
      option != oldDelegate.option;
}

class _ToolStatusRow extends StatelessWidget {
  final _SettingsScreenState host;
  final bool isYtdlp;

  const _ToolStatusRow({required this.host, required this.isYtdlp});

  @override
  Widget build(BuildContext context) {
    final state = context.select<ToolUpdateProvider, ToolUpdateState>(
      (p) => isYtdlp ? p.ytdlpState : p.ffmpegState,
    );
    final version = context.select<PlatformSettingsProvider, String?>(
      (p) => isYtdlp ? p.ytdlpVersion : p.ffmpegVersion,
    );
    final toolProvider = context.read<ToolUpdateProvider>();
    final settingsProvider = context.read<PlatformSettingsProvider>();

    return host._buildToolRow(
      context,
      toolName: isYtdlp ? 'yt-dlp' : 'FFmpeg',
      icon: isYtdlp ? Symbols.terminal_rounded : Symbols.video_settings_rounded,
      state: state,
      version: version,
      onCheckUpdate: () => isYtdlp
          ? toolProvider.checkYtdlpForUpdate(force: true)
          : toolProvider.checkFfmpegForUpdate(force: true),
      onUpdate: state.hasUpdate
          ? () => isYtdlp
                ? toolProvider.updateYtdlp()
                : toolProvider.updateFfmpeg()
          : null,
      onCancel: state.isBusy
          ? () => isYtdlp
                ? toolProvider.cancelYtdlpUpdate()
                : toolProvider.cancelFfmpegUpdate()
          : null,
      onInstall: () =>
          isYtdlp ? toolProvider.installYtdlp() : toolProvider.installFfmpeg(),
      onAdvanced: () => host._showToolAdvancedSheet(
        context,
        settingsProvider,
        toolProvider,
        isYtdlp ? 'yt-dlp' : 'FFmpeg',
      ),
    );
  }
}

class _BatteryOptimizationRow extends StatelessWidget {
  final _SettingsScreenState host;
  const _BatteryOptimizationRow({required this.host});

  @override
  Widget build(BuildContext context) {
    final state = context
        .select<PlatformSettingsProvider, ({bool isExempt, bool isChecking})>(
          (p) => (
            isExempt: p.isBatteryOptimizationIgnored,
            isChecking: p.isCheckingBatteryOptimization,
          ),
        );

    final colors = context.aero;
    return SettingsRow(
      title: 'Unrestricted battery',
      subtitle: state.isExempt ? null : 'Downloads may pause when locked',
      icon: state.isExempt
          ? Symbols.battery_charging_full_rounded
          : Symbols.battery_alert_rounded,
      iconColor: state.isExempt ? colors.success : colors.warning,
      trailing: state.isChecking
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : SettingsStatusDot(
              label: state.isExempt ? 'Allowed' : 'Restricted',
              color: state.isExempt ? colors.success : colors.warning,
              showChevron: !state.isExempt,
            ),
      onTap: state.isChecking
          ? null
          : () async {
              final provider = context.read<PlatformSettingsProvider>();
              final granted = await provider
                  .requestBatteryOptimizationExemption();
              if (!context.mounted) return;
              if (granted) {
                AeroSnack.success(
                  context,
                  message: 'Unrestricted battery allowed',
                );
              } else {
                host._showBatteryHelpDialog(provider);
              }
            },
    );
  }
}

class _OemAutostartRow extends StatelessWidget {
  const _OemAutostartRow();

  @override
  Widget build(BuildContext context) {
    final manufacturer = context.select<PlatformSettingsProvider, String?>(
      (p) => p.deviceManufacturer,
    );
    final colors = context.aero;
    return SettingsRow(
      title: '${manufacturer ?? "OEM"} Autostart',
      icon: Symbols.power_settings_new_rounded,
      trailing: Icon(
        Symbols.open_in_new_rounded,
        size: 18,
        color: colors.onSurfaceFaint,
      ),
      onTap: () =>
          context.read<PlatformSettingsProvider>().openOemAutostartSettings(),
    );
  }
}

class _AppUpdateCheckRow extends StatelessWidget {
  const _AppUpdateCheckRow();

  @override
  Widget build(BuildContext context) {
    final state = context
        .select<
          UpdateProvider,
          ({bool hasUpdate, bool isChecking, String? version})
        >(
          (p) => (
            hasUpdate: p.hasUpdate,
            isChecking: p.isChecking,
            version: p.updateInfo?.version,
          ),
        );
    final colors = context.aero;
    return SettingsRow(
      title: 'Check for updates',
      subtitle: state.hasUpdate ? 'Version ${state.version} available' : null,
      icon: Symbols.system_update_rounded,
      trailing: state.isChecking
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : state.hasUpdate
          ? SettingsStatusDot(
              label: 'Update',
              color: colors.warning,
              showChevron: true,
            )
          : null,
      onTap: state.isChecking
          ? null
          : () async {
              final updateProvider = context.read<UpdateProvider>();
              await updateProvider.checkForUpdates(force: true);
              if (!context.mounted) return;
              if (updateProvider.status == UpdateStatus.available ||
                  updateProvider.status == UpdateStatus.upToDate ||
                  updateProvider.status == UpdateStatus.error) {
                showAeroDialog(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => const UpdateDialog(),
                );
              }
            },
    );
  }
}

class _AutoUpdateSwitchRow extends StatelessWidget {
  const _AutoUpdateSwitchRow();

  @override
  Widget build(BuildContext context) {
    final enabled = context.select<UpdateProvider, bool>(
      (p) => p.autoCheckEnabled,
    );
    return SettingsRow(
      title: 'Check automatically',
      icon: Symbols.update_rounded,
      trailing: AeroToggle(
        value: enabled,
        onChanged: (val) =>
            context.read<UpdateProvider>().setAutoCheckEnabled(val),
      ),
      onTap: () => context.read<UpdateProvider>().setAutoCheckEnabled(!enabled),
    );
  }
}
