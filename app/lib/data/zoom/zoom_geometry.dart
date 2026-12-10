/// Where the picture goes under a zoom mode — Task 41, `architecture.md` §2.21. Pure geometry.
///
/// Every mode is centred, so a zoom is a scale about the middle of the player's box and a clip.
library;

import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

enum ZoomKind { original, auto, cover, ratio }

/// One of the picture modes. [ratio] is width over height and is set for [ZoomKind.ratio] alone.
@immutable
class ZoomMode {
  const ZoomMode._(this.kind, [this.ratio]);
  const ZoomMode.ratioOf(double ratio) : this._(ZoomKind.ratio, ratio);

  static const ZoomMode original = ZoomMode._(ZoomKind.original);
  static const ZoomMode auto = ZoomMode._(ZoomKind.auto);
  static const ZoomMode cover = ZoomMode._(ZoomKind.cover);
  static const ZoomMode wide32 = ZoomMode.ratioOf(32 / 9);
  static const ZoomMode wide21 = ZoomMode.ratioOf(21 / 9);

  final ZoomKind kind;
  final double? ratio;

  @override
  bool operator ==(Object other) => other is ZoomMode && other.kind == kind && other.ratio == ratio;

  @override
  int get hashCode => Object.hash(kind, ratio);

  @override
  String toString() => ratio == null ? 'ZoomMode.${kind.name}' : 'ZoomMode.ratio($ratio)';
}

/// What auto mode cuts off, as a share of the picture: [horizontal] off the left and the same off
/// the right, [vertical] off the top and the same off the bottom.
@immutable
class Crop {
  const Crop({this.horizontal = 0, this.vertical = 0});

  static const Crop none = Crop();

  final double horizontal;
  final double vertical;

  @override
  bool operator ==(Object other) => other is Crop && other.horizontal == horizontal && other.vertical == vertical;

  @override
  int get hashCode => Object.hash(horizontal, vertical);

  @override
  String toString() => 'Crop(h: ${horizontal.toStringAsFixed(3)}, v: ${vertical.toStringAsFixed(3)})';
}

/// The zoom-in steps run from 0 (100%) to this (300%), 10% each.
const int kMaxZoomSteps = 20;

/// Everything the video surface needs to draw a zoom.
@immutable
class ZoomView {
  const ZoomView({this.mode = ZoomMode.original, this.crop = Crop.none, this.steps = 0, this.aspect});

  static const ZoomView none = ZoomView();

  final ZoomMode mode;
  final Crop crop;
  final int steps;

  /// The video's width over its height. Null until it is known, and then nothing is zoomed.
  final double? aspect;

  ZoomView copyWith({ZoomMode? mode, Crop? crop, int? steps, double? aspect}) => ZoomView(
        mode: mode ?? this.mode,
        crop: crop ?? this.crop,
        steps: steps ?? this.steps,
        aspect: aspect ?? this.aspect,
      );

  @override
  bool operator ==(Object other) =>
      other is ZoomView && other.mode == mode && other.crop == crop && other.steps == steps && other.aspect == aspect;

  @override
  int get hashCode => Object.hash(mode, crop, steps, aspect);

  @override
  String toString() => 'ZoomView($mode, $crop, steps: $steps, aspect: $aspect)';
}

/// How the surface is drawn: scaled by [scale] about its middle, and clipped to the middle
/// [widthFactor] by [heightFactor] of the box.
@immutable
class ZoomFrame {
  const ZoomFrame({this.scale = 1, this.widthFactor = 1, this.heightFactor = 1});

  static const ZoomFrame identity = ZoomFrame();

  final double scale;
  final double widthFactor;
  final double heightFactor;

  static ZoomFrame lerp(ZoomFrame a, ZoomFrame b, double t) => ZoomFrame(
        scale: a.scale + (b.scale - a.scale) * t,
        widthFactor: a.widthFactor + (b.widthFactor - a.widthFactor) * t,
        heightFactor: a.heightFactor + (b.heightFactor - a.heightFactor) * t,
      );

  @override
  bool operator ==(Object other) =>
      other is ZoomFrame && other.scale == scale && other.widthFactor == widthFactor && other.heightFactor == heightFactor;

  @override
  int get hashCode => Object.hash(scale, widthFactor, heightFactor);

  @override
  String toString() => 'ZoomFrame($scale, $widthFactor x $heightFactor)';
}

/// The frame that draws [view] in a player of [box], whose video is fitted inside it.
ZoomFrame zoomFrame(ZoomView view, Size box) {
  final aspect = view.aspect;
  if (aspect == null || aspect <= 0 || box.isEmpty || !box.isFinite) return ZoomFrame.identity;
  final mode = view.mode;
  final steps = view.steps.clamp(0, kMaxZoomSteps);
  if (mode.kind == ZoomKind.original && steps == 0) return ZoomFrame.identity;

  // The picture as it is shown with no zoom.
  final picture = box.width / box.height > aspect
      ? Size(box.height * aspect, box.height)
      : Size(box.width, box.width / aspect);

  // The part of it the mode keeps.
  final content = switch (mode.kind) {
    ZoomKind.original || ZoomKind.cover => picture,
    ZoomKind.auto => Size(picture.width * (1 - 2 * view.crop.horizontal), picture.height * (1 - 2 * view.crop.vertical)),
    ZoomKind.ratio => aspect > mode.ratio!
        ? Size(picture.height * mode.ratio!, picture.height)
        : Size(picture.width, picture.width / mode.ratio!),
  };
  final fit = switch (mode.kind) {
    ZoomKind.original => 1.0,
    ZoomKind.cover => math.max(box.width / picture.width, box.height / picture.height),
    ZoomKind.auto || ZoomKind.ratio => math.min(box.width / content.width, box.height / content.height),
  };
  final scale = fit * (1 + steps / 10);
  return ZoomFrame(
    scale: scale,
    widthFactor: math.min(1, content.width * scale / box.width),
    heightFactor: math.min(1, content.height * scale / box.height),
  );
}
