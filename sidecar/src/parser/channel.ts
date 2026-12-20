/**
 * Channel pages — Task 42 §2, `protocol.md` §3.3b, `architecture.md` F67.
 *
 * One `/browse {browseId: UC…}` answers the header, the tab list and the default tab's
 * content; every other tab is the same browse with that tab's `params`. This file turns
 * those responses into flat DTOs (invariant 6) and never throws on a renderer it does not
 * know (invariant 4): a row that will not map is dropped, the page still ships.
 *
 * **Tabs are named by their params, never their titles.** A tab's `params` is a protobuf
 * whose first field is the tab's path (`featured`, `streams`), read by
 * {@link tabSlugFromParams}; the title is localised and only carried for display.
 *
 * **The tiles of a channel's own tabs name no channel** (30 of 30 a page, F67), so the
 * page's header fills a null `channelId`, an empty `channelName` and a null avatar. A
 * continuation page has no header: there only the id is filled, from the request.
 */

import { RpcError } from '../errors.ts';
import { logger } from '../log.ts';
import type {
  ChannelAbout,
  ChannelChip,
  ChannelHeader,
  ChannelLink,
  ChannelPage,
  ChannelTab,
  ChannelTabKind,
  ChannelTabResult,
  FeedItem,
  ShelfItem,
  ShelfLink,
} from '../types.ts';
import { parseFeed, subscriptionEntitiesFrom } from './feed.ts';
import { mapPost } from './shelves.ts';
import { bestImageUrl, text } from './text.ts';
import { asArray, deepFind, get, isObject, str, type Json, type JsonObject } from './tree.ts';

const log = logger('channel');

/** A tab's path → what it is. `community` is the Posts tab's older path. */
const TAB_KINDS: Readonly<Record<string, ChannelTabKind>> = {
  featured: 'home',
  videos: 'videos',
  streams: 'live',
  playlists: 'playlists',
  releases: 'releases',
  podcasts: 'podcasts',
  shows: 'shows',
  posts: 'posts',
  community: 'posts',
};

/** Left out without a word: out of scope, always (Task 42). */
const SILENTLY_DROPPED = new Set(['shorts']);

/** The tabs whose tiles are the channel's own uploads, and so name no channel (F67). */
const OWN_UPLOAD_TABS = new Set<ChannelTabKind>(['videos', 'live']);

/** A chip token that stands for a tab's params rather than a continuation; opaque to the client. */
const PARAMS_TOKEN = 'p:';

/**
 * A tab's slug from its `params`, without trusting the localised title: the params are a
 * base64 protobuf whose first field (tag `0x12`) is the tab's path segment (`videos`,
 * `streams`, `playlists`). Null when it does not decode that way.
 */
export function tabSlugFromParams(params: string): string | null {
  try {
    const bytes = Buffer.from(decodeURIComponent(params).replace(/-/g, '+').replace(/_/g, '/'), 'base64');
    if (bytes[0] !== 0x12) return null;
    const length = bytes[1] ?? 0;
    const slug = bytes.subarray(2, 2 + length).toString('latin1');
    return /^[a-z]{2,20}$/.test(slug) ? slug : null;
  } catch {
    return null;
  }
}

/** A chip token for a params reload (`channel.tab` decodes it). */
export function paramsToken(params: string): string {
  return `${PARAMS_TOKEN}${params}`;
}

/** The params a chip token stands for, or null when it is a continuation. */
export function paramsFromToken(token: string): string | null {
  return token.startsWith(PARAMS_TOKEN) ? token.slice(PARAMS_TOKEN.length) : null;
}

// ---------------------------------------------------------------------------
// Not found
// ---------------------------------------------------------------------------

/**
 * A channel that does not exist answers 200 with an `ERROR` alert and no `contents`
 * (F67). Throws `NOT_FOUND` with YouTube's own sentence for that shape; anything else
 * without tabs is a page this parser cannot read, and is an upstream failure, not a
 * missing channel.
 */
function assertChannelExists(raw: Json): void {
  if (isObject(get(raw, 'contents', 'twoColumnBrowseResultsRenderer'))) return;
  for (const alert of asArray(get(raw, 'alerts'))) {
    const renderer = get(alert, 'alertRenderer') ?? get(alert, 'alertWithButtonRenderer');
    if (str(get(renderer, 'type')) === 'ERROR') {
      throw new RpcError('NOT_FOUND', text(get(renderer, 'text')) ?? 'This channel does not exist.');
    }
  }
  throw new RpcError('UPSTREAM_ERROR', 'the channel page had no tabs');
}

