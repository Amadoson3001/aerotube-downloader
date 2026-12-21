import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/motion/motion.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/tokens/colors.dart';
import '../../core/theme/tokens/typography.dart';
import '../../core/utils/platform_utils.dart';

/// A borderless row within a settings section.
class SettingsRow extends StatelessWidget {
  static const double iconSize = 22.0;
  static const double iconGap = 14.0;

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? iconWidget;
  final Color? iconColor;
  final Color? titleColor;
  final bool destructive;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final bool dense;
  final EdgeInsetsGeometry? padding;

  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconWidget,
    this.iconColor,
    this.titleColor,
    this.destructive = false,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.dense = false,
    this.padding,
  });

  /// Horizontal inset where row dividers begin so they align with the title
  /// column rather than the leading icon.
  static double dividerIndent(bool isMobile) =>
      (isMobile ? 16.0 : 18.0) + iconSize + iconGap;

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final isMobile = PlatformUtils.isMobile;
    final isInteractive = enabled && onTap != null;

    final horizontalPadding = isMobile ? 16.0 : 18.0;
    final verticalPadding = dense ? 10.0 : 14.0;
    final effectivePadding =
        padding ??
        EdgeInsets.symmetric(
          vertical: verticalPadding,
          horizontal: horizontalPadding,
        );

    final effectiveTitleColor = !enabled
        ? colors.onSurfaceFaint
        : titleColor ?? (destructive ? colors.danger : colors.onSurface);

    Widget? leading = iconWidget;
    if (leading == null && icon != null) {
      final defaultIconColor = destructive
          ? colors.danger
          : colors.onSurfaceMuted.withValues(alpha: 0.85);
      leading = SizedBox(
        width: iconSize,
        height: iconSize,
        child: Center(
          child: Icon(
            icon,
            size: 20,
            color: enabled
                ? (iconColor ?? defaultIconColor)
                : colors.onSurfaceFaint,
          ),
        ),
      );
    }

    Widget? trailingWidget = trailing;
    if (trailingWidget == null && isInteractive) {
      trailingWidget = Icon(
        Symbols.chevron_right_rounded,
        size: 17,
        color: destructive
            ? colors.danger.withValues(alpha: 0.75)
            : colors.onSurfaceFaint.withValues(alpha: 0.6),
      );
    }

    final titleWidget = Text(
      title,
      style: AeroText.body.copyWith(
        color: effectiveTitleColor,
        fontSize: 15.0,
        height: 20 / 15.0,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.15,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );

    final subtitleWidget = (subtitle != null && subtitle!.isNotEmpty)
        ? Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              subtitle!,
              style: AeroText.bodySm.copyWith(
                color: enabled ? colors.onSurfaceMuted : colors.onSurfaceFaint,
                fontSize: 12.5,
                height: 17 / 12.5,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          )
        : null;

    final trailingMaxWidth = isMobile ? 148.0 : 240.0;
    Widget rowContent = Padding(
      padding: effectivePadding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (leading != null) ...[leading, const SizedBox(width: iconGap)],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                titleWidget,
                if (subtitleWidget != null) subtitleWidget,
              ],
            ),
          ),
          if (trailingWidget != null) ...[
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: trailingMaxWidth),
              child: trailingWidget,
            ),
          ],
        ],
      ),
    );

    if (isInteractive) {
      rowContent = Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () {
            AeroHaptics.selection(context);
            onTap!();
          },
          hoverColor: colors.surface3.withValues(alpha: 0.35),
          splashColor: colors.primarySoft,
          highlightColor: colors.surface2.withValues(alpha: 0.6),
          child: rowContent,
        ),
      );
    }

    return Semantics(
      button: isInteractive,
      enabled: enabled,
      child: rowContent,
    );
  }
}

/// Compact "current value ›" trailing accessory for navigation-style rows.
class SettingsValue extends StatelessWidget {
  final String text;
  final Color? color;

  const SettingsValue(this.text, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final effectiveTextColor = color ?? colors.onSurfaceMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AeroText.bodySm.copyWith(
              color: effectiveTextColor,
              fontSize: 14.0,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
        const SizedBox(width: 2),
        Icon(
          Symbols.chevron_right_rounded,
          size: 17,
          color: colors.onSurfaceFaint.withValues(alpha: 0.6),
        ),
      ],
    );
  }
}

/// Minimal inline status indicator: small dot + crisp label + optional chevron.
class SettingsStatusDot extends StatelessWidget {
  final String label;
  final Color color;
  final bool showChevron;

  const SettingsStatusDot({
    super.key,
    required this.label,
    required this.color,
    this.showChevron = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AeroText.bodySm.copyWith(
              color: color,
              fontSize: 13.0,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        if (showChevron) ...[
          const SizedBox(width: 2),
          Icon(
            Symbols.chevron_right_rounded,
            size: 18,
            color: colors.onSurfaceFaint,
          ),
        ],
      ],
    );
  }
}

/// Compact toggle for settings rows.
class AeroToggle extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  const AeroToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.aero;
    final active = enabled && onChanged != null;
    final trackColor = value
        ? (active ? colors.primary : colors.primary.withValues(alpha: 0.4))
        : colors.surface3;
    final thumbColor = value
        ? Colors.white
        : Color.lerp(colors.onSurfaceMuted, Colors.white, 0.35)!;

    return Semantics(
      toggled: value,
      enabled: active,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: active
            ? () {
                AeroHaptics.selection(context);
                onChanged!(!value);
              }
            : null,
        child: Container(
          width: 42,
          height: 24,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: trackColor,
            borderRadius: BorderRadius.circular(12),
          ),
          child: AnimatedAlign(
            duration: appMotionDuration(context, AppMotion.short),
            curve: Curves.easeOutCubic,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: thumbColor,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
