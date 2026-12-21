import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'app_motion.dart';

/// Fade the last painted frame over the live navigator. MaterialApp installs
/// the final theme once, so theme consumers don't rebuild on every tick.
class AeroThemeTransition extends StatelessWidget {
  const AeroThemeTransition({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _ThemeFade(
    background: Theme.of(context).scaffoldBackgroundColor,
    size: MediaQuery.sizeOf(context),
    ratio: MediaQuery.devicePixelRatioOf(context),
    duration: appMotionDuration(context, AppMotion.medium),
    child: child,
  );
}

class _ThemeFade extends StatefulWidget {
  const _ThemeFade({
    required this.background,
    required this.size,
    required this.ratio,
    required this.duration,
    required this.child,
  });

  final Color background;
  final Size size;
  final double ratio;
  final Duration duration;
  final Widget child;

  @override
  State<_ThemeFade> createState() => _AeroThemeTransitionState();
}

class _AeroThemeTransitionState extends State<_ThemeFade>
    with SingleTickerProviderStateMixin {
  final _boundary = GlobalKey();
  late final _controller = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) setState(_clear);
    });
  late final _opacity = _controller
      .drive(CurveTween(curve: Curves.easeOutQuad))
      .drive(Tween(begin: 1.0, end: 0.0));
  ui.Image? _frame;
  void _clear() {
    _frame?.dispose();
    _frame = null;
  }

  @override
  void didUpdateWidget(_ThemeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    final duration = widget.duration;
    final resized =
        widget.size != oldWidget.size || widget.ratio != oldWidget.ratio;
    if (resized || duration == Duration.zero) {
      _controller.stop();
      _clear();
      return;
    }
    if (widget.background == oldWidget.background) return;

    final box = _boundary.currentContext?.findRenderObject() as _FrameBoundary?;
    if (box == null || !box.hasSize || box.size.isEmpty) return;
    // Include any partially faded frame on interruption. Bound the temporary
    // texture to roughly 12 MiB even on high-DPI desktops.
    final pixels = box.size.width * box.size.height;
    final frame = box.previousFrame(
      pixelRatio: math.min(widget.ratio, math.sqrt(3000000 / pixels)),
    );
    _clear();
    if (frame == null) return;
    _frame = frame;
    _controller
      ..duration = duration
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _FrameCapture(
      key: _boundary,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: widget.child),
          if (_frame != null)
            IgnorePointer(
              child: RawImage(
                image: _frame,
                fit: BoxFit.fill,
                opacity: _opacity,
              ),
            ),
        ],
      ),
    );
  }
}

class _FrameCapture extends SingleChildRenderObjectWidget {
  const _FrameCapture({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _FrameBoundary();
}

class _FrameBoundary extends RenderRepaintBoundary {
  // A tick can already have scheduled a repaint during build. Snapshot the
  // retained layer from the previous paint, before this frame replaces it.
  ui.Image? previousFrame({required double pixelRatio}) {
    final previous = layer;
    if (previous is! OffsetLayer || !previous.attached) return null;
    return previous.toImageSync(Offset.zero & size, pixelRatio: pixelRatio);
  }
}
