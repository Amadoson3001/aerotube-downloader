import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../providers/platform_settings_provider.dart';

/// Semantic haptic intents used across Aero controls.
enum AeroHapticKind { selection, light, medium, heavy, success, warning, error }

/// Central haptics helper.
///
/// Haptics are gated by the user's `enableHaptics` preference (default on).
/// Calls are fire-and-forget, no-ops on desktop/web, and never throw.
abstract final class AeroHaptics {
  /// Selection tick for tabs, chips, segmented controls and pickers.
  static void selection(BuildContext context) =>
      _fire(context, AeroHapticKind.selection);

  /// Light tap feedback for button presses and row activation.
  static void tap(BuildContext context) => _fire(context, AeroHapticKind.light);

  /// Medium confirmation for primary actions.
  static void action(BuildContext context) =>
      _fire(context, AeroHapticKind.medium);

  /// Success confirmation for completed downloads or saved settings.
  static void success(BuildContext context) =>
      _fire(context, AeroHapticKind.success);

  /// Warning notification.
  static void warning(BuildContext context) =>
      _fire(context, AeroHapticKind.warning);

  /// Error / destructive notification.
  static void error(BuildContext context) =>
      _fire(context, AeroHapticKind.error);

  /// Dispatches an arbitrary [AeroHapticKind] honoring user settings.
  static void fire(BuildContext context, AeroHapticKind kind) =>
      _fire(context, kind);

  static void _fire(BuildContext context, AeroHapticKind kind) {
    if (!_enabledFor(context)) return;
    play(kind);
  }

  static bool _enabledFor(BuildContext context) {
    try {
      return Provider.of<PlatformSettingsProvider>(
        context,
        listen: false,
      ).enableHaptics;
    } catch (_) {
      // No provider (isolated previews/tests): haptics default to enabled.
      return true;
    }
  }

  /// Plays a haptic intent if the current platform supports it.
  static void play(AeroHapticKind kind) {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    try {
      switch (kind) {
        case AeroHapticKind.selection:
          HapticFeedback.selectionClick();
        case AeroHapticKind.light:
          HapticFeedback.lightImpact();
        case AeroHapticKind.medium:
          HapticFeedback.mediumImpact();
        case AeroHapticKind.heavy:
          HapticFeedback.heavyImpact();
        case AeroHapticKind.success:
          HapticFeedback.mediumImpact();
        case AeroHapticKind.warning:
          HapticFeedback.heavyImpact();
        case AeroHapticKind.error:
          HapticFeedback.heavyImpact();
      }
    } catch (_) {
      // Platform channels may be unavailable in previews/tests.
    }
  }
}
