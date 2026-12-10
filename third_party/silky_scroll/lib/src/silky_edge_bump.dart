import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';

/// Largest displayed bump in logical px; repeated kicks saturate towards it.
const double kEdgeBumpMaxPx = 14.0;

/// Spring stiffness (mass is 1).
const double _kBumpStiffness = 500.0;

/// Spring damping ratio: below 1 so there is one tiny overshoot on return.
const double _kBumpDampingRatio = 0.75;

/// Spring velocity (px/s) per px of mouse-wheel delta; one ~100 px notch at
/// rest peaks near 8 px displayed.
const double _kBumpWheelVelocityPerPx = 4.6;

/// Spring velocity (px/s) per px of trackpad / touch overflow.
const double _kBumpPanVelocityPerPx = 60.0;

/// Scale applied to the smooth-scroll impact velocity before it is used.
const double _kBumpImpactScale = 0.35;

/// Largest velocity (px/s) a single kick may carry; approaches [kEdgeBumpMaxPx].
const double _kBumpMaxKickVelocity = 1200.0;

/// Cap on the summed velocity (px/s) so stacked kicks cannot run away.
const double _kBumpMaxVelocity = 1600.0;

/// Cap on the undisplayed spring position (px) so a long burst returns quickly.
const double _kBumpMaxRawPx = kEdgeBumpMaxPx * 3;

/// Displayed offsets smaller than this (px) are reported as exactly zero.
const double _kBumpRestPx = 0.01;

final SpringDescription _kBumpSpring = SpringDescription.withDampingRatio(
  mass: 1.0,
  stiffness: _kBumpStiffness,
  ratio: _kBumpDampingRatio,
);

/// Drives the paint-only "edge bump" of an opted-in [SilkyScroll].
///
/// The spring position is signed in scroll coordinates: positive means the
/// content was pushed past the max end, negative past the start. It never
/// touches the [ScrollPosition]; the widget only translates what it paints by
/// [offset].
final class SilkyEdgeBumpController {
  SilkyEdgeBumpController({required TickerProvider vsync})
    : _controller = AnimationController.unbounded(vsync: vsync);

  final AnimationController _controller;

  /// Notifies on every spring frame.
  Listenable get listenable => _controller;

  /// Whether the spring is moving or displaced.
  bool get isActive => _controller.isAnimating || _rawValue != 0;

  double get _rawValue => _controller.value;

  /// Signed displayed offset in scroll coordinates, `0` at rest.
  double get offset {
    final double raw = _controller.value;
    if (raw.abs() < _kBumpRestPx) return 0.0;
    final double shown = kEdgeBumpMaxPx * _tanh(raw / kEdgeBumpMaxPx);
    return shown.abs() < _kBumpRestPx ? 0.0 : shown;
  }

  /// Kicks the spring from one mouse-wheel notch of [delta] px.
  void kickWheel(double delta) =>
      _kick(_capKick(delta * _kBumpWheelVelocityPerPx));

  /// Kicks the spring from a smooth scroll hitting the end at [velocity] px/s.
  void kickImpact(double velocity) =>
      _kick(_capKick(velocity * _kBumpImpactScale));

  /// Kicks the spring from a trackpad / touch push of [overflow] px.
  ///
  /// Ignored while the spring is still travelling outward, so a continuous pan
  /// does not keep adding velocity.
  void kickPan(double overflow) {
    if (overflow == 0) return;
    if (_controller.velocity * overflow > 0) return;
    _kick(_capKick(overflow * _kBumpPanVelocityPerPx));
  }

  /// Stops the spring and snaps back to zero.
  void reset() {
    if (_controller.value == 0 && !_controller.isAnimating) return;
    _controller.value = 0;
  }

  void dispose() => _controller.dispose();

  double _capKick(double velocity) =>
      velocity.clamp(-_kBumpMaxKickVelocity, _kBumpMaxKickVelocity);

  void _kick(double kick) {
    if (kick == 0) return;
    final double velocity = (_controller.velocity + kick).clamp(
      -_kBumpMaxVelocity,
      _kBumpMaxVelocity,
    );
    final double start = _controller.value.clamp(
      -_kBumpMaxRawPx,
      _kBumpMaxRawPx,
    );
    _controller.animateWith(SpringSimulation(_kBumpSpring, start, 0, velocity));
  }
}

double _tanh(double x) {
  if (x > 20) return 1.0;
  if (x < -20) return -1.0;
  final double e = math.exp(2 * x);
  return (e - 1) / (e + 1);
}
