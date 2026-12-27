/**
 * Renderer → flat DTO mapping.
 *
 * Every mapper returns a fully populated item or `null`. `null` means the node
 * carried too little to be a usable tile (no id, or no title) — not that parsing
 * failed. A missing view count is never a reason to drop a video: optional
 * fields go to `null` and the item still ships.
 */

import type { ArtistPanel, ChannelItem, FeedItem, MixItem, PlaylistItem, ThemedColor, VideoItem } from '../types.ts';
import { premiereStartMs } from './premiere.ts';
import {
  asArray,
  deepCollect,
  deepFind,
  get,
  isObject,
  str,
  type Json,
  type JsonObject,
} from './tree.ts';
import {
  bestImageUrl,
  channelIdFrom,
  countFromText,
  deepTileId,
  durationToSeconds,
  isPublishedText,
  isViewCountText,
  lockupViewCountText,
  metadataRowTexts,
  scanBadges,
  scanOwnerBadges,
  scanTileActions,
  text,
  tileId,
  videoInfoTexts,
} from './text.ts';
import { isRendererKey, normaliseRendererName } from './vocabulary.ts';

/**
 * The video a mix tile advertises and the `params` its own click target
 * carries — `MixItem.seedVideoId` / `startParams`.
 *
 * Found structurally (the first `watchEndpoint` under the tile) rather than by
 * a fixed path: a view-based tile keeps it under
 * `rendererContext.commandContext.onTap.innertubeCommand`, a classic radio tile
 * under `navigationEndpoint`, and the parser's rule is not to bet on either.
 * A `watchEndpoint` naming a *different* playlist is skipped, so a nested
 * button cannot lend the tile somebody else's seed.
 */
function mixStart(node: JsonObject, playlistId: string): { seedVideoId: string | null; startParams: string | null } {
  const holder = deepFind(node, (candidate) => {
    const endpoint = candidate['watchEndpoint'];
    if (!isObject(endpoint) || str(endpoint['videoId']) === null) return false;
    const list = str(endpoint['playlistId']);
    return list === null || list === playlistId;
  });
  const endpoint = holder ? (holder['watchEndpoint'] as JsonObject) : null;
  return {
    seedVideoId: endpoint ? str(endpoint['videoId']) : null,
    startParams: endpoint ? str(endpoint['params']) : null,
  };
}

/** A Mix is a radio playlist. Its id always starts `RD`. */
function isMixId(id: string): boolean {
  return /^RD/.test(id);
}

// ---------------------------------------------------------------------------
// View-based: lockupViewModel
// ---------------------------------------------------------------------------

/**
 * `lockupViewModel` is one renderer for every tile type, discriminated by
 * `contentType`. When `contentType` is absent the tile is an ad shell — those
 * are stripped upstream, but the guard stays here so a stray one cannot ship as
 * a title-less video.
 */
/**
 * The one channel `node` links to; null for none, and null for several: an album by six
 * artists has no single channel its name line could open, and opening the first under a
 * label naming all six would be a wrong link.
 */
function singleChannelId(node: Json): string | null {
  const ids = new Set(
    deepCollect(node, (n) => /^UC[\w-]{20,}$/.test(str(get(n, 'browseEndpoint', 'browseId')) ?? '')).map((n) =>
      str(get(n, 'browseEndpoint', 'browseId')),
    ),
  );
  return ids.size === 1 ? [...ids][0]! : null;
}

/**
 * Who a playlist lockup is by: the first part of its metadata, when that part is a name.
 *
 * It is one on search (`[owner → UC…, "Playlist" → UC…]`). A channel's own `SHOW` puts a video's
 * title there and its `PODCAST` a "View full podcast" link (measured 2026-12-22 on the F67
 * captures), so for those two only a part linked to a channel counts, and a part linked to
 * something that is not a channel never does. On a channel's own Playlists tab the part is the
 * bare type label, linked to the channel; `parser/channel.ts` puts the channel's name there.
 */
function lockupOwner(metadata: Json, contentType: string): { channelName: string | null; channelId: string | null } {
  const part = asArray(get(metadata, 'metadata', 'contentMetadataViewModel', 'metadataRows'))
    .flatMap((row) => asArray(get(row, 'metadataParts')))
    .find((entry) => text(get(entry, 'text')) !== null);
  const linked = asArray(get(part, 'text', 'commandRuns')).length > 0;
  const linksChannel = channelIdFrom(part) !== null;
  const isName = linksChannel || (!linked && !/SHOW|PODCAST/i.test(contentType));
  return { channelName: isName ? text(get(part, 'text')) : null, channelId: singleChannelId(part) };
}

