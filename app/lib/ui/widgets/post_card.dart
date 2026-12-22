import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/feed_item.dart' show VideoItem;
import '../../domain/shelf.dart';
import '../../theme/accent.dart';
import '../../theme/app_theme.dart';
import '../../theme/tokens.dart';
import '../focus_ring.dart';
import '../focus_surface.dart';
import '../link_router.dart' show openInBrowser, openLink;
import '../pages/channel.dart' show openChannelPage;
import '../pages/watch.dart' show LinkifiedText;
import '../player_shell.dart' show openWatchIn;
import 'media_tile.dart' show formatVideoDuration;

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

final RegExp _postUrlPattern = RegExp(r'https?:\/\/[^\s)]+');

/// A community post: author, text, pictures or attached video, likes. Opens the post in the
/// system browser — there is no post page in this app, and nothing renders a browser inside it.
///
/// **It expands where it is when the pointer or the keyboard rests on it** (`architecture.md`
/// §2.8, "A post expands over the page"): after [PostCardMetrics.expandDelay] a larger copy
/// floats over the page, centred on the card, with the whole text and the picture at its own
/// size, capped to the page. Only a card with something cut off expands: a picture, an
/// attached video, or text past its lines. The copy is an `OverlayEntry`, not an
/// `OverlayPortal`, and draws no semantics: the card already names everything in it.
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
  bool get _hasImage => post.images.any((img) => img.imageUrl.isNotEmpty);
  VideoItem? get _video => switch (post.video) {
        final VideoItem v => v,
        _ => null,
      };
  bool get _hasVideo => _video != null;
  bool get _expandable => _hasImage || _hasVideo || _textOverflows;

  String? get _authorChannelId {
    final id = post.authorChannelId;
    return id != null && id.isNotEmpty ? id : null;
  }

  String get _narration {
    final video = _video;
    final parts = <String>[
      'Post by ${post.authorName}',
      if (post.publishedText != null) post.publishedText!,
      if (post.text != null) post.text!,
      if (video != null) 'Video: ${video.title}',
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

  void _openAuthor() {
    final id = _authorChannelId;
    if (id == null) return;
    _collapse();
    openChannelPage(id);
  }

  void _openVideo() {
    final video = _video;
    if (video == null) return;
    _collapse();
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      openWatchIn(container, video);
    } on StateError {
      // Bare harness without ProviderScope.
    }
  }

  void _openInlineLink(String url) {
    _collapse();
    openLink(url, context: context);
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
                openInBrowser(url);
              },
        onAuthorTap: _authorChannelId == null ? null : _openAuthor,
        onVideoTap: post.video == null ? null : _openVideo,
        onLinkTap: _openInlineLink,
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
      onAuthorTap: _authorChannelId == null ? null : _openAuthor,
      onVideoTap: post.video == null ? null : _openVideo,
      onLinkTap: _openInlineLink,
    );

    return FocusSurface(
      child: Focus(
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
            onTap: url == null ? null : () => openInBrowser(url),
            label: _narration,
            borderRadius: 12,
            child: card,
          ),
        ),
      ),
    );
  }
}

/// The overlay's whole content: the expanded copy, placed over the card it came from.
class _ExpandedPostLayer extends StatefulWidget {
  const _ExpandedPostLayer({
    required this.post,
    required this.anchor,
    required this.bounds,
    required this.onHover,
    required this.onOpen,
    required this.onAuthorTap,
    required this.onVideoTap,
    required this.onLinkTap,
    required this.onDismiss,
  });

  final PostItem post;
  final Rect anchor;
  final Rect bounds;
  final ValueChanged<bool> onHover;
  final VoidCallback? onOpen;
  final VoidCallback? onAuthorTap;
  final VoidCallback? onVideoTap;
  final void Function(String url) onLinkTap;
  final VoidCallback onDismiss;

  @override
  State<_ExpandedPostLayer> createState() => _ExpandedPostLayerState();
}

class _ExpandedPostLayerState extends State<_ExpandedPostLayer> {
  int _imageIndex = 0;

