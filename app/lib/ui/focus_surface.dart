import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter/widgets.dart';

import 'focus_ring.dart';

/// The Tab order of the shell's surfaces, in the order Tab walks them.
///
/// Title bar, rail, top bar (search, then its actions), page content. The
/// window buttons are not in the walk (`NativeWindowControls.buttons`). Inside
/// the page content, the surfaces that are their own group — the queue panel and
/// the player controls — sit where they sit in reading order.
abstract final class ShellFocusOrder {
  static const NumericFocusOrder titleBar = NumericFocusOrder(1);
  static const NumericFocusOrder rail = NumericFocusOrder(2);
  static const NumericFocusOrder search = NumericFocusOrder(3);
  static const NumericFocusOrder topBarActions = NumericFocusOrder(4);
  static const NumericFocusOrder content = NumericFocusOrder(5);
}

/// The watch page's Tab order, inside the page content: player, queue, metadata,
/// comments, related videos — in both layouts. The two-column layout puts the
/// queue and the related videos in one rail beside everything else, so reading
/// order alone cannot say it; each part is numbered.
abstract final class WatchFocusOrder {
  static const NumericFocusOrder player = NumericFocusOrder(1);
  static const NumericFocusOrder queue = NumericFocusOrder(2);
  static const NumericFocusOrder meta = NumericFocusOrder(3);

  /// The description's links and "Show more", after the Subscribe button and the
  /// actions row.
  static const NumericFocusOrder description = NumericFocusOrder(3.2);

  /// The narrow layout's "Up Next / Comments" switch, between the metadata and
  /// whichever list it chose.
  static const NumericFocusOrder tabs = NumericFocusOrder(3.5);
  static const NumericFocusOrder comments = NumericFocusOrder(4);
  static const NumericFocusOrder related = NumericFocusOrder(5);
}

/// The playlist page's Tab order.
abstract final class PlaylistFocusOrder {
  static const NumericFocusOrder header = NumericFocusOrder(1);
  static const NumericFocusOrder list = NumericFocusOrder(2);
}

/// Marks a subtree whose focused widgets use the arrow keys themselves — a
/// reorder handle, a slider — so the player's global shortcuts (seek, volume) stand
/// down while one of them has focus. `PlayerShortcuts` runs before the focus
/// tree and would otherwise take every arrow press.
class ArrowKeyClaim extends InheritedWidget {
  const ArrowKeyClaim({super.key, required super.child});

  @override
  bool updateShouldNotify(ArrowKeyClaim oldWidget) => false;
}

/// Marks a menu whose arrows move between its entries, so the player's shortcuts keep their hands
/// off the key's trip through the focus tree (they still act on it, as they always have).
class ArrowNavigation extends InheritedWidget {
  const ArrowNavigation({super.key, required super.child});

  @override
  bool updateShouldNotify(ArrowNavigation oldWidget) => false;
}

/// `SelectionArea` that Tab walks past. A bare one is a Tab stop with no action and
/// no visible state — the "ghost" stops on the watch page (title, channel, views,
/// date, comment text) — while selecting with the mouse and Ctrl+C work as before.
class NoTabSelectionArea extends StatelessWidget {
  const NoTabSelectionArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.text,
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      descendantsAreTraversable: false,
      child: SelectionArea(child: child),
    ),
  );
}

/// [NoTabSelectionArea] for a surface with controls in it (a dialog's whole content): the
/// text selects as one, and Tab still reaches the links and buttons between it. Only the
/// area itself is passed over.
class SelectableSurface extends StatefulWidget {
  const SelectableSurface({super.key, required this.child});

  final Widget child;

  @override
  State<SelectableSurface> createState() => _SelectableSurfaceState();
}

class _SelectableSurfaceState extends State<SelectableSurface> {
  final FocusNode _node = FocusNode(debugLabel: 'selectable surface', skipTraversal: true);

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionArea(focusNode: _node, child: widget.child);
}