export function mapLockup(node: JsonObject): FeedItem | null {
  const id = tileId(node) ?? deepTileId(node);
  if (!id) return null;

  const contentType = str(node['contentType']) ?? '';
  const metadata = get(node, 'metadata', 'lockupMetadataViewModel');
  const title = text(get(metadata, 'title'));

  // No lockupMetadataViewModel means an ad layout (feedAdMetadataViewModel) or a
  // shape we do not model. Either way there is no title to ship.
  if (!title) return null;

  // A backstop, and an English-only one. Measured 2026-10-06: a public playlist
  // read anonymously never contains its unavailable entries — YouTube leaves
  // them out and says so in an alert — so this has nothing to catch there. It
  // is for a view that does list them (the owner's), which has not been
  // captured; when one is, key this on whatever that tile carries instead.
  if (title === '[Deleted video]' || title === '[Private video]') {
    return null;
  }

  const thumbnailUrl = bestImageUrl(node['contentImage']);
  const badges = scanBadges(node['contentImage']);
  const rows = metadataRowTexts(get(metadata, 'metadata', 'contentMetadataViewModel'));
  const flatRows = rows.flat();

  // A `SHOW` is a `PL…` playlist (a channel's Shows, and its Playlists tab's later pages) and
  // an `ALBUM` an `OLAK…` one; a `SHOW` used to fall through to the video branch below and
  // ship a playlist id as a video (architecture.md F67).
  if (/PLAYLIST|PODCAST|ALBUM|SHOW/i.test(contentType)) {
    const subtitle = flatRows[0] ?? null;
    // The count is the thumbnail's badge ("134 videos"), and nowhere else. The
    // metadata rows hold the owner and the first two videos' titles, so the
    // first number in them is whatever those happen to contain — protocol.md §3.3.
    const videoCount = badges.labels.map(countFromText).find((n) => n !== null) ?? null;

    if (isMixId(id) || badges.labels.some((label) => /^mix$/i.test(label))) {
      return {
        kind: 'mix',
        id,
        title,
        subtitle,
        thumbnailUrl: thumbnailUrl ?? '',
        videoCount,
        ...mixStart(node, id),
      } satisfies MixItem;
    }

    return {
      kind: 'playlist',
      id,
      title,
      thumbnailUrl: thumbnailUrl ?? '',
      videoCount,
      ...lockupOwner(metadata, contentType),
    } satisfies PlaylistItem;
  }

  if (/CHANNEL/i.test(contentType)) {
    const ownerBadges = scanOwnerBadges(node);
    return {
      kind: 'channel',
      id,
      name: title,
      avatarUrl: bestImageUrl(node['contentImage']) ?? '',
      subscriberText: flatRows.find((row) => /subscriber/i.test(row)) ?? null,
      // No lockup channel exists anywhere in the corpus (every captured
      // channel tile is a classic `channelRenderer`), so there is no live
      // example to learn a description's location from. `null` is the
      // honest answer until one turns up, not a placeholder for a field
      // that is known to be somewhere else.
      descriptionSnippet: null,
      isVerified: ownerBadges.isVerified,
      isArtistChannel: ownerBadges.isArtistChannel,
    } satisfies ChannelItem;
  }

  // Everything else is a video: LOCKUP_CONTENT_TYPE_VIDEO, and anything new that
  // carries a title and an id. Shipping it as a video beats dropping it.
  //
  // **The detail scan is row-agnostic on purpose.** An ordinary feed/search
  // lockup splits its metadata over two rows — channel on row 0, view count
  // and date on row 1 — but the artist panel's shelf (Task 23) packs all
  // three into a *single* row, so a scan of `rows.slice(1)` finds nothing
  // there and silently drops both. That is not a different renderer; it is
  // the same `lockupViewModel` laid out differently, which is exactly the
  // case §"Renderer vocabulary" warns against keying on. Flattening first
  // yields the same three strings in the same order for the two-row layout,
  // so this is a generalisation rather than a behaviour change.
  //
  // The channel name stays row-0-scoped, because that is true of both
  // layouts and widening it would let a view count win the field on a tile
  // that happens to carry no channel at all.
  const channelRow = rows[0] ?? [];
  const detailRows = flatRows;
  const actions = scanTileActions(node);
  const ownerBadges = scanOwnerBadges(node);
  // One walk of the whole tile for the two flags that live outside the thumbnail.
  const wholeTile = scanBadges(node);

  return {
    kind: 'video',
    id,
    title,
    channelName: channelRow.find((part) => !isViewCountText(part) && !isPublishedText(part)) ?? '',
    channelId: channelIdFrom(metadata),
    channelAvatarUrl: bestImageUrl(get(metadata, 'image')),
    thumbnailUrl: thumbnailUrl ?? '',
    durationSeconds: badges.isLive ? null : badges.durationSeconds,
    isLive: badges.isLive || detailRows.some((row) => /watching now/i.test(row)),
    isStation: badges.isStation,
    viewCountText: lockupViewCountText(get(metadata, 'metadata', 'contentMetadataViewModel')),
    publishedText: detailRows.find(isPublishedText) ?? null,
    descriptionSnippet: null,
    badges: badges.labels,
    // `LOCKUP_CONTENT_TYPE_SHORT` (a channel Home's Collaborations row, F67) carries no SHORTS overlay.
    isShort: badges.isShort || /SHORT/i.test(contentType),
    isMusic: badges.hasMusicNote,
    // The thumbnail's badges are scanned above; the members marker is a
    // `badgeViewModel` in the metadata rows (F61), so the whole tile is searched
    // for it (`wholeTile`, above).
    isMembersOnly: badges.isMembersOnly || wholeTile.isMembersOnly,
    // Same sweep as above: the promoted marker is a `badgeViewModel` outside the thumbnail.
    isPromoted: badges.isPromoted || wholeTile.isPromoted,
    isVerified: ownerBadges.isVerified,
    isArtistChannel: ownerBadges.isArtistChannel,
    premiereAtMs: premiereStartMs(node),
    canWatchLater: actions.canWatchLater,
    canAddToQueue: actions.canAddToQueue,
  } satisfies VideoItem;
}

