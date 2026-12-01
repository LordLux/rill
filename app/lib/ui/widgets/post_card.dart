import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widget_previews.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/shelf.dart';
import '../../theme/accent.dart';
import '../../theme/app_theme.dart';
import '../focus_ring.dart';
import '../focus_surface.dart';

abstract final class PostCardMetrics {
  /// The card as it sits in a shelf row.
  static const double height = 251;

  /// How long the pointer (or keyboard focus) rests on a card before it expands.
  static const Duration expandDelay = Duration(milliseconds: 500);

  /// The expanded card keeps this far from the edges of the page.
  static const double margin = 16;

  /// A post without a picture grows this much wider, and as tall as its text.
  static const double textOnlyWidthFactor = 1.4;

  /// With a picture, the text above it stops at this height so the picture keeps the room.
  static const double textHeightWithImage = 160;
}

const Set<String> _launchableSchemes = {'http', 'https'};

void _openPost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !_launchableSchemes.contains(uri.scheme)) return;
  unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
}

/// A community post: author, text, picture, likes. Opens the post in the system browser
/// — there is no post page in this app, and nothing renders a browser inside it.
///
/// **It expands where it is when the pointer or the keyboard rests on it** (`architecture.md`
/// §2.8, "A post expands over the page"): after [PostCardMetrics.expandDelay] a larger copy
/// floats over the page, centred on the card, with the whole text and the picture at its own
/// size, capped to the page. Only a card with something cut off expands: a picture, or text
/// past its lines. The copy is an `OverlayEntry`, not an `OverlayPortal`, and draws no
/// semantics: the card already names everything in it.
class PostCard extends StatefulWidget {
  const PostCard({super.key, required this.post});

  final PostItem post;

  @override
  State<PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<PostCard> {
  Timer? _timer;
  OverlayEntry? _entry;
  bool _hovered = false;
  bool _overlayHovered = false;
  bool _keyboardFocused = false;
  bool _collapseCheckScheduled = false;

  /// Set during layout by the text, read when expanding; not state, so no rebuild.
  bool _textOverflows = false;
  final List<ScrollPosition> _positions = [];

  PostItem get post => widget.post;
  bool get _hasImage => post.imageUrl != null && post.imageUrl!.isNotEmpty;
  bool get _expandable => _hasImage || _textOverflows;

  String get _narration {
    final parts = <String>[
      'Post by ${post.authorName}',
      if (post.publishedText != null) post.publishedText!,
      if (post.text != null) post.text!,
      if (post.likeCountText != null) '${post.likeCountText} likes',
    ];
    return parts.join(', ');
  }

  @override
  void deactivate() {
    _collapse();
    super.deactivate();
  }

  @override
  void dispose() {
    _collapse();
    super.dispose();
  }

  void _arm() {
    if (_entry != null || _timer != null) return;
    _timer = Timer(PostCardMetrics.expandDelay, _expand);
  }

  void _expand() {
    _timer = null;
    if (!mounted || _entry != null || !_expandable) return;
    if (!_hovered && !_keyboardFocused) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final overlay = Overlay.maybeOf(context);
    final box = context.findRenderObject();
    final overlayBox = overlay?.context.findRenderObject();
    if (overlay == null || box is! RenderBox || overlayBox is! RenderBox || !box.attached || !box.hasSize) return;
    final anchor = MatrixUtils.transformRect(box.getTransformTo(overlayBox), Offset.zero & box.size);

    // Anything that moves the card leaves the copy over the wrong place: close it instead.
    var scope = context;
    ScrollableState? page;
    for (var scrollable = Scrollable.maybeOf(scope); scrollable != null; scrollable = Scrollable.maybeOf(scope)) {
      scrollable.position.addListener(_collapse);
      _positions.add(scrollable.position);
      page = scrollable;
      scope = scrollable.context;
    }
    // The copy stays inside the page's own scrolling area, so it never covers the top bar
    // or the filter chips above it.
    final whole = Offset.zero & overlayBox.size;
    final pageBox = page?.context.findRenderObject();
    final bounds = pageBox is RenderBox && pageBox.hasSize
        ? MatrixUtils.transformRect(pageBox.getTransformTo(overlayBox), Offset.zero & pageBox.size).intersect(whole)
        : whole;

    final url = post.postUrl;
    _entry = OverlayEntry(
      builder: (_) => _ExpandedPostLayer(
        post: post,
        anchor: anchor,
        bounds: bounds,
        onHover: (inside) {
          _overlayHovered = inside;
          if (!inside) _scheduleCollapseCheck();
        },
        onOpen: url == null
            ? null
            : () {
                _collapse();
                _openPost(url);
              },
        onDismiss: _collapse,
      ),
    );
    overlay.insert(_entry!);
  }

  void _collapse() {
    _timer?.cancel();
    _timer = null;
    for (final position in _positions) {
      position.removeListener(_collapse);
    }
    _positions.clear();
    _overlayHovered = false;
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      entry.remove();
      entry.dispose();
    }
  }

