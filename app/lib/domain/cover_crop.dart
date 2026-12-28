/// Detecting square or CD-case album art pillarboxed inside a landscape video
/// thumbnail.
///
/// YouTube Art Tracks ("Provided to YouTube by …") and many OST uploads have
/// no square song-credit cover (or carry YouTube's stock placeholder, which the
/// sidecar drops to null), so audio-only mode falls back to the 16:9 poster or
/// 4:3 tile thumbnail — a centered cover (typically 1:1, or ~1.13:1 for a CD
/// jewel-case front) flanked by two solid-color bars.
///
/// Split in two so pixel work runs once per URL and metadata arriving later
/// (artist badge, description, song credits) re-evaluates synchronously:
///
///  1. [analyzeThumbnailBars] inspects an RGBA pixel buffer and returns a
///     pure [ThumbnailBarAnalysis].
///  2. [decideSquareCoverCrop] combines that analysis with music/Art-Track
///     clues to return a [CoverCrop] (or `null` to keep the 16:9 frame).
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// How to crop a landscape thumbnail down to its centered album cover.
///
/// The crop is centered on the image with aspect ratio [aspectRatio] (1.0 for
/// a square cover, or up to ~1.20 for a CD jewel-case cover) and height
/// [heightFraction] of the source image (`1.0` for a 16:9 poster; `0.75` for a
/// 4:3 `hqdefault` whose top and bottom 12.5% are black letterboxing).
///
/// To paint it inside an [aspectRatio] `BoxFit.cover` frame, scale the image by
/// [displayScale]: `BoxFit.cover` fits the image height to the frame and crops
/// left/right symmetrically to [aspectRatio], while `1 / heightFraction` zooms
/// past any 4:3 top/bottom letterboxing plus a tiny [bleedMargin] to hide JPEG
/// 4:2:0 macroblock ringing along the pillarbox seam.
class CoverCrop {
  const CoverCrop({
    required this.heightFraction,
    this.aspectRatio = 1.0,
    this.bleedMargin = defaultBleedMargin,
  });

  /// Half a percent per side (~3.5 px on 720p) trims JPEG chroma bleed along
  /// the pillarbox seam without visibly clipping album artwork.
  static const double defaultBleedMargin = 0.01;

  /// Active cover height divided by source image height, in `(0, 1]`.
  final double heightFraction;

  /// Detected cover width / height (`1.0` for a square cover, ~`1.13` for a
  /// CD jewel-case cover).
  final double aspectRatio;

  /// Extra scale added on top of `1 / heightFraction` to clip seam ringing.
  final double bleedMargin;

  /// Scale factor to apply to a centered `BoxFit.cover` child in an
  /// [aspectRatio] box.
  double get displayScale => (1.0 / heightFraction) * (1.0 + bleedMargin);

  @override
  bool operator ==(Object other) =>
      other is CoverCrop &&
      other.heightFraction == heightFraction &&
      other.aspectRatio == aspectRatio &&
      other.bleedMargin == bleedMargin;

  @override
  int get hashCode => Object.hash(heightFraction, aspectRatio, bleedMargin);

  @override
  String toString() =>
      'CoverCrop(aspectRatio: ${aspectRatio.toStringAsFixed(3)}, heightFraction: ${heightFraction.toStringAsFixed(3)})';
}

/// Pure pixel measurements of a thumbnail's potential cover pillarboxes.
class ThumbnailBarAnalysis {
  const ThumbnailBarAnalysis({
    required this.width,
    required this.height,
    required this.alreadySquare,
    required this.activeHeightFraction,
    required this.expectedSideFraction,
    required this.detectedAspectRatio,
    required this.barsUniformAndMatching,
    required this.barIsNearBlack,
    required this.centerContentFraction,
    required this.inwardLeftFraction,
    required this.inwardRightFraction,
    required this.leftSeamCoverage,
    required this.rightSeamCoverage,
  });

  /// Sentinel for an image too small or portrait-shaped to analyse.
  static const ThumbnailBarAnalysis none = ThumbnailBarAnalysis(
    width: 0,
    height: 0,
    alreadySquare: false,
    activeHeightFraction: 1.0,
    expectedSideFraction: 0.0,
    detectedAspectRatio: 0.0,
    barsUniformAndMatching: false,
    barIsNearBlack: false,
    centerContentFraction: 0.0,
    inwardLeftFraction: 0.0,
    inwardRightFraction: 0.0,
    leftSeamCoverage: 0.0,
    rightSeamCoverage: 0.0,
  );