// ---------------------------------------------------------------------------
// Classic: videoRenderer and friends
// ---------------------------------------------------------------------------

export function mapClassicVideo(node: JsonObject): VideoItem | null {
  const id = tileId(node) ?? deepTileId(node);
  if (!id) return null;

  const title = text(node['title']) ?? text(node['headline']);
  if (!title) return null;

  if (node['isPlayable'] === false || title === '[Deleted video]' || title === '[Private video]') {
    return null;
  }

  const byline = node['longBylineText'] ?? node['ownerText'] ?? node['shortBylineText'];
  const badges = scanBadges(node);
  const actions = scanTileActions(node);
  const ownerBadges = scanOwnerBadges(node);

  const lengthSeconds =
    durationToSeconds(node['lengthText']) ??
    badges.durationSeconds ??
    (typeof node['lengthSeconds'] === 'string' ? Number(node['lengthSeconds']) : null);

  // An owned playlist's rows and Watch Later's carry neither field: both facts
  // are in `videoInfo`, and without it those tiles had no second line at all.
  const info = videoInfoTexts(node['videoInfo']);
  const viewCountText =
    text(node['viewCountText']) ?? text(node['shortViewCountText']) ?? info.viewCountText;

  // Classic tiles signal live three ways: a LIVE badge, a LIVE-styled time
  // overlay (both caught by scanBadges), or a "watching now" view count.
  const isLive = badges.isLive || (viewCountText !== null && /watching/i.test(viewCountText));

  return {
    kind: 'video',
    id,
    title,
    channelName: text(byline) ?? '',
    channelId: channelIdFrom(byline) ?? channelIdFrom(node['channelThumbnailSupportedRenderers']),
    channelAvatarUrl:
      bestImageUrl(node['channelThumbnailSupportedRenderers']) ?? bestImageUrl(node['avatar']),
    thumbnailUrl: bestImageUrl(node['thumbnail']) ?? '',
    durationSeconds: isLive ? null : (Number.isFinite(lengthSeconds) ? lengthSeconds : null),
    isLive,
    isStation: badges.isStation,
    viewCountText,
    publishedText: text(node['publishedTimeText']) ?? info.publishedText,
    descriptionSnippet:
      text(get(asArray(node['detailedMetadataSnippets'])[0], 'snippetText')) ??
      text(node['descriptionSnippet']) ??
      null,
    badges: badges.labels,
    isShort: badges.isShort,
    isMusic: badges.hasMusicNote,
    isMembersOnly: badges.isMembersOnly,
    isPromoted: badges.isPromoted,
    isVerified: ownerBadges.isVerified,
    isArtistChannel: ownerBadges.isArtistChannel,
    premiereAtMs: premiereStartMs(node),
    canWatchLater: actions.canWatchLater,
    canAddToQueue: actions.canAddToQueue,
  } satisfies VideoItem;
}

