import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../focus_ring.dart' show FocusRingShape;
import '../focus_surface.dart' show ArrowKeyClaim;

/// A horizontal slider drawn and driven here, **not a Material `Slider`**.
///
/// Every `Slider` hosts a value indicator in an `OverlayPortal`, which double-parents its
/// own semantics node when its anchor mounts, scrolls or fades (`architecture.md` F51); the
/// Windows accessibility bridge rejects that update and every one after it. This has no
/// overlay. Made for the volume (`VolumeBar`) and used wherever the app needs a slider.
///
/// Keyboard: the arrows move by [step], Home and End go to the ends, and the arrows are
/// claimed (`ArrowKeyClaim`) so no shortcut behind it fires as well. Screen readers get a
/// slider with increase and decrease actions, named [label] and saying [valueText].
class BarSlider extends StatefulWidget {
  const BarSlider({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    required this.valueText,
    this.min = 0,
    this.max = 100,
    this.step = 5,
    this.snap = 0,
    this.inactiveColor,
  });

  final double value;
  final ValueChanged<double> onChanged;

  /// What a screen reader calls it.
  final String label;

  /// How a value is said ("50%", "150 px").
  final String Function(double value) valueText;

  final double min;
  final double max;

  /// What an arrow key or a screen reader's increase and decrease move it by.
  final double step;

  /// A click or a drag lands on a multiple of this; 0 for anywhere.
  final double snap;

  /// The track beyond the thumb; the colour scheme's outline when null.
  final Color? inactiveColor;

  @override
  State<BarSlider> createState() => _BarSliderState();
}

class _BarSliderState extends State<BarSlider> with TickerProviderStateMixin {
  static const double _thumbRadius = 6;
  static const double _inset = 10;

  double get value => widget.value;
  double get _span => widget.max - widget.min;
  double get _fraction => _span <= 0 ? 0 : ((value - widget.min) / _span).clamp(0.0, 1.0);

  /// 0 to 1: the halo, while the pointer is anywhere on the bar; and the thumb swelling, while it is
  /// on the thumb or holding it. The click cursor is the thumb's alone.
  late final AnimationController _halo = AnimationController(vsync: this, duration: const Duration(milliseconds: 120));
  late final AnimationController _grow = AnimationController(vsync: this, duration: const Duration(milliseconds: 120));
  late final Animation<double> _haloCurve = CurvedAnimation(parent: _halo, curve: Curves.easeOut, reverseCurve: Curves.easeIn);
  late final Animation<double> _growCurve = CurvedAnimation(parent: _grow, curve: Curves.easeOut, reverseCurve: Curves.easeIn);

  bool _overBar = false;
  bool _overThumb = false;
  bool _pressed = false;

  @override
  void dispose() {
    _halo.dispose();
    _grow.dispose();
    super.dispose();
  }

  void _sync() {
    (_overBar || _pressed ? _halo.forward() : _halo.reverse());
    (_overThumb || _pressed ? _grow.forward() : _grow.reverse());
  }

  void _onHover(PointerEvent event, double width) {
    final track = width - 2 * _inset;
    final centre = Offset(_inset + track * _fraction, 20);
    final over = (event.localPosition - centre).distance <= _thumbRadius * 2;
    if (_overBar && over == _overThumb) return;
    setState(() {
      _overBar = true;
      _overThumb = over;
    });
    _sync();
  }

  void _onExit() {
    if (!_overBar && !_overThumb) return;
    setState(() {
      _overBar = false;
      _overThumb = false;
    });
    _sync();
  }

  void _press(bool down) {
    if (_pressed == down) return;
    _pressed = down;
    _sync();
  }

  double _clamped(double v) => v.clamp(widget.min, widget.max);

  void _set(double next) => widget.onChanged(_clamped(next));

  double _snapped(double v) => widget.snap > 0 ? (v / widget.snap).round() * widget.snap : v;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowUp) {
      _set(value + widget.step);
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowDown) {
      _set(value - widget.step);
    } else if (key == LogicalKeyboardKey.home) {
      _set(widget.min);
    } else if (key == LogicalKeyboardKey.end) {
      _set(widget.max);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ArrowKeyClaim(
      child: FocusRingShape(
        shape: const StadiumBorder(),
        child: Focus(
          onKeyEvent: _onKey,
          child: Semantics(
            slider: true,
            label: widget.label,
            value: widget.valueText(value),
            increasedValue: widget.valueText(_clamped(value + widget.step)),
            decreasedValue: widget.valueText(_clamped(value - widget.step)),
            onIncrease: () => _set(value + widget.step),
            onDecrease: () => _set(value - widget.step),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // The track runs between the thumb's end stops, so both ends are reachable.
                const inset = _inset;
                final track = constraints.maxWidth - 2 * inset;
                // Mounted while it animates open, so the track can be zero-width or less.
                double fromDx(double dx) => track <= 0
                    ? value
                    : _snapped(widget.min + ((dx - inset) / track).clamp(0.0, 1.0) * _span);
                return MouseRegion(
                  opaque: false,
                  cursor: _overThumb || _pressed ? SystemMouseCursors.click : MouseCursor.defer,
                  onHover: (event) => _onHover(event, constraints.maxWidth),
                  onExit: (_) => _onExit(),
                  child: Listener(
                    onPointerDown: (_) => _press(true),
                    onPointerUp: (_) => _press(false),
                    onPointerCancel: (_) => _press(false),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (d) => _set(fromDx(d.localPosition.dx)),
                      onHorizontalDragUpdate: (d) => _set(fromDx(d.localPosition.dx)),
                      child: SizedBox(
                        height: 40,
                        width: constraints.maxWidth,
                        child: AnimatedBuilder(
                          animation: Listenable.merge([_haloCurve, _growCurve]),
                          builder: (context, _) => CustomPaint(
                            painter: _BarPainter(
                              fraction: _fraction,
                              active: scheme.primary,
                              inactive: widget.inactiveColor ?? scheme.outlineVariant,
                              inset: inset,
                              halo: _haloCurve.value,
                              grow: _growCurve.value,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.fraction,
    required this.active,
    required this.inactive,
    required this.inset,
    required this.halo,
    required this.grow,
  });

  final double fraction;
  final Color active;
  final Color inactive;
  final double inset;
  final double halo;
  final double grow;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final left = inset;
    final right = size.width - inset;
    final x = left + (right - left) * fraction.clamp(0.0, 1.0);
    final track = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(left, y), Offset(right, y), track..color = inactive);
    canvas.drawLine(Offset(left, y), Offset(x, y), track..color = active);
    // The halo, under the thumb, then the thumb a little bigger while it is hovered or held.
    if (halo > 0) canvas.drawCircle(Offset(x, y), 6 * 1.75 * halo, Paint()..color = active.withValues(alpha: 0.5));
    canvas.drawCircle(Offset(x, y), 6 * (1 + 0.3 * grow), Paint()..color = active);
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      fraction != old.fraction ||
      active != old.active ||
      inactive != old.inactive ||
      inset != old.inset ||
      halo != old.halo ||
      grow != old.grow;
}
