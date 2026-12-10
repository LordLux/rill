import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'silky_scroll_animator.dart';
import 'silky_edge_bump.dart';
import 'silky_scroll_config.dart';
import 'silky_scroll_global_manager.dart';
import 'silky_scroll_state.dart';

/// A widget that provides smooth, animated scrolling on all platforms.
///
/// Wraps any scrollable child and automatically handles mouse wheel, trackpad,
/// and touch input to deliver a silky-smooth scrolling experience.
///
/// Example:
/// ```dart
/// SilkyScroll(
///   builder: (context, controller, physics, pointerDeviceKind) => ListView(
///     controller: controller,
///     physics: physics,
///     children: [...],
///   ),
/// )
/// ```
class SilkyScroll extends StatefulWidget {
  const SilkyScroll({
    super.key,
    this.controller,
    this.silkyScrollDuration = const Duration(milliseconds: 1600),
    this.scrollSpeed = 1,
    this.animationCurve = Curves.easeOutCirc,
    this.direction = Axis.vertical,
    this.physics = const ScrollPhysics(),
    this.edgeLockingDelay = const Duration(milliseconds: 650),
    this.overScrollingLockingDelay = const Duration(milliseconds: 700),
    this.enableStretchEffect = true,
    this.edgeForwardingMode = EdgeForwardingMode.sameAxisOnly,
    this.edgeBump = false,
    this.mouseWheelVerticalDeltaBehavior =
        MouseWheelVerticalDeltaBehavior.forwardToVerticalAncestorOrSelf,
    this.decayLogFactor = kDefaultDecayLogFactor,
    this.blockWebOverscrollBehaviorX = true,
    this.debugMode = false,
    this.isShiftPressed,
    this.setManualPointerDeviceKind,
    this.onScroll,
    this.onEdgeOverScroll,
    required this.builder,
  });

  /// Creates a [SilkyScroll] from a [SilkyScrollConfig] object.
  ///
  /// This is convenient when sharing the same configuration across
  /// multiple scroll widgets.
  SilkyScroll.fromConfig({
    super.key,
    required SilkyScrollConfig config,
    this.controller,
    this.isShiftPressed,
    this.setManualPointerDeviceKind,
    this.onScroll,
    this.onEdgeOverScroll,
    required this.builder,
  }) : silkyScrollDuration = config.silkyScrollDuration,
       scrollSpeed = config.scrollSpeed,
       animationCurve = config.animationCurve,
       direction = config.direction,
       physics = config.physics,
       edgeLockingDelay = config.edgeLockingDelay,
       overScrollingLockingDelay = config.overScrollingLockingDelay,
       enableStretchEffect = config.enableStretchEffect,
       edgeForwardingMode = config.edgeForwardingMode,
       edgeBump = config.edgeBump,
       mouseWheelVerticalDeltaBehavior = config.mouseWheelVerticalDeltaBehavior,
       decayLogFactor = config.decayLogFactor,
       blockWebOverscrollBehaviorX = config.blockWebOverscrollBehaviorX,
       debugMode = config.debugMode;

  /// An optional external [ScrollController].
  ///
  /// If not provided, an internal controller is created and managed
  /// automatically.
  final ScrollController? controller;

  /// Duration of the smooth scroll animation.
  ///
  /// Defaults to 1600 ms.
  final Duration silkyScrollDuration;

  /// Multiplier for the scroll delta. Higher values scroll faster.
  ///
  /// Defaults to `1`.
  final double scrollSpeed;

  /// The animation curve applied to smooth scrolling.
  ///
  /// Defaults to [Curves.easeOutCirc].
  final Curve animationCurve;

  /// The scroll direction. Defaults to [Axis.vertical].
  final Axis direction;

  /// The [ScrollPhysics] applied to the scrollable child.
  final ScrollPhysics physics;

  /// Builder that provides a [ScrollController] and [ScrollPhysics]
  /// for the scrollable child widget.
  final SilkyScrollWidgetBuilder builder;

  /// How long the scroll is locked after reaching an edge.
  ///
  /// Prevents accidental parent-scroll activation. Defaults to 650 ms.
  final Duration edgeLockingDelay;