/// A tap that is also a Tab stop: Enter and Space press it, and the app-wide focus
/// ring (`focus_ring.dart`) shows it. For the bare `GestureDetector` links and
/// buttons the keyboard could not reach.
class KeyboardTap extends StatelessWidget {
  const KeyboardTap({
    super.key,
    required this.onTap,
    required this.child,
    this.label,
    this.borderRadius = 6,
    this.onHoverChanged,
    this.onFocusChanged,
  });

  final VoidCallback? onTap;
  final Widget child;

  /// The focus ring's corner radius, to match what the child looks like.
  final double borderRadius;

  /// What a screen reader says; the child's own text is used when null.
  final String? label;

  /// Notified when the pointer enters or leaves this target.
  final ValueChanged<bool>? onHoverChanged;

  /// Notified when this target gets or loses the keyboard. Not when it is taken away while it has it.
  final ValueChanged<bool>? onFocusChanged;

  @override
  Widget build(BuildContext context) {
    final detector = FocusableActionDetector(
      enabled: onTap != null,
      onFocusChange: onFocusChanged,
      mouseCursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap?.call();
            return null;
          },
        ),
      },
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: child),
    );
    return Semantics(
      button: onTap != null, // with nothing to press it is a text (F74)
      label: label,
      child: FocusRingShape(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(borderRadius)),
        child: onHoverChanged == null
            ? detector
            : MouseRegion(
                onEnter: (_) => onHoverChanged!(true),
                onExit: (_) => onHoverChanged!(false),
                child: detector,
              ),
      ),
    );
  }
}

/// Shared hover state for a clickable label (or an avatar + label pair) so hovering
/// either target smoothly emphasizes the text.
class HoverFlag extends StatefulWidget {
  const HoverFlag({super.key, required this.builder});

  final Widget Function(BuildContext context, bool hovered, ValueChanged<bool> setHovered) builder;

  @override
  State<HoverFlag> createState() => _HoverFlagState();
}

class _HoverFlagState extends State<HoverFlag> {
  bool _hovered = false;

  void _setHovered(bool value) {
    if (mounted && _hovered != value) setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _hovered, _setHovered);
}

/// A [Text] whose [style] animates smoothly (e.g. fontWeight/color on hover) while
/// still passing [style] directly to [Text] so it merges with the ambient
/// `DefaultTextStyle` (preserving Material 3 line height and font family).
class AnimatedStyledText extends ImplicitlyAnimatedWidget {
  const AnimatedStyledText(
    this.data, {
    super.key,
    required this.style,
    this.maxLines,
    this.overflow,
    super.duration = const Duration(milliseconds: 120),
    super.curve = Curves.easeOut,
  });

  final String data;
  final TextStyle style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  ImplicitlyAnimatedWidgetState<AnimatedStyledText> createState() => _AnimatedStyledTextState();
}

class _AnimatedStyledTextState extends AnimatedWidgetBaseState<AnimatedStyledText> {
  TextStyleTween? _style;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _style = visitor(
      _style,
      widget.style,
      (dynamic value) => TextStyleTween(begin: value as TextStyle),
    ) as TextStyleTween?;
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      widget.data,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      style: _style?.evaluate(animation) ?? widget.style,
    );
  }
}

/// A surface that is a deliberate Tab group.
///
/// Reading order *inside* the group, and [order] for where the group sits among
/// its siblings under an `OrderedTraversalPolicy`. Without one, Tab order is
/// whatever the widget tree happens to be (`docs/todo.md` 38, now closed).
class FocusSurface extends StatelessWidget {
  const FocusSurface({super.key, required this.child, this.order, this.ordered = false});

  final Widget child;

  /// Null for a group nested in another group's reading order, which needs no
  /// number of its own.
  final FocusOrder? order;

  /// Whether the group's *children* carry `FocusTraversalOrder` numbers, as the
  /// watch page's main column and rail do. Anything without one falls back to
  /// reading order, which is what a plain surface uses throughout.
  final bool ordered;

  @override
  Widget build(BuildContext context) {
    final group = FocusTraversalGroup(
      policy: ordered ? OrderedTraversalPolicy() : ReadingOrderTraversalPolicy(),
      child: child,
    );
    final order = this.order;
    return order == null ? group : FocusTraversalOrder(order: order, child: group);
  }
}