  final int width;
  final int height;

  /// True when the source thumbnail is already approximately 1:1.
  final bool alreadySquare;

  /// Active height as a fraction of [height] after removing 4:3 black
  /// letterboxing (`1.0` for 16:9 or unletterboxed 4:3; ~`0.75` for 4:3
  /// `hqdefault` carrying a 16:9 frame).
  final double activeHeightFraction;

  /// Width of one pillarbox strip for a centered `1:1` square, as a fraction
  /// of [width] (~`0.21875` on 16:9, `0.125` on unletterboxed 4:3).
  final double expectedSideFraction;

  /// Aspect ratio (`innerWidth / activeHeight`) of the region left between
  /// the detected symmetric left and right bars (`1.0` for a square cover,
  /// ~`1.13` for a CD jewel-case cover, `1.33` for 4:3, `0.56` for 9:16).
  final double detectedAspectRatio;

  /// Whether both detected pillarbox strips are internally flat and match each
  /// other's RGB color within JPEG tolerance.
  final bool barsUniformAndMatching;

  /// Whether the shared pillarbox color is black / near-black.
  final bool barIsNearBlack;

  /// Share of sampled pixels inside the detected cover that differ clearly
  /// from the pillarbox color (rejects solid/blank frames).
  final double centerContentFraction;

  /// How far inward from the left/right edges the uniform bar color continues
  /// before meeting non-bar content, as a fraction of [width].
  final double inwardLeftFraction;
  final double inwardRightFraction;

  /// Share of active rows that step sharply from the bar color into artwork
  /// right at the detected cover's left/right boundaries.
  final double leftSeamCoverage;
  final double rightSeamCoverage;
}

/// Whether [description] carries the boilerplate YouTube stamps on auto-generated
/// Art Tracks.
///
/// Used only as a soft corroborating clue alongside pixel verification — never
/// as a sole gate, because YouTube localises the prose outside English. The
/// `℗` (U+2117) + middle-dot (` · `) pair is language-independent.
bool looksLikeArtTrackDescription(String? description) {
  if (description == null || description.isEmpty) return false;
  if (description.contains('Provided to YouTube by ')) return true;
  if (description.contains('Auto-generated by YouTube.')) return true;
  if (description.contains('\u2117') && description.contains(' \u00B7 ')) return true;
  return false;
}

