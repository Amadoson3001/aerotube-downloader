import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import 'aero_haptics.dart';
import 'motion_policy.dart';
import 'motion_style.dart';
import 'spring_controller.dart';

typedef AeroSpringWidgetBuilder =
    Widget Function(BuildContext context, double value, Widget? child);

/// Drives [builder] with a velocity-preserving spring toward [value].
///
/// Lifecycle:
/// - Mounts already settled at [value] unless [initialValue] is provided.
/// - Retargeting mid-flight interrupts the running simulation and keeps its
///   velocity (no snap). Reversing a quick press/tap blends smoothly.
/// - Under reduced motion / disabled profiles or [snap], jumps instantly and
///   leaves no active ticker running.
class AeroSpringBuilder extends StatelessWidget {
  final double value;
  final double? initialValue;
  final AeroSpringSpec? spring;
  final bool noBounce;
  final bool snap;
  final double? minValue;
  final double? maxValue;
  final bool clampOutput;
  final VoidCallback? onSettled;
  final AeroSpringWidgetBuilder builder;
  final Widget? child;

  const AeroSpringBuilder({
    super.key,
    required this.value,
    this.initialValue,
    this.spring,
    this.noBounce = false,
    this.snap = false,
    this.minValue,
    this.maxValue,
    this.clampOutput = false,
    this.onSettled,
    required this.builder,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    // Resolve here (inside build) so provider `select` is valid and the
    // controller below reacts to policy changes through didUpdateWidget.
    final policy = resolveAeroMotionPolicy(context);
    return _AeroSpringBuilderImpl(config: this, policy: policy);
  }
}

class _AeroSpringBuilderImpl extends StatefulWidget {
  final AeroSpringBuilder config;
  final AeroMotionPolicy policy;

  const _AeroSpringBuilderImpl({required this.config, required this.policy});

  @override
  State<_AeroSpringBuilderImpl> createState() => _AeroSpringBuilderState();
}

class _AeroSpringBuilderState extends State<_AeroSpringBuilderImpl>
    with SingleTickerProviderStateMixin {
  AeroSpringController? _controller;
  late double _staticValue;
  bool _hasDependencies = false;

  AeroSpringBuilder get _config => widget.config;

  bool get _animate => !_config.snap && widget.policy.enabled;

  SpringDescription _resolveSpring() {
    final explicit = _config.spring;
    if (explicit != null) {
      return _config.noBounce
          ? explicit.criticallyDamped
          : explicit.description;
    }
    return widget.policy.spring(noBounce: _config.noBounce);
  }

  AeroSpringController _ensureController() {
    return _controller ??= AeroSpringController(
      vsync: this,
      value: _staticValue,
      spring: _resolveSpring(),
      onSettled: () => _config.onSettled?.call(),
    );
  }

  @override
  void initState() {
    super.initState();
    _staticValue = _config.initialValue ?? _config.value;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hasDependencies) return;
    _hasDependencies = true;
    final target = _config.value;
    if (!_animate ||
        _config.initialValue == null ||
        (_staticValue - target).abs() <= 1e-6) {
      _staticValue = target;
      _controller?.snapTo(target);
    } else {
      _ensureController().animateTo(target);
    }
  }

  @override
  void didUpdateWidget(covariant _AeroSpringBuilderImpl oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldConfig = oldWidget.config;
    final config = _config;
    final animate = _animate;
    final valueChanged = (oldConfig.value - config.value).abs() > 1e-9;
    final existing = _controller;

    if (existing != null) {
      existing.onSettled = () => _config.onSettled?.call();
      existing.setSpring(
        _resolveSpring(),
        retarget: animate && !valueChanged && existing.isAnimating,
      );
    }

    if (!animate) {
      _staticValue = config.value;
      if (existing != null &&
          (existing.isAnimating ||
              (existing.value - config.value).abs() > 1e-9 ||
              (existing.target - config.value).abs() > 1e-9)) {
        existing.snapTo(config.value);
      }
      return;
    }

    final currentTarget = existing?.target ?? _staticValue;
    final currentValue = existing?.value ?? _staticValue;
    final isAnimating = existing?.isAnimating ?? false;

    if (!valueChanged &&
        oldConfig.snap == config.snap &&
        (currentTarget - config.value).abs() <= 1e-6) {
      return;
    }
    if ((currentTarget - config.value).abs() > 1e-6 ||
        (!isAnimating && (currentValue - config.value).abs() > 1e-4)) {
      _staticValue = currentValue;
      _ensureController().animateTo(config.value);
    }
  }