  @override
  Widget build(BuildContext context) {
    final animate = !MediaQuery.disableAnimationsOf(context);
    final images = [for (final img in widget.post.images) if (img.imageUrl.isNotEmpty) img];
    final clampedIndex = images.isEmpty ? 0 : _imageIndex.clamp(0, images.length - 1);

    final copy = MouseRegion(
      cursor: widget.onOpen == null ? MouseCursor.defer : SystemMouseCursors.click,
      onEnter: (_) => widget.onHover(true),
      onExit: (_) => widget.onHover(false),
      // A wheel over the copy would otherwise scroll nothing: close it, and the next notch
      // scrolls the page.
      child: Listener(
        onPointerSignal: (_) => widget.onDismiss(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          child: _PostBody(
            post: widget.post,
            expanded: true,
            minWidth: widget.anchor.width,
            minHeight: widget.anchor.height,
            imageIndex: clampedIndex,
            onImageIndexChanged: images.length > 1 ? (next) => setState(() => _imageIndex = next) : null,
            onAuthorTap: widget.onAuthorTap,
            onVideoTap: widget.onVideoTap,
            onLinkTap: widget.onLinkTap,
          ),
        ),
      ),
    );

    return ExcludeSemantics(
      child: ExcludeFocus(
        child: CustomSingleChildLayout(
          delegate: _ExpandedPostLayout(anchor: widget.anchor, bounds: widget.bounds),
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
    this.onAuthorTap,
    this.onVideoTap,
    this.onLinkTap,
    this.imageIndex = 0,
    this.onImageIndexChanged,
    this.minWidth = 0,
    this.minHeight = 0,
  });

  final PostItem post;
  final bool expanded;
  final ValueChanged<bool>? onTextOverflow;
  final VoidCallback? onAuthorTap;
  final VoidCallback? onVideoTap;
  final void Function(String url)? onLinkTap;
  final int imageIndex;
  final ValueChanged<int>? onImageIndexChanged;
  final double minWidth;
  final double minHeight;

  Widget _quiet(Widget child) => ExcludeSemantics(child: child);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = theme.tokens;
    final textTheme = theme.textTheme;
    final images = [for (final img in post.images) if (img.imageUrl.isNotEmpty) img];
    final hasImage = images.isNotEmpty;
    final currentImage = hasImage ? images[imageIndex.clamp(0, images.length - 1)] : null;
    final video = switch (post.video) {
      final VideoItem v => v,
      _ => null,
    };
    final hasAttachment = hasImage || video != null;
    final avatar = post.authorAvatarUrl;
    final text = post.text;
    final hasLinks = text != null && _postUrlPattern.hasMatch(text);
    final textMaxLines = hasAttachment ? 3 : 7;

    Widget buildAuthorContent({required bool hovered}) => Row(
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
              AnimatedStyledText(
                post.authorName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: (textTheme.bodyMedium ?? const TextStyle()).copyWith(
                  fontWeight: hovered ? FontWeight.w800 : FontWeight.w600,
                ),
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

    final Widget header;
    if (onAuthorTap == null) {
      header = _quiet(buildAuthorContent(hovered: false));
    } else if (expanded) {
      header = HoverFlag(
        builder: (context, authorHovered, setAuthorHovered) => MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setAuthorHovered(true),
          onExit: (_) => setAuthorHovered(false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onAuthorTap,
            child: buildAuthorContent(hovered: authorHovered),
          ),
        ),
      );
    } else {
      header = HoverFlag(
        builder: (context, authorHovered, setAuthorHovered) => Semantics(
          container: true,
          child: KeyboardTap(
            label: 'Go to channel ${post.authorName}',
            borderRadius: 8,
            onTap: onAuthorTap,
            onHoverChanged: setAuthorHovered,
            child: _quiet(buildAuthorContent(hovered: authorHovered)),
          ),
        ),
      );
    }

    final likes = post.likeCountText == null
        ? null
        : _quiet(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.thumb_up_outlined, size: 14, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(post.likeCountText!, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          );

    Widget? attachedVideoWidget() {
      if (video == null) return null;
      final duration = formatVideoDuration(video);
      final strip = Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 96,
                height: 54,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (video.thumbnailUrl.isNotEmpty)
                      Image.network(
                        video.thumbnailUrl,
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                        errorBuilder: (_, _, _) => ColoredBox(color: scheme.surfaceContainer),
                      )
                    else
                      ColoredBox(color: scheme.surfaceContainer),
                    if (duration != null)
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: tokens.scrim.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(duration, style: TextStyle(color: tokens.onScrim, fontSize: 10, fontWeight: FontWeight.w500)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
                  ),
                  if (video.channelName.isNotEmpty)
                    Text(
                      video.channelName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      if (onVideoTap == null) return _quiet(strip);
      if (expanded) {
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onVideoTap, child: strip),
        );
      }
      return Semantics(
        container: true,
        child: KeyboardTap(
          label: 'Play ${video.title}',
          borderRadius: 8,
          onTap: onVideoTap,
          child: _quiet(strip),
        ),
      );
    }

    final decoration = BoxDecoration(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      boxShadow: expanded
          ? [BoxShadow(color: scheme.shadow.withValues(alpha: 0.4), blurRadius: 24, offset: const Offset(0, 8))]
          : null,
    );

    Widget textWidget({required TextStyle style, int? maxLines, TextOverflow? overflow}) {
      if (!hasLinks) {
        return _quiet(Text(text ?? '', maxLines: maxLines, overflow: overflow, style: style));
      }
      return LinkifiedText(
        text: text,
        baseStyle: style,
        linkStyle: style.copyWith(color: scheme.primary),
        maxLines: maxLines,
        overflow: overflow,
        onLinkTap: onLinkTap,
      );
    }

    if (!expanded) {
      final attachedVideo = attachedVideoWidget();
      final bodyStyle = textTheme.bodyMedium ?? const TextStyle();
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
                      final style = DefaultTextStyle.of(context).style.merge(bodyStyle);
                      final painter = TextPainter(
                        text: TextSpan(text: text, style: style),
                        maxLines: textMaxLines,
                        textDirection: Directionality.of(context),
                        textScaler: MediaQuery.textScalerOf(context),
                      )..layout(maxWidth: constraints.maxWidth);
                      // Cut by its lines, or by the room left for it.
                      onTextOverflow?.call(painter.didExceedMaxLines || painter.height > constraints.maxHeight + 0.5);
                      painter.dispose();
                      return textWidget(style: bodyStyle, maxLines: textMaxLines, overflow: TextOverflow.ellipsis);
                    },
                  ),
                ),
              )
            else
              const Spacer(),
            if (hasImage) ...[
              const SizedBox(height: 8),
              _quiet(
                SizedBox(
                  height: 96,
                  width: double.infinity,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.network(
                          currentImage!.imageUrl,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                        if (images.length > 1)
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: tokens.scrim.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '1/${images.length}',
                                style: TextStyle(color: tokens.onScrim, fontSize: 11, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ] else if (attachedVideo != null) ...[
              const SizedBox(height: 8),
              attachedVideo,
            ],
            if (likes != null) ...[const SizedBox(height: 8), likes],
          ],
        ),
      );
    }