/// Inspect [rgba] (4 bytes/pixel, R-G-B-A, row-major) for symmetric solid-color
/// pillarboxes framing a centered album cover.
///
/// Subsamples down to roughly 160 px wide so a 1280x720 poster scans in under
/// half a millisecond on the Dart isolate.
ThumbnailBarAnalysis analyzeThumbnailBars(
  Uint8List rgba, {
  required int width,
  required int height,
}) {
  if (width < 32 || height < 32 || rgba.length < width * height * 4) {
    return ThumbnailBarAnalysis.none;
  }

  final aspect = width / height;
  // Already square (e.g. a native 1:1 thumbnail): frame as 1:1 with no zoom.
  if (aspect >= 0.95 && aspect <= 1.05) {
    return ThumbnailBarAnalysis(
      width: width,
      height: height,
      alreadySquare: true,
      activeHeightFraction: 1.0,
      expectedSideFraction: 0.0,
      detectedAspectRatio: 1.0,
      barsUniformAndMatching: false,
      barIsNearBlack: false,
      centerContentFraction: 1.0,
      inwardLeftFraction: 0.0,
      inwardRightFraction: 0.0,
      leftSeamCoverage: 0.0,
      rightSeamCoverage: 0.0,
    );
  }

  // Portrait thumbnails or nearly-square images have no horizontal pillarboxes.
  if (aspect < 1.15) {
    return ThumbnailBarAnalysis.none;
  }

  // Subsample stride for fast scanning (~160 samples across width).
  final step = math.max(1, width ~/ 160);

  // Step 1: On 4:3-ish thumbnails (`hqdefault` 480x360, `sddefault` 640x480),
  // detect YouTube's symmetric black top/bottom letterbox bars (12.5% each).
  var activeTop = 0;
  var activeBottom = height;
  if (aspect < 1.5) {
    final maxLetterbox = (height * 0.18).floor();
    final topBlack = _scanBlackRows(rgba, width, height, step, fromTop: true, maxRows: maxLetterbox);
    final bottomBlack = _scanBlackRows(rgba, width, height, step, fromTop: false, maxRows: maxLetterbox);
    final minBlack = math.min(topBlack, bottomBlack);
    if (minBlack >= (height * 0.08).floor() && (topBlack - bottomBlack).abs() <= (height * 0.03).ceil()) {
      activeTop = minBlack;
      activeBottom = height - minBlack;
    }
  }

  final activeH = activeBottom - activeTop;
  if (activeH <= 0 || activeH >= width) {
    return ThumbnailBarAnalysis.none;
  }

  final squareSideWidth = (width - activeH) / 2.0;
  final expectedSideFraction = squareSideWidth / width;
  if (expectedSideFraction < 0.08) {
    return ThumbnailBarAnalysis.none;
  }

  final vMargin = math.max(2, (activeH * 0.02).round());
  final yStart = activeTop + vMargin;
  final yEnd = activeBottom - vMargin;
  if (yStart >= yEnd) {
    return ThumbnailBarAnalysis.none;
  }

  // Step 2: Measure the outermost 8% strips on both sides to find the
  // candidate pillarbox color quickly and reject full-bleed thumbnails early.
  final probeWidth = math.max(4, (width * 0.08).round());
  final outerLeftMean = _regionMeanRgb(rgba, width, 0, probeWidth, yStart, yEnd, step);
  final outerRightMean = _regionMeanRgb(rgba, width, width - probeWidth, width, yStart, yEnd, step);

  final outerLrDiff = _maxChannelDiff(
    outerLeftMean.$1,
    outerLeftMean.$2,
    outerLeftMean.$3,
    outerRightMean.$1,
    outerRightMean.$2,
    outerRightMean.$3,
  );

  final barR = (outerLeftMean.$1 + outerRightMean.$1) / 2.0;
  final barG = (outerLeftMean.$2 + outerRightMean.$2) / 2.0;
  final barB = (outerLeftMean.$3 + outerRightMean.$3) / 2.0;
  final barIsNearBlack = math.max(barR, math.max(barG, barB)) <= 24.0;

  final outerLeftUniform = _regionUniformity(rgba, width, 0, probeWidth, yStart, yEnd, step, barR, barG, barB);
  final outerRightUniform =
      _regionUniformity(rgba, width, width - probeWidth, width, yStart, yEnd, step, barR, barG, barB);

  ThumbnailBarAnalysis noBars() => ThumbnailBarAnalysis(
        width: width,
        height: height,
        alreadySquare: false,
        activeHeightFraction: activeH / height,
        expectedSideFraction: expectedSideFraction,
        detectedAspectRatio: 0.0,
        barsUniformAndMatching: false,
        barIsNearBlack: barIsNearBlack,
        centerContentFraction: 0.0,
        inwardLeftFraction: 0.0,
        inwardRightFraction: 0.0,
        leftSeamCoverage: 0.0,
        rightSeamCoverage: 0.0,
      );

  if (outerLrDiff > 12.0 ||
      outerLeftUniform.withinTolFraction < 0.97 ||
      outerRightUniform.withinTolFraction < 0.97 ||
      outerLeftUniform.meanDiff > 6.0 ||
      outerRightUniform.meanDiff > 6.0) {
    return noBars();
  }

  // Step 3: Scan inward from both edges to locate the actual artwork bounds.
  // Measuring the real bar width rather than hardcoding 21.875% catches CD
  // jewel-case covers (~1.13:1, ~18.3% bars) as well as exact 1:1 covers,
  // while still distinguishing 4:3 (12.5% bars) and 9:16 (34% bars).
  final inwardLeftPx = _scanInwardBar(
    rgba,
    width,
    yStart,
    yEnd,
    step,
    barR,
    barG,
    barB,
    fromLeft: true,
    maxCols: (width * 0.45).floor(),
  );
  final inwardRightPx = _scanInwardBar(
    rgba,
    width,
    yStart,
    yEnd,
    step,
    barR,
    barG,
    barB,
    fromLeft: false,
    maxCols: (width * 0.45).floor(),
  );

  final detectedSidePx = math.min(inwardLeftPx, inwardRightPx);
  if (detectedSidePx < (width * 0.08).round()) {
    return noBars();
  }

  // Re-verify full bar uniformity across the whole detected pillarbox width
  // (excluding a narrow seam margin for JPEG 4:2:0 ringing).
  final seamMargin = math.max(2, (width * 0.015).round());
  final leftBarEnd = detectedSidePx - seamMargin;
  final rightBarStart = width - detectedSidePx + seamMargin;
  if (leftBarEnd <= 0 || rightBarStart >= width) {
    return noBars();
  }

  final fullLeftMean = _regionMeanRgb(rgba, width, 0, leftBarEnd, yStart, yEnd, step);
  final fullRightMean = _regionMeanRgb(rgba, width, rightBarStart, width, yStart, yEnd, step);
  final fullLrDiff = _maxChannelDiff(
    fullLeftMean.$1,
    fullLeftMean.$2,
    fullLeftMean.$3,
    fullRightMean.$1,
    fullRightMean.$2,
    fullRightMean.$3,
  );
  final fullBarR = (fullLeftMean.$1 + fullRightMean.$1) / 2.0;
  final fullBarG = (fullLeftMean.$2 + fullRightMean.$2) / 2.0;
  final fullBarB = (fullLeftMean.$3 + fullRightMean.$3) / 2.0;

  final fullLeftUniform = _regionUniformity(rgba, width, 0, leftBarEnd, yStart, yEnd, step, fullBarR, fullBarG, fullBarB);
  final fullRightUniform =
      _regionUniformity(rgba, width, rightBarStart, width, yStart, yEnd, step, fullBarR, fullBarG, fullBarB);

  if (fullLrDiff > 12.0 ||
      fullLeftUniform.withinTolFraction < 0.97 ||
      fullRightUniform.withinTolFraction < 0.97 ||
      fullLeftUniform.meanDiff > 6.0 ||
      fullRightUniform.meanDiff > 6.0) {
    return noBars();
  }

  final leftEdge = detectedSidePx;
  final rightEdge = width - detectedSidePx;
  final innerWidth = rightEdge - leftEdge;
  if (innerWidth <= 0) {
    return noBars();
  }
  final detectedAspectRatio = innerWidth / activeH;

  // Step 4: Verify the center cover actually contains artwork (not blank).
  final innerMargin = math.max(2, (activeH * 0.03).round());
  final centerContentFraction = _nonBarFraction(
    rgba,
    width,
    leftEdge + innerMargin,
    rightEdge - innerMargin,
    yStart,
    yEnd,
    step,
    fullBarR,
    fullBarG,
    fullBarB,
    threshold: 20.0,
  );

  // Step 5: Measure vertical seam coverage right inside the detected cover's
  // left and right boundaries. A pasted cover steps sharply away from the bar
  // color across most of the height on both edges.
  final seamProbeWidth = math.max(3, (width * 0.025).round());
  final leftSeamCoverage = _seamCoverage(
    rgba,
    width,
    xStart: leftEdge + 1,
    xEnd: math.min(width, leftEdge + seamProbeWidth + 1),
    yStart: yStart,
    yEnd: yEnd,
    yStep: step,
    barR: fullBarR,
    barG: fullBarG,
    barB: fullBarB,
    threshold: 18.0,
  );
  final rightSeamCoverage = _seamCoverage(
    rgba,
    width,
    xStart: math.max(0, rightEdge - seamProbeWidth - 1),
    xEnd: rightEdge,
    yStart: yStart,
    yEnd: yEnd,
    yStep: step,
    barR: fullBarR,
    barG: fullBarG,
    barB: fullBarB,
    threshold: 18.0,
  );

  return ThumbnailBarAnalysis(
    width: width,
    height: height,
    alreadySquare: false,
    activeHeightFraction: activeH / height,
    expectedSideFraction: expectedSideFraction,
    detectedAspectRatio: detectedAspectRatio,
    barsUniformAndMatching: true,
    barIsNearBlack: math.max(fullBarR, math.max(fullBarG, fullBarB)) <= 24.0,
    centerContentFraction: centerContentFraction,
    inwardLeftFraction: inwardLeftPx / width,
    inwardRightFraction: inwardRightPx / width,
    leftSeamCoverage: leftSeamCoverage,
    rightSeamCoverage: rightSeamCoverage,
  );
}