  double _clamp(double value) {
    var out = value;
    final min = _config.minValue;
    final max = _config.maxValue;
    if (min != null && out < min) out = min;
    if (max != null && out > max) out = max;
    return out;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return _config.builder(
        context,
        _config.clampOutput ? _clamp(_staticValue) : _staticValue,
        _config.child,
      );
    }
    return AnimatedBuilder(
      animation: controller,
      child: _config.child,
      builder: (context, child) {
        final raw = controller.value;
        _staticValue = raw;
        return _config.builder(
          context,
          _config.clampOutput ? _clamp(raw) : raw,
          child,
        );
      },
    );
  }
}

/// Spring-driven scale feedback for a pressed (or hovered) control.
///
/// Press displacement is scaled by the active motion profile's
/// `pressIntensity`, so `Subtle` barely compresses, `Extra bouncy` overshoots
/// on release, and reduced/disabled profiles remove the effect entirely
/// without changing the widget tree (child state is preserved).
class SpringScale extends StatelessWidget {
  final Widget child;
  final bool pressed;
  final double pressedScale;
  final bool hovered;
  final double? hoverScale;
  final bool enabled;
  final Alignment alignment;
  final AeroSpringSpec? spring;
  final bool noBounce;

  const SpringScale({
    super.key,
    required this.child,
    this.pressed = false,
    this.pressedScale = 0.96,
    this.hovered = false,
    this.hoverScale,
    this.enabled = true,
    this.alignment = Alignment.center,
    this.spring,
    this.noBounce = false,
  });

  @override
  Widget build(BuildContext context) {
    final policy = resolveAeroMotionPolicy(context);
    var target = 1.0;
    if (enabled && policy.enabled) {
      if (pressed) {
        target = 1.0 - (1.0 - pressedScale) * policy.pressIntensity;
      } else if (hovered && hoverScale != null) {
        target = 1.0 + (hoverScale! - 1.0) * policy.pressIntensity;
      }
    }
    return AeroSpringBuilder(
      value: target,
      spring: spring,
      noBounce: noBounce,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, alignment: alignment, child: child),
      child: child,
    );
  }
}

/// Listener-driven spring scale for wrapping existing tap targets
/// ([FilledButton], [IconButton], [InkWell] rows) without competing for
/// gestures. Tracks raw pointer down/up/cancel and scales its child.
class SpringPressScale extends StatefulWidget {
  final Widget child;
  final bool enabled;
  final double pressedScale;
  final AeroSpringSpec? spring;

  const SpringPressScale({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.95,
    this.spring,
  });

  @override
  State<SpringPressScale> createState() => _SpringPressScaleState();
}

class _SpringPressScaleState extends State<SpringPressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    final next = widget.enabled && value;
    if (next == _pressed) return;
    setState(() => _pressed = next);
  }

  @override
  void didUpdateWidget(covariant SpringPressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _pressed) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.deferToChild,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: SpringScale(
        pressed: _pressed,
        pressedScale: widget.pressedScale,
        enabled: widget.enabled,
        spring: widget.spring,
        child: widget.child,
      ),
    );
  }
}

/// Self-contained tap target with spring press feedback and optional haptics.
///
/// Use where the surrounding widget does not already own an InkWell ripple;
/// for Material surfaces keep the existing InkWell and wrap it in [SpringScale]
/// fed by a [Listener].
class SpringPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final double pressedScale;
  final bool haptic;
  final AeroHapticKind hapticKind;
  final HitTestBehavior behavior;
  final AeroSpringSpec? spring;
  final bool semanticButton;

  const SpringPress({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.pressedScale = 0.96,
    this.haptic = true,
    this.hapticKind = AeroHapticKind.light,
    this.behavior = HitTestBehavior.opaque,
    this.spring,
    this.semanticButton = true,
  });

  @override
  State<SpringPress> createState() => _SpringPressState();
}

class _SpringPressState extends State<SpringPress> {
  bool _pressed = false;

