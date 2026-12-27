import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// An [IgnorePointer] that really is only about the pointer, for what is out of sight but still there.
///
/// Flutter's own also takes a screen reader's press away from everything in it, and the reader goes on saying what is
/// there: buttons that do nothing (`architecture.md` F74).
class IgnorePointerOnly extends SingleChildRenderObjectWidget {
  const IgnorePointerOnly({super.key, this.ignoring = true, super.child});

  final bool ignoring;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderIgnorePointerOnly(ignoring);

  @override
  void updateRenderObject(BuildContext context, covariant RenderIgnorePointerOnly renderObject) => renderObject.ignoring = ignoring;
}

class RenderIgnorePointerOnly extends RenderProxyBox {
  RenderIgnorePointerOnly(this.ignoring);

  /// Asked at the next hit test. Nothing that is laid out, painted or read depends on it.
  bool ignoring;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => !ignoring && super.hitTest(result, position: position);
}
