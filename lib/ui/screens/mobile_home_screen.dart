import 'package:material_symbols_icons/symbols.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/tokens/colors.dart';
import '../../core/theme/tokens/radius.dart';
import '../../core/theme/tokens/spacing.dart';
import '../../core/theme/tokens/typography.dart';
import '../../core/utils/error_helper.dart';
import '../../core/utils/platform_utils.dart';
import '../../models/download_item.dart';
import '../../providers/download_provider.dart';
import '../../providers/mobile_download_provider.dart';
import '../../providers/navigation_provider.dart';
import '../../providers/platform_settings_provider.dart';
import '../../providers/video_provider.dart';
import '../../services/core/file_action_service.dart';
import '../components/components.dart';
import 'mobile_result_screen.dart';

/// Minimalist mobile home screen following AeroTube redesign spec section 7.1.
class MobileHomeScreen extends StatefulWidget {
  const MobileHomeScreen({super.key});

  @override
  State<MobileHomeScreen> createState() => _MobileHomeScreenState();
}

class _MobileHomeScreenState extends State<MobileHomeScreen> {
  final _urlController = TextEditingController();
  VideoProvider? _videoProvider;
  String _lastFetchUrl = '';

  bool _isShowingAuthDialog = false;
  bool _isFetchNavigating = false;
  String? _lastAuthErrorMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _videoProvider = context.read<VideoProvider>();
      _videoProvider!.addListener(_onVideoProviderChange);
    });
  }

  @override
  void dispose() {
    _isShowingAuthDialog = false;
    _lastAuthErrorMessage = null;
    _videoProvider?.removeListener(_onVideoProviderChange);
    _urlController.dispose();
    super.dispose();
  }

  void _onVideoProviderChange() {
    if (!mounted || _videoProvider == null) return;

    final url = _videoProvider!.currentUrl;
    if (url != _lastFetchUrl) {
      _lastFetchUrl = url;
      if (url.isNotEmpty && _urlController.text != url) {
        _urlController.text = url;
      }
    }

    // C7: never force-unwrap errorMessage. H23: only re-show the auth dialog
    // when the error message itself changes (not on every notify).
    final err = _videoProvider!.errorMessage;
    if (_videoProvider!.hasError && err != null) {
      if (err == _lastAuthErrorMessage) return;
      final parsed = ErrorHelper.parse(err);
      if (parsed.category == ErrorCategory.authentication) {
        _lastAuthErrorMessage = err;
        _showAuthErrorDialog(parsed.suggestion ?? err);
      }
    } else if (!_videoProvider!.hasError) {
      _lastAuthErrorMessage = null;
    }
  }

  void _showAuthErrorDialog(String message) {
    if (!mounted || _isShowingAuthDialog) return;
    _isShowingAuthDialog = true;
    final colors = context.aero;
    showAeroDialog<void>(
      context: context,
      builder: (dialogContext) => AeroDialog(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colors.warning.withValues(alpha: 0.15),
            shape: BoxShape.circle,
          ),
          child: Icon(
            Symbols.lock_person_rounded,
            color: colors.warning,
            size: 22,
          ),
        ),
        titleText: 'Authentication Required',
        content: Text(
          message,
          style: AeroText.body.copyWith(
            color: colors.onSurfaceMuted,
            height: 1.4,
          ),
        ),
        actions: [
          AeroButton(
            variant: AeroButtonVariant.ghost,
            text: 'Dismiss',
            onPressed: () => Navigator.pop(dialogContext),
          ),
          AeroButton(
            variant: AeroButtonVariant.primary,
            text: 'Sign In',
            icon: const Icon(Symbols.login_rounded, size: 16),
            onPressed: () {
              Navigator.pop(dialogContext);
              Navigator.pushNamed(context, '/youtube_login');
            },
          ),
        ],
      ),
    ).then((_) {
      if (mounted) _isShowingAuthDialog = false;
    });
  }

  Future<void> _handleFetch() async {
    // H22: re-entrancy guard — ignore a second Fetch tap while navigating.
    if (_isFetchNavigating) return;
    final url = _urlController.text.trim();
    if (url.isEmpty) return;

    FocusManager.instance.primaryFocus?.unfocus();
    final videoProvider = context.read<VideoProvider>();
    final settings = context.read<PlatformSettingsProvider>();
    videoProvider.setPreferredQuality(settings.defaultQuality);

    if (url.contains('list=') && !url.contains('v=')) {
      videoProvider.fetchPlaylistInfo(url);
    } else {
      videoProvider.fetchVideoInfo(url);
      videoProvider.setAudioOnly(settings.defaultQuality == 'Audio Only');
    }

    _isFetchNavigating = true;
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => const MobileResultScreen()),
      );
    } finally {
      if (mounted) {
        _isFetchNavigating = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;

    final isLoading = context.select<VideoProvider, bool>((p) => p.isLoading);
    final errorMessage = context.select<VideoProvider, String?>(
      (p) => p.errorMessage,
    );
    final loadingStatus = context.select<VideoProvider, String>(
      (p) => p.loadingStatus,
    );

    final recentDownloads = PlatformUtils.isAndroid
        ? context.select<MobileDownloadProvider, List<DownloadItem>>(
            (p) => p.completedDownloads,
          )
        : context.select<DownloadProvider, List<DownloadItem>>(
            (p) => p.historyDownloads,
          );

    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 450;
              final roomy =
                  constraints.maxWidth > 350 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 18;
              return ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _AeroTubeWordmark(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (roomy) const _TopBarStatusPill(),
                      const SizedBox(width: 8),
                      const _TopBarAvatar(),
                    ],
                  ),
                  SizedBox(
                    height: compact
                        ? 12
                        : recentDownloads.isEmpty
                        ? 64
                        : 28,
                  ),
                  SizedBox(
                    height: compact ? 0 : 94,
                    child: compact
                        ? null
                        : const Align(
                            alignment: Alignment.topCenter,
                            child: _DownloadWave(),
                          ),
                  ),
                  Text(
                    'New download',
                    textAlign: TextAlign.center,
                    style: AeroText.headline.copyWith(
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.7,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 18),
                  UrlComposer(
                    controller: _urlController,
                    onChanged: (_) {
                      final vp = context.read<VideoProvider>();
                      if (vp.hasError && !vp.hasVideo && !vp.isLoading) {
                        vp.clear();
                      }
                    },
                    onFetch: _handleFetch,
                    onCancel: () => context.read<VideoProvider>().cancelFetch(),
                    isLoading: isLoading,
                    statusMessage: loadingStatus.isNotEmpty
                        ? loadingStatus
                        : null,
                    errorMessage: errorMessage,
                    hintText: 'Video or playlist link',
                    showPasteButton: true,
                    showFetchButton: true,
                  ),

                  if (recentDownloads.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
                      child: Text(
                        'You can also share a link to AeroTube from YouTube or your browser.',
                        textAlign: TextAlign.center,
                        style: AeroText.bodySm.copyWith(
                          color: colors.onSurfaceMuted,
                          height: 1.5,
                        ),
                      ),
                    )
                  else ...[
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Recent downloads',
                            style: AeroText.titleSm.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => context
                              .read<NavigationProvider>()
                              .switchToLibrary(),
                          child: const Text('See all'),
                        ),
                      ],
                    ),
                    for (final item in recentDownloads.take(3))
                      _RecentDownloadTile(item: item),
                  ],
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Center(child: _CookieAuthStatusPill()),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A single painted waveform flanks the download symbol.
class _DownloadWave extends StatelessWidget {
  const _DownloadWave();

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    return Center(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _WavePainter(colors.primary),
          child: SizedBox(
            width: 260,
            height: 76,
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primarySoft,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Icon(
                    Symbols.download_rounded,
                    size: 38,
                    color: colors.primary,
                    weight: 600,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  final Color color;
  const _WavePainter(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    const heights = [12, 24, 16, 34, 50, 28, 14, 22, 10, 16, 6];
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < heights.length; i++) {
      paint.color = color.withValues(alpha: .86 - i * .065);
      final dy = heights[i] / 2;
      for (final sign in [-1, 1]) {
        final x = center.dx + sign * (44 + i * 8);
        canvas.drawLine(
          Offset(x, center.dy - dy),
          Offset(x, center.dy + dy),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) => oldDelegate.color != color;
}

/// App wordmark for the mobile top bar.
class _AeroTubeWordmark extends StatelessWidget {
  const _AeroTubeWordmark();

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;

    return RichText(
      text: TextSpan(
        children: [
          TextSpan(
            text: 'Aero',
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: colors.onSurface,
              letterSpacing: -0.5,
            ),
          ),
          TextSpan(
            text: 'Tube',
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 26,
              fontWeight: FontWeight.w300,
              color: colors.primary,
              letterSpacing: -0.5,
            ),
          ),
        ],
      ),
    );
  }
}

/// Status pill in the top bar isolated via selects.
class _TopBarStatusPill extends StatelessWidget {
  const _TopBarStatusPill();

  @override
  Widget build(BuildContext context) {
    final isInitialized = context.select<PlatformSettingsProvider, bool>(
      (p) => p.isInitialized,
    );
    if (!isInitialized) {
      return const StatusPill.info(label: 'Initializing', showSpinner: true);
    }

    final hasChecked = context.select<PlatformSettingsProvider, bool>(
      (p) => p.hasCheckedTools,
    );
    if (hasChecked) {
      final isYtdlpAvailable = context.select<PlatformSettingsProvider, bool>(
        (p) => p.isYtdlpAvailable,
      );
      if (!isYtdlpAvailable) {
        return StatusPill.danger(
          label: 'yt-dlp missing',
          icon: Symbols.warning_amber_rounded,
          onTap: () => context.read<NavigationProvider>().setIndex(3),
        );
      }

      final isFfmpegAvailable = context.select<PlatformSettingsProvider, bool>(
        (p) => p.isFfmpegAvailable,
      );
      if (!isFfmpegAvailable) {
        return StatusPill.warning(
          label: 'FFmpeg missing',
          icon: Symbols.warning_amber_rounded,
          onTap: () => context.read<NavigationProvider>().setIndex(3),
        );
      }
    }

    final isLoggedIn = context.select<PlatformSettingsProvider, bool>(
      (p) => p.isYouTubeLoggedIn,
    );
    if (isLoggedIn) {
      return StatusPill.success(
        label: 'Signed in',
        icon: Symbols.verified_user_rounded,
        onTap: () => context.read<NavigationProvider>().setIndex(3),
      );
    }

    final isCookieActive = context.select<PlatformSettingsProvider, bool>(
      (p) => p.isCookieActive,
    );
    if (isCookieActive) {
      return StatusPill.info(
        label: 'Cookies on',
        icon: Symbols.cookie_rounded,
        onTap: () => context.read<NavigationProvider>().setIndex(3),
      );
    }

    return StatusPill.neutral(
      label: 'Ready',
      showDot: true,
      onTap: () => context.read<NavigationProvider>().setIndex(3),
    );
  }
}

/// Avatar button in the top bar.
class _TopBarAvatar extends StatelessWidget {
  const _TopBarAvatar();

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final isLoggedIn = context.select<PlatformSettingsProvider, bool>(
      (p) => p.isYouTubeLoggedIn,
    );
    final profileImageUrl = context.select<PlatformSettingsProvider, String?>(
      (p) => p.youtubeProfileImageUrl,
    );

    return Tooltip(
      message: isLoggedIn ? 'Account & Settings' : 'Settings',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(17),
          onTap: () => context.read<NavigationProvider>().setIndex(3),
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isLoggedIn
                  ? colors.primary.withValues(alpha: 0.15)
                  : colors.surface2,
              border: Border.all(
                color: isLoggedIn
                    ? colors.primary.withValues(alpha: 0.35)
                    : colors.outline,
                width: 1,
              ),
            ),
            child: ClipOval(
              child: isLoggedIn && profileImageUrl != null
                  ? Image.network(
                      profileImageUrl,
                      width: 34,
                      height: 34,
                      cacheWidth: (34 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      cacheHeight: (34 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Icon(
                        Symbols.person_rounded,
                        size: 18,
                        color: colors.primary,
                      ),
                    )
                  : Icon(
                      Symbols.person_rounded,
                      size: 18,
                      color: isLoggedIn
                          ? colors.primary
                          : colors.onSurfaceMuted,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tile representing a recent download item on Mobile Home.
class _RecentDownloadTile extends StatelessWidget {
  final DownloadItem item;

  const _RecentDownloadTile({required this.item});

  String _formatBadge() {
    if (item.audioOnly) return 'Audio';
    if (item.videoQuality != null && item.videoQuality!.trim().isNotEmpty) {
      final q = item.videoQuality!.trim();
      return q;
    }
    return 'Video';
  }

  Future<void> _handleTap(BuildContext context) async {
    final path = item.savePath ?? item.outputPath;
    final success = await FileActionService().openFile(path);
    if (!success && context.mounted) {
      final msg = FileActionService().lastError ?? 'Could not open file';
      AeroSnack.error(context, message: msg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;

    return Padding(
      padding: const EdgeInsets.only(bottom: AeroSpace.xs + 2),
      child: AeroCard(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        borderRadius: AeroRadius.mdBorderRadius,
        onTap: () => _handleTap(context),
        child: Row(
          children: [
            ThumbnailTile(
              imageUrl: item.thumbnailUrl,
              width: 88,
              height: 49.5,
              borderRadius: AeroRadius.smBorderRadius,
            ),
            const SizedBox(width: AeroSpace.sm + 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    style: AeroText.bodySm.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 3),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface2,
                      borderRadius: AeroRadius.fullBorderRadius,
                      border: Border.all(color: colors.outline, width: 0.8),
                    ),
                    child: Text(
                      _formatBadge(),
                      style: AeroText.caption.copyWith(
                        color: colors.onSurfaceMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AeroSpace.xs),
            Icon(Symbols.play_circle_rounded, color: colors.primary, size: 26),
          ],
        ),
      ),
    );
  }
}

/// Cookie / auth status pill row ("Signed in · cookies on", "Cookies on · not signed in", "Cookies off").
class _CookieAuthStatusPill extends StatelessWidget {
  const _CookieAuthStatusPill();

  @override
  Widget build(BuildContext context) {
    final enabled = context.select<PlatformSettingsProvider, bool>(
      (p) => p.enableCookies,
    );
    final isLoggedIn = context.select<PlatformSettingsProvider, bool>(
      (p) => p.isYouTubeLoggedIn,
    );

    if (!enabled) {
      return StatusPill.neutral(
        label: 'Cookies off',
        icon: Symbols.cookie_rounded,
        tooltip: 'Tap to turn cookies on',
        onTap: () async {
          await context.read<PlatformSettingsProvider>().setEnableCookies(true);
          if (context.mounted) {
            AeroSnack.success(context, message: 'Cookies enabled');
          }
        },
      );
    } else if (isLoggedIn) {
      return StatusPill.success(
        label: 'Signed in · cookies on',
        icon: Symbols.verified_user_rounded,
        tooltip: 'Signed in to YouTube · cookies active',
        onTap: () => context.read<NavigationProvider>().setIndex(3),
      );
    } else {
      return StatusPill.warning(
        label: 'Cookies on · not signed in',
        icon: Symbols.cookie_rounded,
        tooltip: 'Tap to sign in to YouTube',
        onTap: () {
          Navigator.pushNamed(context, '/youtube_login');
        },
      );
    }
  }
}
