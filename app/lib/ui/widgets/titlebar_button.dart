import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/screen_values.dart';
import '../page_wrapper.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Titlebar button shell — shared sizing and padding for every non-window button
// ─────────────────────────────────────────────────────────────────────────────

/// Provides the standard sized hit-box, padding, ink-splash, and optional
/// tooltip for a titlebar button whose content is an arbitrary widget.
///
/// **[onTap] non-null** → the shell owns the interaction: wraps [child] in an
/// [InkWell] (and a [Tooltip] when [tooltip] is also set). Use this for passive
/// content like icons.
///
/// **[onTap] null** → the button is disabled, or the child manages its own
/// interaction (e.g. a [PopupMenuButton]) and has a name of its own: then leave
/// [tooltip] null. The shell only contributes sizing, padding, and the
/// [Material] the child's own ink will splash against.
class TitleBarWidgetButton extends ConsumerWidget {
  const TitleBarWidgetButton({
    super.key,
    required this.child,
    this.onTap,
    this.tooltip,
    this.label,
    this.overrideRadius,
    this.focusNode,
  });

  final Widget child;
  final VoidCallback? onTap;

  /// What the button does. Also its name for a screen reader, disabled or not, unless it has a [label].
  final String? tooltip;
  final String? label;
  final double? overrideRadius;

  /// For a button that opens something and has to take focus back when it
  /// closes (`account_button.dart`).
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDrawerOpen = ref.watch(drawerStateProvider);
    final radius = overrideRadius ?? (isDrawerOpen ? ScreenValues.railItemBorderRadiusSelected : ScreenValues.railItemBorderRadius);
    final br = BorderRadius.circular(radius);

    Widget content = SizedBox(
      width: ScreenValues.railButtonWidth,
      height: ScreenValues.railButtonHeight,
      child: child,
    );

    if (onTap != null) {
      content = InkWell(onTap: onTap, borderRadius: br, focusNode: focusNode, child: content);
      if (tooltip != null) content = Tooltip(message: tooltip!, excludeFromSemantics: true, child: content);
    }
    final name = label ?? tooltip;
    if (name != null) {
      // Windows leaves out a control that has only a tooltip, its focus included, and says a name
      // and a tooltip both (F73). Around the tooltip, so that its overlay hangs off this node.
      content = Semantics(container: true, button: true, enabled: onTap != null, label: name, child: content);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: br,
        clipBehavior: Clip.antiAlias,
        child: content,
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Icon-specific convenience — delegates to [TitleBarWidgetButton]
// ─────────────────────────────────────────────────────────────────────────────

class TitleBarIconButton extends ConsumerWidget {
  const TitleBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.label,
    required this.onTap,
    required this.scheme,
    this.overrideRadius,
  });

  final IconData icon;
  final String tooltip;

  /// What a screen reader says, where that is not the tooltip.
  final String? label;
  final VoidCallback? onTap;
  final ColorScheme scheme;
  final double? overrideRadius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = onTap != null;
    // A null [onTap] means disabled here, and has to look it: Material's 38%
    // for the glyph. [TitleBarWidgetButton] reads a null `onTap` as "the child
    // handles its own taps" and drops the tooltip, so a disabled button adds
    // its own — a disabled control is exactly the one that needs to say why.
    Widget child = Icon(
      icon,
      color: enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.38),
      size: 22,
    );
    if (!enabled) child = Tooltip(message: tooltip, excludeFromSemantics: true, child: child);
    return TitleBarWidgetButton(
      onTap: onTap,
      tooltip: tooltip,
      label: label,
      overrideRadius: overrideRadius,
      child: child,
    );
  }
}
