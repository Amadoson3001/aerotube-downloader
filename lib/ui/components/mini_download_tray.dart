import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/motion/motion.dart';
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
///
/// Motion:
/// - Springs in/out of its slot with a velocity-preserving dock animation
///   (interruptible when a new download starts mid-collapse).
/// - Keeps the last snapshot mounted only while collapsing, then fully
///   unmounts so there is no idle ticker or leftover height at rest.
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
    return _TrayDock(snapshot: topItem);
  }
}

class _TrayDock extends StatefulWidget {
  final _TraySnapshot? snapshot;

  const _TrayDock({required this.snapshot});

  @override
  State<_TrayDock> createState() => _TrayDockState();
}

class _TrayDockState extends State<_TrayDock> {
  _TraySnapshot? _lastSnapshot;
  bool _settledHidden = false;

  @override
  void initState() {
    super.initState();
    _lastSnapshot = widget.snapshot;
  }

  @override
  void didUpdateWidget(covariant _TrayDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.snapshot != null) {
      _lastSnapshot = widget.snapshot;
      // Re-entering while hidden remounts the spring; reset so it can animate.
      if (_settledHidden) _settledHidden = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.snapshot != null;
    final snapshot = widget.snapshot ?? _lastSnapshot;
    if (snapshot == null) {
      return const SizedBox.shrink(key: ValueKey('tray-empty'));
    }
    if (_settledHidden && !visible) {
      return const SizedBox.shrink(key: ValueKey('tray-empty'));
    }

    return AeroSpringBuilder(
      key: const ValueKey('tray-dock'),
      value: visible ? 1.0 : 0.0,
      initialValue: 0.0,
      minValue: 0.0,
      maxValue: 1.0,
      clampOutput: true,
      onSettled: () {
        if (!mounted) return;
        if (!visible && !_settledHidden) {
          setState(() => _settledHidden = true);
        }
      },
      builder: (context, progress, child) {
        final eased = Curves.easeOutCubic.transform(progress);
        return ClipRect(
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: progress,
            child: Opacity(
              opacity: eased,
              child: Transform.translate(
                offset: Offset(0, (1.0 - eased) * 14.0),
                child: child,
              ),
            ),
          ),
        );
      },
      child: _TrayContent(
        item: snapshot,
        isMobile: PlatformUtils.isMobile,
      ),
    );
  }
}

class _TrayContent extends StatelessWidget {
  final _TraySnapshot item;
  final bool isMobile;

  const _TrayContent({required this.item, required this.isMobile});

  void _pause(BuildContext context) {
    AeroHaptics.tap(context);
    if (isMobile) {
      context.read<MobileDownloadProvider>().pauseDownload(item.id);
    } else {
      context.read<DownloadProvider>().pauseDownload(item.id);
    }
  }

  void _resume(BuildContext context) {
    AeroHaptics.tap(context);
    if (isMobile) {
      context.read<MobileDownloadProvider>().resumeDownload(item.id);
    } else {
      context.read<DownloadProvider>().resumeDownload(item.id);
    }
  }

  void _cancel(BuildContext context) {
    AeroHaptics.tap(context);
    if (isMobile) {
      context.read<MobileDownloadProvider>().cancelDownload(item.id);
    } else {
      context.read<DownloadProvider>().cancelDownload(item.id);
    }
  }

  String _formatSpeed() {
    final speed = item.speed;
    if (speed <= 0) return '';
    if (speed < 1024) return '${speed.toStringAsFixed(0)} B/s';
    if (speed < 1024 * 1024) return '${(speed / 1024).toStringAsFixed(1)} KB/s';
    if (speed < 1024 * 1024 * 1024) {
      return '${(speed / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    return '${(speed / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB/s';
  }

  String _formatSubtitle() {
    final percent = (item.progress * 100).clamp(0, 100).toInt();
    final parts = <String>[];
    if (item.audioOnly) {
      parts.add('Audio');
    } else if (item.videoQuality != null && item.videoQuality!.isNotEmpty) {
      parts.add(item.videoQuality!);
    }

    if (item.status == DownloadStatus.merging) {
      parts.add(item.audioOnly ? 'Converting…' : 'Merging…');
      return parts.join(' · ');
    }
    if (item.status == DownloadStatus.queued) {
      parts.add('Queued');
      return parts.join(' · ');
    }
    if (item.status == DownloadStatus.pending) {
      parts.add('Preparing…');
      return parts.join(' · ');
    }
    if (item.status == DownloadStatus.paused) {
      parts.add('Paused');
      if (percent > 0) parts.add('$percent%');
      return parts.join(' · ');
    }

    final speed = _formatSpeed();
    if (speed.isNotEmpty) {
      parts.add(speed);
    }
    parts.add('$percent%');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final isPaused = item.status == DownloadStatus.paused;
    final isMerging = item.status == DownloadStatus.merging;
    final isQueued =
        item.status == DownloadStatus.queued ||
        item.status == DownloadStatus.pending;
    final iconSwapDuration = appMotionDuration(context, AppMotion.short);
    final accentColor = isPaused
        ? colors.warning
        : isMerging
        ? colors.info
        : colors.primary;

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
                value: isMerging
                    ? null
                    : (isPaused || isQueued)
                    ? item.progress
                    : (item.progress > 0 ? item.progress : null),
                height: 2.0,
                color: accentColor,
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
                            : isMerging
                            ? Symbols.sync_rounded
                            : Symbols.downloading_rounded,
                        size: 22,
                        color: accentColor,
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
                      // Pause / Resume toggle button (hidden while merging/converting)
                      if (!isMerging)
                        IconButton(
                          iconSize: 20,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          tooltip: isPaused ? 'Resume' : 'Pause',
                          icon: AnimatedSwitcher(
                            duration: iconSwapDuration,
                            transitionBuilder: (child, animation) =>
                                ScaleTransition(
                                  scale: animation,
                                  child: FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  ),
                                ),
                            child: Icon(
                              isPaused
                                  ? Symbols.play_arrow_rounded
                                  : Symbols.pause_rounded,
                              key: ValueKey(isPaused),
                              color: colors.onSurfaceMuted,
                            ),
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
