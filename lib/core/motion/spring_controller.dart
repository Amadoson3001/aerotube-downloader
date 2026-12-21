import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';

/// Velocity-preserving spring driver built on [AnimationController.unbounded].
///
/// Unlike `AnimationController.animateTo`, retargeting mid-flight starts a new
/// [SpringSimulation] from the current value and velocity, so rapid taps,
/// reversals, or progress updates continue smoothly instead of snapping.
class AeroSpringController extends ChangeNotifier {
  AeroSpringController({
    required TickerProvider vsync,
    required double value,
    required SpringDescription spring,
    this.onSettled,
  }) : _controller = AnimationController.unbounded(vsync: vsync, value: value),
       _spring = spring,
       _target = value {
    _controller.addListener(_handleValueChanged);
    _controller.addStatusListener(_handleStatusChanged);
  }

  static const Tolerance _tolerance = Tolerance(
    distance: 0.0001,
    velocity: 0.01,
  );

  final AnimationController _controller;
  SpringDescription _spring;
  double _target;
  bool _disposed = false;
  bool _snapping = false;

  /// Called once each time a spring settles on its target.
  VoidCallback? onSettled;

  double get value => _controller.value;

  /// Current velocity in units per second (zero while at rest).
  double get velocity => _controller.isAnimating ? _controller.velocity : 0.0;

  double get target => _target;

  bool get isAnimating => _controller.isAnimating;

  SpringDescription get spring => _spring;

  void _handleValueChanged() {
    if (!_disposed) notifyListeners();
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (_disposed || _snapping) return;
    if (status == AnimationStatus.completed) {
      final settledValue = _target;
      if ((_controller.value - settledValue).abs() > 1e-6) {
        _snapping = true;
        _controller.value = settledValue;
        _snapping = false;
      }
      onSettled?.call();
    }
  }

  /// Updates the spring shape. When [retarget] is true and a simulation is
  /// running, continues toward the existing target with the new spring while
  /// preserving the current velocity.
  void setSpring(SpringDescription next, {bool retarget = true}) {
    if (_sameSpring(_spring, next)) return;
    _spring = next;
    if (retarget && _controller.isAnimating) {
      final currentVelocity = _controller.velocity;
      final simulation = SpringSimulation(
        _spring,
        _controller.value,
        _target,
        currentVelocity,
      )..tolerance = _tolerance;
      _controller.animateWith(simulation);
    }
  }

  /// Animates toward [next] using the current spring, preserving any existing
  /// velocity. Calling this while already animating produces a seamless
  /// interruption/reversal without restarting from rest.
  void animateTo(double next, {double? initialVelocity}) {
    if (!next.isFinite) return;
    final currentVelocity = initialVelocity ?? velocity;
    final current = _controller.value;
    if ((current - next).abs() < 1e-6 && currentVelocity.abs() < 1e-2) {
      _target = next;
      if (_controller.isAnimating) _controller.stop();
      return;
    }
    _target = next;
    final simulation = SpringSimulation(_spring, current, next, currentVelocity)
      ..tolerance = _tolerance;
    _controller.animateWith(simulation);
  }

  /// Jumps immediately to [next] and stops any running ticker.
  void snapTo(double next) {
    if (!next.isFinite) return;
    _target = next;
    if (_controller.isAnimating) _controller.stop();
    if ((_controller.value - next).abs() > 1e-9) {
      _controller.value = next;
    }
  }

  /// Freezes the current value without settling on the previous target.
  void stop() {
    if (_controller.isAnimating) _controller.stop();
    _target = _controller.value;
  }

  static bool _sameSpring(SpringDescription a, SpringDescription b) {
    return a.mass == b.mass &&
        a.stiffness == b.stiffness &&
        a.damping == b.damping;
  }

  @override
  void dispose() {
    _disposed = true;
    onSettled = null;
    _controller.removeListener(_handleValueChanged);
    _controller.removeStatusListener(_handleStatusChanged);
    _controller.dispose();
    super.dispose();
  }
}
