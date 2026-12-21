import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../../core/motion/motion.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/tokens/colors.dart';
import '../../core/theme/tokens/radius.dart';
import '../../core/theme/tokens/spacing.dart';
import '../../core/theme/tokens/typography.dart';
import '../../core/utils/error_helper.dart';
import '../../core/utils/platform_utils.dart';
import '../../providers/download_provider.dart';
import '../../providers/mobile_download_provider.dart';
import '../../providers/platform_settings_provider.dart';
import '../../providers/tool_update_provider.dart';
import '../../providers/update_provider.dart';
import '../../services/core/android_storage_service.dart';
import '../../services/core/logging_service.dart';
import '../components/aero_button.dart';
import '../components/aero_density.dart';
import '../components/aero_dialog.dart';
import '../components/aero_snack.dart';
import '../components/component_gallery_screen.dart';
import '../components/empty_state.dart';
import '../components/settings_row.dart';
import '../widgets/app_logo.dart';
import '../widgets/bug_report_dialog.dart';
import '../widgets/error_details_dialog.dart';
import '../widgets/floating_progress_overlay.dart';
import '../widgets/logs_viewer.dart';
import '../widgets/update_dialog.dart';

part 'settings_rows.dart';

/// Searchable settings grouped by task on mobile and desktop.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

