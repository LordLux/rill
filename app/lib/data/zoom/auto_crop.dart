/// Deciding what auto mode crops, from one scan after another — Task 41, `architecture.md` §2.21.
/// Pure: measurements and the time they were taken go in, a [Crop] comes out.
///
/// The rules, and why each is there:
/// - **A mostly black frame cannot zoom in** ([minLit]): its "bars" are the dark picture. It can
///   zoom out: darkness only makes a bar look larger, so a smaller one is a lit pixel in the crop.
/// - **Centred only**: opposite sides lose the same, the smaller of the two. A dark half of a
///   scene is not a bar.
/// - **Zooming in is slow**: [agreeingScans] scans that agree, over at least [hold], so a white
///   box on black for a moment changes nothing. Except when the viewer asks ([add]'s `now`).
/// - **Zooming out is immediate**: the first scan that finds anything in a cropped area.
/// - **At most [maxHorizontal] a side and [maxVertical] top and bottom**, whatever was measured.
/// - **Text or a logo in a bar keeps that side** for [contentHold] after it was last seen, or the
///   picture would zoom in and out with every line of a burned-in subtitle.
library;

import 'dart:math' as math;

import 'bar_detect.dart';
import 'zoom_geometry.dart';

class AutoCrop {
  AutoCrop({
    this.agreeingScans = 3,
    this.hold = const Duration(seconds: 6),
    this.contentHold = const Duration(minutes: 2),
  });

  final int agreeingScans;
  final Duration hold;
  final Duration contentHold;

  static const double maxHorizontal = 0.35;
  static const double maxVertical = 0.25;

  /// Share of the picture that must be lit for a frame to count. False bars on dark frames were
  /// measured at up to 0.24 lit, the darkest true letterbox frame at 0.34.
  static const double minLit = 0.3;

  /// Two scans agree, and a crop is unchanged, within this share of the picture.
  static const double tolerance = 0.008;

  /// How far a side's mostly-lit part must start past its first lit pixel for what lies between to
  /// be text or a logo in a bar.
  static const double sparseGap = 0.02;

  final _Axis _horizontal = _Axis(maxHorizontal);
  final _Axis _vertical = _Axis(maxVertical);

  Crop get crop => Crop(horizontal: _horizontal.current, vertical: _vertical.current);

  /// Whether a crop is waiting to be confirmed, so the next scan is worth taking soon.
  bool get pending => _horizontal.pendingCount > 0 || _vertical.pendingCount > 0;

  void reset() {
    _horizontal.reset();
    _vertical.reset();
  }

  /// Takes one scan made at [at], a clock that need only run while scanning does. True when [crop]
  /// changed. [now] is the viewer asking for what is on screen: a frame lit enough to count is
  /// taken at once, without waiting for others to agree.
  bool add(BarMeasurement scan, Duration at, {bool now = false}) {
    if (scan.blank) return false;
    final dark = !usable(scan);
    final before = crop;
    final bars = scan.bars;
    final picture = scan.picture;
    _take(_horizontal, bars.left, picture.left, bars.right, picture.right, at, dark, now);
    _take(_vertical, bars.top, picture.top, bars.bottom, picture.bottom, at, dark, now);
    return crop != before;
  }

  /// Whether a frame can say how much to crop.
  static bool usable(BarMeasurement scan) => !scan.blank && scan.lit >= minLit;

  void _take(_Axis axis, double near, double nearPicture, double far, double farPicture, Duration at, bool dark, bool now) {
    axis.remember(0, near, nearPicture, at, contentHold);
    axis.remember(1, far, farPicture, at, contentHold);
    final smaller = math.min(near, far);

    // Anything inside the cropped area: show it now.
    if (smaller < axis.current - tolerance) {
      axis.current = math.min(smaller, axis.limit);
      axis.clearPending();
      return;
    }
    // A dark frame neither starts, counts toward nor breaks an agreement to zoom in.
    if (dark) return;
    // The scan ran to its end without meeting the picture: not a bar that was found.
    if (math.max(near, far) >= kMaxBarFraction - 0.001) {
      axis.clearPending();
      return;
    }

    var candidate = math.min(smaller, axis.limit);
    for (final held in axis.held) {
      if (held != null) candidate = math.min(candidate, held.bar);
    }
    if (now) {
      axis.current = candidate;
      axis.clearPending();
      return;
    }
    if (candidate <= axis.current + tolerance) {
      axis.clearPending();
      return;
    }
    if (axis.pendingCount == 0 || (candidate - axis.pendingFirst).abs() > tolerance) {
      axis
        ..pendingFirst = candidate
        ..pendingLow = candidate
        ..pendingSince = at
        ..pendingCount = 1;
    } else {
      axis
        ..pendingLow = math.min(axis.pendingLow, candidate)
        ..pendingCount += 1;
    }
    if (axis.pendingCount >= agreeingScans && at - axis.pendingSince >= hold) {
      axis.current = axis.pendingLow;
      axis.clearPending();
    }
  }
}

class _Axis {
  _Axis(this.limit);

  final double limit;
  double current = 0;

  double pendingFirst = 0;
  double pendingLow = 0;
  Duration pendingSince = Duration.zero;
  int pendingCount = 0;

  /// Per side: the smallest bar measured while something sparse sat in it, and when last.
  final List<({double bar, Duration at})?> held = [null, null];

  void remember(int side, double bar, double picture, Duration at, Duration contentHold) {
    var entry = held[side];
    if (entry != null && at - entry.at > contentHold) entry = null;
    if (picture - bar > AutoCrop.sparseGap) {
      entry = (bar: entry == null ? bar : math.min(bar, entry.bar), at: at);
    }
    held[side] = entry;
  }

  void clearPending() => pendingCount = 0;

  void reset() {
    current = 0;
    pendingCount = 0;
    held[0] = null;
    held[1] = null;
  }
}
