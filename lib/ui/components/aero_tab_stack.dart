import 'package:flutter/cupertino.dart' show CupertinoTheme;
import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';

/// Keeps every tab subtree mounted for state, but only paints the active page
/// (and, while switching, the page that is leaving).
///
/// Inactive pages are [Offstage] so they cannot show through a transparent
/// screen such as Settings. Each painted page sits on an opaque
/// [ColoredBox] matching the scaffold background.
class AeroTabTransitionStack extends StatefulWidget {
  final int index;
  final Duration duration;
  final List<Widget> children;

  const AeroTabTransitionStack({
    super.key,
    required this.index,
    required this.duration,
    required this.children,
  });

  @override
  State<AeroTabTransitionStack> createState() => _AeroTabTransitionStackState();
}

class _AeroTabTransitionStackState extends State<AeroTabTransitionStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _inCurve;
  late Animation<double> _blend;
  int? _outgoingIndex;
  int _generation = 0;
  // Lazy-mount tabs on first visit so cold start doesn't instantiate all 4
  // top-level screens (and their providers/I/O) on frame 1; once visited, keep
  // mounted so scroll position and local state are preserved across switches.
  late final Set<int> _visitedIndices;
  // Keep inactive tabs on their last palette until they become visible.
  final _tabThemes = <int, ThemeData>{};

  @override
  void initState() {
    super.initState();
    _visitedIndices = {widget.index};
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1.0,
    );
    _inCurve = CurvedAnimation(
      parent: _controller,
      curve: AppMotion.decelerate,
      reverseCurve: AppMotion.accelerate,
    );
    _blend = _inCurve;
  }

  @override
  void didUpdateWidget(covariant AeroTabTransitionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visitedIndices.add(widget.index);
    if (_controller.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    if (widget.duration == Duration.zero) {
      _outgoingIndex = null;
      _controller.value = 1.0;
      return;
    }

    if (oldWidget.index == widget.index) return;
    // Preserve the currently painted blend when reversing a quick tap.
    final reversing = widget.index == _outgoingIndex;
    final start = reversing ? 1.0 - _blend.value : 0.0;
    _blend = start == 0
        ? _inCurve
        : Tween<double>(begin: start, end: 1).animate(_inCurve);
    _outgoingIndex = oldWidget.index;
    final gen = ++_generation;
    _controller.forward(from: 0).whenComplete(() {
      if (!mounted || gen != _generation) return;
      setState(() => _outgoingIndex = null);
    });
  }

  @override
  void dispose() {
    _inCurve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final animate = widget.duration > Duration.zero;
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          _layer(index: i, background: bg, animate: animate),
      ],
    );
  }

  Widget _layer({
    required int index,
    required Color background,
    required bool animate,
  }) {
    final active = index == widget.index;
    final outgoing = index == _outgoingIndex;
    final onstage = active || outgoing;

    if (!onstage && !_visitedIndices.contains(index)) {
      return const SizedBox.shrink();
    }

    if (onstage) _tabThemes[index] = Theme.of(context);
    final Animation<double> opacity;
    // Only fade the upper layer. Fading both exposes the scaffold and
    // makes the crossfade look different depending on travel direction.
    if (!animate || _outgoingIndex == null) {
      opacity = active ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation;
    } else if (active && index > _outgoingIndex!) {
      opacity = _blend;
    } else if (outgoing && index > widget.index) {
      opacity = ReverseAnimation(_blend);
    } else {
      opacity = kAlwaysCompleteAnimation;
    }

    return Offstage(
      offstage: !onstage,
      child: TickerMode(
        enabled: active,
        child: ExcludeFocus(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: ExcludeSemantics(
              excluding: !active,
              child: FadeTransition(
                opacity: opacity,
                child: ColoredBox(
                  color: background,
                  // Theme.of also subscribes to the Cupertino palette.
                  child: CupertinoTheme(
                    data: MaterialBasedCupertinoThemeData(
                      materialTheme: _tabThemes[index]!,
                    ),
                    child: Theme(
                      data: _tabThemes[index]!,
                      child: widget.children[index],
                    ),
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
