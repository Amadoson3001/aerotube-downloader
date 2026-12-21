import 'package:flutter/physics.dart';

/// A spring description paired with the visual intensity for a profile.
///
/// Higher stiffness settles faster; lower [dampingRatio] adds bounce.
class AeroSpringSpec {
  final double mass;
  final double stiffness;
  final double dampingRatio;

  const AeroSpringSpec({
    required this.stiffness,
    required this.dampingRatio,
    this.mass = 1.0,
  }) : assert(mass > 0),
       assert(stiffness > 0),
       assert(dampingRatio > 0);

  SpringDescription get description => SpringDescription.withDampingRatio(
    mass: mass,
    stiffness: stiffness,
    ratio: dampingRatio,
  );

  /// Critically damped variant for progress bars and other values that must
  /// not overshoot or move backwards.
  SpringDescription get criticallyDamped => SpringDescription.withDampingRatio(
    mass: mass,
    stiffness: stiffness,
    ratio: 1.0,
  );

  AeroSpringSpec withDampingRatio(double ratio) =>
      AeroSpringSpec(mass: mass, stiffness: stiffness, dampingRatio: ratio);

  AeroSpringSpec scaled({double stiffnessScale = 1.0, double? dampingRatio}) =>
      AeroSpringSpec(
        mass: mass,
        stiffness: stiffness * stiffnessScale,
        dampingRatio: dampingRatio ?? this.dampingRatio,
      );
}

/// User-selectable motion profiles.
///
/// Durations and curves remain the shared [AppMotion] tokens; this profile
/// scales them and chooses the spring used by tactile/elastic controls.
enum AeroMotionStyle {
  subtle(
    storageKey: 'subtle',
    label: 'Subtle',
    description: 'Quick, calm springs with almost no bounce.',
    spring: AeroSpringSpec(stiffness: 560, dampingRatio: 0.84),
    durationScale: 0.82,
    pressIntensity: 0.6,
  ),
  bouncy(
    storageKey: 'bouncy',
    label: 'Bouncy',
    description: 'Playful, interruptible springs with gentle overshoot.',
    spring: AeroSpringSpec(stiffness: 420, dampingRatio: 0.64),
    durationScale: 1.0,
    pressIntensity: 1.0,
  ),
  extraBouncy(
    storageKey: 'extra_bouncy',
    label: 'Extra bouncy',
    description: 'Loose, lively springs with pronounced bounce.',
    spring: AeroSpringSpec(stiffness: 300, dampingRatio: 0.46),
    durationScale: 1.12,
    pressIntensity: 1.35,
  ),
  reduced(
    storageKey: 'reduced',
    label: 'Reduced motion',
    description: 'Removes spatial motion and bounce; changes apply instantly.',
    spring: AeroSpringSpec(stiffness: 500, dampingRatio: 1.0),
    durationScale: 0.0,
    pressIntensity: 0.0,
  ),
  disabled(
    storageKey: 'disabled',
    label: 'Disabled',
    description: 'Turns off app motion. Controls still respond instantly.',
    spring: AeroSpringSpec(stiffness: 500, dampingRatio: 1.0),
    durationScale: 0.0,
    pressIntensity: 0.0,
  );

  const AeroMotionStyle({
    required this.storageKey,
    required this.label,
    required this.description,
    required this.spring,
    required this.durationScale,
    required this.pressIntensity,
  });

  final String storageKey;
  final String label;
  final String description;
  final AeroSpringSpec spring;

  /// Multiplier applied to [AppMotion] duration tokens.
  final double durationScale;

  /// Multiplier for press-feedback displacement. `0` removes scale feedback.
  final double pressIntensity;

  static const AeroMotionStyle defaultStyle = AeroMotionStyle.bouncy;

  /// Profiles that allow animated transitions.
  static const List<AeroMotionStyle> activeStyles = <AeroMotionStyle>[
    AeroMotionStyle.subtle,
    AeroMotionStyle.bouncy,
    AeroMotionStyle.extraBouncy,
  ];

  bool get allowsMotion =>
      this == AeroMotionStyle.subtle ||
      this == AeroMotionStyle.bouncy ||
      this == AeroMotionStyle.extraBouncy;

  /// True for profiles that keep spatial motion at rest.
  bool get isReduced =>
      this == AeroMotionStyle.reduced || this == AeroMotionStyle.disabled;

  /// Parses a persisted storage key, falling back to [defaultStyle].
  static AeroMotionStyle fromStorage(String? raw) {
    if (raw == null) return defaultStyle;
    for (final style in values) {
      if (style.storageKey == raw) return style;
    }
    return defaultStyle;
  }

  /// Parses by enum index (used by settings persistence). Unknown values fall
  /// back to [defaultStyle].
  static AeroMotionStyle fromIndex(int? index) {
    if (index == null || index < 0 || index >= values.length) {
      return defaultStyle;
    }
    return values[index];
  }

  Duration scaleDuration(Duration base) {
    if (base <= Duration.zero || durationScale <= 0) return Duration.zero;
    if (durationScale == 1.0) return base;
    return Duration(
      microseconds: (base.inMicroseconds * durationScale).round(),
    );
  }
}