// ---------------------------------------------------------------------------
// Classic: playlistRenderer / radioRenderer / channelRenderer
// ---------------------------------------------------------------------------

export function mapClassicPlaylist(node: JsonObject): MixItem | PlaylistItem | null {
  const id =
    str(node['playlistId']) ?? str(node['playlist_id']) ?? (tileId(node) ?? deepTileId(node));
  if (!id) return null;

  const title = text(node['title']);
  if (!title) return null;

  const thumbnailUrl = bestImageUrl(node['thumbnail'] ?? node['thumbnails']) ?? '';
  const videoCount =
    countFromText(node['videoCountText']) ??
    countFromText(node['videoCountShortText']) ??
    countFromText(node['videoCount']);

  if (isMixId(id)) {
    return {
      kind: 'mix',
      id,
      title,
      subtitle: text(node['secondaryTitle']) ?? text(node['longBylineText']) ?? null,
      thumbnailUrl,
      videoCount,
      ...mixStart(node, id),
    } satisfies MixItem;
  }

  return {
    kind: 'playlist',
    id,
    title,
    thumbnailUrl,
    videoCount,
    channelName: text(node['longBylineText'] ?? node['shortBylineText'] ?? node['ownerText']),
    channelId: singleChannelId([node['longBylineText'], node['shortBylineText'], node['ownerText']]),
  } satisfies PlaylistItem;
}

/**
 * `gridShowRenderer`, a channel's Shows tab (F67): a `PL…` playlist reached through a
 * `VL…` browse, with its count on the thumbnail overlay. Shipped as a playlist.
 */
export function mapClassicShow(node: JsonObject): PlaylistItem | null {
  const browseId = str(get(node, 'navigationEndpoint', 'browseEndpoint', 'browseId'));
  const id = browseId !== null && browseId.startsWith('VL') ? browseId.slice(2) : null;
  const title = text(node['title']);
  if (!id || !title) return null;
  const thumbnail = get(node, 'thumbnailRenderer', 'showCustomThumbnailRenderer', 'thumbnail') ?? get(node, 'thumbnailRenderer');
  const overlayCount = asArray(node['thumbnailOverlays'])
    .map((overlay) => countFromText(get(overlay, 'thumbnailOverlayBottomPanelRenderer', 'text')))
    .find((n) => n !== null);
  return {
    kind: 'playlist',
    id,
    title,
    thumbnailUrl: bestImageUrl(thumbnail) ?? '',
    videoCount: overlayCount ?? null,
    channelName: text(node['shortBylineText']) ?? text(node['longBylineText']) ?? null,
    channelId: singleChannelId([node['longBylineText'], node['shortBylineText']]),
  };
}

export function mapClassicChannel(node: JsonObject): ChannelItem | null {
  const id = str(node['channelId']) ?? channelIdFrom(node);
  if (!id) return null;

  const name = text(node['title']) ?? text(node['displayName']);
  if (!name) return null;

  const ownerBadges = scanOwnerBadges(node);

  return {
    kind: 'channel',
    id,
    name,
    avatarUrl: bestImageUrl(node['thumbnail']) ?? '',
    subscriberText: subscriberishText(node),
    descriptionSnippet: text(node['descriptionSnippet']) ?? null,
    isVerified: ownerBadges.isVerified,
    isArtistChannel: ownerBadges.isArtistChannel,
  } satisfies ChannelItem;
}

/**
 * `channelRenderer`'s subscriber count, from whichever field actually holds it.
 *
 * `videoCountText`, despite the name, is where a search channel result puts
 * "21.2M subscribers" — measured 2026-08-27. `subscriberCountText` is *not* a
 * fallback for it; on that same node it held `"@mkbhd"`, the handle. Trusting
 * field-name order the way `mapClassicVideo`'s byline does would have shipped
 * a handle as a subscriber count, silently — nothing throws, the string is
 * just wrong. So this checks shape instead of name: a handle starts with `@`
 * and is skipped rather than trusted.
 */
