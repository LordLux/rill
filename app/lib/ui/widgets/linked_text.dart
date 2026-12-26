import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../focus_surface.dart';

/// A piece of a [LinkedText]. With [onTap] it is a link.
class TextPiece {
  const TextPiece(this.text, {this.style, this.onTap, this.spoken});

  final String text;

  /// On top of the text's own.
  final TextStyle? style;
  final VoidCallback? onTap;

  /// What a screen reader says for [text], where that is not the same.
  final String? spoken;
}

/// A text with links in it, which open by pointer, by keyboard and by screen reader.
///
/// A link inside a text cannot take the focus, so an invisible Tab stop lies over each one. It is silent, because a
/// screen reader finds the link itself, in its place in the text, and the link says whether its stop has the keyboard
/// (`architecture.md` F74).
class LinkedText extends StatefulWidget {
  const LinkedText(
    this.pieces, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.selectable = true,
  });

  final List<TextPiece> pieces;
  final TextStyle? style;
  final TextAlign textAlign;
  final int? maxLines;
  final TextOverflow overflow;

  /// Selects on its own. False for one that is part of a larger selection, or of none.
  final bool selectable;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  final GlobalKey _paragraphKey = GlobalKey();

  /// Where each link sits in the text, and what it does now. An empty one has no place, so it is none.
  List<({int start, int end, VoidCallback onTap})> _links = const [];

  /// One for each link, and the same one for as long as the text stays the same: with a new one, a click is lost when
  /// the page is built between press and release.
  List<TapGestureRecognizer> _recognizers = const [];

  /// The Tab stops, for the first so many links: the rest are cut off.
  List<Rect> _stops = const [];

  /// Which stop has the keyboard.
  int? _focused;

  @override
  void initState() {
    super.initState();
    _findLinks();
    _makeRecognizers();
  }

  @override
  void didUpdateWidget(LinkedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _findLinks();
    List<Object> said(LinkedText of) => [for (final piece in of.pieces) (piece.text, piece.onTap != null)];
    if (listEquals(said(oldWidget), said(widget))) return;
    _disposeRecognizers();
    _makeRecognizers();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _findLinks() {
    final links = <({int start, int end, VoidCallback onTap})>[];
    var start = 0;
    for (final piece in widget.pieces) {
      final end = start + piece.text.length;
      final onTap = piece.onTap;
      if (onTap != null && end > start) links.add((start: start, end: end, onTap: onTap));
      start = end;
    }
    _links = links;
  }

  void _makeRecognizers() {
    _recognizers = [for (var i = 0; i < _links.length; i++) TapGestureRecognizer()..onTap = () => _links[i].onTap()];
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
  }

  /// Measures the links after every layout of the paragraph, not only after a build: a description that opens grows
  /// around the same text, and brings more of them into view. Keeps those that are showing, because a Tab stop on text
  /// nobody can see would be a ghost.
  void _measureLinks() {
    if (!mounted) return;
    final render = _paragraphKey.currentContext?.findRenderObject();
    if (render is! RenderParagraph || !render.hasSize) return;
    final stops = <Rect>[];
    for (final link in _links) {
      final boxes = render.getBoxesForSelection(TextSelection(baseOffset: link.start, extentOffset: link.end));
      if (boxes.isEmpty) break;
      var rect = boxes.first.toRect();
      for (final box in boxes.skip(1)) {
        rect = rect.expandToInclude(box.toRect());
      }
      if (rect.bottom > render.size.height + 1) break;
      stops.add(rect);
    }
    if (listEquals(stops, _stops)) return;
    setState(() {
      _stops = stops;
      // One that goes while it has the keyboard does not report that it lost it.
      if ((_focused ?? -1) >= stops.length) _focused = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    var next = 0;
    final span = TextSpan(
      style: widget.style,
      children: [
        for (final piece in widget.pieces)
          if (piece.text.isNotEmpty)
            TextSpan(
              text: piece.text,
              style: piece.style,
              semanticsLabel: piece.spoken,
              recognizer: piece.onTap == null ? null : _recognizers[next++],
            ),
      ],
    );
    final paragraph = Builder(
      builder: (context) => _LinkParagraph(
        key: _paragraphKey,
        text: span,
        textAlign: widget.textAlign,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
        textScaler: MediaQuery.textScalerOf(context),
        selectionRegistrar: SelectionContainer.maybeOf(context),
        selectionColor: DefaultSelectionStyle.of(context).selectionColor ?? DefaultSelectionStyle.defaultColor,
        links: [
          for (final (i, recognizer) in _recognizers.indexed)
            (onTap: recognizer.onTap!, focused: i < _stops.length ? i == _focused : null),
        ],
        onLaidOut: () => WidgetsBinding.instance.addPostFrameCallback((_) => _measureLinks()),
      ),
    );
    return FocusSurface(
      ordered: true, // as in the text: a link that wraps reaches further left than the one before it
      child: Stack(
        fit: StackFit.passthrough, // the text gets the room that it would have on its own
        children: [
          if (widget.selectable)
            // In front of the links, so that Tab goes on to the first of them after a click into the text.
            FocusTraversalOrder(order: const NumericFocusOrder(-1), child: NoTabSelectionArea(child: paragraph))
          else
            paragraph,
          for (final (i, rect) in _stops.take(_links.length).indexed) // a new text is measured after its first frame
            Positioned.fromRect(
              rect: rect,
              // Keyboard only: the pointer goes through to the span's own recognizer,
              // so a drag that starts on a link can still select text.
              child: IgnorePointer(
                // The link in the text speaks for it: with a name here, it is read twice.
                child: ExcludeSemantics(
                  child: FocusTraversalOrder(
                    order: NumericFocusOrder(i.toDouble()),
                    child: KeyboardTap(
                      onTap: _recognizers[i].onTap,
                      onFocusChanged: (focused) {
                        // Of two stops, the one that loses the keyboard could be the last to say so.
                        if (mounted && (focused || _focused == i)) setState(() => _focused = focused ? i : null);
                      },
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A [RichText] whose links say what is true of the Tab stops that lie over them.
class _LinkParagraph extends RichText {
  _LinkParagraph({
    super.key,
    required super.text,
    super.textAlign,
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
  _RenderLinkParagraph createRenderObject(BuildContext context) => _RenderLinkParagraph(
    text,
    textAlign: textAlign,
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
  void updateRenderObject(BuildContext context, _RenderLinkParagraph renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..links = links
      ..onLaidOut = onLaidOut;
  }
}

class _RenderLinkParagraph extends RenderParagraph {
  _RenderLinkParagraph(
    super.text, {
    super.textAlign,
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