  /// The pointer left the card or the copy. Which one it moved to (the copy appears over
  /// the card, so the card reports an exit as it does) is only settled once the frame's
  /// hover updates are all in.
  void _scheduleCollapseCheck() {
    if (_collapseCheckScheduled) return;
    _collapseCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _collapseCheckScheduled = false;
      if (!mounted) return;
      if (!_hovered && !_overlayHovered && !_keyboardFocused) _collapse();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape && _entry != null) {
      _collapse();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final url = post.postUrl;
    final card = _PostBody(
      post: post,
      expanded: false,
      onTextOverflow: (overflows) => _textOverflows = overflows,
    );

    return Focus(
      // Only watches: whether the card's own Tab stop has keyboard focus.
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: _onKey,
      onFocusChange: (hasFocus) {
        _keyboardFocused = hasFocus && KeyboardNavigation.active;
        if (_keyboardFocused) {
          _arm();
        } else {
          _scheduleCollapseCheck();
          if (!_hovered) {
            _timer?.cancel();
            _timer = null;
          }
        }
      },
      child: MouseRegion(
        onEnter: (_) {
          _hovered = true;
          _arm();
        },
        onExit: (_) {
          _hovered = false;
          if (_entry == null && !_keyboardFocused) {
            _timer?.cancel();
            _timer = null;
          } else {
            _scheduleCollapseCheck();
          }
        },
        child: KeyboardTap(
          onTap: url == null ? null : () => _openPost(url),
          label: _narration,
          borderRadius: 12,
          child: ExcludeSemantics(child: card),
        ),
      ),
    );
  }
}

/// The overlay's whole content: the expanded copy, placed over the card it came from.
class _ExpandedPostLayer extends StatelessWidget {
  const _ExpandedPostLayer({
    required this.post,
    required this.anchor,
    required this.bounds,
    required this.onHover,
    required this.onOpen,
    required this.onDismiss,
  });

  final PostItem post;
  final Rect anchor;
  final Rect bounds;
  final ValueChanged<bool> onHover;
  final VoidCallback? onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final animate = !MediaQuery.disableAnimationsOf(context);
    final copy = MouseRegion(
      cursor: onOpen == null ? MouseCursor.defer : SystemMouseCursors.click,
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      // A wheel over the copy would otherwise scroll nothing: close it, and the next notch
      // scrolls the page.
      child: Listener(
        onPointerSignal: (_) => onDismiss(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          child: _PostBody(post: post, expanded: true, minWidth: anchor.width, minHeight: anchor.height),
        ),
      ),
    );

    return ExcludeSemantics(
      child: ExcludeFocus(
        child: CustomSingleChildLayout(
          delegate: _ExpandedPostLayout(anchor: anchor, bounds: bounds),
          child: animate
              ? TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => Opacity(
                    opacity: t,
                    child: Transform.scale(scale: 0.94 + 0.06 * t, child: child),
                  ),
                  child: copy,
                )
              : copy,
        ),
      ),
    );
  }
}

/// Centres the copy on the card it came from, and keeps it inside [bounds] (the page's
/// scrolling area, in the overlay's coordinates) less [PostCardMetrics.margin].
class _ExpandedPostLayout extends SingleChildLayoutDelegate {
  const _ExpandedPostLayout({required this.anchor, required this.bounds});

  final Rect anchor;
  final Rect bounds;

