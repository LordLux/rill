/**
 * Home shelves (`todo.md` 111): what a titled row is, what is in it, and which
 * category it belongs to.
 *
 * `parseFeed` flattened every shelf into the grid until now, which hid the members
 * shelf and let one channel crowd the page (`architecture.md` F61). With shelves
 * asked for, a shelf container collects its own tiles instead, and this file turns
 * what it collected into a {@link Shelf}.
 *
 * **The category is structure, never the title.** The title is localised — the
 * same trap as the members label — so it is only ever carried through for display.
 * What decides is what the tiles *are*: all Shorts, all posts, all members-only.
 * Anything else, including a shelf of mixed tiles, is `other`, deliberately: a
 * shelf with no rule yet is shown or hidden by the user's "other" setting rather
 * than guessed into a category.
 */

import { logger } from '../log.ts';
import type { PostImage, PostItem, Shelf, ShelfCategory, ShelfItem, ShelfLink, VideoItem } from '../types.ts';
import { mapClassicVideo } from './items.ts';
import { textWithWholeLinks } from './links.ts';
import { bestImageUrl, channelIdFrom, text } from './text.ts';
import { asArray, get, isObject, str, type Json, type JsonObject } from './tree.ts';

const log = logger('shelves');

/** Container renderers (normalised) that are a titled row rather than the grid. */
export const SHELF_RENDERERS: ReadonlySet<string> = new Set(['richshelf', 'brandvideoshelf', 'shelf']);

/**
 * A shelf's header text: its own `title`/`headline`, else the headline of the
 * `sectionHeaderViewModel` a `brandVideoShelfRenderer` carries. Null when it has
 * neither — never a guess from the tiles.
 */
export function shelfTitle(payload: Json): string | null {
  if (!isObject(payload)) return null;
  const direct = text(payload['title']) ?? text(payload['headline']);
  if (direct) return direct;
  for (const key of ['header', 'headerViewModel']) {
    const header = payload[key];
    if (!isObject(header)) continue;
    const inner = header['sectionHeaderViewModel'] ?? header['shelfHeaderRenderer'] ?? header;
    const found = text(get(inner, 'headline')) ?? text(get(inner, 'title'));
    if (found) return found;
  }
  return null;
}

/**
 * `shortsLockupViewModel` → a `VideoItem` with `isShort: true`, so the app's own
 * Short tile and the "open as a video" path already apply. YouTube ships no channel,
 * duration, or badges on `shortsLockupViewModel` — `channelName` is `''` and `channelId`
 * is `null`. Adding to the local queue and Watch Later only need `videoId`, so both
 * actions stay enabled.
 *
 * The id comes from the tile's own `reelWatchEndpoint`, never from `entityId`
 * (a store key whose spelling is not a contract).
 */
export function mapShortsLockup(node: Json): VideoItem | null {
  if (!isObject(node)) return null;
  const id = str(get(node, 'onTap', 'innertubeCommand', 'reelWatchEndpoint', 'videoId'));
  if (!id) return null;
  const title = text(get(node, 'overlayMetadata', 'primaryText')) ?? text(node['accessibilityText']);
  if (!title) return null;
  return {
    kind: 'video',
    id,
    title,
    channelName: '',
    channelId: null,
    channelAvatarUrl: null,
    thumbnailUrl: bestImageUrl(get(node, 'thumbnailViewModel')) ?? bestImageUrl(get(node, 'onTap')) ?? '',
    durationSeconds: null,
    isLive: false,
    isStation: false,
    viewCountText: text(get(node, 'overlayMetadata', 'secondaryText')),
    publishedText: null,
    descriptionSnippet: null,
    badges: [],
    isShort: true,
    isMusic: false,
    isMembersOnly: false,
    isPromoted: false,
    isVerified: false,
    isArtistChannel: false,
    premiereAtMs: null,
    canWatchLater: true,
    canAddToQueue: true,
  };
}

/**
 * The size asked of Google's image host for a post's picture, whole.
 *
 * Measured 2026-12-01 on one post from the home feed's posts shelf: the renderer's widest
 * thumbnail was `=s288-c-fcrop64=…`, a 288x288 square cropped to the subject, while the
 * same path with `=s2048-rw-nd-v1` answered the whole picture, 896x1200 and uncropped, as a
 * 50 KB WebP (a bare `=s0` or `=s2048` answered the same picture as a 1 MB PNG). `s` caps the
 * longer side, so a picture smaller than 2048 comes back at its own size. Sized here rather
 * than in the client because the client constructs no URLs (`protocol.md` §3.7), as
 * `parser/music.ts` does for covers. One post measured, so anything that is not this host
 * and shape is not rewritten: the field is null and the client shows `imageUrl`.
 */