  bool get _interactive =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  void _setPressed(bool value) {
    if (!_interactive || _pressed == value) return;
    setState(() => _pressed = value);
  }

  void _handleTapDown(TapDownDetails _) {
    if (!_interactive) return;
    _setPressed(true);
    if (widget.haptic) {
      AeroHaptics.fire(context, widget.hapticKind);
    }
  }

  void _handleTapUp(TapUpDetails _) => _setPressed(false);

  void _handleTapCancel() => _setPressed(false);

  @override
  void didUpdateWidget(covariant SpringPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_interactive && _pressed) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    Widget content = SpringScale(
      pressed: _pressed,
      pressedScale: widget.pressedScale,
      enabled: _interactive,
      spring: widget.spring,
      child: widget.child,
    );

    if (_interactive) {
      content = GestureDetector(
        behavior: widget.behavior,
        onTapDown: _handleTapDown,
        onTapUp: _handleTapUp,
        onTapCancel: _handleTapCancel,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: content,
      );
    }

    if (!widget.semanticButton) return content;
    return Semantics(button: true, enabled: widget.enabled, child: content);
  }
}

/// Finite one-shot entrance reveal: fades in while sliding a few pixels into
/// place. Never loops; settles at rest and stops its ticker. Under reduced
/// motion the child renders immediately at its final state.
class MotionReveal extends StatelessWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;
  final double offsetY;
  final double offsetX;
  final double beginOpacity;
  final bool animateOnMount;

  const MotionReveal({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 320),
    this.offsetY = 12.0,
    this.offsetX = 0.0,
    this.beginOpacity = 0.0,
    this.animateOnMount = true,
  });

  @override
  Widget build(BuildContext context) {
    // Resolve in build so provider `select` is legal; the body reacts to
    // policy changes in didUpdateWidget.
    final policy = resolveAeroMotionPolicy(context);
    return _MotionRevealImpl(config: this, policy: policy);
  }
}

class _MotionRevealImpl extends StatefulWidget {
  final MotionReveal config;
  final AeroMotionPolicy policy;

  const _MotionRevealImpl({required this.config, required this.policy});

  @override
  State<_MotionRevealImpl> createState() => _MotionRevealState();
}

class _MotionRevealState extends State<_MotionRevealImpl>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _started = false;

  MotionReveal get _config => widget.config;

  Duration get _total => _config.delay + _config.duration;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.policy.scale(_total),
      value: 0.0,
    );
  }

  void _applyPolicy() {
    final policy = widget.policy;
    final scaled = policy.scale(_total);
    if (!policy.enabled) {
      if (_controller.value != 1.0) {
        _controller.stop();
        _controller.value = 1.0;
      }
      _controller.duration = scaled;
      return;
    }
    _controller.duration = scaled;
    if (_started) return;
    _started = true;
    if (!_config.animateOnMount) {
      _controller.value = 1.0;
      return;
    }
    if (_controller.duration == Duration.zero) {
      _controller.value = 1.0;
      return;
    }
    // If the delay already elapsed while the motion style was changing,
    // jump straight to the final state instead of replaying the reveal.
    if (_controller.value >= 1.0) return;
    _controller.forward(from: 0.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _applyPolicy();
  }

  @override
  void didUpdateWidget(covariant _MotionRevealImpl oldWidget) {
    super.didUpdateWidget(oldWidget);
    _applyPolicy();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: _config.child,
      builder: (context, child) {
        final raw = _controller.value;
        final totalMicros = _total.inMicroseconds;
        final delayMicros = _config.delay.inMicroseconds;
        final double progress;
        if (totalMicros <= 0 || raw >= 1.0) {
          progress = 1.0;
        } else {
          final delayFraction = delayMicros / totalMicros;
          final span = 1.0 - delayFraction;
          progress = span <= 0
              ? 1.0
              : ((raw - delayFraction) / span).clamp(0.0, 1.0);
        }
        final curved = AppMotion.decelerate.transform(progress);

        final dx = _config.offsetX * (1.0 - curved);
        final dy = _config.offsetY * (1.0 - curved);
        // Keep both wrappers mounted at rest. Removing either one would
        // recreate stateful descendants just as their entrance settles.
        final opacity =
            _config.beginOpacity + (1.0 - _config.beginOpacity) * curved;
        return Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(dx, dy), child: child),
        );
      },
    );
  }
}