  Rect get _room {
    const m = PostCardMetrics.margin;
    return Rect.fromLTRB(
      bounds.left + m,
      bounds.top + m,
      (bounds.right - m).clamp(bounds.left + m, double.infinity),
      (bounds.bottom - m).clamp(bounds.top + m, double.infinity),
    );
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: _room.width, maxHeight: _room.height);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final room = _room;
    double place(double centre, double extent, double lo, double hi) {
      final last = hi - extent;
      return last < lo ? lo : (centre - extent / 2).clamp(lo, last);
    }

    return Offset(
      place(anchor.center.dx, childSize.width, room.left, room.right),
      place(anchor.center.dy, childSize.height, room.top, room.bottom),
    );
  }

  @override
  bool shouldRelayout(_ExpandedPostLayout oldDelegate) =>
      anchor != oldDelegate.anchor || bounds != oldDelegate.bounds;
}

/// The card's face, in the row ([expanded] false: fixed height, text cut to a few lines)
/// or as the expanded copy (the whole text, and the picture at its own size).
class _PostBody extends StatelessWidget {
  const _PostBody({
    required this.post,
    required this.expanded,
    this.onTextOverflow,
    this.minWidth = 0,
    this.minHeight = 0,
  });

  final PostItem post;
  final bool expanded;
  final ValueChanged<bool>? onTextOverflow;
  final double minWidth;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final image = post.imageUrl;
    final hasImage = image != null && image.isNotEmpty;
    final avatar = post.authorAvatarUrl;
    final text = post.text;
    final textMaxLines = hasImage ? 3 : 7;

    final header = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(
          radius: 16,
          backgroundImage: avatar == null || avatar.isEmpty ? null : NetworkImage(avatar),
          onBackgroundImageError: avatar == null || avatar.isEmpty ? null : (_, _) {},
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                post.authorName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (post.publishedText != null)
                Text(
                  post.publishedText!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ],
    );

    final likes = post.likeCountText == null
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.thumb_up_outlined, size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(post.likeCountText!, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          );

    final decoration = BoxDecoration(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      boxShadow: expanded
          ? [BoxShadow(color: scheme.shadow.withValues(alpha: 0.4), blurRadius: 24, offset: const Offset(0, 8))]
          : null,
    );

