import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A [RichText] whose links speak for the Tab stops that lie over them (`LinkifiedText`).
///
/// A link inside a text cannot take the focus, so its Tab stop is a widget of its own. A screen reader finds the link in
/// its place in the text, because Flutter makes every link an item. With a name on the stop it found the same link again,
/// outside the text (`architecture.md` F74). So the stop is silent, and the link says what is true of the stop.
class LinkParagraph extends RichText {
  LinkParagraph({
    super.key,
    required super.text,
    super.maxLines,
    super.overflow,
    super.textScaler,
    super.selectionRegistrar,
    super.selectionColor,
    required this.links,
    required this.onLaidOut,
  });

  /// Every link in [text], in order: what a press does, and whether it has the keyboard. Null where Tab does not stop.
  final List<({VoidCallback onTap, bool? focused})> links;

  /// After every layout: a link may have moved, or be cut off now.
  final VoidCallback onLaidOut;

  @override
  RenderLinkParagraph createRenderObject(BuildContext context) => RenderLinkParagraph(
    text,
    textDirection: Directionality.of(context),
    maxLines: maxLines,
    overflow: overflow,
    textScaler: textScaler,
    locale: Localizations.maybeLocaleOf(context),
    registrar: selectionRegistrar,
    selectionColor: selectionColor,
    links: links,
    onLaidOut: onLaidOut,
  );

  @override
  void updateRenderObject(BuildContext context, RenderLinkParagraph renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..links = links
      ..onLaidOut = onLaidOut;
  }
}

class RenderLinkParagraph extends RenderParagraph {
  RenderLinkParagraph(
    super.text, {
    required super.textDirection,
    super.maxLines,
    super.overflow,
    super.textScaler,
    super.locale,
    super.registrar,
    super.selectionColor,
    required this._links,
    required this.onLaidOut,
  });

  VoidCallback onLaidOut;

  List<({VoidCallback onTap, bool? focused})> _links;
  set links(List<({VoidCallback onTap, bool? focused})> value) {
    if (listEquals(value, _links)) return;
    _links = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void performLayout() {
    super.performLayout();
    onLaidOut();
  }

  /// Flutter's own items, with the focus added to those of the links: a link has no way to bring it along.
  ///
  /// **To check when Flutter is updated:** `updateWith` replaces all that an item holds, so whatever a newer Flutter puts
  /// into these is lost unless it is copied here. One that lets a link take the focus makes this class unnecessary.
  @override
  void assembleSemanticsNode(SemanticsNode node, SemanticsConfiguration config, Iterable<SemanticsNode> children) {
    super.assembleSemanticsNode(node, config, children);
    var next = 0;
    node.visitChildren((item) {
      if (!item.flagsCollection.isLink) return true;
      final link = _links[next++]; // those that are cut off are the last, and have no item
      item.updateWith(
        config: SemanticsConfiguration()
          ..sortKey = item.sortKey
          ..textDirection = item.textDirection
          ..attributedLabel = item.attributedLabel
          ..isHidden = item.flagsCollection.isHidden
          ..isLink = true
          ..onTap = link.onTap
          ..isFocused = link.focused,
      );
      return true;
    });
  }
}
