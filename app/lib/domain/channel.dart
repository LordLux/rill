import 'package:freezed_annotation/freezed_annotation.dart';

import 'feed_item.dart';
import 'shelf.dart';

part 'channel.freezed.dart';
part 'channel.g.dart';

/// Channel pages — Task 42, `protocol.md` §3.3b. Dumb models: the sidecar has already
/// decided everything (invariant 6); a tab is named by what it opens, never its title.

/// What a channel tab opens. [unknown] is a value a newer sidecar might send; the page
/// leaves such a tab out rather than failing on it.
enum ChannelTabKind {
  home,
  videos,
  live,
  playlists,
  releases,
  podcasts,
  shows,
  posts,
  unknown;

  static ChannelTabKind fromWire(Object? value) => ChannelTabKind.values.firstWhere(
        (kind) => kind.name == value && kind != unknown,
        orElse: () => unknown,
      );
}

/// The top of a channel page.
@freezed
abstract class ChannelHeader with _$ChannelHeader {
  const factory ChannelHeader({
    required String channelId,
    required String name,

    /// `@name`; null on a Topic channel.
    String? handle,
    String? avatarUrl,
    String? bannerUrl,
    @Default(false) bool isVerified,
    @Default(false) bool isArtistChannel,

    /// `17M`: YouTube's header draws an icon beside it, not a word, so there is no unit.
    String? subscriberCountText,
    String? videoCountText,

    /// The counts with their units, `17 million subscribers, 8K videos`: what Narrator says.
    String? countsLabel,
    String? descriptionSnippet,
    String? firstLinkText,
    String? moreLinksText,

    /// False when there is no subscribe button at all (a Topic channel).
    @Default(false) bool canSubscribe,
    @Default(false) bool isSubscribed,
  }) = _ChannelHeader;

  factory ChannelHeader.fromJson(Map<String, Object?> json) => _$ChannelHeaderFromJson(json);
}

@freezed
abstract class ChannelTab with _$ChannelTab {
  const ChannelTab._();

  const factory ChannelTab({
    @JsonKey(name: 'kind') required String kindWire,

    /// Localised, display only.
    required String title,

    /// Opaque; `channel.tab`'s `params`.
    required String params,
  }) = _ChannelTab;

  factory ChannelTab.fromJson(Map<String, Object?> json) => _$ChannelTabFromJson(json);

  ChannelTabKind get kind => ChannelTabKind.fromWire(kindWire);
}

/// A sort or filter choice on a channel tab. Its [token] goes back as `channel.tab`'s
/// `continuation`, whatever it stands for.
@freezed
abstract class ChannelChip with _$ChannelChip {
  const ChannelChip._();

  const factory ChannelChip({
    required String label,
    required String token,
    @Default(false) bool selected,

    /// `sort` (Latest / Popular / Oldest) or `filter` (Members only / Public).
    required String role,
  }) = _ChannelChip;

  factory ChannelChip.fromJson(Map<String, Object?> json) => _$ChannelChipFromJson(json);

  bool get isFilter => role == 'filter';
}

/// One page of a channel tab. Posts on Posts, tiles everywhere else, Home's rows in
/// [shelves].
class ChannelTabResult {
  const ChannelTabResult({
    required this.kind,
    required this.items,
    required this.shelves,
    required this.chips,
    required this.continuation,
  });

  /// Null on a continuation page, which only the caller can place.
  final ChannelTabKind? kind;
  final List<ShelfItem> items;
  final List<Shelf> shelves;
  final List<ChannelChip> chips;
  final String? continuation;

  factory ChannelTabResult.fromJson(Map<String, Object?> json) => ChannelTabResult(
        kind: json['kind'] == null ? null : ChannelTabKind.fromWire(json['kind']),
        items: [
          for (final raw in (json['items'] as List<dynamic>? ?? const [])) ShelfItem.fromJson(raw as Map<String, Object?>),
        ],
        shelves: [
          for (final raw in (json['shelves'] as List<dynamic>? ?? const [])) Shelf.fromJson(raw as Map<String, Object?>),
        ],
        chips: [
          for (final raw in (json['chips'] as List<dynamic>? ?? const [])) ChannelChip.fromJson(raw as Map<String, Object?>),
        ],
        continuation: json['continuation'] as String?,
      );
}

/// `channel.get`: everything the first page of a channel says.
class ChannelPage {
  const ChannelPage({
    required this.header,
    required this.tabs,
    required this.droppedTabs,
    required this.searchParams,
    required this.aboutToken,
    required this.firstTab,
  });

  final ChannelHeader header;

  /// YouTube's order, Shorts and the dropped tabs already left out.
  final List<ChannelTab> tabs;

  /// The titles of tabs this app does not show, for the log and one snackbar.
  final List<String> droppedTabs;

  /// For `channel.search`; null when the channel has no search.
  final String? searchParams;

  /// For `channel.about`.
  final String? aboutToken;

  /// The tab the first response already held.
  final ChannelTabResult? firstTab;

  factory ChannelPage.fromJson(Map<String, Object?> json) => ChannelPage(
        header: ChannelHeader.fromJson(json['header'] as Map<String, Object?>),
        tabs: [for (final raw in (json['tabs'] as List<dynamic>? ?? const [])) ChannelTab.fromJson(raw as Map<String, Object?>)],
        droppedTabs: [for (final raw in (json['droppedTabs'] as List<dynamic>? ?? const [])) raw as String],
        searchParams: json['searchParams'] as String?,
        aboutToken: json['aboutToken'] as String?,
        firstTab: json['firstTab'] == null ? null : ChannelTabResult.fromJson(json['firstTab'] as Map<String, Object?>),
      );
}

@freezed
abstract class ChannelLink with _$ChannelLink {
  const factory ChannelLink({
    required String title,

    /// The target, already unwrapped from YouTube's redirect by the sidecar.
    required String url,
  }) = _ChannelLink;

  factory ChannelLink.fromJson(Map<String, Object?> json) => _$ChannelLinkFromJson(json);
}

/// `channel.about`.
@freezed
abstract class ChannelAbout with _$ChannelAbout {
  const factory ChannelAbout({
    /// Plain text; the page linkifies it.
    String? description,
    String? artistBio,
    @Default(<ChannelLink>[]) List<ChannelLink> links,

    /// `17M subscribers`: About's own strings carry their units.
    String? subscriberCountText,
    String? videoCountText,
    String? viewCountText,
    String? joinedText,
    String? country,
    String? canonicalUrl,
  }) = _ChannelAbout;

  factory ChannelAbout.fromJson(Map<String, Object?> json) => _$ChannelAboutFromJson(json);
}

/// `channel.search`'s answer.
class ChannelSearchResult {
  const ChannelSearchResult({required this.items, required this.continuation});

  final List<FeedItem> items;
  final String? continuation;

  factory ChannelSearchResult.fromJson(Map<String, Object?> json) => ChannelSearchResult(
        items: [for (final raw in (json['items'] as List<dynamic>? ?? const [])) FeedItem.fromJson(raw as Map<String, Object?>)],
        continuation: json['continuation'] as String?,
      );
}