  /// How long the overscroll effect is suppressed after touch-up.
  ///
  /// Defaults to 700 ms.
  final Duration overScrollingLockingDelay;

  /// Exponential-decay log factor for the smooth-scroll animation.
  ///
  /// Higher values make the scroll converge faster.
  /// Defaults to [kDefaultDecayLogFactor] (12).
  final double decayLogFactor;

  /// Whether to allow the platform stretch / glow overscroll effect.
  ///
  /// Defaults to `true`.
  final bool enableStretchEffect;

  /// Whether to block browser back/forward swipe gestures on web.
  ///
  /// When `true`, `overscroll-behavior-x: none` is applied while
  /// this widget is mounted. Defaults to `true`.
  final bool blockWebOverscrollBehaviorX;

  /// Controls how edge-locked scroll deltas are forwarded to
  /// ancestor [Scrollable] widgets.
  ///
  /// Defaults to [EdgeForwardingMode.sameAxisOnly], which forwards
  /// outward scroll deltas at edges only when the ancestor scrollable
  /// shares the same axis direction.
  ///
  /// Use [EdgeForwardingMode.always] to forward regardless of axis
  /// direction, or [EdgeForwardingMode.none] to disable forwarding
  /// entirely.
  final EdgeForwardingMode edgeForwardingMode;

  /// At either end, a scroll along this axis is not handed to an ancestor; the
  /// content springs a few pixels past the end and back. For inner rows whose
  /// axis differs from the page's.
  final bool edgeBump;

  /// How a horizontal scrollable handles regular vertical mouse-wheel deltas
  /// when Shift is not pressed.
  final MouseWheelVerticalDeltaBehavior mouseWheelVerticalDeltaBehavior;

  /// Called on every scroll delta (both mouse and touch).
  final void Function(double delta)? onScroll;

  /// Called when the user scrolls past the edge.
  final void Function(double delta)? onEdgeOverScroll;

  /// Allows manually overriding the detected pointer device kind.
  final Function(PointerDeviceKind)? setManualPointerDeviceKind;

  /// Provides the current Shift key state.
  ///
  /// Defaults to [HardwareKeyboard.instance.isShiftPressed]. This exists so
  /// widget tests can provide deterministic modifier-key state.
  final bool Function()? isShiftPressed;

  /// Enables debug logging. Defaults to `false`.
  final bool debugMode;

  @override
  State<SilkyScroll> createState() => _SilkyScrollState();
}

