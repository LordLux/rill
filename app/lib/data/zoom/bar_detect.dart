/// Finding solid black bars in one decoded frame — Task 41, `architecture.md` §2.21.
///
/// Pure Dart over a pixel buffer, so it runs in the grab isolate on mpv's own memory and in tests
/// on synthetic frames. Four bytes a pixel; the order of the colour bytes does not matter, since a
/// pixel's brightness is the largest of its first three.
library;

import 'dart:typed_data';

/// Four distances in from the frame's edges, as fractions of its width (left, right) or height
/// (top, bottom).
class BarInsets {
  const BarInsets({this.left = 0, this.top = 0, this.right = 0, this.bottom = 0});

  static const BarInsets none = BarInsets();

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool get isNone => left == 0 && top == 0 && right == 0 && bottom == 0;

  @override
  bool operator ==(Object other) =>
      other is BarInsets && other.left == left && other.top == top && other.right == right && other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() =>
      'BarInsets(l ${left.toStringAsFixed(3)}, t ${top.toStringAsFixed(3)}, r ${right.toStringAsFixed(3)}, b ${bottom.toStringAsFixed(3)})';
}

/// What one frame says about its bars.
class BarMeasurement {
  const BarMeasurement({
    required this.width,
    required this.height,
    required this.bars,
    required this.picture,
    required this.lit,
    required this.blank,
  });

  final int width;
  final int height;

  /// Solid black from each edge inwards: every sampled pixel of every row or column in it is at or
  /// below the threshold.
  final BarInsets bars;

  /// Where each side's *picture* starts: the first row or column that is at least half lit. Never
  /// nearer the edge than [bars]. What lies between the two is sparse content (a subtitle, a logo).
  final BarInsets picture;

  /// The fraction of sampled pixels above the threshold inside the rectangle [bars] leaves.
  final double lit;

  /// Nothing in the frame is above the threshold.
  final bool blank;
}

/// The furthest in from one edge a bar is looked for. A vertical video in a 16:9 frame is 34% a
/// side; anything past this is a dark picture, not a bar.
const double kMaxBarFraction = 0.4;

/// Brightness at or below which a pixel counts as black (0–255). Chosen from the measured noise in
/// real bars (`architecture.md` F66).
const int kDefaultBlackThreshold = 24;

/// The brightest value in every row and in every column. For measurements (`RILL_ZOOM_PROBE`).
(Uint8List, Uint8List) peakProfiles(Uint8List pixels, {required int width, required int height, required int stride}) {
  final rows = Uint8List(height);
  final columns = Uint8List(width);
  for (var y = 0; y < height; y++) {
    var offset = y * stride;
    for (var x = 0; x < width; x++, offset += 4) {
      var peak = pixels[offset];
      if (pixels[offset + 1] > peak) peak = pixels[offset + 1];
      if (pixels[offset + 2] > peak) peak = pixels[offset + 2];
      if (peak > rows[y]) rows[y] = peak;
      if (peak > columns[x]) columns[x] = peak;
    }
  }
  return (rows, columns);
}

/// Measure [pixels]. [step] samples every n-th pixel *along* a row or column; every row and column
/// from the edge inwards is still visited, so a bar cannot hide a line of text.
BarMeasurement measureBars(
  Uint8List pixels, {
  required int width,
  required int height,
  required int stride,
  int threshold = kDefaultBlackThreshold,
  int step = 2,
}) {
  bool isLit(int offset) =>
      pixels[offset] > threshold || pixels[offset + 1] > threshold || pixels[offset + 2] > threshold;

  /// How many of the samples on one line are lit; stops early once [stopAt] are.
  int litOn(int start, int pixelStride, int count, int stopAt) {
    var found = 0;
    for (var i = 0; i < count; i += step) {
      if (isLit(start + i * pixelStride)) {
        found++;
        if (found >= stopAt) break;
      }
    }
    return found;
  }

  /// Scan inwards over [lines] lines of [length] pixels: the number of black ones, and the index of
  /// the first at least half lit.
  (int, int) scan(int lines, int length, int Function(int line) startOf, int pixelStride) {
    final limit = (lines * kMaxBarFraction).floor();
    final half = (((length + step - 1) ~/ step) / 2).ceil();
    var black = 0;
    while (black < limit && litOn(startOf(black), pixelStride, length, 1) == 0) {
      black++;
    }
    var dense = black;
    while (dense < limit && litOn(startOf(dense), pixelStride, length, half) < half) {
      dense++;
    }
    return (black, dense);
  }

  final (top, pictureTop) = scan(height, width, (y) => y * stride, 4);
  final (bottom, pictureBottom) = scan(height, width, (y) => (height - 1 - y) * stride, 4);
  // Columns are read between the horizontal bars: what is in those is black, and half lit means
  // half of the picture's own height.
  final rows = height - top - bottom;
  final (left, pictureLeft) = scan(width, rows, (x) => top * stride + x * 4, stride);
  final (right, pictureRight) = scan(width, rows, (x) => top * stride + (width - 1 - x) * 4, stride);

  var sampled = 0;
  var litCount = 0;
  for (var y = top; y < height - bottom; y += 4) {
    for (var x = left; x < width - right; x += 4) {
      sampled++;
      if (isLit(y * stride + x * 4)) litCount++;
    }
  }
  var blank = litCount == 0;
  if (blank) {
    // The coarse grid can miss a thin line: ask every row the bars did not cover.
    for (var y = 0; y < height && blank; y++) {
      if (litOn(y * stride, 4, width, 1) > 0) blank = false;
    }
  }

  return BarMeasurement(
    width: width,
    height: height,
    bars: BarInsets(left: left / width, top: top / height, right: right / width, bottom: bottom / height),
    picture: BarInsets(
      left: pictureLeft / width,
      top: pictureTop / height,
      right: pictureRight / width,
      bottom: pictureBottom / height,
    ),
    lit: sampled == 0 ? 0 : litCount / sampled,
    blank: blank,
  );
}
