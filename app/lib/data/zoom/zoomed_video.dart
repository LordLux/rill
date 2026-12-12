/// The zoom itself: a scale and a clip around the engine's own video widget — Task 41,
/// `architecture.md` §2.21.
///
/// **Inside the engine's surface, below the captions' link.** Captions are drawn by Flutter from
/// the unzoomed box (`caption_geometry.dart`) and follow `videoLayerLink`, whose target is outside
/// this, so a zoom moves nothing but the picture.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'zoom_geometry.dart';

/// How long a change of zoom takes.
const Duration kZoomDuration = Duration(milliseconds: 200);

class ZoomedVideo extends StatefulWidget {
  const ZoomedVideo({super.key, required this.zoom, required this.child});

  final ValueListenable<ZoomView> zoom;
  final Widget child;

  @override
  State<ZoomedVideo> createState() => _ZoomedVideoState();
}

class _ZoomedVideoState extends State<ZoomedVideo> with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(vsync: this, duration: kZoomDuration, value: 1);

  /// Where the change in flight started from, and what is on screen now.
  ZoomFrame _from = ZoomFrame.identity;
  ZoomFrame _shown = ZoomFrame.identity;

  /// The box [_shown] was drawn in, and the one [_from] belongs to. A frame is a scale of a box, so
  /// a change that arrives with a new box (fullscreen, theatre, a resize) cannot be blended with
  /// the old frame: it snaps.
  Size? _box;
  Size? _fromBox;

  @override
  void initState() {
    super.initState();
    widget.zoom.addListener(_changed);
  }

  @override
  void didUpdateWidget(ZoomedVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.zoom, widget.zoom)) return;
    oldWidget.zoom.removeListener(_changed);
    widget.zoom.addListener(_changed);
  }

  /// A surface mounted while zoomed shows the zoom at once; only a change animates.
  void _changed() {
    _from = _shown;
    _fromBox = _box;
    _animation.forward(from: 0);
    setState(() {});
  }

  @override
  void dispose() {
    widget.zoom.removeListener(_changed);
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final box = constraints.biggest;
        final target = zoomFrame(widget.zoom.value, box);
        _box = box;
        // The same three widgets zoomed or not, so a change of zoom never remounts the video.
        return AnimatedBuilder(
          animation: _animation,
          child: widget.child,
          builder: (context, child) {
            final blending = _animation.value < 1 && (_fromBox == null || _fromBox == box);
            _shown = !blending
                ? target
                : ZoomFrame.lerp(_from, target, Curves.easeInOut.transform(_animation.value));
            return ClipRect(
              clipper: _MiddleClipper(_shown.widthFactor, _shown.heightFactor),
              child: Transform.scale(scale: _shown.scale, child: child),
            );
          },
        );
      },
    );
  }
}

/// The middle part of the box.
class _MiddleClipper extends CustomClipper<Rect> {
  const _MiddleClipper(this.widthFactor, this.heightFactor);

  final double widthFactor;
  final double heightFactor;

  @override
  Rect getClip(Size size) => Rect.fromCenter(
        center: size.center(Offset.zero),
        width: size.width * widthFactor,
        height: size.height * heightFactor,
      );

  @override
  bool shouldReclip(covariant _MiddleClipper oldClipper) =>
      oldClipper.widthFactor != widthFactor || oldClipper.heightFactor != heightFactor;
}