class _SilkyScrollState extends State<SilkyScroll>
    with TickerProviderStateMixin {
  late final SilkyScrollState silkyScrollState;
  late final SilkyScrollGlobalManager silkyScrollGlobalManager;
  late ScrollPhysics currentPhysics;
  bool _lastBlocked = false;
  PointerDeviceKind? _currentDeviceKind;
  @override
  void initState() {
    super.initState();
    silkyScrollGlobalManager = SilkyScrollGlobalManager.instance;
    silkyScrollState = SilkyScrollState(
      scrollController: widget.controller,
      widgetScrollPhysics: widget.physics,
      silkyScrollDuration: widget.silkyScrollDuration,
      animationCurve: widget.animationCurve,
      edgeLockingDelay: widget.edgeLockingDelay,
      scrollSpeed: widget.scrollSpeed,
      setManualPointerDeviceKind: widget.setManualPointerDeviceKind,
      isVertical: widget.direction == Axis.vertical,
      edgeForwardingMode: widget.edgeForwardingMode,
      edgeBump: widget.edgeBump,
      mouseWheelVerticalDeltaBehavior: widget.mouseWheelVerticalDeltaBehavior,
      isShiftPressed: widget.isShiftPressed,
      decayLogFactor: widget.decayLogFactor,
      silkyScrollGlobalManager: silkyScrollGlobalManager,
      onScroll: widget.onScroll,
      onEdgeOverScroll: widget.onEdgeOverScroll,
      debugMode: widget.debugMode,
      vsync: this,
    );
    currentPhysics = silkyScrollState.currentScrollPhysics;
    silkyScrollState.addListener(_onPhysicsChanged);
    if (widget.blockWebOverscrollBehaviorX) {
      silkyScrollGlobalManager.incrementWidgetBlock();
    }
  }

  @override
  void didUpdateWidget(covariant SilkyScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollSpeed != widget.scrollSpeed ||
        oldWidget.silkyScrollDuration != widget.silkyScrollDuration ||
        oldWidget.animationCurve != widget.animationCurve ||
        oldWidget.edgeLockingDelay != widget.edgeLockingDelay ||
        oldWidget.decayLogFactor != widget.decayLogFactor) {
      silkyScrollState.setScrollBehavior(
        scrollSpeed: widget.scrollSpeed,
        silkyScrollDuration: widget.silkyScrollDuration,
        animationCurve: widget.animationCurve,
        edgeLockingDelay: widget.edgeLockingDelay,
        decayLogFactor: widget.decayLogFactor,
      );
    }
    if (oldWidget.physics != widget.physics) {
      silkyScrollState.setWidgetScrollPhysics(scrollPhysics: widget.physics);
    }
    if (oldWidget.mouseWheelVerticalDeltaBehavior !=
        widget.mouseWheelVerticalDeltaBehavior) {
      silkyScrollState.setMouseWheelVerticalDeltaBehavior(
        widget.mouseWheelVerticalDeltaBehavior,
      );
    }
    if (oldWidget.isShiftPressed != widget.isShiftPressed) {
      silkyScrollState.setIsShiftPressedProvider(
        widget.isShiftPressed ?? () => HardwareKeyboard.instance.isShiftPressed,
      );
    }
    if (oldWidget.blockWebOverscrollBehaviorX !=
        widget.blockWebOverscrollBehaviorX) {
      if (widget.blockWebOverscrollBehaviorX) {
        silkyScrollGlobalManager.incrementWidgetBlock();
      } else {
        silkyScrollGlobalManager.decrementWidgetBlock();
      }
    }
  }

  /// Called whenever [SilkyScrollState] fires [notifyListeners].
  /// Triggers a rebuild when the physics reference or blocking state changed.
  void _onPhysicsChanged() {
    final newPhysics = silkyScrollState.currentScrollPhysics;
    final newBlocked = silkyScrollState.isScrollBlocked;
    if (newPhysics != currentPhysics || newBlocked != _lastBlocked) {
      setState(() {
        currentPhysics = newPhysics;
        _lastBlocked = newBlocked;
      });
    }
  }

  @override
  void dispose() {
    if (widget.blockWebOverscrollBehaviorX) {
      silkyScrollGlobalManager.decrementWidgetBlock();
    }
    silkyScrollState.removeListener(_onPhysicsChanged);
    silkyScrollState.dispose();
    super.dispose();
  }

  void _updateDeviceKind(PointerDeviceKind kind) {
    if (_currentDeviceKind != kind) {
      setState(() {
        _currentDeviceKind = kind;
      });
    }
  }

  bool _handleTrackpadCheck(PointerDeviceKind kind) {
    if (kind == PointerDeviceKind.trackpad) {
      silkyScrollState.setPointerDeviceKind(PointerDeviceKind.trackpad);
      silkyScrollGlobalManager.markTrackpadHeuristic();
      _updateDeviceKind(PointerDeviceKind.trackpad);
      return true;
    } else {
      return false;
    }
  }

  PointerScrollEvent? _currentEvent;

  /// A [PointerScrollEvent]'s delta points the way the content scrolls, while
  /// `triggerTouchAction` takes a finger-movement delta and negates it (off the
  /// web). Silky has always passed the scroll delta straight through, which
  /// turns a wheel scroll classified as trackpad (a tilt wheel, a tiny vertical
  /// delta) around before the edge check sees it. Corrected only for an
  /// [SilkyScroll.edgeBump] scrollable, whose bump needs the right end; the
  /// others keep the behaviour they were tuned with.
  /// Only near an end ([SilkyScrollState.isInEdgeBumpZone]): mid-row the delta
  /// goes through untouched, as for any other scrollable.
  Offset _scrollEventAsTouchDelta(Offset scrollDelta) {
    if (!widget.edgeBump || silkyScrollState.isWebPlatform) return scrollDelta;
    final double along = widget.direction == Axis.vertical
        ? scrollDelta.dy
        : scrollDelta.dx;
    return silkyScrollState.isInEdgeBumpZone(along) ? -scrollDelta : scrollDelta;
  }

  void _onPointerSignal(PointerSignalEvent signalEvent) {
    if (signalEvent is! PointerScrollEvent) return;

    if (silkyScrollGlobalManager.isEventConsumed(signalEvent)) return;
    _currentEvent = signalEvent;

    try {
      // ── Step 1: Platform directly reports trackpad ──
      if (_handleTrackpadCheck(signalEvent.kind)) {
        _ensureTrackpadMode();
        silkyScrollState.triggerTouchAction(
          _scrollEventAsTouchDelta(signalEvent.scrollDelta),
          PointerDeviceKind.trackpad,
        );
        return;
      }

      final double scrollDeltaY = signalEvent.scrollDelta.dy;
      final double scrollDeltaX = signalEvent.scrollDelta.dx;

      // ── Step 2: Heuristic — horizontal delta or tiny vertical delta → trackpad ──
      // ★ Runs before timer checks → detects device switch immediately ★
      final bool horizontalMouseWheel =
          signalEvent.kind == PointerDeviceKind.mouse &&
          widget.direction == Axis.horizontal &&
          (silkyScrollState.isShiftPressed ||
              widget.mouseWheelVerticalDeltaBehavior ==
                  MouseWheelVerticalDeltaBehavior.always) &&
          scrollDeltaX.abs() >= 0.1;
      if (!horizontalMouseWheel &&
          (scrollDeltaX.abs() >= 0.1 || scrollDeltaY.abs() < 4)) {
        _handleTrackpadCheck(PointerDeviceKind.trackpad);
        _ensureTrackpadMode();
        silkyScrollState.triggerTouchAction(
          _scrollEventAsTouchDelta(signalEvent.scrollDelta),
          PointerDeviceKind.trackpad,
        );
        return;
      }

      // ── Step 3: Recent trackpad activity → trackpad (fast vertical swipe) ──
      if (silkyScrollGlobalManager.isRecentlyTrackpad) {
        _updateDeviceKind(PointerDeviceKind.trackpad);
        silkyScrollState.triggerTouchAction(
          _scrollEventAsTouchDelta(signalEvent.scrollDelta),
          PointerDeviceKind.trackpad,
        );
        return;
      }

      // ── Step 4: Treat as mouse ──
      if (_shouldOwnHorizontalMouseWheel(signalEvent)) {
        _ownPointerSignal(signalEvent);
      }
      _updateDeviceKind(PointerDeviceKind.mouse);
      final bool handled = silkyScrollState.triggerMouseAction(signalEvent.scrollDelta);
      if (handled && _currentEvent != null) {
        silkyScrollGlobalManager.consumeEvent(_currentEvent!);
      }
    } finally {
      _currentEvent = null;
    }
  }

  bool _shouldOwnHorizontalMouseWheel(PointerScrollEvent event) {
    if (widget.direction != Axis.horizontal ||
        event.kind != PointerDeviceKind.mouse ||
        (!silkyScrollState.isShiftPressed &&
            widget.mouseWheelVerticalDeltaBehavior !=
                MouseWheelVerticalDeltaBehavior.always)) {
      return false;
    }
    return event.scrollDelta.dx.abs() > 0 || event.scrollDelta.dy.abs() > 0;
  }

  void _ownPointerSignal(PointerScrollEvent event) {
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
  }

  /// Cancel any in-progress mouse animation when switching to trackpad mode.
  void _ensureTrackpadMode() {
    silkyScrollState.cancelSilkyScroll();
  }

  @override
  Widget build(BuildContext context) {
    silkyScrollState.widgetContext = context;
    silkyScrollState.detectBouncingPhysics(context);
    if (widget.edgeBump) {
      silkyScrollState.bumpMotionDisabled =
          MediaQuery.maybeDisableAnimationsOf(context) == true;
    }
    Widget content = widget.builder(
      context,
      silkyScrollState.silkyScrollController,
      currentPhysics,
      _currentDeviceKind,
    );
    final SilkyEdgeBumpController? bump = silkyScrollState.bumpController;
    if (widget.edgeBump && bump != null) {
      // Same tree whether or not a bump is playing, so nothing is remounted;
      // only this small subtree rebuilds per spring frame.
      content = AnimatedBuilder(
        animation: bump.listenable,
        child: content,
        builder: (BuildContext context, Widget? child) {
          final double offset = bump.offset;
          return ClipRect(
            clipBehavior: offset == 0 ? Clip.none : Clip.hardEdge,
            child: Transform.translate(
              offset: _bumpTranslation(offset),
              child: child,
            ),
          );
        },
      );
    }
    return MouseRegion(
      onEnter: (e) {
        silkyScrollGlobalManager.enteredKey(silkyScrollState.instanceKey);
      },
      onExit: (e) {
        silkyScrollGlobalManager.exitKey(silkyScrollState.instanceKey);
      },
      opaque: false,
      child: NotificationListener<OverscrollIndicatorNotification>(
        onNotification: (OverscrollIndicatorNotification overscroll) {
          if (silkyScrollState.isEdgeLocked ||
              silkyScrollState.isOverscrollLocked ||
              !widget.enableStretchEffect) {
            overscroll.disallowIndicator();
            return false;
          }
          silkyScrollState.isOverScrolling = true;
          return true;
        },
        child: Listener(
          onPointerHover: (PointerHoverEvent signalEvent) {
            _handleTrackpadCheck(signalEvent.kind);
          },
          onPointerSignal: _onPointerSignal,
          onPointerDown: (PointerDownEvent event) {
            if (event.kind == PointerDeviceKind.touch) {
              silkyScrollState.onTouchDown();
            }
          },
          onPointerMove: (PointerMoveEvent event) {
            if (event.kind == PointerDeviceKind.touch) {
              _updateDeviceKind(PointerDeviceKind.touch);
              silkyScrollState.setPointerDeviceKind(PointerDeviceKind.touch);
              // silkyScrollState.tryGestureUnlock(event.delta);
              silkyScrollState.triggerTouchAction(
                event.delta,
                PointerDeviceKind.touch,
              );
            }
          },
          onPointerPanZoomUpdate: (PointerPanZoomUpdateEvent event) {
            _updateDeviceKind(PointerDeviceKind.trackpad);
            silkyScrollState.setPointerDeviceKind(PointerDeviceKind.trackpad);
            silkyScrollGlobalManager.markPanZoomActivity();
            silkyScrollState.cancelSilkyScroll();

            silkyScrollState.triggerTouchAction(
              event.panDelta,
              PointerDeviceKind.trackpad,
            );
          },
          onPointerPanZoomEnd: (PointerPanZoomEndEvent event) {
            silkyScrollGlobalManager.clearPanZoomMemory();
          },
          onPointerUp: (PointerUpEvent event) {
            if (event.kind == PointerDeviceKind.touch) {
              if (silkyScrollState.isOverScrolling) {
                silkyScrollState.beginOverscrollLock(
                  widget.overScrollingLockingDelay,
                );
              }
              silkyScrollState.onTouchUp();
            }
          },
          child: content,
        ),
      ),
    );
  }

  /// Maps a signed bump [offset] (positive: pushed past the max end) to a
  /// translation along the scroll axis. Hitting the far end moves the content
  /// toward the start, so a gap opens past the end that was hit.
  Offset _bumpTranslation(double offset) {
    if (offset == 0) return Offset.zero;
    final ScrollController controller = silkyScrollState.clientController;
    final AxisDirection axisDirection = controller.hasClients
        ? controller.positions.first.axisDirection
        : (widget.direction == Axis.vertical
              ? AxisDirection.down
              : AxisDirection.right);
    final double shift = axisDirectionIsReversed(axisDirection)
        ? offset
        : -offset;
    return switch (axisDirectionToAxis(axisDirection)) {
      Axis.horizontal => Offset(shift, 0),
      Axis.vertical => Offset(0, shift),
    };
  }
}

/// Signature for the builder callback used by [SilkyScroll].
///
/// Receives a managed [ScrollController] and [ScrollPhysics] that must
/// be forwarded to the scrollable child.
typedef SilkyScrollWidgetBuilder =
    Widget Function(
      BuildContext context,
      ScrollController controller,
      ScrollPhysics physics,
      PointerDeviceKind? pointerDeviceKind,
    );