function subscriberishText(node: JsonObject): string | null {
  for (const value of [node['videoCountText'], node['subscriberCountText']]) {
    const candidate = text(value);
    if (candidate && !candidate.startsWith('@')) return candidate;
  }
  return null;
}

// ---------------------------------------------------------------------------
// officialCardViewModel — the artist panel (Task 21 §3)
// ---------------------------------------------------------------------------

/**
 * `officialCardViewModel` → `ArtistPanel`. Live-confirmed the top item of a
 * search-results `itemSectionRenderer` for an artist-name query, and absent
 * for an ordinary creator query — its presence is itself the "is an official
 * artist channel" fact, so unlike every other mapper here this one has no
 * badge check of its own to gate on.
 *
 * `subscriptionEntities` resolves `isSubscribed`: this view-model does **not**
 * carry the current subscription state inline. `subscribeButtonContent` and
 * `unsubscribeButtonContent` both ship, each with its own hardcoded
 * `subscribeState.subscribed` (`false` and `true` respectively) describing
 * what clicking *that* variant would produce — not which variant is active.
 * The real answer is the response's `frameworkUpdates.entityBatchUpdate`
 * entity store, looked up by `stateEntityStoreKey`; `parseFeed` resolves that
 * map once per response and threads it down here.
 */
export function mapArtistPanel(
  node: JsonObject,
  subscriptionEntities: ReadonlyMap<string, boolean>,
): ArtistPanel | null {
  const header = get(node, 'header', 'pageHeaderViewModel');
  if (!isObject(header)) return null;

  const channelId = channelIdFrom(header);
  if (!channelId) return null;

  const name = text(get(header, 'title', 'dynamicTextViewModel', 'text'));
  if (!name) return null;

  const avatarUrl = bestImageUrl(get(header, 'image')) ?? '';
  const rows = metadataRowTexts(get(header, 'metadata', 'contentMetadataViewModel')).flat();
  const handle = rows.find((row) => row.startsWith('@')) ?? null;
  const subscriberText = rows.find((row) => /subscriber/i.test(row)) ?? null;
  const videoCountText = rows.find((row) => /video/i.test(row)) ?? null;
  const description = text(get(header, 'description', 'descriptionPreviewViewModel', 'description'));

  const subscribeVm = deepFind(header, (candidate) => typeof candidate['stateEntityStoreKey'] === 'string');
  const stateKey = subscribeVm ? str(subscribeVm['stateEntityStoreKey']) : null;
  const isSubscribed = stateKey !== null ? (subscriptionEntities.get(stateKey) ?? false) : false;

  // The panel's "Mix" action, found by its `RD…` playlist id rather than by
  // button title — `buttonViewModel.title` is the localised label ("Mix" is
  // English-only), and the id shape is the same structural check `isMixId`
  // uses everywhere else in this file.
  const mixHolder = deepFind(get(header, 'actions'), (candidate) => {
    const playlistId = candidate['playlistId'];
    return typeof playlistId === 'string' && isMixId(playlistId);
  });
  const mixPlaylistId = mixHolder ? str(mixHolder['playlistId']) : null;

  // The shelf hangs off the card, not the header — `contents[]`, holding a
  // single `horizontalShelfViewModel` whose `items[]` are ordinary lockups.
  // Found structurally (an object with an `items` array) rather than by
  // index or key name, for the usual reason: the surrounding shape is
  // YouTube's to change, and one renamed wrapper should cost the shelf, not
  // the whole panel.
  const shelf = deepFind(node['contents'], (candidate) => Array.isArray(candidate['items']));
  const shelfItems: FeedItem[] = [];
  for (const entry of asArray(shelf?.['items'])) {
    if (!isObject(entry)) continue;
    // Dispatch per tile through the shared vocabulary, never assuming the
    // shelf is all one generation — the same rule the rest of the parser
    // follows. An unrecognised tile is skipped, not thrown on (invariant 4).
    for (const [key, payload] of Object.entries(entry)) {
      if (!isRendererKey(key) || !isObject(payload)) continue;
      const mapped = mapItem(normaliseRendererName(key), payload);
      if (!mapped) continue;

      // **The shelf's tiles carry no avatar of their own** — measured: the
      // lockup here has no `image`, and the whole subtree contains no avatar
      // host at all, so `channelAvatarUrl` maps to null and every tile draws
      // the placeholder person glyph. The panel's own avatar is the missing
      // value: these are the artist's uploads, on the artist's panel. Filled
      // only when the tile's channel *is* this panel's, so a guest upload or
      // a tile whose channel could not be extracted keeps its honest null
      // rather than being stamped with the wrong face.
      if (mapped.kind === 'video' && mapped.channelAvatarUrl === null && mapped.channelId === channelId && avatarUrl !== '') {
        mapped.channelAvatarUrl = avatarUrl;
      }
      shelfItems.push(mapped);
    }
  }

  return {
    channelId,
    name,
    handle,
    avatarUrl,
    subscriberText,
    videoCountText,
    description,
    isSubscribed,
    mixPlaylistId,
    backdropUrl: bestImageUrl(get(header, 'background', 'cinematicContainerViewModel', 'backgroundImageConfig')),
    backgroundColor: themedColor(node['backgroundColor']),
    baseBackgroundColor: themedColor(node['baseBackgroundColor']),
    shelfItems,
  } satisfies ArtistPanel;
}

