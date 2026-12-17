import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/tokens/colors.dart';
import '../../core/theme/tokens/typography.dart';
import '../../core/utils/platform_utils.dart';
import '../../models/download_item.dart';
import '../../providers/download_provider.dart';
import '../../providers/mobile_download_provider.dart';
import '../../providers/navigation_provider.dart';
import '../components/aero_progress.dart';

typedef _TraySnapshot = ({
  String id,
  String title,
  DownloadStatus status,
  double progress,
  double speed,
  bool audioOnly,
  String? videoQuality,
});

_TraySnapshot? _snapshotFirst(DownloadItem? d) {
  if (d == null) return null;
  return (
    id: d.id,
    title: d.title,
    status: d.status,
    progress: d.progress,
    speed: d.speed,
    audioOnly: d.audioOnly,
    videoQuality: d.videoQuality,
  );
}

/// Persistent 56 dp mini download tray docked above bottom nav (on Android / mobile)
/// or docked at the bottom of the main content column (on Windows / desktop).
///
/// Shows top active download, thin progress line, and pause/cancel button.
/// Tap anywhere on the tray navigates to the Library tab (index 2).
class MiniDownloadTray extends StatelessWidget {
  const MiniDownloadTray({super.key});

  @override
  Widget build(BuildContext context) {
    final _TraySnapshot? topItem;
    if (PlatformUtils.isMobile) {
      topItem = context.select<MobileDownloadProvider, _TraySnapshot?>(
        (p) => _snapshotFirst(p.firstActiveDownload),
      );
    } else {
      topItem = context.select<DownloadProvider, _TraySnapshot?>(
        (p) => _snapshotFirst(p.firstActiveDownload),
      );
    }

    final Widget trayChild;
    if (topItem == null) {
      trayChild = const SizedBox.shrink(key: ValueKey('tray-empty'));
    } else {
      trayChild = _TrayContent(
        key: const ValueKey('tray-active'),
        item: topItem,
        isMobile: PlatformUtils.isMobile,
      );
    }

    final duration = appMotionDuration(context, AppMotion.medium);
    if (duration == Duration.zero) {
      return trayChild;
    }

    // Size and opacity share one timeline, including when the last item exits.
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: AppMotion.emphasized,
      switchOutCurve: AppMotion.emphasized,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.bottomCenter,
        children: [
          for (final child in previous)
            IgnorePointer(child: ExcludeSemantics(child: child)),
          if (current != null) current,
        ],
      ),
      transitionBuilder: (child, animation) => SizeTransition(
        sizeFactor: animation,
        alignment: Alignment.topCenter,
        child: FadeTransition(opacity: animation, child: child),
      ),
      child: trayChild,
    );
  }
}

class _TrayContent extends StatelessWidget {
  final _TraySnapshot item;
  final bool isMobile;

  const _TrayContent({
    super.key,
    required this.item,
    required this.isMobile,
  });

  void _pause(BuildContext context) {
    if (isMobile) {
      context.read<MobileDownloadProvider>().pauseDownload(item.id);
    } else {
      context.read<DownloadProvider>().pauseDownload(item.id);
    }
  }

  void _resume(BuildContext context) {
    if (isMobile) {
      context.read<MobileDownloadProvider>().resumeDownload(item.id);
    } else {
      context.read<DownloadProvider>().resumeDownload(item.id);
    }
  }

  void _cancel(BuildContext context) {
    if (isMobile) {
      context.read<MobileDownloadProvider>().cancelDownload(item.id);
    } else {
      context.read<DownloadProvider>().cancelDownload(item.id);
    }
  }

  String _formatSubtitle() {
    final speed = item.speed > 0
        ? '${(item.speed / (1024 * 1024)).toStringAsFixed(1)} MB/s'
        : null;
    final percent = (item.progress * 100).clamp(0, 100).toInt();

    final parts = <String>[];
    if (item.audioOnly) {
      parts.add('Audio');
    } else if (item.videoQuality != null && item.videoQuality!.isNotEmpty) {
      parts.add(item.videoQuality!);
    }

    if (item.status == DownloadStatus.paused) {
      parts.add('Paused');
    } else if (item.status == DownloadStatus.merging) {
      parts.add('Merging');
    } else if (speed != null) {
      parts.add(speed);
    }

    parts.add('$percent%');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final isPaused = item.status == DownloadStatus.paused;
    final isQueued =
        item.status == DownloadStatus.queued ||
        item.status == DownloadStatus.pending;

    return Material(
      color: colors.surface1,
      child: InkWell(
        onTap: () {
          context.read<NavigationProvider>().switchToLibrary();
        },
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: colors.outline, width: 0.5),
              bottom: BorderSide(color: colors.outline, width: 0.5),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Thin progress line at the very top of the tray.
              // Keep determinate 0.0 for paused/queued items so idle queues
              // don't spin a continuous 60/120fps indeterminate shimmer.
              AeroProgress(
                value: (isPaused || isQueued)
                    ? item.progress
                    : (item.progress > 0 ? item.progress : null),
                height: 2.0,
                color: isPaused ? colors.warning : colors.primary,
                backgroundColor: colors.surface3.withValues(alpha: 0.3),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 53),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 2,
                  ),
                  child: Row(
                    children: [
                      // Status or download icon
                      Icon(
                        isPaused
                            ? Symbols.pause_circle_filled_rounded
                            : Symbols.downloading_rounded,
                        size: 22,
                        color: isPaused ? colors.warning : colors.primary,
                      ),
                      const SizedBox(width: 12),
                      // Title and status line
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AeroText.bodySm.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colors.onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _formatSubtitle(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AeroText.caption
                                  .copyWith(color: colors.onSurfaceMuted)
                                  .withTabularFigures(),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Pause / Resume toggle button
                      IconButton(
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        tooltip: isPaused ? 'Resume' : 'Pause',
                        icon: Icon(
                          isPaused
                              ? Symbols.play_arrow_rounded
                              : Symbols.pause_rounded,
                          color: colors.onSurfaceMuted,
                        ),
                        onPressed: () =>
                            isPaused ? _resume(context) : _pause(context),
                      ),
                      // Cancel button
                      IconButton(
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        tooltip: 'Cancel',
                        icon: Icon(
                          Symbols.close_rounded,
                          color: colors.onSurfaceMuted,
                        ),
                        onPressed: () => _cancel(context),
                      ),
                    ],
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
