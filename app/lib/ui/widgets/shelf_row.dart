import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:silky_scroll/silky_scroll.dart';

import '../../domain/feed_item.dart';
import '../../domain/shelf.dart';
import '../focus_surface.dart';
import '../members_only_preference.dart';
import '../open_video.dart';
import '../promoted_preference.dart';
import 'feed_grid_metrics.dart';
import 'feed_view.dart' show ChannelTile;
import 'media_tile.dart';
import 'post_card.dart';

/// What a shelf is called when YouTube sent no header for it.
String shelfFallbackTitle(ShelfCategory category) => switch (category) {
      ShelfCategory.members => 'From your memberships',
      ShelfCategory.shorts => 'Shorts',
      ShelfCategory.posts => 'Latest posts',
      ShelfCategory.other => 'More to watch',
    };

IconData _iconFor(ShelfCategory category) => switch (category) {
      ShelfCategory.members => Icons.star_rounded,
      ShelfCategory.shorts => Icons.smart_display_outlined,
      ShelfCategory.posts => Icons.forum_outlined,
      ShelfCategory.other => Icons.video_library_outlined,
    };

/// A titled row of the home feed with its own horizontal scroll — YouTube's shelf
/// (`todo.md` 111, `architecture.md` F62).
///
/// **One Tab group per row** (`FocusSurface`): Tab walks the tiles of a row left to
/// right and then on to the next row, instead of the row being part of one flat walk of
/// the whole feed. Every tile is built, not lazily — a lazily built tile past the cache
/// extent cannot be Tabbed to, and a row holds a dozen at most.
///
/// Geometry is borrowed from the two shelves `FeedView` already had (the members row's
/// 16:9 tiles, the Shorts row's tall ones) so a tile looks the same here as it did there.
class ShelfRow extends ConsumerWidget {
  const ShelfRow({super.key, required this.shelf, this.trailing});

  final Shelf shelf;

  /// Beside the title: a channel Home's "View all" / "Play all" (Task 42). Null for none.
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final title = shelf.title ?? shelfFallbackTitle(shelf.category);
    final showPromoted = ref.watch(promotedVisibleProvider);
    final showMembersOnly = ref.watch(membersOnlyVisibleProvider);
    final entries = [
      for (final entry in shelf.items)
        if (entry is! ShelfTile ||
            ((showPromoted || !isPromotedItem(entry.item)) && (showMembersOnly || !isMembersOnlyItem(entry.item))))
          entry,
    ];
    // A row whose every tile was hidden has nothing left to show.
    if (entries.isEmpty) return const SizedBox.shrink();
    final kind = _GeometryKind.of(shelf);

    return FocusSurface(
      child: Padding(
        padding: const EdgeInsets.only(top: 8.0, bottom: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 9.0),
              child: Semantics(
                header: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ExcludeSemantics(child: Icon(_iconFor(shelf.category), size: 20, color: scheme.onSurface)),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: scheme.onSurface),
                      ),
                    ),
                    if (trailing != null) ...[const SizedBox(width: 12), trailing!],
                  ],
                ),
              ),
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final itemWidth = kind.itemWidth(constraints.maxWidth);
                // **As tall as its tallest tile, not a height worked out in advance**, as a
                // grid row is (`feed_view.dart`). A fixed height assumed the video tile's
                // two-line title, channel and views, so a row of mixes (two short lines)
                // kept that much empty space under every tile and its hover card filled it.
                // Every tile is built anyway (see the class comment), so a scroll view over
                // one `Row` costs nothing a lazy list was saving.
                return SilkySingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  edgeBump: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var index = 0; index < entries.length; index++)
                        Padding(
                          padding: EdgeInsets.only(right: 16.0, bottom: 8.0, top: 9.0, left: index == 0 ? 10.5 : 0),
                          child: SizedBox(width: itemWidth, child: _tile(context, ref, entries[index], kind)),
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, WidgetRef ref, ShelfItem entry, _GeometryKind kind) {
    switch (entry) {
      case ShelfPost(:final post):
        return PostCard(post: post);
      // A channel Home's Featured Channels row (Task 42): channels, not media.
      case ShelfTile(item: final ChannelItem channel):
        return ChannelTile.small(channel: channel);
      case ShelfTile(:final item):
        final spec = specFor(item);
        if (spec == null) return const SizedBox.shrink();
        final onTap = tapHandlerFor(context, ref, item);
        final onThumbnailTap = thumbnailTapHandlerFor(context, ref, item);
        void onAddToQueue() => queueFromTile(ref, item);
        void onWatchLater() => unawaited(addToWatchLater(context, item));
        final menu = menuForTile(context, ref, item, spec);
        return kind == _GeometryKind.shorts
            ? MediaTile.shorts(
                spec: spec,
                onTap: onTap,
                onThumbnailTap: onThumbnailTap,
                onAddToQueue: onAddToQueue,
                onWatchLater: onWatchLater,
                menu: menu,
              )
            : MediaTile(
                spec: spec,
                onTap: onTap,
                onThumbnailTap: onThumbnailTap,
                onAddToQueue: onAddToQueue,
                onWatchLater: onWatchLater,
                menu: menu,
              );
    }
  }
}

/// Which tile shape a row is laid out for. A mixed row is `video`: its Shorts and posts
/// then sit in 16:9 slots, which is what an `other` shelf of mixed tiles deserves.
enum _GeometryKind {
  video,
  shorts,
  posts;

  static _GeometryKind of(Shelf shelf) {
    if (shelf.items.isNotEmpty && shelf.items.every((e) => e is ShelfPost)) return posts;
    final allShorts = shelf.items.isNotEmpty &&
        shelf.items.every((e) => e is ShelfTile && e.item is VideoItem && (e.item as VideoItem).isShort);
    return allShorts ? shorts : video;
  }

  /// A tile's width. Its height is its own: the row is as tall as its tallest tile.
  double itemWidth(double maxWidth) => switch (this) {
        // One column narrower than the grid, so the row reads as a strip that continues
        // past the edge rather than as a short row that happens to be indented.
        video => (maxWidth / (FeedGridMetrics.columnCount(maxWidth, false) + 0.4)).clamp(180.0, 340.0),
        shorts => (maxWidth / 3.5).clamp(140.0, 200.0),
        posts => (maxWidth / 3.2).clamp(240.0, 340.0),
      };
}
