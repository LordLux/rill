import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'tile_badges.dart';
import '../../domain/feed_item.dart';
import '../../theme/screen_values.dart';
import '../../theme/tokens.dart';
import '../auth_controller.dart';
import '../focus_ring.dart';
import '../focus_surface.dart';
import '../hover_preview.dart';
import 'channel_badge.dart';
import '../open_video.dart';
import '../pages/channel.dart' show openChannelPage;
import '../spoken.dart';
import 'shortcut_tooltip.dart';

// ---- TEMPORARY: unfed tile slots ----
// Master switch to turn off all placeholder elements at once
const bool tmpShowPlaceholders = false;

// waiting on: percentDurationWatched extracted in the sidecar parser, added to the DTO in docs/protocol.md, and a corpus re-export
const double tmpProgressBarValue = 0.65;

// waiting on: menu items data from DTO
const List<String> tmpMenuContents = [];

// The stacked-card colours moved to `theme/tokens.dart` as
// `stackedCardBack`/`stackedCardFront`, still waiting on palette extraction from
// the thumbnail, cached off the UI isolate.
// -------------------------------------

/// `mix` is the odd one out: the others describe a *duration*, and a mix has
/// none — it is a list whose length changes as it extends. It reuses this enum
/// because it occupies the same corner of the thumbnail and nothing else about
/// the badge differs.
enum DurationBadgeTone { normal, live, music, station, mix }

/// The reminder CTA on a premiere tile.
const Key tileNotifyKey = ValueKey('tile-notify');

/// Finds a tile's clickable channel name (and Tab stop) in tests.
@visibleForTesting
const Key tileChannelKey = ValueKey('tile-channel');

/// Finds a tile's clickable channel avatar in tests.
@visibleForTesting
const Key tileAvatarKey = ValueKey('tile-avatar');

/// `Notify me` — with the date when the card is wide enough to carry it.
///
/// Short by design: this sits under a channel name in a grid column, and the
/// long form ("Premieres 22/8/2026 at 15:00") is the watch page's job, where
/// there is room for it to be the headline rather than a button label.
String tilePremiereLabel(int premiereAtMs) {
  final at = DateTime.fromMillisecondsSinceEpoch(premiereAtMs).toLocal();
  final minute = at.minute.toString().padLeft(2, '0');
  return 'Notify me • ${at.day}/${at.month} ${at.hour}:$minute';
}

class TileSpec {
  final String title;
  final String thumbnailUrl;

  /// The video whose storyboard this tile previews on hover, or null for a tile
  /// with nothing to preview.
  ///
  /// Deliberately the same derivation as [watchTargetFor]: a mix previews its
  /// seed video because that is what the tile opens, and a playlist previews
  /// nothing because it opens nothing. A tile that previewed one video and
  /// opened another would be worse than a tile that previews nothing.
  final String? previewVideoId;

  // top slots
  final bool isStackedCards;
  final bool isShort;
  final String? durationText;

  /// How many videos a playlist or mix holds, where the tile says so — carried as a number so
  /// the screen reader's "1 video" / "24 videos" is not parsed back out of [durationText].
  final int? videoCount;
  final DurationBadgeTone durationTone;
  final List<String> badges;

  /// Members-only content — drives the green pill. A flag rather than a
  /// [badges] entry, because the label is localised and the style is not.
  final bool isMembersOnly;
  final bool canWatchLater;
  final bool canAddToQueue;

  /// When this video premieres, unix ms — null for everything already out.
  ///
  /// Drives the reminder CTA at the foot of the card. A tile carries this from
  /// the feed response itself, so a grid of premieres costs no extra request.
  final int? premiereAtMs;

  // bottom slots
  final String? avatarUrl;
  final String primaryLine;
  final String? secondaryLine;
  final String? descriptionSnippet;

  /// The uploading channel's verified checkmark, shown beside [primaryLine].
  /// Never true alongside [isArtistChannel] — YouTube ships one badge per
  /// channel.
  final bool isVerified;

  /// The uploading channel's "Official Artist Channel" badge.
  final bool isArtistChannel;

  /// The uploading channel's id, where the item has one — the key
  /// `ChannelBadge` caches the verified observation under. Null for mix tiles,
  /// or playlist tiles without an owner channel id attached.
  final String? channelId;

  const TileSpec({
    required this.title,
    required this.thumbnailUrl,
    this.previewVideoId,
    required this.isStackedCards,
    this.isShort = false,
    this.durationText,
    this.videoCount,
    required this.durationTone,
    required this.badges,
    this.isMembersOnly = false,
    required this.canWatchLater,
    required this.canAddToQueue,
    this.premiereAtMs,
    this.avatarUrl,
    required this.primaryLine,
    this.secondaryLine,
    this.descriptionSnippet,
    this.isVerified = false,
    this.isArtistChannel = false,
    this.channelId,
  });
}