typedef _SettingsVisibility = ({
  bool isAndroid,
  bool enableCookies,
  bool isYouTubeLoggedIn,
  bool isAggressiveOem,
});

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  String _appVersion = '';
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _searchFilter = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAppVersion();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final provider = context.read<PlatformSettingsProvider>();
      if (provider.isAndroid) {
        provider.refreshBatteryOptimizationStatus();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final provider = context.read<PlatformSettingsProvider>();
      if (provider.isAndroid) {
        provider.refreshBatteryOptimizationStatus();
      }
    }
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _appVersion = info.version;
        });
      }
    } catch (_) {
      // Ignore platform version lookup failures (e.g. headless test runners).
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibility = context
        .select<PlatformSettingsProvider, _SettingsVisibility>(
          (p) => (
            isAndroid: p.isAndroid,
            enableCookies: p.enableCookies,
            isYouTubeLoggedIn: p.isYouTubeLoggedIn,
            isAggressiveOem: p.isAggressiveOem,
          ),
        );
    final query = _searchFilter.toLowerCase();
    final groups = <Widget>[];
    void section(
      String title,
      IconData icon,
      List<_SettingItemSpec> items, {
      bool collapsible = true,
      String alias = '',
      Widget? footer,
    }) {
      final matches =
          title.toLowerCase().contains(query) || alias.contains(query);
      final visible = matches
          ? items
          : items.where((item) => item.matches(query)).toList();
      if (visible.isEmpty) return;
      groups.add(
        _SettingsSectionGroup(
          key: ValueKey(title),
          title: title,
          icon: icon,
          items: visible,
          collapsible: collapsible && query.isEmpty,
          footer: footer,
        ),
      );
    }

    section(
      'Downloads',
      Symbols.download_rounded,
      _getDownloadsSpecs(),
      collapsible: false,
    );
    section(
      'Motion & feedback',
      Symbols.animation_rounded,
      _getAppearanceSpecs(),
      alias: 'appearance',
    );
    section(
      'Files & history',
      Symbols.folder_rounded,
      _getFileSpecs(visibility),
    );
    section(
      'YouTube account',
      Symbols.account_circle_rounded,
      _getAccountSpecs(visibility),
    );
    section(
      'Background & notifications',
      Symbols.notifications_rounded,
      _getBackgroundSpecs(visibility),
    );
    section('Download engines', Symbols.tune_rounded, _getToolsSpecs());
    section('Diagnostics', Symbols.bug_report_rounded, _getAdvancedSpecs());
    section(
      'About & updates',
      Symbols.info_rounded,
      _getAboutSpecs(),
      footer: Builder(builder: _buildAboutFooter),
    );

    final showTheme = _themeSetting.matches(query);
    if (groups.isEmpty && !showTheme) {
      groups.add(
        Padding(
          padding: const EdgeInsets.only(top: AeroSpace.xxl),
          child: EmptyState(
            icon: Symbols.search_off_rounded,
            title: 'No settings found',
            description: 'No results for "$_searchFilter"',
            actionLabel: 'Clear search',
            onAction: _clearSearch,
          ),
        ),
      );
    }

    final tools = <Widget>[
      const SizedBox(height: 20),
      const Text('Settings', style: AeroText.headline),
      const SizedBox(height: 16),
      _SettingsSearchField(
        controller: _searchController,
        onChanged: _filter,
        onClear: _clearSearch,
      ),
      if (showTheme) Builder(builder: _themeSetting.builder),
    ];

    final content = SafeArea(
      child: Stack(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 800;
                  final list = CustomScrollView(
                    key: const PageStorageKey('settings_scroll'),
                    controller: _scrollController,
                    scrollCacheExtent: const ScrollCacheExtent.viewport(0.25),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          wide ? 0 : 18,
                          0,
                          wide ? 24 : 18,
                          64,
                        ),
                        sliver: SliverList.list(
                          children: [if (!wide) ...tools, ...groups],
                        ),
                      ),
                    ],
                  );
                  if (!wide) return list;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 360,
                        child: SingleChildScrollView(
                          primary: false,
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: tools,
                          ),
                        ),
                      ),
                      Expanded(child: list),
                    ],
                  );
                },
              ),
            ),
          ),
          const RepaintBoundary(
            child: FloatingProgressOverlay(showDownloadProgress: false),
          ),
        ],
      ),
    );
    return Builder(
      builder: (context) => ColoredBox(color: context.aero.bg, child: content),
    );
  }

  void _filter(String text) {
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    setState(() => _searchFilter = text.trim());
  }

  void _clearSearch() {
    _searchController.clear();
    _filter('');
  }

  static const _themeSetting = _SettingItemSpec(
    id: 'theme_mode',
    title: 'Theme',
    description: 'Appearance, Auto, Light, Dark, AMOLED',
    keywords: ['oled', 'black', 'system', 'mode', 'color', 'battery'],
    builder: _buildThemePicker,
  );

  static Widget _buildThemePicker(BuildContext context) => const _ThemePicker();

  List<_SettingItemSpec> _getAccountSpecs(_SettingsVisibility visibility) {
    return [
      _SettingItemSpec(
        id: 'youtube_account',
        title: 'YouTube Account',
        description: 'Sign in and manage YouTube session status',
        keywords: [
          'status',
          'google',
          'profile',
          'auth',
          'signed in',
          'guest',
          'login',
          'sign in',
          'authenticate',
          'webview',
          'channel',
          'members',
        ],
        builder: (_) => const _YouTubeAccountRow(),
      ),
      if (!visibility.isAndroid)
        _SettingItemSpec(
          id: 'browser_cookies',
          title: 'Browser Cookies',
          description: 'Select browser profile for YouTube cookies',
          keywords: [
            'chrome',
            'firefox',
            'edge',
            'brave',
            'cookies',
            'browser',
          ],
          builder: (_) => _BrowserCookiesRow(host: this),
        ),
      _SettingItemSpec(
        id: 'enable_cookies',
        title: 'Use a cookies file',
        description: 'Import Netscape format cookies.txt',
        keywords: ['cookies.txt', 'netscape', 'cookie', 'file'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Use a cookies file',
          icon: Symbols.file_copy_rounded,
          selector: (p) => p.enableCookies,
          onChanged: (p, v) => p.setEnableCookies(v),
        ),
      ),
      if (visibility.enableCookies)
        _SettingItemSpec(
          id: 'import_cookies',
          title: 'Import cookies.txt',
          description: 'Select Netscape cookies.txt file',
          keywords: ['upload', 'cookies.txt', 'netscape', 'import'],
          builder: (_) => const _ImportCookiesRow(),
        ),
      if (visibility.isYouTubeLoggedIn)
        _SettingItemSpec(
          id: 'logout_youtube',
          title: 'Log out of YouTube',
          description: 'Disconnect YouTube account and remove active session',
          keywords: ['logout', 'sign out', 'disconnect', 'leave', 'remove'],
          builder: (ctx) => SettingsRow(
            title: 'Log out of YouTube',
            icon: Symbols.logout_rounded,
            destructive: true,
            onTap: () =>
                _confirmLogout(ctx, ctx.read<PlatformSettingsProvider>()),
          ),
        ),
    ];
  }

  List<_SettingItemSpec> _getDownloadsSpecs() {
    return [
      _SettingItemSpec(
        id: 'download_location',
        title: 'Download folder',
        description: 'Choose folder where downloaded media is saved',
        keywords: [
          'location',
          'directory',
          'path',
          'save',
          'storage',
          'output',
        ],
        builder: (_) => const _DownloadLocationRow(),
      ),
      _SettingItemSpec(
        id: 'default_quality',
        title: 'Default quality',
        description: 'Preferred video resolution or audio-only preset',
        keywords: [
          'resolution',
          '1080p',
          '4k',
          '720p',
          'audio',
          'format',
          'quality',
        ],
        builder: (_) => _DefaultQualityRow(host: this),
      ),
      _SettingItemSpec(
        id: 'default_subtitle_language',
        title: 'Default subtitles',
        description: 'Preferred subtitle language for downloads',
        keywords: [
          'subtitles',
          'captions',
          'language',
          'english',
          'auto',
          'subs',
        ],
        builder: (_) => _DefaultSubtitleRow(host: this),
      ),
      _SettingItemSpec(
        id: 'concurrent_downloads',
        title: 'Parallel downloads',
        description: 'Max concurrent background downloads',
        keywords: [
          'concurrency',
          'parallel',
          'threads',
          'simultaneous',
          'speed',
          'limit',
        ],
        builder: (_) => const _ConcurrentDownloadsControl(),
      ),
    ];
  }

  List<_SettingItemSpec> _getFileSpecs(_SettingsVisibility visibility) {
    return [
      if (visibility.isAndroid)
        _SettingItemSpec(
          id: 'storage_access',
          title: 'Storage access',
          description: 'Manage public storage write permissions',
          keywords: ['permission', 'storage', 'sd card', 'android', 'access'],
          builder: (ctx) => _AndroidStoragePermissionTile(
            provider: ctx.read<PlatformSettingsProvider>(),
          ),
        ),
      _SettingItemSpec(
        id: 'embed_thumbnail',
        title: 'Embed thumbnail',
        description: 'Add video thumbnail as cover artwork',
        keywords: ['cover', 'album art', 'image', 'picture', 'thumbnail'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Embed thumbnail',
          icon: Symbols.image_rounded,
          selector: (p) => p.embedThumbnail,
          onChanged: (p, v) => p.setEmbedThumbnail(v),
        ),
      ),
      _SettingItemSpec(
        id: 'embed_metadata',
        title: 'Embed metadata',
        description: 'Include video details and tags in file metadata',
        keywords: ['tags', 'artist', 'description', 'info', 'metadata'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Embed metadata',
          icon: Symbols.info_rounded,
          selector: (p) => p.embedMetadata,
          onChanged: (p, v) => p.setEmbedMetadata(v),
        ),
      ),
      _SettingItemSpec(
        id: 'sponsorblock',
        title: 'SponsorBlock',
        description: 'Skip sponsors and non-music segments automatically',
        keywords: [
          'skip',
          'sponsors',
          'segments',
          'intro',
          'outro',
          'sponsorblock',
        ],
        builder: (_) => _SettingsSwitchRow(
          title: 'SponsorBlock',
          subtitle: 'Skip sponsors & non-music segments',
          icon: Symbols.skip_next_rounded,
          selector: (p) => p.sponsorBlockEnabled,
          onChanged: (p, v) => p.setSponsorBlockEnabled(v),
        ),
      ),
      _SettingItemSpec(
        id: 'download_archive',
        title: 'Skip existing downloads',
        description: 'Track downloaded video IDs to avoid duplicate downloads',
        keywords: [
          'archive',
          'duplicate',
          'history',
          're-download',
          'skip existing',
        ],
        builder: (_) => _SettingsSwitchRow(
          title: 'Skip existing downloads',
          subtitle: 'Check the download archive for duplicates',
          icon: Symbols.history_rounded,
          selector: (p) => p.useDownloadArchive,
          onChanged: (p, v) => p.setUseDownloadArchive(v),
        ),
      ),
      _SettingItemSpec(
        id: 'clear_history',
        title: 'Clear download history',
        description: 'Remove completed history items without deleting files',
        keywords: ['delete', 'remove', 'history', 'clean', 'clear'],
        builder: (ctx) => SettingsRow(
          title: 'Clear download history',
          icon: Symbols.delete_rounded,
          destructive: true,
          onTap: () => _confirmClearHistory(ctx),
        ),
      ),
    ];
  }

  List<_SettingItemSpec> _getAppearanceSpecs() {
    return [
      _SettingItemSpec(
        id: 'enable_animations',
        title: 'Animations',
        description: 'Linear transitions and loading animations',
        keywords: ['motion', 'transitions', 'reduce motion', 'animation'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Animations',
          icon: Symbols.animation_rounded,
          selector: (p) => p.enableAnimations,
          onChanged: (p, v) => p.setEnableAnimations(v),
        ),
      ),
      _SettingItemSpec(
        id: 'motion_style',
        title: 'Motion Style',
        description: 'Spring feel for buttons, tabs, lists, and transitions',
        keywords: [
          'motion',
          'spring',
          'bounce',
          'bouncy',
          'subtle',
          'extra bouncy',
          'elastic',
          'reduce motion',
          'animation',
          'style',
          'feel',
        ],
        builder: (_) => const _MotionStyleRow(),
      ),
      _SettingItemSpec(
        id: 'enable_haptics',
        title: 'Haptics',
        description: 'Tactile feedback for taps, selections, and completions',
        keywords: [
          'haptic',
          'haptics',
          'vibrate',
          'vibration',
          'feedback',
          'tactile',
          'touch',
        ],
        builder: (_) => _SettingsSwitchRow(
          title: 'Haptics',
          icon: Symbols.vibration_rounded,
          selector: (p) => p.enableHaptics,
          onChanged: (p, v) => p.setEnableHaptics(v),
        ),
      ),
    ];
  }

  List<_SettingItemSpec> _getToolsSpecs() {
    return [
      _SettingItemSpec(
        id: 'tool_ytdlp',
        title: 'yt-dlp',
        description: 'Core video download engine',
        keywords: [
          'ytdlp',
          'binary',
          'version',
          'update',
          'downloader',
          'core',
        ],
        builder: (_) => _ToolStatusRow(host: this, isYtdlp: true),
      ),
      _SettingItemSpec(
        id: 'tool_ffmpeg',
        title: 'FFmpeg',
        description: 'Media stream merge and format conversion engine',
        keywords: [
          'ffmpeg',
          'binary',
          'version',
          'update',
          'muxer',
          'audio',
          'convert',
        ],
        builder: (_) => _ToolStatusRow(host: this, isYtdlp: false),
      ),
    ];
  }

  List<_SettingItemSpec> _getBackgroundSpecs(_SettingsVisibility visibility) {
    return [
      _SettingItemSpec(
        id: 'download_notifications',
        title: 'Notifications',
        description: 'Show system alerts on download progress and completion',
        keywords: ['alerts', 'push', 'notifications', 'tray', 'background'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Notifications',
          icon: Symbols.notifications_rounded,
          selector: (p) => p.enableNotifications,
          onChanged: (p, v) => p.setEnableNotifications(v),
        ),
      ),
      if (visibility.isAndroid)
        _SettingItemSpec(
          id: 'unrestricted_battery',
          title: 'Unrestricted Battery',
          description: 'Allow background downloads when the screen is locked',
          keywords: ['battery', 'unrestricted', 'doze', 'pause', 'screen off'],
          builder: (_) => _BatteryOptimizationRow(host: this),
        ),
      if (visibility.isAndroid && visibility.isAggressiveOem)
        _SettingItemSpec(
          id: 'oem_autostart',
          title: 'OEM Autostart Settings',
          description: 'Configure device-specific background whitelist',
          keywords: [
            'autostart',
            'xiaomi',
            'samsung',
            'oppo',
            'vivo',
            'huawei',
          ],
          builder: (_) => const _OemAutostartRow(),
        ),
    ];
  }

  List<_SettingItemSpec> _getAdvancedSpecs() {
    return [
      if (kDebugMode)
        _SettingItemSpec(
          id: 'component_gallery',
          title: 'Component Gallery',
          description: 'Interactive catalog of all Aero design system widgets',
          keywords: [
            'components',
            'gallery',
            'design',
            'tokens',
            'debug',
            'ui',
          ],
          builder: (ctx) => SettingsRow(
            title: 'Component Gallery',
            icon: Symbols.widgets_rounded,
            onTap: () => Navigator.push(
              ctx,
              MaterialPageRoute(builder: (_) => const ComponentGalleryScreen()),
            ),
          ),
        ),
      _SettingItemSpec(
        id: 'view_logs',
        title: 'View logs',
        description: 'Developer debugging logs and runtime events',
        keywords: ['logs', 'view', 'console', 'debug', 'errors', 'terminal'],
        builder: (ctx) => SettingsRow(
          title: 'View logs',
          icon: Symbols.receipt_long_rounded,
          onTap: () => _showLogsViewer(ctx),
        ),
      ),
      _SettingItemSpec(
        id: 'export_logs',
        title: 'Export logs',
        description: 'Save or copy app.log for troubleshooting',
        keywords: ['export', 'save logs', 'copy', 'file', 'share'],
        builder: (ctx) => SettingsRow(
          title: 'Export logs',
          icon: Symbols.file_download_rounded,
          onTap: () => _exportLogs(ctx),
        ),
      ),
      _SettingItemSpec(
        id: 'report_bug',
        title: 'Report a bug',
        description: 'Compile diagnostic report to file on GitHub',
        keywords: ['bug', 'report', 'issue', 'github', 'crash', 'problem'],
        builder: (ctx) => SettingsRow(
          title: 'Report a bug',
          icon: Symbols.pest_control_rounded,
          onTap: () => BugReportDialog.show(ctx),
        ),
      ),
      _SettingItemSpec(
        id: 'enable_logging',
        title: 'Debug logging',
        description: 'Write debug information to file',
        keywords: ['logging', 'debug', 'trace', 'file'],
        builder: (_) => _SettingsSwitchRow(
          title: 'Debug logging',
          icon: Symbols.bug_report_rounded,
          selector: (p) => p.enableLogging,
          onChanged: (p, v) => p.setEnableLogging(v),
        ),
      ),
    ];
  }

  List<_SettingItemSpec> _getAboutSpecs() {
    return [
      _SettingItemSpec(
        id: 'check_updates',
        title: 'Check for Updates',
        description: 'Check for new AeroTube releases',
        keywords: ['update', 'version', 'github', 'download', 'upgrade'],
        builder: (_) => const _AppUpdateCheckRow(),
      ),
      _SettingItemSpec(
        id: 'auto_check_updates',
        title: 'Auto-check for Updates',
        description: 'Check automatically at app launch',
        keywords: ['auto check', 'startup', 'updates', 'automatic'],
        builder: (_) => const _AutoUpdateSwitchRow(),
      ),
    ];
  }

  Widget _buildToolRow(
    BuildContext context, {
    required String toolName,
    required IconData icon,
    required ToolUpdateState state,
    required String? version,
    required VoidCallback onCheckUpdate,
    VoidCallback? onUpdate,
    VoidCallback? onCancel,
    required VoidCallback onInstall,
    required VoidCallback onAdvanced,
  }) {
    final colors = context.aero;
    final isMobile = PlatformUtils.isMobile;
    final bundled = state.tool == ToolType.ffmpeg && PlatformUtils.isAndroid;
    String subtitle;
    Color? iconColor;
    Color statusColor = colors.onSurfaceMuted;
    String statusLabel = 'Ready';

    if (state.isBusy) {
      subtitle = state.statusMessage ?? 'Updating…';
      iconColor = colors.info;
      statusColor = colors.info;
      statusLabel = 'Updating';
    } else if (state.status == ToolUpdateStatus.error) {
      subtitle = 'Error — tap to inspect';
      iconColor = colors.danger;
      statusColor = colors.danger;
      statusLabel = 'Error';
    } else if (bundled && state.isAvailable) {
      subtitle = 'Bundled';
      iconColor = colors.success;
      statusColor = colors.success;
      statusLabel = 'Ready';
    } else if (bundled) {
      subtitle = 'Pending';
      iconColor = null;
      statusColor = colors.info;
      statusLabel = 'Pending';
    } else if (state.hasUpdate) {
      subtitle = 'v${state.latestVersion} available';
      iconColor = colors.warning;
      statusColor = colors.warning;
      statusLabel = 'Update';
    } else if (state.currentVersion != null || version != null) {
      final v = state.currentVersion ?? version;
      subtitle = 'v$v';
      iconColor = colors.success;
      statusColor = colors.success;
      statusLabel = 'Ready';
    } else {
      subtitle = 'Not installed';
      iconColor = colors.warning;
      statusColor = colors.warning;
      statusLabel = 'Missing';
    }

    Widget trailing;
    if (isMobile) {
      if (state.isBusy) {
        trailing = GestureDetector(
          onTap: onCancel,
          child: SettingsStatusDot(label: 'Cancel', color: colors.info),
        );
      } else if (state.status == ToolUpdateStatus.error) {
        trailing = GestureDetector(
          onTap: () {
            final parsed = ErrorHelper.parse(
              state.errorMessage ?? 'Tool error',
            );
            ErrorDetailsDialog.show(
              context,
              error: parsed,
              customTitle: '$toolName Error',
              onRetry: onCheckUpdate,
            );
          },
          child: SettingsStatusDot(label: 'Error', color: colors.danger),
        );
      } else if (state.hasUpdate) {
        trailing = AeroButton.primary(
          text: 'Update',
          height: 28,
          density: AeroDensity.compact,
          onPressed: onUpdate,
        );
      } else if (!state.isAvailable && !bundled) {
        trailing = AeroButton.primary(
          text: 'Install',
          height: 28,
          density: AeroDensity.compact,
          onPressed: onInstall,
        );
      } else {
        trailing = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: bundled
                  ? 'Check FFmpeg availability'
                  : 'Check $toolName for updates',
              child: InkWell(
                borderRadius: AeroRadius.smBorderRadius,
                onTap: state.isBusy ? null : onCheckUpdate,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(
                    Symbols.refresh_rounded,
                    size: 18,
                    color: colors.onSurfaceMuted,
                  ),
                ),
              ),
            ),
            Icon(
              Symbols.chevron_right_rounded,
              size: 18,
              color: colors.onSurfaceFaint,
            ),
          ],
        );
      }
    } else {
      final Widget actionButton;
      if (state.isBusy) {
        actionButton = AeroButton.tonal(
          text: 'Cancel',
          height: 28,
          density: AeroDensity.compact,
          onPressed: onCancel,
        );
      } else if (state.hasUpdate) {
        actionButton = AeroButton.primary(
          text: 'Update',
          height: 28,
          density: AeroDensity.compact,
          onPressed: onUpdate,
        );
      } else if (!state.isAvailable && !bundled) {
        actionButton = AeroButton.primary(
          text: 'Install',
          height: 28,
          density: AeroDensity.compact,
          onPressed: onInstall,
        );
      } else {
        actionButton = AeroButton.tonal(
          text: 'Check',
          height: 28,
          density: AeroDensity.compact,
          isLoading: state.status == ToolUpdateStatus.checking,
          onPressed: onCheckUpdate,
        );
      }

      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsStatusDot(label: statusLabel, color: statusColor),
          const SizedBox(width: AeroSpace.sm),
          actionButton,
          const SizedBox(width: 4),
          Icon(
            Symbols.chevron_right_rounded,
            size: 18,
            color: colors.onSurfaceFaint,
          ),
        ],
      );
    }

    return SettingsRow(
      title: toolName,
      subtitle: subtitle,
      icon: icon,
      iconColor: iconColor,
      onTap: onAdvanced,
      trailing: trailing,
    );
  }

  void _showBatteryHelpDialog(PlatformSettingsProvider provider) {
    showAeroDialog<void>(
      context: context,
      builder: (dialogContext) => AeroDialog(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: dialogContext.aero.danger.withValues(alpha: 0.15),
            borderRadius: AeroRadius.smBorderRadius,
          ),
          alignment: Alignment.center,
          child: Icon(
            Symbols.battery_alert_rounded,
            color: dialogContext.aero.danger,
            size: 20,
          ),
        ),
        titleText: 'Downloads May Pause',
        content: Text(
          'Your device did not grant unrestricted battery. To fix background paused downloads, locate AeroTube in your system battery optimization settings and choose "Unrestricted".',
          style: AeroText.bodySm.copyWith(
            color: dialogContext.aero.onSurfaceMuted,
          ),
        ),
        actions: [
          AeroButton.ghost(
            text: 'Later',
            density: AeroDensity.compact,
            onPressed: () => Navigator.pop(dialogContext),
          ),
          AeroButton.primary(
            text: 'Open Battery Settings',
            density: AeroDensity.compact,
            onPressed: () {
              Navigator.pop(dialogContext);
              provider.openBatteryOptimizationSettings();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAboutFooter(BuildContext context) {
    final colors = context.aero;

    return Center(
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: const AppLogo(
              size: 36,
              useAnimations: false,
              showGlow: false,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _appVersion.isNotEmpty ? 'AeroTube $_appVersion' : 'AeroTube',
            style: AeroText.caption.copyWith(
              color: colors.onSurfaceFaint.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // MODAL SHEETS & ACTIONS
  // =========================================================================

  Future<void> _confirmLogout(
    BuildContext context,
    PlatformSettingsProvider provider,
  ) async {
    final confirmed = await showAeroDialog<bool>(
      context: context,
      builder: (dialogContext) => AeroDialog(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: dialogContext.aero.danger.withValues(alpha: 0.15),
            borderRadius: AeroRadius.smBorderRadius,
          ),
          alignment: Alignment.center,
          child: Icon(
            Symbols.logout_rounded,
            color: dialogContext.aero.danger,
            size: 20,
          ),
        ),
        titleText: 'Log out of YouTube?',
        content: Text(
          'You will need to sign in again to download members-only or age-restricted videos.',
          style: AeroText.bodySm.copyWith(
            color: dialogContext.aero.onSurfaceMuted,
          ),
        ),
        actions: [
          AeroButton.ghost(
            text: 'Cancel',
            density: AeroDensity.compact,
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          AeroButton.danger(
            text: 'Log out',
            density: AeroDensity.compact,
            onPressed: () => Navigator.pop(dialogContext, true),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await provider.logoutFromYouTube();
      await provider.setCookieBrowser(null);
      if (context.mounted) {
        AeroSnack.info(context, message: 'Logged out of YouTube');
      }
    }
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final confirmed = await showAeroDialog<bool>(
      context: context,
      builder: (dialogContext) => AeroDialog(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: dialogContext.aero.danger.withValues(alpha: 0.15),
            borderRadius: AeroRadius.smBorderRadius,
          ),
          alignment: Alignment.center,
          child: Icon(
            Symbols.delete_rounded,
            color: dialogContext.aero.danger,
            size: 20,
          ),
        ),
        titleText: 'Clear download history?',
        content: Text(
          'This will remove all downloaded entries from your history list. Files on disk will remain untouched.',
          style: AeroText.bodySm.copyWith(
            color: dialogContext.aero.onSurfaceMuted,
          ),
        ),
        actions: [
          AeroButton.ghost(
            text: 'Cancel',
            density: AeroDensity.compact,
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          AeroButton.danger(
            text: 'Clear history',
            density: AeroDensity.compact,
            onPressed: () => Navigator.pop(dialogContext, true),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      if (PlatformUtils.isMobile) {
        context.read<MobileDownloadProvider>().clearCompleted();
        context.read<MobileDownloadProvider>().clearFailed();
        context.read<MobileDownloadProvider>().clearCancelled();
      } else {
        await context.read<DownloadProvider>().clearHistory();
      }
      if (context.mounted) {
        AeroSnack.success(context, message: 'Download history cleared');
      }
    }
  }

  void _showQualitySheet(
    BuildContext context,
    PlatformSettingsProvider provider,
  ) {
    const qualities = ['Best', '4K', '1080p', '720p', '480p', 'Audio Only'];

    showAeroSheet(
      context: context,
      titleText: 'Default Download Quality',
      builder: (sheetContext) {
        final colors = sheetContext.aero;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: qualities.map((q) {
            final isSelected = provider.defaultQuality == q;
            return SettingsRow(
              title: q,
              icon: _getQualityIcon(q),
              trailing: isSelected
                  ? Icon(Symbols.check_rounded, color: colors.primary, size: 20)
                  : null,
              onTap: () {
                provider.setDefaultQuality(q);
                Navigator.pop(sheetContext);
              },
            );
          }).toList(),
        );
      },
    );
  }

  IconData _getQualityIcon(String quality) {
    switch (quality) {
      case 'Best':
        return Symbols.auto_awesome_rounded;
      case '4K':
        return Symbols.four_k_rounded;
      case '1080p':
        return Symbols.hd_rounded;
      case '720p':
      case '480p':
        return Symbols.sd_rounded;
      case 'Audio Only':
        return Symbols.audiotrack_rounded;
      default:
        return Symbols.high_quality_rounded;
    }
  }

  void _showDefaultSubtitleLanguageSheet(
    BuildContext context,
    PlatformSettingsProvider provider,
  ) {
    const subtitleLanguages = <Map<String, String>>[
      {'code': 'auto', 'label': 'Auto (Video Default)'},
      {'code': 'en', 'label': 'English'},
      {'code': 'ar', 'label': 'Arabic'},
      {'code': 'es', 'label': 'Spanish'},
      {'code': 'fr', 'label': 'French'},
      {'code': 'de', 'label': 'German'},
      {'code': 'it', 'label': 'Italian'},
      {'code': 'pt', 'label': 'Portuguese'},
      {'code': 'ru', 'label': 'Russian'},
      {'code': 'hi', 'label': 'Hindi'},
      {'code': 'tr', 'label': 'Turkish'},
      {'code': 'ja', 'label': 'Japanese'},
      {'code': 'ko', 'label': 'Korean'},
      {'code': 'zh', 'label': 'Chinese'},
    ];

    showAeroSheet(
      context: context,
      titleText: 'Default Subtitle Language',
      builder: (sheetContext) {
        final colors = sheetContext.aero;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: subtitleLanguages.map((lang) {
            final isSelected = provider.defaultSubtitleLanguage == lang['code'];
            return SettingsRow(
              title: lang['label']!,
              subtitle: lang['code'] == 'auto'
                  ? 'Pick first available subtitle stream automatically'
                  : 'Language code: ${lang['code']}',
              icon: _getSubtitleLanguageIcon(lang['code']!),
              trailing: isSelected
                  ? Icon(Symbols.check_rounded, color: colors.primary, size: 20)
                  : null,
              onTap: () {
                provider.setDefaultSubtitleLanguage(lang['code']!);
                Navigator.pop(sheetContext);
              },
            );
          }).toList(),
        );
      },
    );
  }

  String _shortSubtitleLanguageLabel(String code) {
    if (code == 'auto') return 'Auto';
    return _subtitleLanguageLabel(code);
  }

  String _subtitleLanguageLabel(String code) {
    const labels = <String, String>{
      'auto': 'Auto (Video Default)',
      'en': 'English',
      'ar': 'Arabic',
      'es': 'Spanish',
      'fr': 'French',
      'de': 'German',
      'it': 'Italian',
      'pt': 'Portuguese',
      'ru': 'Russian',
      'hi': 'Hindi',
      'tr': 'Turkish',
      'ja': 'Japanese',
      'ko': 'Korean',
      'zh': 'Chinese',
    };
    return labels[code] ?? code.toUpperCase();
  }

  IconData _getSubtitleLanguageIcon(String code) {
    if (code == 'auto') return Symbols.auto_awesome_rounded;
    if (code == 'ar') return Symbols.language_rounded;
    return Symbols.translate_rounded;
  }

  void _showBrowserSheet(
    BuildContext context,
    PlatformSettingsProvider provider,
  ) {
    const browsers = ['chrome', 'firefox', 'edge', 'opera', 'brave', 'vivaldi'];

    showAeroSheet(
      context: context,
      titleText: 'Select Browser for Cookies',
      builder: (sheetContext) {
        final colors = sheetContext.aero;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: browsers.map((b) {
            final isSelected = provider.settings.cookieBrowser == b;
            return SettingsRow(
              title: b[0].toUpperCase() + b.substring(1),
              icon: _getBrowserIcon(b),
              trailing: isSelected
                  ? Icon(Symbols.check_rounded, color: colors.primary, size: 20)
                  : null,
              onTap: () {
                provider.setCookieBrowser(b);
                Navigator.pop(sheetContext);
              },
            );
          }).toList(),
        );
      },
    );
  }

  String _getBrowserLabel(String? browser) {
    if (browser == null || browser.isEmpty) return 'Not selected';
    return browser[0].toUpperCase() + browser.substring(1);
  }

  IconData _getBrowserIcon(String browser) {
    switch (browser.toLowerCase()) {
      case 'chrome':
        return Symbols.public_rounded;
      case 'firefox':
        return Symbols.local_fire_department_rounded;
      case 'edge':
        return Symbols.open_in_browser_rounded;
      case 'opera':
        return Symbols.circle_rounded;
      case 'brave':
        return Symbols.shield_rounded;
      case 'vivaldi':
        return Symbols.apps_rounded;
      default:
        return Symbols.web_rounded;
    }
  }

  void _showToolAdvancedSheet(
    BuildContext context,
    PlatformSettingsProvider provider,
    ToolUpdateProvider toolProvider,
    String toolName,
  ) {
    final isYtdlp = toolName == 'yt-dlp';
    final currentPath = isYtdlp
        ? provider.activeYtdlpPath
        : (provider.activeFfmpegPath ?? 'System PATH');

    final toolState = isYtdlp
        ? toolProvider.ytdlpState
        : toolProvider.ffmpegState;
    final currentVersion = toolState.currentVersion;
    final latestVersion = toolState.latestVersion;

    showAeroSheet(
      context: context,
      titleText: '$toolName Configuration',
      builder: (sheetContext) {
        final colors = sheetContext.aero;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(AeroSpace.md),
              decoration: BoxDecoration(
                color: colors.surface2,
                borderRadius: AeroRadius.mdBorderRadius,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Installed Path:',
                    style: AeroText.caption.copyWith(
                      color: colors.onSurfaceMuted,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    currentPath,
                    style: AeroText.bodySm.copyWith(fontFamily: 'monospace'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Version: ${currentVersion ?? "Unknown"} (Latest: ${latestVersion ?? "Unknown"})',
                    style: AeroText.caption.copyWith(
                      color: colors.onSurfaceMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AeroSpace.md),
            SettingsRow(
              title: 'Download / Reinstall',
              subtitle: 'Download latest official release binary',
              icon: Symbols.download_for_offline_rounded,
              onTap: () {
                Navigator.pop(sheetContext);
                if (isYtdlp) {
                  toolProvider.installYtdlp();
                } else {
                  toolProvider.installFfmpeg();
                }
              },
            ),
            if (PlatformUtils.isWindows)
              SettingsRow(
                title: 'Select Custom Binary',
                subtitle: 'Choose custom executable path (.exe)',
                icon: Symbols.file_open_rounded,
                onTap: () async {
                  Navigator.pop(sheetContext);
                  final result = await FilePicker.pickFile(
                    type: FileType.custom,
                    allowedExtensions: ['exe'],
                  );
                  if (result?.path != null) {
                    if (isYtdlp) {
                      await provider.setYtdlpPath(result!.path);
                    } else {
                      await provider.setFfmpegPath(result!.path);
                    }
                    await toolProvider.refreshAvailability();
                  }
                },
              ),
            SettingsRow(
              title: 'Reset to Managed',
              subtitle: 'Restore application default managed binary',
              icon: Symbols.restart_alt_rounded,
              onTap: () async {
                Navigator.pop(sheetContext);
                if (isYtdlp) {
                  await provider.setYtdlpPath(null);
                } else {
                  await provider.setFfmpegPath(null);
                }
                await toolProvider.refreshAvailability();
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _exportLogs(BuildContext context) async {
    final service = LoggingService();

    try {
      // ignore: deprecated_member_use
      final pickedPath = await FilePicker.getDirectoryPath(
        dialogTitle: 'Select folder to export logs',
      );

      if (pickedPath == null || !context.mounted) return;

      if (PlatformUtils.isAndroid) {
        final validation = await AndroidStorageService()
            .validateCustomDirectory(pickedPath);
        if (!context.mounted) return;
        if (!validation.ok) {
          AeroSnack.warning(
            context,
            message: validation.reason ?? 'Folder not usable.',
          );
          return;
        }
      }

      final exportedPath = await service.exportLogsToFile(pickedPath);
      if (context.mounted) {
        AeroSnack.success(context, message: 'Logs saved to $exportedPath');
      }
    } catch (e) {
      if (PlatformUtils.isMobile) {
        try {
          final copiedText = service.exportLogs();
          if (copiedText.trim().isNotEmpty) {
            await Clipboard.setData(ClipboardData(text: copiedText));
            if (context.mounted) {
              AeroSnack.info(context, message: 'Logs copied to clipboard');
            }
            return;
          }
        } catch (_) {}
      }
      if (context.mounted) {
        AeroSnack.error(context, message: 'Failed to export logs: $e');
      }
    }
  }

  void _showLogsViewer(BuildContext context) {
    final windowHeight = MediaQuery.sizeOf(context).height;
    final desktopPanelHeight = (windowHeight - 180)
        .clamp(220.0, 640.0)
        .toDouble();

    if (PlatformUtils.isDesktop) {
      showAeroDialog<void>(
        context: context,
        builder: (_) => AeroDialog(
          maxWidth: 920,
          titleText: 'Runtime Logs',
          showCloseButton: true,
          content: SizedBox(
            height: desktopPanelHeight,
            child: const LogsViewer(showTitle: false),
          ),
        ),
      );
      return;
    }

    showAeroSheet<void>(
      context: context,
      titleText: 'Runtime Logs',
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.72,
        child: const LogsViewer(showTitle: false),
      ),
    );
  }
}

/// Storage permission tile for Android
class _AndroidStoragePermissionTile extends StatefulWidget {
  const _AndroidStoragePermissionTile({required this.provider});

  final PlatformSettingsProvider provider;

  @override
  State<_AndroidStoragePermissionTile> createState() =>
      _AndroidStoragePermissionTileState();
}

class _AndroidStoragePermissionTileState
    extends State<_AndroidStoragePermissionTile>
    with WidgetsBindingObserver {
  bool _granted = true;
  bool _checking = true;
  bool _requesting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _checking = true);
    try {
      final storage = AndroidStorageService();
      final granted = await storage.hasStoragePermission();
      if (!mounted) return;
      setState(() {
        _granted = granted;
        _checking = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _checking = false);
    }
  }

  Future<void> _request() async {
    if (_requesting) return;
    setState(() => _requesting = true);
    try {
      final storage = AndroidStorageService();
      await storage.requestStoragePermission();
      if (!mounted) return;
      final granted = await storage.hasStoragePermission();
      if (!granted) {
        await storage.openManageStorageSettings();
      }
      await _refresh();
      if (mounted && _granted) {
        try {
          final preferred = await storage.getPreferredDownloadDirectory();
          if (preferred != widget.provider.outputPath) {
            await widget.provider.setOutputPath(preferred);
          }
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _requesting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final title = _granted ? 'Storage access' : 'Grant storage access';
    final String? subtitle = _checking
        ? 'Checking permission…'
        : _granted
        ? null
        : 'Allow All files access to save downloads';

    return SettingsRow(
      title: title,
      subtitle: subtitle,
      icon: _granted
          ? Symbols.sd_storage_rounded
          : Symbols.warning_amber_rounded,
      iconColor: _granted ? colors.success : colors.warning,
      trailing: (_requesting || _checking)
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : SettingsStatusDot(
              label: _granted ? 'Granted' : 'Required',
              color: _granted ? colors.success : colors.warning,
              showChevron: !_granted,
            ),
      onTap: _requesting ? null : _request,
    );
  }
}

/// Compact inline stepper control for concurrent downloads (1..6).
class _ConcurrentDownloadsControl extends StatelessWidget {
  const _ConcurrentDownloadsControl();

  @override
  Widget build(BuildContext context) {
    final count = context
        .select<PlatformSettingsProvider, int>((p) => p.maxConcurrentDownloads)
        .clamp(1, 6);
    final colors = context.aero;
    final pillColor = colors.surface2;

    Widget stepButton({
      required IconData icon,
      required bool enabled,
      required String tooltip,
      required VoidCallback onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: enabled
              ? () {
                  AeroHaptics.selection(context);
                  onTap();
                }
              : null,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 38,
            height: 40,
            child: Icon(
              icon,
              size: 16,
              color: enabled
                  ? colors.onSurface
                  : colors.onSurfaceFaint.withValues(alpha: 0.4),
            ),
          ),
        ),
      );
    }

    return SettingsRow(
      title: 'Parallel downloads',
      icon: Symbols.downloading_rounded,
      trailing: Container(
        height: 40,
        decoration: BoxDecoration(
          color: pillColor,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            stepButton(
              icon: Symbols.remove_rounded,
              enabled: count > 1,
              tooltip: 'Decrease concurrent downloads',
              onTap: () => context
                  .read<PlatformSettingsProvider>()
                  .setMaxConcurrentDownloads(count - 1),
            ),
            SizedBox(
              width: 24,
              child: Text(
                '$count',
                textAlign: TextAlign.center,
                style: AeroText.bodySm.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            stepButton(
              icon: Symbols.add_rounded,
              enabled: count < 6,
              tooltip: 'Increase concurrent downloads',
              onTap: () => context
                  .read<PlatformSettingsProvider>()
                  .setMaxConcurrentDownloads(count + 1),
            ),
          ],
        ),
      ),
    );
  }
}
