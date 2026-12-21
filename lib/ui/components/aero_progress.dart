import 'package:flutter/material.dart';

import '../../core/motion/motion.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/tokens/colors.dart';
import '../../core/theme/tokens/radius.dart';

/// A sleek 4 px linear progress indicator featuring the Aero design language.
///
/// Highlights:
/// - 4 px default track height with full radius (999).
/// - Primary fill with a faint glow at the progress head for determinate progress.
/// - Smooth shimmer sweep for indeterminate state.
/// - Integrated motion duration scaling honoring user/OS reduced motion.
class AeroProgress extends StatefulWidget {
  /// Progress value between 0.0 and 1.0, or null for indeterminate.
  final double? value;

  /// Height of the progress track. Defaults to 4.0 px.
  final double height;

  /// Custom bar color. Defaults to [AeroColors.primary].
  final Color? color;

  /// Custom track background color. Defaults to [AeroColors.surface3].
  final Color? backgroundColor;

  /// Custom glow color at the head of the progress. Defaults to [AeroColors.primaryGlow].
  final Color? glowColor;

  /// Optional custom border radius. Defaults to [AeroRadius.fullBorderRadius].
  final BorderRadius? borderRadius;

  /// Semantics label for accessibility screen readers.
  final String? semanticsLabel;

  /// Semantics value for accessibility screen readers.
  final String? semanticsValue;

  const AeroProgress({
    super.key,
    this.value,
    this.height = 4.0,
    this.color,
    this.backgroundColor,
    this.glowColor,
    this.borderRadius,
    this.semanticsLabel,
    this.semanticsValue,
  });

  @override
  State<AeroProgress> createState() => _AeroProgressState();
}

class _AeroProgressState extends State<AeroProgress>
    with SingleTickerProviderStateMixin {
  // Lazily allocated only when value == null (indeterminate) so determinate
  // download bars don't allocate an unused AnimationController + Ticker.
  AnimationController? _shimmerController;
  bool _wantsShimmer = false;
  bool _shimmerSyncScheduled = false;

  /// Controller listeners must not fire during build. Starting or stopping
  /// the shimmer is deferred to the next frame.
  void _requestShimmer(bool run) {
    final isAnimating = _shimmerController?.isAnimating ?? false;
    if (_wantsShimmer == run && isAnimating == run) return;
    _wantsShimmer = run;
    if (_shimmerSyncScheduled) return;
    _shimmerSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _shimmerSyncScheduled = false;
      if (!mounted) return;
      if (_wantsShimmer) {
        final ctrl = _shimmerController ??= AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 1400),
        );
        if (!ctrl.isAnimating) {
          ctrl.repeat();
          setState(() {});
        }
      } else if (_shimmerController?.isAnimating == true) {
        _shimmerController!.stop();
      }
    });
  }

  @override
  void dispose() {
    _shimmerController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final primaryColor = widget.color ?? colors.primary;
    final trackColor = widget.backgroundColor ?? colors.surface3;
    final glow = widget.glowColor ?? colors.primaryGlow;
    final isIndeterminate = widget.value == null;
    final motionEnabled =
        appMotionDuration(context, AppMotion.short) != Duration.zero;
    _requestShimmer(isIndeterminate && motionEnabled);

    final semanticValueString =
        widget.semanticsValue ??
        (widget.value != null ? '${(widget.value! * 100).toInt()}%' : null);

    return Semantics(
      label: widget.semanticsLabel ?? 'Download progress',
      value: semanticValueString,
      child: SizedBox(
        height: widget.height,
        child: isIndeterminate
            ? _buildIndeterminateTrack(trackColor, primaryColor, glow)
            : _buildDeterminateTrack(context, trackColor, primaryColor, glow),
      ),
    );
  }

  Widget _buildIndeterminateTrack(
    Color trackColor,
    Color activeColor,
    Color glowColor,
  ) {
    final effectiveDuration = appMotionDuration(
      context,
      const Duration(milliseconds: 1400),
    );

    final shimmerCtrl = _shimmerController;
    if (effectiveDuration == Duration.zero || shimmerCtrl == null) {
      // A steady tint indicates activity without implying 50% completion.
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            activeColor.withValues(alpha: 0.45),
            trackColor,
          ),
          borderRadius: widget.borderRadius ?? AeroRadius.fullBorderRadius,
        ),
        child: const SizedBox.expand(),
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: shimmerCtrl,
        builder: (context, child) {
          return CustomPaint(
            size: Size.infinite,
            painter: _IndeterminateShimmerPainter(
              animationValue: shimmerCtrl.value,
              trackColor: trackColor,
              shimmerColor: activeColor,
              glowColor: glowColor,
            ),
          );
        },
      ),
    );
  }

  Widget _buildDeterminateTrack(
    BuildContext context,
    Color trackColor,
    Color activeColor,
    Color glowColor,
  ) {
    final targetValue = (widget.value ?? 0.0).clamp(0.0, 1.0);
    final policy = resolveAeroMotionPolicy(context);

    // Smooth, velocity-preserving progress: retargeting mid-flight continues
    // from the current value instead of restarting. Critically damped so the
    // bar never overshoots or moves backwards; settles with no active ticker.
    return RepaintBoundary(
      child: AeroSpringBuilder(
        value: targetValue,
        noBounce: true,
        snap: !policy.enabled,
        minValue: 0.0,
        maxValue: 1.0,
        clampOutput: true,
        builder: (context, animatedValue, _) {
          return CustomPaint(
            size: Size.infinite,
            painter: _DeterminateProgressPainter(
              progress: animatedValue,
              trackColor: trackColor,
              activeColor: activeColor,
              glowColor: glowColor,
            ),
          );
        },
      ),
    );
  }
}

