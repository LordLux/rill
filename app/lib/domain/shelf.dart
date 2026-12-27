import 'package:freezed_annotation/freezed_annotation.dart';

import 'feed_item.dart';

part 'shelf.freezed.dart';
part 'shelf.g.dart';

/// What a home shelf is — decided by the sidecar from what its tiles are, never from
/// its (localised) title. `protocol.md` §3.2; `todo.md` 111.
///
/// [other] is a category in its own right, not a fallback for a parse failure: a shelf
/// the sidecar has no rule for, a mixed one, and a category a *newer* sidecar might add
/// all land there, so a shelf is never silently lost to an enum that did not know it.
enum ShelfCategory {
  members,
  shorts,
  posts,
  other;

  static ShelfCategory fromWire(Object? value) => switch (value) {
        'members' => members,
        'shorts' => shorts,
        'posts' => posts,
        _ => other,
      };
}

/// One picture of a [PostItem]. `protocol.md` §3.2.
@freezed
abstract class PostImage with _$PostImage {
  const factory PostImage({
    required String imageUrl,

    /// The same picture whole and at its own size, for the expanded post; [imageUrl] is the
    /// feed's small square crop. Sized by the sidecar: the client builds no URLs.
    String? imageFullUrl,
  }) = _PostImage;

  factory PostImage.fromJson(Map<String, Object?> json) => _$PostImageFromJson(json);
}

/// A community post, which exists inside a [Shelf] and on a channel's Posts tab.
/// Deliberately not a `FeedItem`: that union is switched over by every grid, search
/// result and watch-page rail, and none of them has anywhere to put a post.
@freezed
abstract class PostItem with _$PostItem {
  const PostItem._();

  const factory PostItem({
    @Default('post') String kind,
    required String id,
    required String authorName,
    String? authorChannelId,
    String? authorAvatarUrl,
    String? text,

    /// In YouTube's order; empty for a post with none. Several for a multi-image post.
    @Default(<PostImage>[]) List<PostImage> images,

    /// The video attached to the post, always a [FeedItem.video]; null for none.
    FeedItem? video,
    String? publishedText,
    String? likeCountText,

    /// Absolute, taken from the post's own link by the sidecar. Opened in the system
    /// browser; there is no post page in this app.
    String? postUrl,
  }) = _PostItem;

  factory PostItem.fromJson(Map<String, Object?> json) => _$PostItemFromJson(json);

  /// The picture the card shows, the first of [images]; null for a post with none.
  PostImage? get firstImage => images.isEmpty ? null : images.first;
}

/// What a [Shelf] holds: a feed tile or a post.
sealed class ShelfItem {
  const ShelfItem();

  factory ShelfItem.fromJson(Map<String, Object?> json) => json['kind'] == 'post'
      ? ShelfPost(PostItem.fromJson(json))
      : ShelfTile(FeedItem.fromJson(json));
}

class ShelfTile extends ShelfItem {
  const ShelfTile(this.item);
  final FeedItem item;
}

class ShelfPost extends ShelfItem {
  const ShelfPost(this.post);
  final PostItem post;
}

/// The video tiles of a list that can hold posts as well. A video attached to a post has no
/// tile, and its card does not say when it starts.
extension ShelfVideos on List<ShelfItem> {
  List<VideoItem> get videos => [
        for (final entry in this)
          if (entry case ShelfTile(item: final VideoItem video)) video,
      ];

  /// The same list with [next] in the place of that video's tile.
  List<ShelfItem> withVideo(VideoItem next) => [
        for (final entry in this)
          if (entry case ShelfTile(item: VideoItem(:final id)) when id == next.id) ShelfTile(next) else entry,
      ];
}

/// Where a shelf's "view all" goes (a channel's Home, Task 42): a playlist, or another tab
/// of the same channel by that tab's opaque params. `protocol.md` §3.2.
class ShelfLink {
  const ShelfLink({this.playlistId, this.tabParams});

  final String? playlistId;
  final String? tabParams;

  factory ShelfLink.fromJson(Map<String, Object?> json) =>
      ShelfLink(playlistId: json['playlistId'] as String?, tabParams: json['tabParams'] as String?);
}

/// A titled row of the home feed or a channel's Home, in the position YouTube put it.
class Shelf {
  const Shelf({
    required this.category,
    required this.title,
    required this.index,
    required this.items,
    this.link,
  });

  final ShelfCategory category;

  /// YouTube's header for the row, in the viewer's language; `null` when it had none.
  final String? title;

  /// How many of the *page's* grid tiles come before this shelf. A continuation page's
  /// `index` is relative to that page; [FeedState] adds the tiles already loaded.
  final int index;

  final List<ShelfItem> items;

  /// The row's "view all"; always null on the home feed.
  final ShelfLink? link;

  /// The same shelf, moved to an absolute grid position.
  Shelf shifted(int by) => Shelf(category: category, title: title, index: index + by, items: items, link: link);

  /// The same shelf with other tiles.
  Shelf withItems(List<ShelfItem> items) => Shelf(category: category, title: title, index: index, items: items, link: link);

  factory Shelf.fromJson(Map<String, Object?> json) => Shelf(
        category: ShelfCategory.fromWire(json['category']),
        title: json['title'] as String?,
        index: (json['index'] as num?)?.toInt() ?? 0,
        items: [
          for (final raw in (json['items'] as List<dynamic>? ?? const []))
            ShelfItem.fromJson(raw as Map<String, Object?>),
        ],
        link: switch (json['link']) {
          final Map<String, Object?> link => ShelfLink.fromJson(link),
          _ => null,
        },
      );
}