// ---------------------------------------------------------------------------
// Header
// ---------------------------------------------------------------------------

/** Every `imageName`/`icon` string under `node`. */
function iconNames(node: Json): string[] {
  const names: string[] = [];
  (function walk(value: Json): void {
    if (Array.isArray(value)) return value.forEach(walk);
    if (!isObject(value)) return;
    for (const [key, child] of Object.entries(value)) {
      if ((key === 'imageName' || key === 'icon' || key === 'iconName') && typeof child === 'string') names.push(child);
      else walk(child);
    }
  })(node);
  return names;
}

function countRole(icons: readonly string[]): 'subscribers' | 'videos' | null {
  if (icons.some((name) => /PERSON/.test(name))) return 'subscribers';
  if (icons.some((name) => /VIDEO/.test(name))) return 'videos';
  return null;
}

/**
 * The counts part: `17M8K` with a person icon in front and a video icon at index 3. Each
 * number is named by the icon before it, never by its position, because a channel can put
 * its pronouns in the same row (F67).
 */
function headerCounts(parts: readonly JsonObject[]): {
  subscribers: string | null;
  videos: string | null;
  label: string | null;
} {
  for (const part of parts) {
    const content = str(get(part, 'text', 'content'));
    if (!content) continue;
    const runs = asArray(get(part, 'text', 'attachmentRuns'))
      .filter(isObject)
      .map((run) => ({ start: Number(run['startIndex'] ?? 0), length: Number(run['length'] ?? 0), icons: iconNames(run['element']) }))
      .sort((a, b) => a.start - b.start);
    const lead = countRole(iconNames(part['leadingIcon']));
    if (lead === null && !runs.some((run) => countRole(run.icons) !== null)) continue;

    const found: { subscribers: string | null; videos: string | null } = { subscribers: null, videos: null };
    const segments: { role: 'subscribers' | 'videos' | null; from: number; to: number }[] = [];
    segments.push({ role: lead, from: 0, to: runs[0]?.start ?? content.length });
    runs.forEach((run, i) => {
      segments.push({ role: countRole(run.icons), from: run.start + run.length, to: runs[i + 1]?.start ?? content.length });
    });
    for (const segment of segments) {
      const value = str(content.slice(segment.from, segment.to));
      if (segment.role && value) found[segment.role] ??= value;
    }
    return { ...found, label: str(part['accessibilityLabel']) };
  }
  return { subscribers: null, videos: null, label: null };
}

/** Whether the header offers a subscribe button at all, and whether it is on. */
function subscribeState(header: JsonObject, raw: Json): { canSubscribe: boolean; isSubscribed: boolean } {
  const actions = get(header, 'actions');
  // Signed in, the view model that the artist panel uses; its state is an entity (feed.ts).
  const viewModel = deepFind(actions, (node) => isObject(node['subscribeButtonViewModel']));
  if (viewModel) {
    const key = str(get(viewModel, 'subscribeButtonViewModel', 'stateEntityStoreKey'));
    const subscribed = key !== null ? subscriptionEntitiesFrom(raw).get(key) : undefined;
    return { canSubscribe: true, isSubscribed: subscribed === true };
  }
  if (deepFind(actions, (node) => isObject(node['subscribeButtonRenderer']))) {
    const classic = deepFind(actions, (node) => isObject(node['subscribeButtonRenderer']));
    return { canSubscribe: true, isSubscribed: get(classic, 'subscribeButtonRenderer', 'subscribed') === true };
  }
  // Anonymous, a button opening a sign-in prompt; the Join button is a sponsorships flow.
  const signIn = deepFind(actions, (node) => isObject(node['signInEndpoint']));
  return { canSubscribe: signIn !== null, isSubscribed: false };
}

