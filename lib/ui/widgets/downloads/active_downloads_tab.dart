import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../models/download_item.dart';
import '../../../providers/download_provider.dart';
import '../../../providers/mobile_download_provider.dart';
import '../../../providers/navigation_provider.dart';
import '../../../core/motion/motion.dart';
import '../../../core/utils/platform_utils.dart';
import '../../../core/theme/tokens/spacing.dart';
import '../../components/empty_state.dart';
import '../download_item_card.dart';

class ActiveDownloadsTab extends StatelessWidget {
  const ActiveDownloadsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final List<String> downloads = PlatformUtils.isMobile
        ? context.select<MobileDownloadProvider, List<String>>(
            (p) => p.activeDownloadIds,
          )
        : context.select<DownloadProvider, List<String>>(
            (p) => p.activeDownloadIds,
          );

    if (downloads.isEmpty) {
      return EmptyState(
        icon: Symbols.download_rounded,
        title: 'No active downloads',
        description:
            'Add a video URL on Home and your transfer progress will appear here.',
        actionLabel: 'Go to Home',
        onAction: () => context.read<NavigationProvider>().switchToHome(),
      );
    }

    return ListView.builder(
      scrollCacheExtent: const ScrollCacheExtent.pixels(400),
      padding: const EdgeInsets.symmetric(
        horizontal: AeroSpace.lg,
        vertical: AeroSpace.sm,
      ),
      itemCount: downloads.length,
      itemBuilder: (context, index) =>
          _ActiveRow(key: ValueKey(downloads[index]), id: downloads[index]),
    );
  }
}

// Keep each subscription outside the sliver builder so a progress tick
// only rebuilds the row whose DownloadItem was replaced.
class _ActiveRow extends StatelessWidget {
  const _ActiveRow({required this.id, required super.key});
  final String id;

  @override
  Widget build(BuildContext context) {
    Widget buildCard(DownloadItem item, Widget Function() card) {
      return MotionReveal(
        offsetY: 8,
        duration: const Duration(milliseconds: 280),
        child: card(),
      );
    }

    if (PlatformUtils.isMobile) {
      final item = context.select<MobileDownloadProvider, DownloadItem?>(
        (p) => p.activeDownloadById(id),
      );
      if (item == null) return const SizedBox.shrink();
      final provider = context.read<MobileDownloadProvider>();
      return buildCard(
        item,
        () => DownloadItemCard(
          item: item,
          onCancel: () => provider.cancelDownload(id),
          onPause: () => provider.pauseDownload(id),
          onResume: () => provider.resumeDownload(id),
          onRetry: () => provider.retryDownload(id),
        ),
      );
    }
    final item = context.select<DownloadProvider, DownloadItem?>(
      (p) => p.activeDownloadById(id),
    );
    if (item == null) return const SizedBox.shrink();
    final provider = context.read<DownloadProvider>();
    return buildCard(
      item,
      () => DownloadItemCard(
        item: item,
        onCancel: () => provider.cancelDownload(id),
        onPause: () => provider.pauseDownload(id),
        onResume: () => provider.resumeDownload(id),
        onRetry: () => provider.retryDownload(id),
      ),
    );
  }
}