const FULL_IMAGE_SIZE = 's2048-rw-nd-v1';
const GOOGLE_IMAGE = /^(https:\/\/(?:yt3\.ggpht\.com|[a-z0-9-]+\.googleusercontent\.com)\/[^=?#\s]+)(?:=[^?#\s]*)?$/;

export function fullImageUrl(url: string | null): string | null {
  if (url === null) return null;
  const match = GOOGLE_IMAGE.exec(url);
  return match ? `${match[1]}=${FULL_IMAGE_SIZE}` : null;
}

function postImage(imageRenderer: Json): PostImage | null {
  const url = bestImageUrl(get(imageRenderer, 'image'));
  return url === null ? null : { imageUrl: url, imageFullUrl: fullImageUrl(url) };
}

/**
 * What a post's `backstageAttachment` holds, or `'unshown'` for one this app cannot show
 * (a poll, or any kind not named here). Measured 2026-12-20 over 50 channel posts: one
 * image, several images, a video, a poll, or nothing (`protocol.md` §3.2).
 */
function postAttachment(node: JsonObject): { images: PostImage[]; video: VideoItem | null } | 'unshown' {
  const attachment = node['backstageAttachment'];
  if (attachment === undefined || attachment === null) return { images: [], video: null };
  if (!isObject(attachment)) return 'unshown';
  const single = attachment['backstageImageRenderer'];
  if (single !== undefined) {
    const image = postImage(single);
    return { images: image ? [image] : [], video: null };
  }
  const multi = attachment['postMultiImageRenderer'];
  if (multi !== undefined) {
    const images = asArray(get(multi, 'images'))
      .map((entry) => postImage(get(entry, 'backstageImageRenderer')))
      .filter((image): image is PostImage => image !== null);
    return { images, video: null };
  }
  const video = attachment['videoRenderer'];
  if (isObject(video)) {
    const item = mapClassicVideo(video);
    // A video that will not map (deleted, private) leaves the post as text.
    return { images: [], video: item };
  }
  return 'unshown';
}

/**
 * A post's renderer → a {@link PostItem}: `postRenderer` in a home shelf, `backstagePostRenderer`
 * on a channel's Posts tab (the same fields). Null when it carries no post id, or when its
 * attachment is one this app does not show (a poll): such a post is dropped and logged, never
 * shown with a hole where the poll was.
 */
export function mapPost(node: Json, context = 'post'): PostItem | null {
  if (!isObject(node)) return null;
  const id = str(node['postId']);
  if (!id) return null;
  const attachment = postAttachment(node);
  if (attachment === 'unshown') {
    const kind = isObject(node['backstageAttachment']) ? Object.keys(node['backstageAttachment'])[0] : typeof node['backstageAttachment'];
    log.info(`post with a ${kind ?? 'empty'} attachment dropped in ${context}`);
    return null;
  }
  const author = node['authorText'];
  // The link on the timestamp is the post's own permalink; a relative path is the
  // only shape seen, so anything else is not carried rather than guessed at.
  const path = str(get(node, 'publishedTimeText', 'runs', '0', 'navigationEndpoint', 'commandMetadata', 'webCommandMetadata', 'url'));
  return {
    kind: 'post',
    id,
    authorName: text(author) ?? '',
    authorChannelId: channelIdFrom(author) ?? str(get(node, 'authorEndpoint', 'browseEndpoint', 'browseId')),
    authorAvatarUrl: bestImageUrl(node['authorThumbnail']),
    text: textWithWholeLinks(node['contentText']),
    images: attachment.images,
    video: attachment.video,
    publishedText: text(node['publishedTimeText']),
    likeCountText: text(node['voteCount']),
    postUrl: path !== null && path.startsWith('/') ? `https://www.youtube.com${path}` : null,
  };
}

/** What a shelf's tiles say it is. Pure structure; see the file comment. */
export function categorise(items: readonly ShelfItem[]): ShelfCategory {
  if (items.length === 0) return 'other';
  if (items.every((item) => item.kind === 'post')) return 'posts';
  if (items.every((item) => item.kind === 'video' && item.isShort)) return 'shorts';
  if (items.every((item) => item.kind === 'video' && item.isMembersOnly)) return 'members';
  return 'other';
}

/** A finished shelf, or null for one with nothing mappable in it (a row of nothing is not shown). */
export function buildShelf(
  title: string | null,
  index: number,
  items: ShelfItem[],
  link: ShelfLink | null = null,
): Shelf | null {
  if (items.length === 0) return null;
  return { category: categorise(items), title, index, items, link };
}