function parseHeader(raw: Json, requestedId: string | null): ChannelHeader | null {
  const header = get(raw, 'header', 'pageHeaderRenderer', 'content', 'pageHeaderViewModel');
  if (!isObject(header)) return null;
  const metadata = get(raw, 'metadata', 'channelMetadataRenderer');
  const channelId = str(get(metadata, 'externalId')) ?? requestedId;
  const name =
    text(get(header, 'title', 'dynamicTextViewModel', 'text')) ??
    str(get(raw, 'header', 'pageHeaderRenderer', 'pageTitle')) ??
    str(get(metadata, 'title'));
  if (!channelId || !name) return null;

  const marks = iconNames(get(header, 'title'));
  const parts = asArray(get(header, 'metadata', 'contentMetadataViewModel', 'metadataRows'))
    .flatMap((row) => asArray(get(row, 'metadataParts')))
    .filter(isObject);
  const handle = parts.map((part) => str(get(part, 'text', 'content'))).find((value) => value?.startsWith('@')) ?? null;
  const counts = headerCounts(parts);
  const attribution = get(header, 'attribution', 'attributionViewModel');

  return {
    channelId,
    name,
    handle,
    avatarUrl: bestImageUrl(get(header, 'image', 'decoratedAvatarViewModel', 'avatar', 'avatarViewModel', 'image')),
    bannerUrl: bestImageUrl(get(header, 'banner', 'imageBannerViewModel', 'image')),
    isVerified: marks.includes('CHECK_CIRCLE_FILLED'),
    isArtistChannel: marks.includes('AUDIO_BADGE'),
    subscriberCountText: counts.subscribers,
    videoCountText: counts.videos,
    countsLabel: counts.label,
    descriptionSnippet: text(get(header, 'description', 'descriptionPreviewViewModel', 'description')),
    firstLinkText: text(get(attribution, 'text')),
    moreLinksText: text(get(attribution, 'suffix')),
    ...subscribeState(header, raw),
  };
}

/** The continuation behind the description's "…more": the About panel. */
function aboutToken(raw: Json): string | null {
  const description = get(raw, 'header', 'pageHeaderRenderer', 'content', 'pageHeaderViewModel', 'description');
  const command = deepFind(description, (node) => isObject(node['continuationCommand']));
  return str(get(command, 'continuationCommand', 'token'));
}

// ---------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------

/** The tab content the response holds: the selected tab's, or null. */
function selectedTabContent(raw: Json): Json {
  for (const tab of asArray(get(raw, 'contents', 'twoColumnBrowseResultsRenderer', 'tabs'))) {
    const renderer = get(tab, 'tabRenderer') ?? get(tab, 'expandableTabRenderer');
    if (get(renderer, 'selected') === true) return get(renderer, 'content') ?? null;
  }
  return null;
}

/**
 * Sort and filter chips: a grid's chip bar, or a sort sub-menu. On a plain bar the chips
 * are Latest/Popular/Oldest; where the bar's first chip opens a sheet, the sheet's entries
 * are the sorts and the plain chips beside it are filters (Members only / Public, F67).
 */
function parseChips(node: Json): ChannelChip[] {
  const chips: ChannelChip[] = [];
  const bar = asArray(get(deepFind(node, (n) => isObject(n['chipBarViewModel'])), 'chipBarViewModel', 'chips'))
    .map((chip) => get(chip, 'chipViewModel'))
    .filter(isObject);
  const hasSheet = bar.some((vm) => isObject(get(vm, 'tapCommand', 'innertubeCommand', 'showSheetCommand')));
  for (const vm of bar) {
    const command = get(vm, 'tapCommand', 'innertubeCommand');
    const sheet = get(command, 'showSheetCommand');
    if (isObject(sheet)) {
      for (const entry of asArray(get(deepFind(sheet, (n) => isObject(n['listViewModel'])), 'listViewModel', 'listItems'))) {
        const item = get(entry, 'listItemViewModel');
        const label = text(get(item, 'title'));
        const token = str(get(deepFind(item, (n) => isObject(n['continuationCommand'])), 'continuationCommand', 'token'));
        if (label && token) chips.push({ label, token, selected: get(item, 'isSelected') === true, role: 'sort' });
      }
      continue;
    }
    const label = text(vm['text']);
    const token = str(get(command, 'continuationCommand', 'token'));
    if (label && token) chips.push({ label, token, selected: vm['selected'] === true, role: hasSheet ? 'filter' : 'sort' });
  }

  const sortMenu = get(deepFind(node, (n) => isObject(n['sortFilterSubMenuRenderer'])), 'sortFilterSubMenuRenderer');
  for (const item of asArray(get(sortMenu, 'subMenuItems'))) {
    const label = text(get(item, 'title'));
    const params = str(get(item, 'navigationEndpoint', 'browseEndpoint', 'params'));
    if (label && params) chips.push({ label, token: paramsToken(params), selected: get(item, 'selected') === true, role: 'sort' });
  }
  return chips;
}

