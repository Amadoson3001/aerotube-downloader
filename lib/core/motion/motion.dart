/// Shared spring-physics motion engine.
///
/// Public entry points:
/// - [AeroMotionStyle] profiles (`Subtle`, `Bouncy`, `Extra bouncy`,
///   `Reduced motion`, `Disabled`).
/// - [AeroMotionPolicy] / [resolveAeroMotionPolicy] for effective motion and
///   haptic gating.
/// - [AeroSpringController] velocity-preserving spring driver.
/// - [AeroSpringBuilder], [SpringScale], [SpringPress], [MotionReveal],
///   [MotionStaggerScope], [MotionStaggerItem], [AeroMotionSwitcher] and
///   [MotionNumber] reusable motion primitives.
library;

export 'aero_haptics.dart';
export 'motion_policy.dart';
export 'motion_style.dart';
export 'motion_widgets.dart';
export 'spring_controller.dart';