/// Decide whether to crop to a centered album cover, combining pixel evidence
/// from [analysis] with metadata clues.
///
/// - [hasMusicClue]: the video is music-flagged (♪ badge, artist channel,
///   Topic channel, song credit card, or Art Track description).
/// - [isArtTrack]: stronger clue that YouTube auto-generated this as an Art
///   Track (Topic channel or Art Track description).
CoverCrop? decideSquareCoverCrop(
  ThumbnailBarAnalysis analysis, {
  required bool hasMusicClue,
  bool isArtTrack = false,
}) {
  if (analysis.alreadySquare) {
    return const CoverCrop(heightFraction: 1.0, aspectRatio: 1.0, bleedMargin: 0.0);
  }
  if (!analysis.barsUniformAndMatching) return null;
  if (analysis.centerContentFraction < 0.08) return null;

  final aspect = analysis.detectedAspectRatio;
  final expected = analysis.expectedSideFraction;
  final inL = analysis.inwardLeftFraction;
  final inR = analysis.inwardRightFraction;

  // Reject 4:3 video content (~1.33:1) and narrow portrait/9:16 content (~0.56:1).
  // Album covers are 1:1 or slightly wider for CD jewel-case scans (~1.13:1).
  const maxCoverAspect = 1.20;
  const minMusicCoverAspect = 0.80;
  const minStrictCoverAspect = 0.95;

  if (aspect > maxCoverAspect || aspect < minMusicCoverAspect) {
    return null;
  }

  // Reject vertical 9:16 clips whose bars reach ~34% each side.
  if (math.min(inL, inR) > expected + 0.07) {
    return null;
  }

  // Snap near-1:1 detections to exact 1.0 square; preserve genuinely wider
  // CD-case covers (e.g. 1.13:1) so nothing is clipped off their left/right
  // edges. For an Art Track whose own margin blends into the pillarbox color
  // (`aspect < 1.0`), snap back to the full 1.0 square so the margin is kept.
  double resolvedAspect() {
    if (aspect >= 0.96 && aspect <= 1.04) return 1.0;
    if (isArtTrack && aspect < 1.0) return 1.0;
    return aspect;
  }

  if (hasMusicClue) {
    // Music / Art Track: tolerate album covers whose edges partially blend into
    // the pillarbox color (e.g. dark sky on black bars, white margin on white).
    final modestBothSeams = analysis.leftSeamCoverage >= 0.30 && analysis.rightSeamCoverage >= 0.30;
    final strongOneSeam = math.max(analysis.leftSeamCoverage, analysis.rightSeamCoverage) >= 0.50;
    final coloredArtTrack = isArtTrack && !analysis.barIsNearBlack;
    if (modestBothSeams || strongOneSeam || coloredArtTrack) {
      return CoverCrop(
        heightFraction: analysis.activeHeightFraction,
        aspectRatio: resolvedAspect(),
      );
    }
    return null;
  }

  // Non-music channel (e.g. unofficial OST upload): require a square or
  // CD-case aspect ratio, symmetric pillarboxes, and razor-sharp vertical
  // seams right at both cover edges so studio backdrops and centered text
  // cards are never mis-cropped.
  if (aspect < minStrictCoverAspect) return null;
  final symmetric = (inL - inR).abs() <= 0.025;
  final crispSeams = analysis.leftSeamCoverage >= 0.65 && analysis.rightSeamCoverage >= 0.65;

  if (symmetric && crispSeams) {
    return CoverCrop(
      heightFraction: analysis.activeHeightFraction,
      aspectRatio: resolvedAspect(),
    );
  }
  return null;
}