/** Every post on a Posts page (`backstagePostThreadRenderer > backstagePostRenderer`). */
function parsePosts(node: Json, context: string): ShelfItem[] {
  const posts: ShelfItem[] = [];
  (function walk(value: Json): void {
    if (Array.isArray(value)) return value.forEach(walk);
    if (!isObject(value)) return;
    const thread = value['backstagePostThreadRenderer'];
    if (isObject(thread)) {
      const post = get(thread, 'post');
      const body = get(post, 'backstagePostRenderer') ?? get(post, 'postRenderer');
      const mapped = body !== null ? mapPost(body, context) : null;
      if (mapped) posts.push(mapped);
      else if (body === null) log.info(`${context}: a post of kind ${isObject(post) ? Object.keys(post)[0] : 'none'} dropped`);
      return;
    }
    for (const child of Object.values(value)) walk(child);
  })(node);
  return posts;
}

/** The last continuation on a page of posts. */
function postsContinuation(node: Json): string | null {
  let token: string | null = null;
  (function walk(value: Json): void {
    if (Array.isArray(value)) return value.forEach(walk);
    if (!isObject(value)) return;
    const marker = value['continuationItemRenderer'];
    if (isObject(marker)) {
      token = str(get(marker, 'continuationEndpoint', 'continuationCommand', 'token')) ?? token;
      return;
    }
    if (isObject(value['backstagePostThreadRenderer'])) return;
    for (const child of Object.values(value)) walk(child);
  })(node);
  return token;
}

interface Owner {
  channelId: string;
  name: string | null;
  avatarUrl: string | null;
}

/** Fill what a channel's own tile leaves out (F67). A tile naming a channel keeps it. */
export function fillOwner(items: readonly ShelfItem[], owner: Owner): ShelfItem[] {
  return items.map((item) => {
    if (item.kind !== 'video' || item.channelId !== null) return item;
    return {
      ...item,
      channelId: owner.channelId,
      channelName: item.channelName === '' && owner.name !== null ? owner.name : item.channelName,
      channelAvatarUrl: item.channelAvatarUrl ?? owner.avatarUrl,
    };
  });
}

/** A Home row's "view all": a playlist, or another tab of this channel. */
function shelfLinkFor(channelId: string): (payload: Json) => ShelfLink | null {
  return (payload) => {
    const browse = get(payload, 'endpoint', 'browseEndpoint');
    const browseId = str(get(browse, 'browseId'));
    if (!browseId) return null;
    if (browseId.startsWith('VL')) return { playlistId: browseId.slice(2), tabParams: null };
    const params = str(get(browse, 'params'));
    if (browseId === channelId && params) return { playlistId: null, tabParams: params };
    return null;
  };
}

/** One tab's content (from a full page) or a continuation page, as a {@link ChannelTabResult}. */
export function parseChannelTab(
  raw: Json,
  options: { channelId: string; continuation: boolean; requestedKind?: ChannelTabKind | null },
): ChannelTabResult {
  const { channelId } = options;
  const header = options.continuation ? null : parseHeader(raw, channelId);
  const owner: Owner = { channelId, name: header?.name ?? null, avatarUrl: header?.avatarUrl ?? null };
  const content = options.continuation ? raw : selectedTabContent(raw);
  const kind = options.continuation ? null : (options.requestedKind ?? selectedKind(raw));
  const context = `channel:${kind ?? 'continuation'}`;

  const posts = parsePosts(content, context);
  if (kind === 'posts' || (kind === null && posts.length > 0)) {
    return { kind, items: posts, shelves: [], chips: [], continuation: postsContinuation(content) };
  }

  const feed = parseFeed(content, context, undefined, { shelves: kind === 'home', shelfLink: shelfLinkFor(channelId) });
  // Videos and Live are the channel's own uploads; on a continuation page the kind is not
  // known, and a tile naming no channel on a channel's page is still the channel's (F67).
  const fill = kind === null || OWN_UPLOAD_TABS.has(kind);
  return {
    kind,
    items: fill ? fillOwner(feed.items, owner) : feed.items,
    shelves: feed.shelves ?? [],
    chips: parseChips(content),
    continuation: feed.continuation,
  };
}

function selectedKind(raw: Json): ChannelTabKind | null {
  for (const tab of asArray(get(raw, 'contents', 'twoColumnBrowseResultsRenderer', 'tabs'))) {
    const renderer = get(tab, 'tabRenderer');
    if (get(renderer, 'selected') !== true) continue;
    const params = str(get(renderer, 'endpoint', 'browseEndpoint', 'params'));
    const slug = params ? tabSlugFromParams(params) : null;
    return slug ? (TAB_KINDS[slug] ?? null) : null;
  }
  return null;
}