/// The duration text for a video tile's badge — `null` while live, or when
/// YouTube gave no duration at all (a mix's synthetic seed-video entry, for
/// instance).
String? formatVideoDuration(VideoItem v) {
  if (v.isLive || v.durationSeconds == null) return null;
  final d = Duration(seconds: v.durationSeconds!);
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Which badge a video tile draws — station and live share a look but not a
/// label (architecture.md F22).
DurationBadgeTone durationToneFor(VideoItem v) {
  if (v.isStation) return DurationBadgeTone.station;
  if (v.isLive) return DurationBadgeTone.live;
  if (v.isMusic) return DurationBadgeTone.music;
  return DurationBadgeTone.normal;
}

TileSpec? specFor(FeedItem item) {
  return item.map(
    video: (v) {
      return TileSpec(
        title: v.title,
        thumbnailUrl: v.thumbnailUrl,
        previewVideoId: v.id.isEmpty ? null : v.id,
        isStackedCards: false,
        isShort: v.isShort,
        durationText: formatVideoDuration(v),
        durationTone: durationToneFor(v),
        badges: v.badges,
        isMembersOnly: v.isMembersOnly,
        canWatchLater: v.canWatchLater,
        canAddToQueue: v.canAddToQueue,
        premiereAtMs: v.premiereAtMs,
        avatarUrl: v.channelAvatarUrl,
        primaryLine: v.channelName,
        secondaryLine: v.isShort
            ? v.viewCountText
            : ((v.viewCountText != null || v.publishedText != null)
                  ? '${v.viewCountText ?? ''}${v.viewCountText != null && v.publishedText != null ? ' • ' : ''}${v.publishedText ?? ''}'
                        .trim()
                  : null),
        descriptionSnippet: v.descriptionSnippet,
        isVerified: v.isVerified,
        isArtistChannel: v.isArtistChannel,
        channelId: v.channelId,
      );
    },
    mix: (m) => TileSpec(
      title: m.title,
      thumbnailUrl: m.thumbnailUrl,
      // The song the tile advertises, carried rather than derived — the
      // thumbnail-URL guess (`mixSeedVideoId`) that used to fill this is gone.
      // Null only for a tile with no click target, which keeps its still.
      previewVideoId: m.seedVideoId,
      isStackedCards: true,
      isShort: false,
      // A mix tile usually carries no count at all — YouTube ships the literal
      // word "Mix" where a playlist ships "24 videos" — so the badge is drawn
      // from the tone rather than from text that is normally absent.
      durationText: m.videoCount == null ? null : videoCountLabel(m.videoCount!),
      videoCount: m.videoCount,
      durationTone: DurationBadgeTone.mix,
      badges: const [],
      canWatchLater: false,
      canAddToQueue: false,
      avatarUrl: null,
      primaryLine: m.subtitle ?? '',
      secondaryLine: null,
    ),
    playlist: (p) => TileSpec(
      title: p.title,
      thumbnailUrl: p.thumbnailUrl,
      isStackedCards: true,
      isShort: false,
      durationText: p.videoCount == null ? null : videoCountLabel(p.videoCount!),
      videoCount: p.videoCount,
      durationTone: DurationBadgeTone.normal,
      badges: const [],
      canWatchLater: false,
      canAddToQueue: false,
      avatarUrl: null,
      primaryLine: p.channelName ?? '',
      secondaryLine: null,
      channelId: p.channelId,
    ),
    channel: (c) => null,
    unknown: (u) => null,
  );
}

enum MediaTileLayout { standard, wide, shorts }

enum MediaTileSize { standard, large }

class MediaTile extends StatefulWidget {
  final TileSpec spec;
  final MediaTileLayout layout;
  final MediaTileSize size;

  /// Opens the tile. Null for a kind that cannot be watched — a playlist is
  /// explicitly out of scope for now, and an inert tile is better than a route
  /// to nothing.
  final VoidCallback? onTap;

  /// What the thumbnail does when that is not what the rest of the tile does:
  /// it **plays** what the tile shows, while [onTap] opens it. The thumbnail is
  /// then a target of its own, named "Play" and the title and reached by Tab,
  /// and the tile is named "Open", its kind and the title.
  final VoidCallback? onThumbnailTap;

  /// The two hover actions. Both sit inside `IconButton`s, which win the gesture
  /// arena against the tile behind them — so pressing one does not also navigate
  /// (task §6). That is asserted in `media_tile_tap_test.dart` as behaviour,
  /// because "the arena handles it" is exactly the kind of thing that stops
  /// being true after an innocent-looking wrapper is added.
  final VoidCallback? onWatchLater;
  final VoidCallback? onAddToQueue;

  /// The 3-dot menu's entries — `tileMenuFor` builds them (Task 25 §5: "the
  /// tile's 3-dot menu... opens this", the save-to-playlist dialog). Empty draws
  /// the button disabled rather than absent, so a tile with nothing to offer
  /// does not shift its neighbours' layout.
  ///
  /// Replaces `onMore`, a bare callback that no call site ever passed, so every
  /// 3-dot button in the app was drawn disabled (the b0b81db review). A menu has
  /// to open from somewhere, and a callback has no position to give it.
  final List<TileMenuItem> menu;

  /// The widest a large wide tile's thumbnail gets. Null is the search page's
  /// 400 (250 for a Short); a list of rows wants a smaller one, and the row
  /// then takes its height from whichever of the thumbnail and the text is taller.
  final double? thumbnailWidth;

  /// The 1-based place in a numbered list (a playlist's rows), said first by the tile so the
  /// number the row draws beside it is not a separate, unnamed thing to a screen reader.
  final int? position;

  const MediaTile({
    super.key,
    required this.spec,
    this.onTap,
    this.onThumbnailTap,
    this.onWatchLater,
    this.onAddToQueue,
    this.menu = const [],
  }) : layout = MediaTileLayout.standard,
       size = MediaTileSize.standard,
       thumbnailWidth = null,
       position = null;

  const MediaTile.wide({
    super.key,
    required this.spec,
    this.onTap,
    this.onThumbnailTap,
    this.onWatchLater,
    this.onAddToQueue,
    this.menu = const [],
    this.size = MediaTileSize.standard,
    this.thumbnailWidth,
    this.position,
  }) : layout = MediaTileLayout.wide;

  const MediaTile.shorts({
    super.key,
    required this.spec,
    this.onTap,
    this.onThumbnailTap,
    this.onWatchLater,
    this.onAddToQueue,
    this.menu = const [],
  }) : layout = MediaTileLayout.shorts,
       size = MediaTileSize.standard,
       thumbnailWidth = null,
       position = null;

  @override
  State<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<MediaTile> {
  bool isHovering = false;

  /// Keyboard focus on the tile itself, for the ring. `FocusableActionDetector`
  /// reports focus for descendants too, so this is gated on `_tileFocus.hasPrimaryFocus`.
  bool _showFocusRing = false;
  bool _focusHighlight = false;

  /// Hover's visual lift — the growing animation and the highlighted background —
  /// for a pointer *or* keyboard focus. The hover-only buttons stay on
  /// `isHovering` alone: they are not Tab stops, so showing them on focus would
  /// draw controls the keyboard cannot reach.
  bool get _lifted => isHovering || _showFocusRing;

  /// Keyboard focus asks for the preview the way hovering the thumbnail does.
  bool _focusPreview = false;

  /// The tile draws its own ring (it has to grow with the hover animation), so the
  /// app-wide `FocusRing` leaves it alone.
  final FocusNode _tileFocus = RinglessFocusNode(debugLabel: 'media tile');
  bool isHoveringThumbnail = false;
  bool _isHoveringChannel = false;

  void _setChannelHover(bool hovered) {
    if (mounted && _isHoveringChannel != hovered) {
      setState(() => _isHoveringChannel = hovered);
    }
  }

  @override
  void initState() {
    super.initState();
    _tileFocus.addListener(_syncPrimaryFocus);
  }

  void _syncPrimaryFocus() {
    if (!mounted) return;
    final primary = _focusHighlight && _tileFocus.hasPrimaryFocus;
    if (primary != _showFocusRing || primary != _focusPreview) {
      setState(() => _showFocusRing = primary);
      _focusPreview = primary;
      _updatePreviewState();
    }
  }

  String? get _channelId {
    final id = widget.spec.channelId;
    return id != null && id.isNotEmpty ? id : null;
  }

  String get _channelLabel {
    final name = widget.spec.primaryLine.trim();
    return name.isEmpty ? 'Go to channel' : 'Go to channel $name';
  }

  void _openChannel() {
    final id = _channelId;
    if (id == null) return;
    _wantsPreview = false;
    _stopPreview();
    openChannelPage(id);
  }

  /// This tile's preview slot. The shared [HoverPreview] writes to at most one across the grid,
  /// so a running preview rebuilds one builder rather than every tile on screen.
  final PreviewSink _slot = PreviewSink(null);

  /// Null outside a [HoverPreviewScope], which disables previews entirely.
  HoverPreview? _preview;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = HoverPreviewScope.maybeOf(context);
    if (identical(next, _preview)) return;
    _stopPreview();
    _preview = next;
  }

  @override
  void didUpdateWidget(MediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.spec.previewVideoId;
    if (previous == widget.spec.previewVideoId) return;

    // A recycled tile is a different video in the same element. Stop the **old** one by id:
    // `didUpdateWidget` runs after `widget` is swapped, so passing the new id makes `exit` bail
    // early and leaves the previous video decoding forever.
    _stopPreview(videoId: previous);

    // The pointer never left, so no `onEnter` is coming. Without this the tile under a
    // stationary cursor sits inert until the user moves off and back on.
    _wantsPreview = false;
    _updatePreviewState();
  }

  @override
  void dispose() {
    _previewStateTimer?.cancel();
    _stopPreview();
    _slot.dispose();
    _tileFocus.removeListener(_syncPrimaryFocus);
    _tileFocus.dispose();
    super.dispose();
  }

  void _stopPreview({String? videoId}) {
    final id = videoId ?? widget.spec.previewVideoId;
    if (id != null) _preview?.exit(id);
    _slot.value = null;
  }

  bool isHoveringButtons = false;
  bool _wantsPreview = false;
  Timer? _previewStateTimer;

  void _updatePreviewState() {
    _previewStateTimer?.cancel();
    _previewStateTimer = Timer(const Duration(milliseconds: 50), () {
      if (!mounted) return;

      final bool isActuallyPlaying = _isPreviewing(_slot.value);
      final bool shouldPlay =
          isHoveringThumbnail || _focusPreview || (isHoveringButtons && isActuallyPlaying);

      if (shouldPlay && !_wantsPreview) {
        _wantsPreview = true;
        final videoId = widget.spec.previewVideoId;
        if (videoId != null) _preview?.enter(videoId, _slot);
      } else if (!shouldPlay && _wantsPreview) {
        _wantsPreview = false;
        _stopPreview();
      }
    });
  }

  void _onEnterTile() {
    setState(() => isHovering = true);
  }

  void _onExitTile() {
    setState(() => isHovering = false);
    _wantsPreview = false;
    _stopPreview();
  }

  void _onEnterPreview() {
    isHoveringThumbnail = true;
    _updatePreviewState();
  }

  void _onExitPreview() {
    isHoveringThumbnail = false;
    _updatePreviewState();
  }

  /// A preview with a picture on screen — the state the tile's chrome reacts to.
  static bool _isPreviewing(PreviewSession? session) =>
      session != null && session.visible;

  /// One hover button. Scrim rather than a surface role: it sits over an arbitrary thumbnail.
  Widget _hoverButton({
    required RillTokens tokens,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool disabled = false,
  }) {
    // Drawn in the tree, to the left: the thumbnail clips, and an overlay tooltip's semantics node is
    // what an AXTree error was traced to (`architecture.md` F51).
    return ShortcutTooltip(
      label: tooltip,
      silent: true,
      side: TooltipSide.left,
      child: IconButton(
      style: IconButton.styleFrom(
        backgroundColor: tokens.scrim.withValues(alpha: 0.7),
        // Without this a disabled button loses its scrim and the glyph is left
        // floating over whatever the thumbnail happens to be.
        disabledBackgroundColor: tokens.scrim.withValues(alpha: 0.7),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      hoverColor: tokens.scrim,
      mouseCursor: disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
      icon: Icon(icon, semanticLabel: tooltip, color: disabled ? tokens.onScrim.withValues(alpha: 0.38) : tokens.onScrim, size: 23),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: EdgeInsets.zero,
      onPressed: onPressed,
    ));
  }

  /// The duration / LIVE / STATION pill. Scrim family rather than a surface
  /// role: it sits over an arbitrary thumbnail.
  ///
  /// STATION shares LIVE's red background and broadcast icon — a station is
  /// `isLive: true` underneath (architecture.md F22) and reads the same way
  /// at a glance — but draws its own text, since that is the one thing about
  /// it worth telling apart from an ordinary live stream.
  Widget _durationBadge(RillTokens tokens) {
    final isLive = widget.spec.durationTone == DurationBadgeTone.live;
    final isStation = widget.spec.durationTone == DurationBadgeTone.station;
    final isLiveLike = isLive || isStation;
    final isMix = widget.spec.durationTone == DurationBadgeTone.mix;
    final badgeText = _getBadgeText(isStation, isLive, isMix);
    return Container(
      padding: const EdgeInsets.only(
        left: 4.5,
        right: 4.5,
        bottom: .75,
        top: .5,
      ),
      decoration: BoxDecoration(
        color: isLiveLike
            ? tokens.liveBadge.withValues(alpha: 0.8)
            : tokens.scrim.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isMix)
            Padding(
              // No right padding when the badge is icon-only, which is the
              // usual case for a mix.
              padding: EdgeInsets.only(right: badgeText.isEmpty ? 0 : 4.0),
              child: Icon(Icons.playlist_play, size: 14, color: tokens.onScrim),
            )
          else if (isLiveLike)
            Padding(
              padding: const EdgeInsets.only(right: 4.0),
              child: Icon(Icons.sensors, size: 12, color: tokens.onScrim),
            )
          else if (widget.spec.durationTone == DurationBadgeTone.music)
            Padding(
              padding: const EdgeInsets.only(right: 2.0),
              child: Transform.translate(
                offset: const Offset(-1, 0.25),
                  child: Icon(Icons.music_note, size: 11, color: tokens.onScrim,
                )
              ),
            ),
          if (badgeText.isNotEmpty)
            Text(
              badgeText,
              style: TextStyle(
                color: tokens.onScrim,
                fontSize: 11.2,
                letterSpacing: 0.5,
                fontWeight: FontWeight.w500,
                height: 1.6,
              ),
            ),
        ],
      ),
    );
  }

  /// What a screen reader says for the tile, in the order that matters: what kind of thing it
  /// is, its title, who made it, then (last) how long it is.
  ///
  /// A mix is not announced as one — its title already says "Mix". Live and station say so
  /// instead of a length, music says "Music Video", an ordinary video says "Video".
  /// Built here rather than left to merge the tile's texts, which read the duration first,
  /// as digits ("twelve fifty"), and a mix's badge twice.
  String _narration() {
    final spec = widget.spec;
    final count = spec.videoCount;
    final length = switch (spec.durationTone) {
      DurationBadgeTone.mix => null,
      _ when count != null => videoCountLabel(count),
      // Live and station are the `kind` below, not also a length.
      DurationBadgeTone.live || DurationBadgeTone.station => null,
      _ => spokenClockLength(spec.durationText),
    };
    final kind = switch (spec.durationTone) {
      DurationBadgeTone.live => 'Live',
      DurationBadgeTone.station => 'Station',
      DurationBadgeTone.mix => null,
      DurationBadgeTone.music => 'Music Video',
      DurationBadgeTone.normal => spec.isStackedCards ? 'Playlist' : (spec.isShort ? 'Short' : 'Video'),
    };
    // Views and age ("1M views • 3y ago"): after who made it, before the badges and the length.
    // Spelled out, since a reader says "M" and "y" as letters.
    final secondary = spec.secondaryLine == null ? null : spokenStats(spec.secondaryLine!);
    final position = widget.position;
    return [
      if (position != null) spokenOrdinal(position),
      // A tile whose thumbnail plays it says what the tile itself does, since
      // "Play …" is the thumbnail's name. From the kind, not a fixed word: a
      // playlist is the only tile with a second action today, not by definition.
      if (widget.onThumbnailTap != null)
        ['Open', ?kind?.toLowerCase(), spec.title].join(' ')
      else ...[?kind, spec.title],
      spec.primaryLine,
      ?secondary,
      if (spec.isMembersOnly) 'Members only',
      ...spec.badges,
      ?length,
    ].where((part) => part.trim().isNotEmpty).join(', ');
  }

  /// A piece of the tile that [_narration] already says: kept on screen, out of the tree.
  Widget _quiet(Widget child) => ExcludeSemantics(child: child);

  Widget _interactiveThumbnail({required void Function(PointerEvent) onEnter, required void Function(PointerEvent) onExit, required Widget child}) {
    final region = MouseRegion(onEnter: onEnter, onExit: onExit, child: child);
    if (widget.onThumbnailTap == null) return region;
    // A second target with its own action, so its own name and its own Tab stop:
    // left to the mouse, the keyboard could open a playlist's page but not play it.
    // `container`, or its name merges up into the tile's and the two read as one
    // button called "Open playlist …, Play …".
    return Semantics(
      container: true,
      child: KeyboardTap(
        // Only a playlist has this target today, and it plays the first video; the tile
        // before it in the Tab order has already said which playlist.
        label: 'Play first video',
        borderRadius: 12,
        onTap: widget.onThumbnailTap,
        child: region,
      ),
    );
  }

  String _getBadgeText(bool isStation, bool isLive, bool isMix) {
    if (isStation) return 'STATION';
    if (isLive) return 'LIVE';
    if (isMix) return 'Mix';
    return widget.spec.durationText ?? '';
  }

  /// The top-right hover cluster: mute and CC while previewing, Watch Later and Add to
  /// queue otherwise. Not both — three buttons over a 16:9 thumbnail is a toolbar, and the
  /// previewing branch stays at two for the same reason.
  ///
  /// CC is drawn only when the preview's video has a track, which the sidecar answers from a
  /// `/player` response the preload already cached (`protocol.md` §3.8, `allowFallback: false`)
  /// — so a pointer sweeping the grid costs no request. A preview is muted, which makes
  /// captions the control that decides whether it is legible at all.
  Widget _hoverActions(RillTokens tokens, PreviewSession? session) {
    final playing = _isPreviewing(session) ? session! : null;
    final showsAnything =
        playing != null ||
        widget.spec.canWatchLater ||
        widget.spec.canAddToQueue;
    if (!showsAnything) return const SizedBox.shrink();

    // Out of the semantics tree for good, not only while faded: the 3-dot menu offers the same
    // actions, and a pair of unnamed-role "group" nodes read after the tile's own label is noise.
    // Constant, so nothing is added or removed from the tree as the pointer comes and goes.
    return ExcludeSemantics(child: AnimatedOpacity(
      opacity: isHovering ? 1 : 0,
      duration: const Duration(milliseconds: 100),
      child: IgnorePointer(
        // Faded-out buttons must not swallow clicks meant for the tile underneath.
        ignoring: !isHovering,
        // Never a Tab stop: the 3-dot menu has the same actions, and a stop on a
        // button that only appears under the pointer is a ghost.
        child: ExcludeFocus(child: Column(
          children: playing != null
              ? [
                  _hoverButton(
                    tokens: tokens,
                    icon: playing.muted ? Icons.volume_off : Icons.volume_up,
                    tooltip: playing.muted ? 'Unmute preview' : 'Mute preview',
                    onPressed: () => unawaited(_preview!.toggleMute()),
                  ),
                  if (playing.captionTrack != null) ...[
                    const SizedBox(height: 8.0),
                    _hoverButton(
                      tokens: tokens,
                      icon: playing.captionsOn
                          ? Icons.closed_caption
                          : Icons.closed_caption_outlined,
                      tooltip: playing.captionsOn
                          ? 'Hide captions'
                          : 'Show captions',
                      onPressed: () => unawaited(_preview!.toggleCaptions()),
                    ),
                  ],
                ]
              : [
                  if (widget.spec.canWatchLater) ...[
                    // Account-only (Task 31 §4): greyed out with the same
                    // sentence as the watch page's, not pressable and then
                    // refused after the round trip.
                    Consumer(
                      builder: (context, ref, _) {
                        final blocked = signedInActionBlocker(
                          ref.watch(authProvider.select((auth) => auth.status)),
                          'save videos',
                        );
                        return _hoverButton(
                          tokens: tokens,
                          icon: Icons.schedule,
                          tooltip: blocked ?? 'Watch later',
                          onPressed: blocked == null ? widget.onWatchLater : null,
                          disabled: blocked != null,
                        );
                      },
                    ),
                    const SizedBox(height: 8.0),
                  ],
                  if (widget.spec.canAddToQueue)
                    _hoverButton(
                      tokens: tokens,
                      icon: Icons.playlist_play,
                      tooltip: 'Add to queue',
                      onPressed: widget.onAddToQueue,
                    ),
                ],
        )),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = theme.tokens;

    // Thumbnail area
    Widget topArea({bool isShort = false}) => AspectRatio(
      aspectRatio: isShort
          ? ScreenValues.shortAspectRatioSecondary
          : ScreenValues.normalAspectRatio,
      child: Padding(
        padding: EdgeInsets.zero,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // Stacked cards for Mixes
            if (widget.spec.isStackedCards) ...[
              AnimatedPositioned(
                duration: const Duration(milliseconds: 100),
                top: _lifted ? -14 : -8,
                left: 24,
                right: 24,
                bottom: 8,
                child: Container(
                  decoration: BoxDecoration(
                    color: tokens.stackedCardBack,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 100),
                top: _lifted ? -7 : -4,
                left: 12,
                right: 12,
                bottom: 4,
                child: Container(
                  decoration: BoxDecoration(
                    color: tokens.stackedCardFront,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
            // Thumbnail image and overlays
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // MouseRegion for preview that covers the background
                    Positioned.fill(
                      child: _interactiveThumbnail(
                        onEnter: (_) => _onEnterPreview(),
                        onExit: (_) => _onExitPreview(),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Thumbnail image. `cover` unconditionally: YouTube's
                            // own thumbnail for a Short is a 16:9 canvas with the
                            // real 9:16 video pillarboxed inside it (coloured/
                            // blurred fill either side), and `cover` into the
                            // `shortAspectRatioSecondary` box above crops *some*
                            // of that fill — but a landscape-into-portrait cover
                            // crop alone is not tight enough to remove it (see
                            // `shortThumbnailZoom`'s doc for the measured
                            // numbers). The extra `Transform.scale` for Shorts is
                            // what actually does that — a paint-time transform,
                            // not a relayout or a second image load, and the
                            // surrounding `ClipRRect` already clips the overflow
                            // it produces.
                            Transform.scale(
                              scale: isShort
                                  ? ScreenValues.shortThumbnailZoom
                                  : 1.0,
                              child: Image.network(
                                widget.spec.thumbnailUrl,
                                // Not "image": the tile's narration already says what it is, and
                                // an image node made Narrator add the word to every tile.
                                excludeFromSemantics: true,
                                fit: BoxFit.cover,
                                errorBuilder: (context, error, stackTrace) =>
                                    Container(
                                      color: scheme.surfaceContainerHighest,
                                      child: Icon(
                                        Icons.image,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                              ),
                            ),
                            // The hover preview, over the thumbnail and under the chrome (§2.6).
                            //
                            // Mounted as soon as there is a session and hidden until the first frame, rather
                            // than unmounted: media_kit sizes its native VideoOutput from the mounted
                            // texture, so a surface never in the tree can leave mpv rendering into 0×0.
                            // `Opacity` keeps the child laid out and skips only the paint.
                            Positioned.fill(
                              child: ValueListenableBuilder<PreviewSession?>(
                                valueListenable: _slot,
                                builder: (context, session, _) {
                                  if (session == null) return const SizedBox.shrink();

                                  return Opacity(
                                    opacity: session.visible ? 1 : 0,
                                    // `cover` matches the `Image.network` underneath, so the swap does not reframe the picture
                                    child: RepaintBoundary(
                                      child: session.engine.videoSurface(
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Duration badge — hidden while a preview is playing: it describes the
                    // thumbnail, and over a running video it is stale chrome.
                    if (widget.spec.durationText != null ||
                        widget.spec.durationTone == DurationBadgeTone.live ||
                        widget.spec.durationTone == DurationBadgeTone.station ||
                        widget.spec.durationTone == DurationBadgeTone.mix)
                      Positioned(
                        bottom: 6,
                        right: 6,
                        child: IgnorePointer(
                          child: ValueListenableBuilder<PreviewSession?>(
                            valueListenable: _slot,
                            builder: (context, session, child) =>
                                _isPreviewing(session)
                                ? const SizedBox.shrink()
                                : child!,
                            child: _quiet(_durationBadge(tokens)),
                          ),
                        ),
                      ),

                    // Progress bar
                    if (tmpShowPlaceholders && tmpProgressBarValue > 0)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        height: 4,
                        child: IgnorePointer(
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: tmpProgressBarValue,
                            // The watched-progress bar is one of the places the
                            // accent belongs (§3.3).
                            child: Container(color: scheme.primary),
                          ),
                        ),
                      ),

                    // Watch Later + Add to Queue — or, while a preview is
                    // playing, the mute toggle that replaces them.
                    Positioned(
                      top: 8,
                      right: 8,
                      child: MouseRegion(
                        onEnter: (_) {
                          isHoveringButtons = true;
                          _updatePreviewState();
                        },
                        onExit: (_) {
                          isHoveringButtons = false;
                          _updatePreviewState();
                        },
                        child: ValueListenableBuilder<PreviewSession?>(
                          valueListenable: _slot,
                          builder: (context, session, _) =>
                              _hoverActions(tokens, session),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    // Metadata area
    Widget bottomArea({bool showAvatar = true}) {
      showAvatar = showAvatar && !widget.spec.isShort;
      final canOpenChannel = _channelId != null;
      if (widget.size == MediaTileSize.large) {
        // The 3-dot button hangs off the *whole* text column, not off the title
        // row. A `Stack` hit-tests its children only inside its own bounds, and the
        // title row is one text line — about 20 px — against a 48 px tap target, so
        // hung off the row the lower half of the button was dead on any tile with a
        // one-line title (measured 2026-09-20). Nothing showed it while the button
        // was disabled. The column is taller than the button, and the offsets are
        // the same, so nothing on screen moves.
        Widget largeAvatar() => widget.spec.avatarUrl != null
            ? CircleAvatar(
                key: tileAvatarKey,
                radius: 12,
                backgroundImage: NetworkImage(widget.spec.avatarUrl!),
                onBackgroundImageError: (error, stackTrace) {},
              )
            : const CircleAvatar(
                key: tileAvatarKey,
                radius: 12,
                child: Icon(Icons.person, size: 16),
              );

        final largeName = AnimatedStyledText(
          widget.spec.primaryLine,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: canOpenChannel && _isHoveringChannel
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
            fontSize: 12,
            fontWeight: canOpenChannel && _isHoveringChannel
                ? FontWeight.w700
                : FontWeight.w400,
          ),
        );

        final largeChannelRow = Row(
          children: [
            if (canOpenChannel)
              Flexible(
                child: Semantics(
                  container: true,
                  child: KeyboardTap(
                    key: tileChannelKey,
                    label: _channelLabel,
                    borderRadius: 6,
                    onTap: _openChannel,
                    onHoverChanged: _setChannelHover,
                    child: ExcludeSemantics(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showAvatar) largeAvatar(),
                          SizedBox(width: showAvatar ? 8 : 0),
                          Flexible(child: largeName),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else ...[
              if (showAvatar) _quiet(largeAvatar()),
              SizedBox(width: showAvatar ? 8 : 0),
              Flexible(child: _quiet(largeName)),
            ],
            _quiet(
              Transform.translate(
                offset: const Offset(0, 1),
                child: ChannelBadge(
                  channelId: widget.spec.channelId,
                  isArtistChannel: widget.spec.isArtistChannel,
                  isVerified: widget.spec.isVerified,
                  paddingLeft: 4,
                ),
              ),
            ),
          ],
        );

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                // Title
                _quiet(
                  SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 28.0, top: 4.0),
                      child: _TitleTip(
                        title: widget.spec.title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w400,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                // Views + date
                if (widget.spec.secondaryLine != null &&
                    widget.spec.secondaryLine!.isNotEmpty)
                  _quiet(
                    Text(
                      widget.spec.secondaryLine!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ),
                if (!widget.spec.isShort) ...[
                  const SizedBox(height: 12),
                  // Channel Avatar + Name
                  largeChannelRow,
                  const SizedBox(height: 12),
                ],
                // Description snippet
                if (widget.spec.descriptionSnippet != null &&
                    widget.spec.descriptionSnippet!.isNotEmpty)
                  _quiet(
                    Text(
                      widget.spec.descriptionSnippet!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ),
                _quiet(
                  TileBadges(
                    badges: widget.spec.badges,
                    isMembersOnly: widget.spec.isMembersOnly,
                  ),
                ),
              ],
            ),
            Positioned(
              top: -1,
              right: -2,
              child: _TileMoreButton(items: widget.menu),
            ),
          ],
        );
      }

      Widget? standardAvatar;
      if (widget.spec.avatarUrl != null && showAvatar) {
        standardAvatar = Padding(
          padding: const EdgeInsets.only(top: 4.0),
          child: CircleAvatar(
            radius: 18,
            backgroundImage: NetworkImage(widget.spec.avatarUrl!),
            onBackgroundImageError: (error, stackTrace) {},
          ),
        );
      } else if (!widget.spec.isStackedCards && showAvatar) {
        standardAvatar = const Padding(
          padding: EdgeInsets.only(top: 4.0),
          child: CircleAvatar(
            radius: 18,
            child: Icon(Icons.person, size: 20),
          ),
        );
      }

      final standardNameText = AnimatedStyledText(
        widget.spec.primaryLine,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: canOpenChannel && _isHoveringChannel
              ? scheme.onSurface
              : scheme.onSurfaceVariant,
          fontSize: 12,
          fontWeight: canOpenChannel && _isHoveringChannel
              ? FontWeight.w700
              : FontWeight.w400,
        ),
      );

      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Channel avatar: pointer-only duplicate so Tab stops once per tile's channel
          // (on the name line below, which exists in every non-Short layout).
          if (standardAvatar != null)
            canOpenChannel
                ? ExcludeSemantics(
                    child: ExcludeFocus(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        onEnter: (_) => _setChannelHover(true),
                        onExit: (_) => _setChannelHover(false),
                        child: GestureDetector(
                          key: tileAvatarKey,
                          behavior: HitTestBehavior.opaque,
                          onTap: _openChannel,
                          child: standardAvatar,
                        ),
                      ),
                    ),
                  )
                : _quiet(KeyedSubtree(key: tileAvatarKey, child: standardAvatar)),

          SizedBox(
            width: widget.spec.isStackedCards || !showAvatar ? 0 : 12,
          ), // Separator if channel avatar is present
          // Title + primary/secondary lines + 3 dot menu
          Expanded(
            // The button hangs off the whole column, not the title row — see the
            // large layout above for why.
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Title
                    _quiet(
                      SizedBox(
                        width: double.infinity,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 28.0, top: 0.0),
                          child: _TitleTip(
                            title: widget.spec.title,
                            style: TextStyle(
                              fontSize: widget.spec.isShort ? 16 : 14,
                              fontWeight: widget.spec.isShort
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    // Channel name
                    if (!widget.spec.isShort)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: canOpenChannel
                                ? Semantics(
                                    container: true,
                                    child: KeyboardTap(
                                      key: tileChannelKey,
                                      label: _channelLabel,
                                      borderRadius: 4,
                                      onTap: _openChannel,
                                      onHoverChanged: _setChannelHover,
                                      child: ExcludeSemantics(child: standardNameText),
                                    ),
                                  )
                                : _quiet(standardNameText),
                          ),
                          _quiet(
                            ChannelBadge(
                              channelId: widget.spec.channelId,
                              isArtistChannel: widget.spec.isArtistChannel,
                              isVerified: widget.spec.isVerified,
                              paddingLeft: 4,
                            ),
                          ),
                        ],
                      ),
                    // Secondary line (view count + published date)
                    if (widget.spec.secondaryLine != null &&
                        widget.spec.secondaryLine!.isNotEmpty)
                      _quiet(
                        Padding(
                          padding: EdgeInsets.only(
                            top: widget.spec.isShort ? 2.0 : 2.0,
                          ),
                          child: Text(
                            widget.spec.secondaryLine!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: widget.spec.isShort ? 13 : 12,
                            ),
                          ),
                        ),
                      ),
                    _quiet(
                      TileBadges(
                        badges: widget.spec.badges,
                        isMembersOnly: widget.spec.isMembersOnly,
                        topPadding: 4.0,
                      ),
                    ),
                    // **The premiere CTA, at the foot of the card.**
                    //
                    // Disabled, like the watch page's: the affordance is real, the
                    // reminder is not wired to YouTube yet, and a button that looks
                    // like it worked and did nothing is the worse of the two.
                    //
                    // Full width rather than tucked beside the metadata, because it is
                    // the only thing on this tile that is not describing the video —
                    // and because the grid's tiles are narrow enough that a button
                    // sharing a row with a channel name would truncate one of them.
                    if (widget.spec.premiereAtMs != null)
                      _quiet(
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              key: tileNotifyKey,
                              onPressed: null,
                              icon: const Icon(Icons.notifications_none, size: 16),
                              label: Text(
                                tilePremiereLabel(widget.spec.premiereAtMs!),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                Positioned(
                  top: -1,
                  right: -4,
                  child: _TileMoreButton(items: widget.menu),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // `onExit` fires when the pointer leaves *this* region, and a nested
    // `MouseRegion` — the two action buttons are inside `IconButton`s, which
    // have one — does not trigger it. That is what keeps hovering Watch Later
    // from stopping the preview, and it is asserted rather than assumed.
    return LayoutBuilder(
      builder: (context, constraints) {
        final (Widget layout, bool isEffectiveWide) = _getTileLayout(
          constraints,
          topArea,
          bottomArea,
        );
        final bool isShort = widget.spec.isShort || widget.layout == MediaTileLayout.shorts;
        final EdgeInsets hoverExpansion = _lifted
            ? isShort
                  ? EdgeInsets.all(-10.0).copyWith(top: -9.0) // Shorts
                  : widget.layout == MediaTileLayout.standard
                      ? EdgeInsets.symmetric(horizontal: -10.0).copyWith(top: -9.0, bottom: -4.0) // Standard
                      : EdgeInsets.all(-4.0) // Wide
            : EdgeInsets.zero;

        // A tile is its own Tab group — the tile, then its buttons — so Tab goes
        // tile by tile instead of across every button in a row of the grid. And a
        // stop in its own right: Enter opens it, which a bare `GestureDetector`
        // left to the mouse.
        return FocusSurface(
          child: MouseRegion(
          onEnter: (_) => _onEnterTile(),
          onExit: (_) => _onExitTile(),
          cursor: SystemMouseCursors.click,
          child: FocusableActionDetector(
            focusNode: _tileFocus,
            enabled: widget.onTap != null,
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onTap?.call();
                  return null;
                },
              ),
            },
            onShowFocusHighlight: (show) {
              _focusHighlight = show;
              final primary = show && _tileFocus.hasPrimaryFocus;
              setState(() => _showFocusRing = primary);
              _focusPreview = primary;
              _updatePreviewState();
            },
            child: GestureDetector(
            onTap: widget.onTap,
            // Opaque so the whole tile — including the gaps between its children —
            // is a target. `deferToChild` would leave the padding dead, which reads
            // as a tile that only sometimes opens.
            behavior: HitTestBehavior.opaque,
            // The tile's one name; its buttons (hover actions, the 3-dot menu) stay
            // separate nodes of their own.
            child: Semantics(
              label: _narration(),
              // It opens something: said as a button, not as an anonymous "group".
              button: widget.onTap != null,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 100),
                    curve: Curves.easeInOut,
                    top: hoverExpansion.top,
                    bottom: hoverExpansion.bottom,
                    left: hoverExpansion.left,
                    right: hoverExpansion.right,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 100),
                      curve: Curves.easeInOut,
                      decoration: BoxDecoration(
                        color: _lifted
                            ? scheme.surfaceContainerHighest.withValues(alpha: 0.75)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(16),
                        border: _showFocusRing ? Border.all(color: scheme.primary, width: 2) : null,
                      ),
                    ),
                  ),
                  Padding(
                    padding: isEffectiveWide
                        ? const EdgeInsets.all(8.0)
                        : const EdgeInsets.only(bottom: 8.0, top: 2.0),
                    child: layout,
                  ),
                ],
              ),
            ),
          ),
          ),
          ),
        );
      },
    );
  }

  (Widget layout, bool isEffectiveWide) _getTileLayout(
    BoxConstraints constraints,
    Widget Function({bool isShort}) topArea,
    Widget Function({bool showAvatar}) bottomArea,
  ) {
    // The watch page sidebar uses standard wide tiles and needs them to stay wide
    // even in narrow spaces. The fallback is only for large tiles (search results),
    // and not for one given its own thumbnail width, which fits a narrow row as it is.
    final bool isEffectiveWide =
        widget.layout == MediaTileLayout.wide &&
        (widget.size == MediaTileSize.standard || widget.thumbnailWidth != null || constraints.maxWidth >= 483);

    final Widget layout = switch (widget.layout) {
      MediaTileLayout.wide when isEffectiveWide => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.size == MediaTileSize.large
              ? Flexible(
                  flex: 0,
                  fit: FlexFit.loose,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.thumbnailWidth ?? (widget.spec.isShort ? 250 : 400),
                    ),
                    child: topArea(isShort: widget.spec.isShort),
                  ),
                )
              : Expanded(
                  flex: widget.spec.isShort ? 2 : 5,
                  child: topArea(isShort: widget.spec.isShort),
                ),
          const SizedBox(width: 10),
          Expanded(
            flex: widget.size == MediaTileSize.large ? 1 : 5,
            // The avatar earns its place only in the one
            // layout with room for it beside the channel
            // name — wide *and* large. Every other
            // combination (wide-but-not-large included)
            // stays text-only.
            child: bottomArea(showAvatar: widget.size == MediaTileSize.large),
          ),
        ],
      ),

      MediaTileLayout.shorts => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          topArea(isShort: true),
          const SizedBox(height: 6),
          bottomArea(showAvatar: false),
        ],
      ),

      /// Standard layouts or Wide layouts where isEffectiveWide is false
      MediaTileLayout.standard || MediaTileLayout.wide => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          topArea(isShort: widget.spec.isShort),
          const SizedBox(height: 6),
          bottomArea(showAvatar: true),
        ],
      ),
    };

    return (layout, isEffectiveWide);
  }
}

/// Finds a tile's 3-dot button in a test.
@visibleForTesting
const Key tileMoreButtonKey = ValueKey('tile-more');

/// The 3-dot menu for the tile [spec] draws from [item]: [tileMenuFor], with the
/// two flags it needs read off the spec, so a call site is one short line.
List<TileMenuItem> menuForTile(BuildContext context, WidgetRef ref, FeedItem item, TileSpec spec) =>
    tileMenuFor(context, ref, item, canWatchLater: spec.canWatchLater, canAddToQueue: spec.canAddToQueue);

/// The tile's 3-dot button and the menu it opens.
///
/// A `MenuAnchor` rather than a `PopupMenuButton`, the way `SubscribeButton` does
/// it: the menu is an overlay entry, not a pushed route,
/// so nothing that watches the navigator (`RouteTracker`, `player_shell.dart`)
/// sees it. The button keeps exactly the look and hit target the disabled one
/// always had; an empty [items] draws that disabled button and nothing else.
///
/// Hover is tracked by a `MouseRegion` on each entry, not by `MenuItemButton`'s
/// own hovered state, which stuck once the pointer left the menu —
/// `subscribe_button.dart` has the account of it, and this is the same
/// workaround for the same reason.
class _TileMoreButton extends ConsumerStatefulWidget {
  const _TileMoreButton({required this.items});

  final List<TileMenuItem> items;

  @override
  ConsumerState<_TileMoreButton> createState() => _TileMoreButtonState();
}

class _TileMoreButtonState extends ConsumerState<_TileMoreButton> {
  int? _hovered;
  final MenuController _menuController = MenuController();
  ScrollPosition? _scrollPosition;

  /// What the menu hands focus to and gets it back from: opening moves focus to
  /// the first entry, and `MenuAnchor` returns it to the button on close only
  /// when it is told which node the button is (`childFocusNode`).
  final FocusNode _buttonFocus = FocusNode(debugLabel: 'tile menu button');
  final FocusNode _firstItemFocus = FocusNode(debugLabel: 'tile menu first entry');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newScrollPosition = Scrollable.maybeOf(context)?.position;
    if (_scrollPosition != newScrollPosition) {
      _scrollPosition?.removeListener(_onScroll);
      _scrollPosition = newScrollPosition;
      _scrollPosition?.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    try {
      _scrollPosition?.removeListener(_onScroll);
    } catch (_) {}
    _buttonFocus.dispose();
    _firstItemFocus.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_menuController.isOpen) _menuController.close();
  }

  void _toggle(MenuController controller) {
    if (controller.isOpen) {
      controller.close();
      return;
    }
    controller.open();
    KeyboardNavigation.focusAfterOpen(_firstItemFocus, stillWanted: () => mounted && controller.isOpen);
  }

  /// The tooltip is for the eyes: the entry's own name gives the reason too.
  Widget _withBlocker(String? blocker, Widget child) =>
      blocker == null ? child : ShortcutTooltip(label: blocker, announce: false, child: child);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    Widget button({VoidCallback? onPressed}) => IconButton(
      key: tileMoreButtonKey,
      focusNode: _buttonFocus,
      icon: Icon(Icons.more_vert, size: 21, color: scheme.onSurface, semanticLabel: 'More actions'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      mouseCursor: SystemMouseCursors.click,
      onPressed: onPressed,
    );

    if (widget.items.isEmpty) return button();

    // An entry that needs an account is disabled and says why while there is
    // none (Task 31 §4), read here so it follows the account if that changes
    // while the tile is on screen.
    final status = ref.watch(authProvider.select((auth) => auth.status));
    final blockers = [
      for (final item in widget.items)
        item.needsAccountTo == null ? null : signedInActionBlocker(status, item.needsAccountTo!),
    ];

    return MenuAnchor(
      controller: _menuController,
      childFocusNode: _buttonFocus,
      // Escape or a pick closes it, and focus is handed back to the button unless
      // the pick moved it somewhere on purpose (a dialog it opened).
      onClose: () {
        if (mounted && _firstItemFocus.hasFocus) _buttonFocus.requestFocus();
      },
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHighest),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
        ),
        mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.click),
      ),
      animated: false,
      alignmentOffset: const Offset(0, 8),
      builder: (context, controller, _) => button(onPressed: () => _toggle(controller)),
      menuChildren: [
        for (var i = 0; i < widget.items.length; i++)
          _withBlocker(
            blockers[i],
            MouseRegion(
              onEnter: (_) => setState(() => _hovered = i),
              onExit: (_) => setState(() {
                if (_hovered == i) _hovered = null;
              }),
              // A full-bleed row of the menu: the ring sits inside it, not as a gap.
              child: FocusRingShape(inflate: -1, child: MenuItemButton(
                focusNode: i == 0 ? _firstItemFocus : null,
                style: MenuItemButton.styleFrom(
                  overlayColor: Colors.transparent,
                  backgroundColor: _hovered == i && blockers[i] == null && widget.items[i].onPressed != null
                      ? scheme.onSurface.withValues(alpha: 0.07)
                      : null,
                ),
                leadingIcon: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(widget.items[i].icon),
                ),
                onPressed: blockers[i] == null ? widget.items[i].onPressed : null,
                child: Semantics(
                  button: true, // in here: a menu entry is an item of its own, and no button on Windows (F74)
                  child: Padding(
                    padding: const EdgeInsets.only(right: 16),
                    child: Text(
                      widget.items[i].label,
                      semanticsLabel: blockers[i] == null ? null : '${widget.items[i].label}, ${blockers[i]}',
                    ),
                  ),
                ),
              )),
            ),
          ),
      ],
    );
  }
}

/// A tile's title, at most two lines. When it is cut, hovering shows all of it in a tooltip drawn in
/// the tree (no overlay: `architecture.md` F51); when it fits there is no tooltip at all.
class _TitleTip extends StatelessWidget {
  const _TitleTip({required this.title, required this.style});

  final String title;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final text = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: style);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: title, style: DefaultTextStyle.of(context).style.merge(style)),
          maxLines: 2,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final cut = painter.didExceedMaxLines;
        painter.dispose();
        // Announced by the tile's own narration, which already says the whole title.
        return cut
            ? ShortcutTooltip(label: title, silent: true, announce: false, delay: const Duration(milliseconds: 500), child: text)
            : text;
      },
    );
  }
}