class _DeterminateProgressPainter extends CustomPainter {
  static final Paint _trackPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _activePaint = Paint()..style = PaintingStyle.fill;
  static final Paint _glowPaint = Paint()..style = PaintingStyle.fill;

  final double progress;
  final Color trackColor;
  final Color activeColor;
  final Color glowColor;

  _DeterminateProgressPainter({
    required this.progress,
    required this.trackColor,
    required this.activeColor,
    required this.glowColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final radius = Radius.circular(size.height / 2);
    final trackRRect = RRect.fromRectAndRadius(rect, radius);

    // Track background
    _trackPaint.color = trackColor;
    canvas.drawRRect(trackRRect, _trackPaint);

    if (progress <= 0.0) return;

    final fillWidth = (size.width * progress).clamp(0.0, size.width);
    final activeRect = Rect.fromLTWH(0, 0, fillWidth, size.height);
    final activeRRect = RRect.fromRectAndRadius(activeRect, radius);

    canvas.save();
    canvas.clipRRect(trackRRect);

    // Active progress fill
    _activePaint.color = activeColor;
    canvas.drawRRect(activeRRect, _activePaint);

    // Faint glow at the head (lightweight translucent circle without MaskFilter.blur)
    if (fillWidth > 2.0 && fillWidth < size.width) {
      _glowPaint.color = glowColor.withValues(alpha: 0.35);
      canvas.drawCircle(
        Offset(fillWidth, size.height / 2),
        size.height * 1.2,
        _glowPaint,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DeterminateProgressPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.glowColor != glowColor;
  }
}

class _IndeterminateShimmerPainter extends CustomPainter {
  static final Paint _trackPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _shimmerPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _glowPaint = Paint()..style = PaintingStyle.fill;

  final double animationValue;
  final Color trackColor;
  final Color shimmerColor;
  final Color glowColor;

  _IndeterminateShimmerPainter({
    required this.animationValue,
    required this.trackColor,
    required this.shimmerColor,
    required this.glowColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final radius = Radius.circular(size.height / 2);
    final trackRRect = RRect.fromRectAndRadius(rect, radius);

    // Draw track
    _trackPaint.color = trackColor;
    canvas.drawRRect(trackRRect, _trackPaint);

    canvas.save();
    canvas.clipRRect(trackRRect);

    // Calculate shimmer band (width is 45% of total width)
    final bandWidth = size.width * 0.45;
    final totalDistance = size.width + bandWidth;
    final currentLeft = (animationValue * totalDistance) - bandWidth;

    final bandRect = Rect.fromLTWH(currentLeft, 0, bandWidth, size.height);

    final gradient = LinearGradient(
      colors: [
        shimmerColor.withValues(alpha: 0.0),
        shimmerColor.withValues(alpha: 0.4),
        shimmerColor,
        shimmerColor.withValues(alpha: 0.4),
        shimmerColor.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.25, 0.5, 0.75, 1.0],
    );

    _shimmerPaint.shader = gradient.createShader(bandRect);
    canvas.drawRect(bandRect, _shimmerPaint);

    // Subtle glow at the head (lightweight translucent circle without MaskFilter.blur)
    final headX = currentLeft + bandWidth * 0.75;
    if (headX > 0 && headX < size.width) {
      _glowPaint.color = glowColor.withValues(alpha: 0.35);
      canvas.drawCircle(Offset(headX, size.height / 2), size.height, _glowPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _IndeterminateShimmerPainter oldDelegate) {
    return oldDelegate.animationValue != animationValue ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.shimmerColor != shimmerColor ||
        oldDelegate.glowColor != glowColor;
  }
}