/// Shared stagger configuration for a group of [MotionStaggerItem] children.
class MotionStaggerScope extends InheritedWidget {
  final Duration step;
  final Duration initialDelay;

  const MotionStaggerScope({
    super.key,
    this.step = const Duration(milliseconds: 40),
    this.initialDelay = Duration.zero,
    required super.child,
  });

  static MotionStaggerScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<MotionStaggerScope>();
  }

  @override
  bool updateShouldNotify(MotionStaggerScope oldWidget) {
    return oldWidget.step != step || oldWidget.initialDelay != initialDelay;
  }
}

/// A [MotionReveal] whose delay is derived from its index in the nearest
/// [MotionStaggerScope]. Finite and bounded so lists settle quickly.
class MotionStaggerItem extends StatelessWidget {
  final int index;
  final Widget child;
  final Duration duration;
  final double offsetY;
  final double offsetX;
  final Duration? delayOverride;
  final bool animateOnMount;

  const MotionStaggerItem({
    super.key,
    required this.index,
    required this.child,
    this.duration = const Duration(milliseconds: 300),
    this.offsetY = 12.0,
    this.offsetX = 0.0,
    this.delayOverride,
    this.animateOnMount = true,
  });

  @override
  Widget build(BuildContext context) {
    final scope = MotionStaggerScope.maybeOf(context);
    final step = scope?.step ?? Duration.zero;
    final base = scope?.initialDelay ?? Duration.zero;
    final cappedIndex = index.clamp(0, 8);
    final delay = delayOverride ?? base + step * cappedIndex;
    return MotionReveal(
      delay: delay,
      duration: duration,
      offsetY: offsetY,
      offsetX: offsetX,
      animateOnMount: animateOnMount,
      child: child,
    );
  }
}

/// Fade + slide switcher for inline content swaps (status lines, inline
/// errors). Uses [aeroFillSwitcherLayout] only when requested so callers keep
/// their own layout behavior.
class AeroMotionSwitcher extends StatelessWidget {
  final Widget? child;
  final Duration duration;
  final Offset slideOffset;
  final bool fill;
  final AlignmentGeometry alignment;
  final bool clip;

  const AeroMotionSwitcher({
    super.key,
    required this.child,
    this.duration = AppMotion.medium,
    this.slideOffset = const Offset(0, 0.08),
    this.fill = false,
    this.alignment = AlignmentDirectional.topStart,
    this.clip = true,
  });

  @override
  Widget build(BuildContext context) {
    final effective = appMotionDuration(context, duration);
    if (effective == Duration.zero) return child ?? const SizedBox.shrink();

    return AnimatedSwitcher(
      duration: effective,
      switchInCurve: AppMotion.decelerate,
      switchOutCurve: AppMotion.accelerate,
      layoutBuilder: fill
          ? aeroFillSwitcherLayout
          : (current, previous) => Stack(
              alignment: alignment,
              clipBehavior: clip ? Clip.hardEdge : Clip.none,
              children: [
                ...previous.map(
                  (child) =>
                      IgnorePointer(child: ExcludeSemantics(child: child)),
                ),
                if (current != null) current,
              ],
            ),
      transitionBuilder: (child, animation) {
        final fade = FadeTransition(opacity: animation, child: child);
        if (slideOffset == Offset.zero) return fade;
        return SlideTransition(
          position: Tween<Offset>(
            begin: slideOffset,
            end: Offset.zero,
          ).animate(animation),
          child: fade,
        );
      },
      child: child,
    );
  }
}

/// Text that smoothly counts to [value] using a critically damped spring.
/// Starts at the current value (no counting from zero on mount) and snaps
/// instantly when motion is disabled.
class MotionNumber extends StatelessWidget {
  final double value;
  final String Function(double value) formatter;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  const MotionNumber({
    super.key,
    required this.value,
    required this.formatter,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
  });

  @override
  Widget build(BuildContext context) {
    final policy = resolveAeroMotionPolicy(context);
    return AeroSpringBuilder(
      value: value,
      noBounce: true,
      snap: !policy.enabled,
      builder: (context, animated, _) => Text(
        formatter(animated),
        style: style,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: overflow,
      ),
    );
  }
}