/// Whether [analysis] could still produce a [CoverCrop] once stronger music /
/// Art Track metadata arrives from `videoInfoProvider`.
///
/// False for normal full-bleed thumbnails, so they can paint immediately
/// without waiting for `/next` to finish loading.
bool couldCropWithMusicClue(ThumbnailBarAnalysis analysis) =>
    decideSquareCoverCrop(analysis, hasMusicClue: true, isArtTrack: true) != null;

int _scanBlackRows(
  Uint8List rgba,
  int width,
  int height,
  int xStep, {
  required bool fromTop,
  required int maxRows,
}) {
  const blackThreshold = 24;
  var count = 0;
  for (var i = 0; i < maxRows; i++) {
    final y = fromTop ? i : (height - 1 - i);
    final rowBase = y * width * 4;
    var total = 0;
    var black = 0;
    for (var x = 0; x < width; x += xStep) {
      final o = rowBase + x * 4;
      final peak = math.max(rgba[o], math.max(rgba[o + 1], rgba[o + 2]));
      total++;
      if (peak <= blackThreshold) black++;
    }
    if (total > 0 && black / total >= 0.98) {
      count++;
    } else {
      break;
    }
  }
  return count;
}

(double, double, double) _regionMeanRgb(
  Uint8List rgba,
  int width,
  int xStart,
  int xEnd,
  int yStart,
  int yEnd,
  int step,
) {
  var sumR = 0.0;
  var sumG = 0.0;
  var sumB = 0.0;
  var count = 0;
  for (var y = yStart; y < yEnd; y += step) {
    final rowBase = y * width * 4;
    for (var x = xStart; x < xEnd; x += step) {
      final o = rowBase + x * 4;
      sumR += rgba[o];
      sumG += rgba[o + 1];
      sumB += rgba[o + 2];
      count++;
    }
  }
  if (count == 0) return (0, 0, 0);
  return (sumR / count, sumG / count, sumB / count);
}

