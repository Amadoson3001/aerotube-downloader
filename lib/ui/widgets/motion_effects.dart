import 'package:flutter/material.dart';

import '../../core/motion/motion.dart';
import '../../models/download_item.dart';

/// One-shot spring scale (0.94 to 1) for a card whose download just completed.
///
/// Plays on a real false->true [completed] transition and, via [playOnMount],
/// for cards that appear already completed (history lists) when the completion
/// is only seconds old - the moment a finished download is actually seen.
///
/// The spring is critically damped so the pop never overshoots past 1.0 and
/// clips neighboring cards. The ticker rests at scale 1.0 and only runs for the
/// pop itself; under reduced motion / disabled motion it jumps instantly with
/// no ticker. The success haptic fires once per real completion.
class CompletionPop extends StatelessWidget {
  final bool completed;
  final bool playOnMount;
  final Widget child;

  const CompletionPop({
    super.key,
    required this.completed,
    this.playOnMount = false,
    required this.child,
  });

  /// Pop for a card in a history list whose download finished only seconds
  /// ago - the moment a finished download is actually seen. Older history
  /// items mount at rest.
  factory CompletionPop.recent(
    DownloadItem item, {
    Key? key,
    required Widget child,
  }) {
    final date = item.completedDate;
    final justFinished =
        item.status == DownloadStatus.completed &&
        date != null &&
        DateTime.now().difference(date) < const Duration(seconds: 5);
    return CompletionPop(
      key: key,
      completed: item.status == DownloadStatus.completed,
      playOnMount: justFinished,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Resolve in build so provider `select` is legal and policy changes
    // retarget the body through didUpdateWidget.
    final policy = resolveAeroMotionPolicy(context);
    return _CompletionPopBody(config: this, policy: policy);
  }
}

class _CompletionPopBody extends StatefulWidget {
  final CompletionPop config;
  final AeroMotionPolicy policy;

  const _CompletionPopBody({required this.config, required this.policy});

  @override
  State<_CompletionPopBody> createState() => _CompletionPopState();
}

class _CompletionPopState extends State<_CompletionPopBody>
    with SingleTickerProviderStateMixin {
  late final AeroSpringController _controller;
  bool _mountedPopScheduled = false;

  CompletionPop get _config => widget.config;

  @override
  void initState() {
    super.initState();
    _controller = AeroSpringController(
      vsync: this,
      value: 1.0,
      spring: widget.policy.spring(noBounce: true),
    );
    if (_config.playOnMount && _config.completed) {
      _mountedPopScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_mountedPopScheduled) return;
        _mountedPopScheduled = false;
        _triggerPop();
      });
    }
  }

  @override
  void didUpdateWidget(covariant _CompletionPopBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final policy = widget.policy;
    _controller.setSpring(
      policy.spring(noBounce: true),
      retarget: _controller.isAnimating && policy.enabled,
    );
    if (!policy.enabled) {
      _mountedPopScheduled = false;
      if (_controller.isAnimating || _controller.value != 1.0) {
        _controller.snapTo(1.0);
      }
    }
    final becameCompleted = _config.completed && !oldWidget.config.completed;
    if (becameCompleted) {
      _triggerPop();
    } else if (!_config.completed && oldWidget.config.completed) {
      // Re-queued / restarted card: reset to rest without replaying an effect.
      _mountedPopScheduled = false;
      _controller.snapTo(1.0);
    }
  }

  void _triggerPop() {
    AeroHaptics.success(context);
    final policy = widget.policy;
    if (!policy.enabled) {
      _controller.snapTo(1.0);
      return;
    }
    _controller.setSpring(policy.spring(noBounce: true));
    _controller.snapTo(0.94);
    _controller.animateTo(1.0);
  }

  @override
  void dispose() {
    _mountedPopScheduled = false;
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: _config.child,
      builder: (context, child) {
        return Transform.scale(
          scale: _controller.value.clamp(0.0, 1.0),
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }
}