/**
 * `{ lightTheme, darkTheme }` → [ThemedColor]. Both halves must be numbers:
 * a partial pair is not a colour anyone can paint with, and shipping half of
 * one would leave the client silently picking a default for the other theme.
 */
function themedColor(value: Json): ThemedColor | null {
  if (!isObject(value)) return null;
  const light = value['lightTheme'];
  const dark = value['darkTheme'];
  if (typeof light !== 'number' || typeof dark !== 'number') return null;
  return { light, dark };
}

// ---------------------------------------------------------------------------
// Dispatch
// ---------------------------------------------------------------------------

/**
 * Map one recognised item renderer. `renderer` is the normalised vocabulary name
 * (`lockup`, `gridvideo`, …) and `node` its payload.
 */
export function mapItem(renderer: string, node: Json): FeedItem | null {
  if (!isObject(node)) return null;

  switch (renderer) {
    case 'lockup':
      return mapLockup(node);

    case 'video':
    case 'gridvideo':
    case 'compactvideo':
    case 'playlistvideo':
    case 'videowithcontext':
    case 'playlistpanelvideo':
    case 'endscreenvideo':
      return mapClassicVideo(node);

    case 'playlist':
    case 'gridplaylist':
    case 'compactplaylist':
    case 'endscreenplaylist':
    case 'radio':
    case 'gridradio':
    case 'compactradio':
      return mapClassicPlaylist(node);

    case 'channel':
    case 'gridchannel':
    case 'compactchannel':
      return mapClassicChannel(node);

    case 'gridshow':
      return mapClassicShow(node);

    default:
      return null;
  }
}

// ---------------------------------------------------------------------------
// Chips
// ---------------------------------------------------------------------------

/**
 * Chips carry their replay handle two different ways, and `scope` is what tells
 * the caller which it is:
 *
 *   feed  (chipCloudChipRenderer) → a continuation token, replayed via /browse
 *                                   with `continuation`
 *   shelf (chipViewModel)         → `browseEndpoint.params`, replayed via
 *                                   /browse with `browseId` + `params`
 *
 * Both are opaque strings Flutter hands straight back, so they share one field
 * rather than widening the DTO with a second one.
 *
 * The selected chip ("All") on the home feed carries neither — it *is* the
 * default feed. An empty token means "no filter", not "extraction failed".
 */
export function mapChip(
  node: JsonObject,
  scope: 'feed' | 'shelf',
): { label: string; token: string; selected: boolean; scope: 'feed' | 'shelf' } | null {
  const label = text(node['text']) ?? text(node['label']) ?? text(node['chipText']);
  if (!label) return null;

  const tokenHolder = deepFind(node, (candidate) => typeof candidate['token'] === 'string');
  const paramsHolder = deepFind(
    node,
    (candidate) => typeof get(candidate, 'browseEndpoint', 'params') === 'string',
  );

  const token =
    (tokenHolder ? str(tokenHolder['token']) : null) ??
    (paramsHolder ? str(get(paramsHolder, 'browseEndpoint', 'params')) : null) ??
    '';

  const selected =
    node['selected'] === true ||
    node['isSelected'] === true ||
    node['is_selected'] === true ||
    str(node['style']) === 'STYLE_SELECTED' ||
    asArray(get(node, 'style')).some((entry) => str(entry) === 'STYLE_SELECTED');

  return { label, token, selected, scope };
}
