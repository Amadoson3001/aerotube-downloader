import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/platform_settings_provider.dart';
import 'motion_style.dart';

/// Immutable snapshot of the motion-related settings read from
/// [PlatformSettingsProvider]. Compared by value so `context.select` only
/// rebuilds when one of these fields actually changes.
@immutable
class AeroMotionInputs {
  final bool enableAnimations;
  final AeroMotionStyle style;
  final bool enableHaptics;

  const AeroMotionInputs({
    required this.enableAnimations,
    required this.style,
    required this.enableHaptics,
  });

  factory AeroMotionInputs.fromProvider(PlatformSettingsProvider p) {
    return AeroMotionInputs(
      enableAnimations: p.enableAnimations,
      style: p.motionStyle,
      enableHaptics: p.enableHaptics,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is AeroMotionInputs &&
        other.enableAnimations == enableAnimations &&
        other.style == style &&
        other.enableHaptics == enableHaptics;
  }

  @override
  int get hashCode => Object.hash(enableAnimations, style, enableHaptics);
}

/// Resolved motion policy for a widget subtree.
///
/// Precedence (highest first):
/// 1. OS reduce-motion accessibility flag (`MediaQuery.disableAnimations`).
/// 2. App motion profile (`Reduced motion` / `Disabled` disable motion).
/// 3. App `Enable Animations` preference.
@immutable
class AeroMotionPolicy {
  final AeroMotionStyle style;
  final bool appAnimationsEnabled;
  final bool osReduceMotion;
  final bool hapticsEnabled;

  const AeroMotionPolicy({
    this.style = AeroMotionStyle.defaultStyle,
    this.appAnimationsEnabled = true,
    this.osReduceMotion = false,
    this.hapticsEnabled = true,
  });

  /// Whether animated transitions and spring feedback should run.
  bool get enabled =>
      appAnimationsEnabled && !osReduceMotion && style.allowsMotion;

  /// True when motion is fully suppressed (jump to end state).
  bool get instant => !enabled;

  /// Effective spring for tactile/elastic elements. Falls back to a
  /// critically damped spring under reduced motion so any code that still
  /// drives a simulation settles without bouncing.
  SpringDescription spring({bool noBounce = false}) {
    final spec = style.spring;
    if (!enabled || noBounce) return spec.criticallyDamped;
    return spec.description;
  }

  /// Multiplier for press-feedback displacement.
  double get pressIntensity => enabled ? style.pressIntensity : 0.0;

  /// Scales a base motion duration according to the active profile.
  /// Returns [Duration.zero] whenever motion is suppressed.
  Duration scale(Duration base) {
    if (!enabled) return Duration.zero;
    return style.scaleDuration(base);
  }
}

/// Resolves the effective motion policy.
///
/// With [listen] true (the default), call this only from a widget's `build`
/// method so the provider selection dependency is registered there. Lifecycle
/// callbacks (`didChangeDependencies`, `initState`, `didUpdateWidget`) and
/// gesture handlers must pass `false` (provider `select` is only valid while
/// building). Contexts without a [PlatformSettingsProvider] (isolated previews
/// and tests) default to animations enabled with the bouncy profile.
AeroMotionPolicy resolveAeroMotionPolicy(
  BuildContext context, {
  bool listen = true,
}) {
  var enableAnimations = true;
  var style = AeroMotionStyle.defaultStyle;
  var enableHaptics = true;

  try {
    if (listen) {
      final inputs = context.select<PlatformSettingsProvider, AeroMotionInputs>(
        AeroMotionInputs.fromProvider,
      );
      enableAnimations = inputs.enableAnimations;
      style = inputs.style;
      enableHaptics = inputs.enableHaptics;
    } else {
      final provider = Provider.of<PlatformSettingsProvider>(
        context,
        listen: false,
      );
      enableAnimations = provider.enableAnimations;
      style = provider.motionStyle;
      enableHaptics = provider.enableHaptics;
    }
  } catch (_) {
    enableAnimations = true;
    style = AeroMotionStyle.defaultStyle;
    enableHaptics = true;
  }

  final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  return AeroMotionPolicy(
    style: style,
    appAnimationsEnabled: enableAnimations,
    osReduceMotion: reduceMotion,
    hapticsEnabled: enableHaptics,
  );
}