    // The whole picture, sized by the sidecar; the row's is a small square crop.
    final image = currentImage?.imageUrl;
    final fullImage = currentImage?.imageFullUrl ?? image;
    final attachedVideo = attachedVideoWidget();
    final bodyStyle = textTheme.bodyMedium ?? const TextStyle();

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final cap = maxWidth < minWidth ? minWidth : maxWidth;
        // **The card's own width, with a picture.** Sizing the copy to the picture's own
        // pixels made it jump from the card's width to the window's a moment after it opened,
        // when the whole picture arrived (`architecture.md` §2.8). The picture fills the width
        // at its own aspect ratio, shrunk to the height there is.
        final width = hasImage ? minWidth : (minWidth * PostCardMetrics.textOnlyWidthFactor).clamp(minWidth, cap);
        final imageWidth = width - 24;
        final body = textWidget(style: bodyStyle, overflow: TextOverflow.fade);
        final safeIndex = images.isEmpty ? 0 : imageIndex.clamp(0, images.length - 1);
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
                        width: imageWidth,
                        fit: BoxFit.contain,
                        excludeFromSemantics: true,
                        // Until the whole picture arrives, the row's crop (already loaded).
                        frameBuilder: (context, child, frame, _) => frame != null
                            ? child
                            : Image.network(
                                image!,
                                width: imageWidth,
                                fit: BoxFit.contain,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) => const SizedBox.shrink(),
                              ),
                        errorBuilder: (_, _, _) => Image.network(
                          image!,
                          width: imageWidth,
                          fit: BoxFit.contain,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                  if (images.length > 1) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.chevron_left, size: 18, semanticLabel: 'Previous image'),
                          visualDensity: VisualDensity.compact,
                          onPressed: safeIndex > 0 ? () => onImageIndexChanged?.call(safeIndex - 1) : null,
                        ),
                        Text(
                          '${safeIndex + 1} / ${images.length}',
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        IconButton(
                          icon: const Icon(Icons.chevron_right, size: 18, semanticLabel: 'Next image'),
                          visualDensity: VisualDensity.compact,
                          onPressed: safeIndex < images.length - 1 ? () => onImageIndexChanged?.call(safeIndex + 1) : null,
                        ),
                      ],
                    ),
                  ],
                ],
                if (attachedVideo != null) ...[
                  const SizedBox(height: 8),
                  attachedVideo,
                ],
                if (likes != null) ...[const SizedBox(height: 8), likes],
              ],
            ),
          ),
        );
      },
    );
  }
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
  images: [PostImage(imageUrl: 'https://i.ytimg.com/vi/aqz-KE-bpKQ/hqdefault.jpg')],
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