({double withinTolFraction, double meanDiff}) _regionUniformity(
  Uint8List rgba,
  int width,
  int xStart,
  int xEnd,
  int yStart,
  int yEnd,
  int step,
  double barR,
  double barG,
  double barB,
) {
  const pixelTol = 16.0;
  var total = 0;
  var within = 0;
  var diffSum = 0.0;
  for (var y = yStart; y < yEnd; y += step) {
    final rowBase = y * width * 4;
    for (var x = xStart; x < xEnd; x += step) {
      final o = rowBase + x * 4;
      final diff = _maxChannelDiff(rgba[o].toDouble(), rgba[o + 1].toDouble(), rgba[o + 2].toDouble(), barR, barG, barB);
      total++;
      diffSum += diff;
      if (diff <= pixelTol) within++;
    }
  }
  if (total == 0) return (withinTolFraction: 0.0, meanDiff: 255.0);
  return (withinTolFraction: within / total, meanDiff: diffSum / total);
}

double _nonBarFraction(
  Uint8List rgba,
  int width,
  int xStart,
  int xEnd,
  int yStart,
  int yEnd,
  int step,
  double barR,
  double barG,
  double barB, {
  required double threshold,
}) {
  var total = 0;
  var different = 0;
  for (var y = yStart; y < yEnd; y += step) {
    final rowBase = y * width * 4;
    for (var x = xStart; x < xEnd; x += step) {
      final o = rowBase + x * 4;
      final diff = _maxChannelDiff(rgba[o].toDouble(), rgba[o + 1].toDouble(), rgba[o + 2].toDouble(), barR, barG, barB);
      total++;
      if (diff > threshold) different++;
    }
  }
  if (total == 0) return 0.0;
  return different / total;
}

int _scanInwardBar(
  Uint8List rgba,
  int width,
  int yStart,
  int yEnd,
  int yStep,
  double barR,
  double barG,
  double barB, {
  required bool fromLeft,
  required int maxCols,
}) {
  const threshold = 18.0;
  var cols = 0;
  for (var i = 0; i < maxCols; i++) {
    final x = fromLeft ? i : (width - 1 - i);
    var total = 0;
    var nonBar = 0;
    for (var y = yStart; y < yEnd; y += yStep) {
      final o = (y * width + x) * 4;
      final diff = _maxChannelDiff(rgba[o].toDouble(), rgba[o + 1].toDouble(), rgba[o + 2].toDouble(), barR, barG, barB);
      total++;
      if (diff > threshold) nonBar++;
    }
    if (total > 0 && nonBar / total >= 0.10) {
      break;
    }
    cols++;
  }
  return cols;
}

double _seamCoverage(
  Uint8List rgba,
  int width, {
  required int xStart,
  required int xEnd,
  required int yStart,
  required int yEnd,
  required int yStep,
  required double barR,
  required double barG,
  required double barB,
  required double threshold,
}) {
  if (xStart >= xEnd) return 0.0;
  var rows = 0;
  var stepped = 0;
  for (var y = yStart; y < yEnd; y += yStep) {
    rows++;
    final rowBase = y * width * 4;
    var hit = false;
    for (var x = xStart; x < xEnd; x++) {
      final o = rowBase + x * 4;
      final diff = _maxChannelDiff(rgba[o].toDouble(), rgba[o + 1].toDouble(), rgba[o + 2].toDouble(), barR, barG, barB);
      if (diff > threshold) {
        hit = true;
        break;
      }
    }
    if (hit) stepped++;
  }
  if (rows == 0) return 0.0;
  return stepped / rows;
}

double _maxChannelDiff(double r1, double g1, double b1, double r2, double g2, double b2) {
  final dr = (r1 - r2).abs();
  final dg = (g1 - g2).abs();
  final db = (b1 - b2).abs();
  return math.max(dr, math.max(dg, db));
}