    if (!expanded) {
      return Container(
        height: PostCardMetrics.height,
        padding: const EdgeInsets.all(12),
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 8),
            if (text != null)
              Expanded(
                child: ClipRect(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final style = DefaultTextStyle.of(context).style.merge(textTheme.bodyMedium);
                      final painter = TextPainter(
                        text: TextSpan(text: text, style: style),
                        maxLines: textMaxLines,
                        textDirection: Directionality.of(context),
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout(maxWidth: constraints.maxWidth);
                      // Cut by its lines, or by the room left for it.
                      onTextOverflow?.call(painter.didExceedMaxLines || painter.height > constraints.maxHeight + 0.5);
                      painter.dispose();
                      return Text(text, maxLines: textMaxLines, overflow: TextOverflow.ellipsis, style: textTheme.bodyMedium);
                    },
                  ),
                ),
              )
            else
              const Spacer(),
            if (hasImage) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 96,
                width: double.infinity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    image,
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ],
            if (likes != null) ...[const SizedBox(height: 8), likes],
          ],
        ),
      );
    }

    // The whole picture, sized by the sidecar; the row's is a small square crop.
    final fullImage = post.imageFullUrl ?? image;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        return _ImageSize(
          url: hasImage ? fullImage : null,
          builder: (context, imageSize) {
            final double width;
            // The picture at its own size, shrunk (never stretched, never distorted) to the
            // room the page leaves once the header, the text and the likes have theirs. The
            // text's share is its cap, so a short text can leave the picture a little small.
            Size? shown;
            if (hasImage && imageSize != null) {
              final reserved = 24 + 40 + 8 +
                  (text != null ? PostCardMetrics.textHeightWithImage + 8 : 0) +
                  (likes != null ? 8 + 20 : 0);
              final room = Size(maxWidth - 24, constraints.maxHeight - reserved);
              final scale = [1.0, room.width / imageSize.width, room.height / imageSize.height]
                  .reduce((a, b) => a < b ? a : b)
                  .clamp(0.0, 1.0);
              shown = imageSize * scale;
            }
            if (hasImage) {
              final wanted = shown == null ? minWidth : shown.width + 24;
              width = wanted.clamp(minWidth, maxWidth < minWidth ? minWidth : maxWidth);
            } else {
              width = (minWidth * PostCardMetrics.textOnlyWidthFactor).clamp(minWidth, maxWidth < minWidth ? minWidth : maxWidth);
            }
            final body = Text(text ?? '', style: textTheme.bodyMedium, overflow: TextOverflow.fade);
            return ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight.clamp(0.0, constraints.maxHeight)),
              child: Container(
                width: width,
                padding: const EdgeInsets.all(12),
                decoration: decoration,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    header,
                    if (text != null) ...[
                      const SizedBox(height: 8),
                      if (hasImage)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: PostCardMetrics.textHeightWithImage),
                          child: ClipRect(child: body),
                        )
                      else
                        Flexible(child: ClipRect(child: body)),
                    ],
                    if (hasImage) ...[
                      const SizedBox(height: 8),
                      Flexible(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.network(
                            fullImage!,
                            width: shown?.width,
                            height: shown?.height,
                            fit: BoxFit.contain,
                            excludeFromSemantics: true,
                            // Until the whole picture arrives, the row's crop (already loaded).
                            frameBuilder: (context, child, frame, _) => frame != null
                                ? child
                                : Image.network(
                                    image,
                                    width: minWidth - 24,
                                    fit: BoxFit.contain,
                                    excludeFromSemantics: true,
                                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                  ),
                            errorBuilder: (_, _, _) => Image.network(
                              image,
                              width: minWidth - 24,
                              fit: BoxFit.contain,
                              excludeFromSemantics: true,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (likes != null) ...[const SizedBox(height: 8), likes],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// The picture's own size in logical pixels — one image pixel to one screen pixel — once it
/// has loaded. The row's card has already loaded the same URL, so this is normally at once.
class _ImageSize extends StatefulWidget {
  const _ImageSize({required this.url, required this.builder});

  final String? url;
  final Widget Function(BuildContext context, Size? size) builder;

  @override
  State<_ImageSize> createState() => _ImageSizeState();
}

class _ImageSizeState extends State<_ImageSize> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  Size? _size;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final url = widget.url;
    if (url == null || _stream != null) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    _stream = NetworkImage(url).resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener(
      (info, _) {
        if (!mounted) return;
        setState(() => _size = Size(info.image.width / dpr, info.image.height / dpr));
        info.dispose();
      },
      onError: (_, _) {},
    );
    _stream!.addListener(_listener!);
  }

  @override
  void dispose() {
    if (_listener != null) _stream?.removeListener(_listener!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _size);
}

// ---------------------------------------------------------------------------------------------
// Previews

const PostItem _previewImagePost = PostItem(
  id: 'preview-image',
  authorName: 'A channel with a long name',
  publishedText: '2 hours ago',
  text: 'A post with a picture under it and a few lines of text, enough that the card in the row '
      'has to cut it after three of them and the expanded copy shows the rest.',
  likeCountText: '1.2K',
  imageUrl: 'https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg',
);

const PostItem _previewTextPost = PostItem(
  id: 'preview-text',
  authorName: 'Text only',
  publishedText: '1 day ago',
  text: 'A post with no picture. Its text runs on long enough that the row cuts it after seven lines, '
      'which is the case the expanded copy is for: hovering it shows the whole thing, wider and as '
      'tall as it needs, and moving the pointer away puts it back. It goes on a little more, so that '
      'the cut is visible in the row, and then a little more again, and then it stops here.',
  likeCountText: '55',
);

/// The two faces of each kind of post, side by side: in the row, and expanded.
@Preview(name: 'Post card, in the row and expanded')
Widget postCardPreview() => MaterialApp(
      theme: buildRillTheme(kDefaultAccent),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Wrap(
            spacing: 24,
            runSpacing: 24,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              for (final post in [_previewImagePost, _previewTextPost]) ...[
                SizedBox(width: 300, child: PostCard(post: post)),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700, maxHeight: 640),
                  child: _PostBody(post: post, expanded: true, minWidth: 300, minHeight: PostCardMetrics.height),
                ),
              ],
            ],
          ),
        ),
      ),
    );