/** `channel.get`: the first `/browse` of a channel. */
export function parseChannelPage(raw: Json, requestedId: string | null): ChannelPage {
  assertChannelExists(raw);
  const header = parseHeader(raw, requestedId);
  if (!header) throw new RpcError('UPSTREAM_ERROR', 'the channel page had no header this parser can read');

  const tabs: ChannelTab[] = [];
  const droppedTabs: string[] = [];
  let searchParams: string | null = null;
  for (const tab of asArray(get(raw, 'contents', 'twoColumnBrowseResultsRenderer', 'tabs'))) {
    const search = get(tab, 'expandableTabRenderer');
    if (search !== null) {
      searchParams ??= str(get(search, 'endpoint', 'browseEndpoint', 'params'));
      continue;
    }
    const renderer = get(tab, 'tabRenderer');
    const params = str(get(renderer, 'endpoint', 'browseEndpoint', 'params'));
    const title = text(get(renderer, 'title')) ?? '';
    const slug = params ? tabSlugFromParams(params) : null;
    const kind = slug ? TAB_KINDS[slug] : undefined;
    if (params && kind) {
      tabs.push({ kind, title, params });
    } else if (!slug || !SILENTLY_DROPPED.has(slug)) {
      droppedTabs.push(title);
      log.info(`channel tab "${slug ?? 'unknown'}" not shown`);
    }
  }

  const firstKind = selectedKind(raw);
  return {
    header,
    tabs,
    droppedTabs,
    searchParams,
    aboutToken: aboutToken(raw),
    firstTab: firstKind ? parseChannelTab(raw, { channelId: header.channelId, continuation: false, requestedKind: firstKind }) : null,
  };
}

// ---------------------------------------------------------------------------
// About, search
// ---------------------------------------------------------------------------

/** YouTube's `/redirect?…&q=<target>` → the target; an ordinary absolute link → itself. */
export function unwrapRedirect(url: string): string | null {
  // Absolute, or a path on youtube.com; anything else is not a link and is left out.
  if (!/^https?:\/\//i.test(url) && !url.startsWith('/')) return null;
  let parsed: URL;
  try {
    parsed = new URL(url, 'https://www.youtube.com');
  } catch {
    return null;
  }
  if (/(^|\.)youtube\.com$/.test(parsed.hostname) && parsed.pathname === '/redirect') {
    const target = parsed.searchParams.get('q');
    return target !== null && /^https?:\/\//i.test(target) ? target : target !== null ? `https://${target}` : null;
  }
  return /^https?:$/.test(parsed.protocol) ? parsed.toString() : null;
}

/** `channel.about`: the `aboutChannelViewModel` behind the header's "…more". */
export function parseChannelAbout(raw: Json): ChannelAbout {
  const about = get(deepFind(raw, (node) => isObject(node['aboutChannelViewModel'])), 'aboutChannelViewModel');
  if (!isObject(about)) throw new RpcError('UPSTREAM_ERROR', 'the About panel had nothing in it');
  const links: ChannelLink[] = [];
  for (const entry of asArray(about['links'])) {
    const link = get(entry, 'channelExternalLinkViewModel');
    const title = text(get(link, 'title'));
    const raw = str(get(deepFind(get(link, 'link'), (node) => isObject(node['urlEndpoint'])), 'urlEndpoint', 'url'));
    const url = raw !== null ? unwrapRedirect(raw) : null;
    if (title && url) links.push({ title, url });
  }
  return {
    description: str(about['description']),
    artistBio: text(about['artistBio']),
    links,
    subscriberCountText: text(about['subscriberCountText']),
    videoCountText: text(about['videoCountText']),
    viewCountText: text(about['viewCountText']),
    joinedText: text(about['joinedDateText']),
    country: text(about['country']),
    canonicalUrl: text(about['displayCanonicalChannelUrl']),
  };
}

/** `channel.search`: a first page (inside the expanded search tab) or a continuation. */
export function parseChannelSearch(
  raw: Json,
  options: { channelId: string; continuation: boolean },
): { items: FeedItem[]; continuation: string | null } {
  const header = options.continuation ? null : parseHeader(raw, options.channelId);
  const content = options.continuation ? raw : selectedTabContent(raw);
  const feed = parseFeed(content, 'channel:search');
  const owner: Owner = { channelId: options.channelId, name: header?.name ?? null, avatarUrl: header?.avatarUrl ?? null };
  return { items: fillOwner(feed.items, owner) as FeedItem[], continuation: feed.continuation };
}
