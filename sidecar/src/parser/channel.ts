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
const TAB_KINDS: ReadonlyMap<string, ChannelTabKind> = new Map([
  ['featured', 'home'],
  ['videos', 'videos'],
  ['streams', 'live'],
  ['playlists', 'playlists'],
  ['releases', 'releases'],
  ['podcasts', 'podcasts'],
  ['shows', 'shows'],
  ['posts', 'posts'],
  ['community', 'posts'],
]);

/** Left out without a word: out of scope, always (Task 42). */
const SILENTLY_DROPPED = new Set(['shorts']);

/** The tabs whose tiles are the channel's own, and so name no channel (F67). */
const OWN_TABS = new Set<ChannelTabKind>(['videos', 'live', 'playlists', 'releases', 'podcasts', 'shows']);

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

/** Whether `params` decodes to a channel tab kind this app renders. */
export function isSupportedTabParams(params: string): boolean {
  const slug = tabSlugFromParams(params);
  return slug !== null && TAB_KINDS.has(slug);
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

/**
 * Whether the header offers a subscribe button at all, and whether it is on, read from
 * `actions` (the subtree the button is in). Anonymously the button opens a sign-in prompt
 * (F67); signed in, the artist panel's view model is expected (protocol.md §3.3b), and a
 * classic renderer or a bare subscribe/unsubscribe endpoint is accepted too, so a button
 * of a shape not yet measured still counts as a button rather than as none.
 */
function subscribeState(actions: Json, raw: Json): { canSubscribe: boolean; isSubscribed: boolean } {
  const viewModel = deepFind(actions, (node) => isObject(node['subscribeButtonViewModel']));
  if (viewModel) {
    const key = str(get(viewModel, 'subscribeButtonViewModel', 'stateEntityStoreKey'));
    const subscribed = key !== null ? subscriptionEntitiesFrom(raw).get(key) : undefined;
    return { canSubscribe: true, isSubscribed: subscribed === true };
  }
  const classic = deepFind(actions, (node) => isObject(node['subscribeButtonRenderer']));
  if (classic) {
    return { canSubscribe: true, isSubscribed: get(classic, 'subscribeButtonRenderer', 'subscribed') === true };
  }
  const subscribe = deepFind(actions, (node) => isObject(node['subscribeEndpoint']));
  const unsubscribe = deepFind(actions, (node) => isObject(node['unsubscribeEndpoint']));
  if (subscribe || unsubscribe) {
    log.info(`channel header: a subscribe button of an unmeasured shape (${subscribe ? 'subscribe' : ''}${unsubscribe ? ' unsubscribe' : ''})`);
    // A button that can only unsubscribe is the one shown to a subscriber.
    return { canSubscribe: true, isSubscribed: unsubscribe !== null && subscribe === null };
  }
  // Anonymous, a button opening a sign-in prompt; the Join button is a sponsorships flow.
  const signIn = deepFind(actions, (node) => isObject(node['signInEndpoint']));
  return { canSubscribe: signIn !== null, isSubscribed: false };
}

/** `@name` from a vanity URL (`http://www.youtube.com/@name`); null for a `/channel/UC…` one. */
function handleFromUrl(url: string | null): string | null {
  const match = url !== null ? /\/(@[^/?#\s]+)$/.exec(url) : null;
  return match ? decodeURIComponent(match[1]!) : null;
}

/**
 * A header from `channelMetadataRenderer`, plus whatever a `c4TabbedHeaderRenderer` holds,
 * for a page whose header is not a `pageHeaderViewModel` (invariant 4: an unknown header
 * costs the header's details, never the page). The counts, marks and links stay null: they
 * are not in the metadata, and a guess at a renderer not measured here would be a lie.
 */
function fallbackHeader(raw: Json, requestedId: string | null): ChannelHeader | null {
  const metadata = get(raw, 'metadata', 'channelMetadataRenderer');
  const classic = get(raw, 'header', 'c4TabbedHeaderRenderer');
  const channelId = str(get(metadata, 'externalId')) ?? str(get(classic, 'channelId')) ?? requestedId;
  const name = str(get(metadata, 'title')) ?? text(get(classic, 'title'));
  if (!channelId || !name) return null;
  log.warn(`channel header: no pageHeaderViewModel (${Object.keys(isObject(get(raw, 'header')) ? (get(raw, 'header') as JsonObject) : {}).join(', ') || 'none'}); shipped from metadata`);
  const description = str(get(metadata, 'description'));
  return {
    channelId,
    name,
    handle: handleFromUrl(str(get(metadata, 'vanityChannelUrl'))),
    avatarUrl: bestImageUrl(get(metadata, 'avatar')) ?? bestImageUrl(get(classic, 'avatar')),
    bannerUrl: bestImageUrl(get(classic, 'banner')),
    isVerified: false,
    isArtistChannel: false,
    subscriberCountText: null,
    videoCountText: null,
    countsLabel: null,
    descriptionSnippet: description,
    firstLinkText: null,
    moreLinksText: null,
    ...subscribeState(classic, raw),
  };
}

function parseHeader(raw: Json, requestedId: string | null): ChannelHeader | null {
  const header = get(raw, 'header', 'pageHeaderRenderer', 'content', 'pageHeaderViewModel');
  if (!isObject(header)) return fallbackHeader(raw, requestedId);
  const metadata = get(raw, 'metadata', 'channelMetadataRenderer');
  const channelId = str(get(metadata, 'externalId')) ?? requestedId;
  const name =
    text(get(header, 'title', 'dynamicTextViewModel', 'text')) ??
    str(get(raw, 'header', 'pageHeaderRenderer', 'pageTitle')) ??
    str(get(metadata, 'title'));
  if (!channelId || !name) return fallbackHeader(raw, requestedId);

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
    ...subscribeState(get(header, 'actions'), raw),
  };
}

/**
 * The continuation that opens the About panel: behind the description's "…more", or, on a
 * channel with no description, behind the links' "and N more links" (the same panel).
 */
function aboutToken(raw: Json): string | null {
  const header = get(raw, 'header', 'pageHeaderRenderer', 'content', 'pageHeaderViewModel');
  for (const entry of [get(header, 'description'), get(header, 'attribution')]) {
    const command = deepFind(entry, (node) => isObject(node['continuationCommand']));
    const token = str(get(command, 'continuationCommand', 'token'));
    if (token) return token;
  }
  return null;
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

/**
 * Fill what a channel's own tile leaves out (F67). A tile naming a channel keeps it.
 *
 * A playlist tile of this channel's carries the type label ("Playlist") where the owner's name
 * goes on every other surface, or no name at all (a show, a podcast), so the name is put there
 * unless the line already holds it ("Coldplay · Album").
 */
export function fillOwner(items: readonly ShelfItem[], owner: Owner): ShelfItem[] {
  return items.map((item) => {
    if (item.kind === 'playlist') {
      const own = item.channelId === owner.channelId || (item.channelId === null && item.channelName === null);
      if (!own) return item;
      const named = owner.name === null || (item.channelName?.includes(owner.name) ?? false);
      return { ...item, channelId: owner.channelId, channelName: named ? item.channelName : owner.name };
    }
    // On Home the channel's own videos link it from the avatar and still leave the name out.
    const nameless = item.kind === 'video' && item.channelId === owner.channelId && item.channelName === '';
    if (item.kind !== 'video' || (item.channelId !== null && !nameless)) return item;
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
  // Every tab but Home and Posts lists the channel's own; on a continuation page the kind is not
  // known, and a tile naming no channel on a channel's page is still the channel's (F67).
  const fill = kind === null || OWN_TABS.has(kind);
  // Home's rows mix the channel's tiles with others', so only one that links this channel is
  // named: a tile there with no channel at all is not assumed to be its own.
  const nameOwn = (items: ShelfItem[]) =>
    items.flatMap((item) => ('channelId' in item && item.channelId === channelId ? fillOwner([item], owner) : [item]));
  return {
    kind,
    items: fill ? fillOwner(feed.items, owner) : feed.items,
    shelves: (feed.shelves ?? []).map((shelf) => ({ ...shelf, items: nameOwn(shelf.items) })),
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
    return slug ? (TAB_KINDS.get(slug) ?? null) : null;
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
    const kind = slug ? TAB_KINDS.get(slug) : undefined;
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
    if (target === null) return null;
    // The target is the channel's own text: a bare `example.test` gets a scheme, and then it
    // has to be an http(s) URL with a host, or it is not a link this app opens.
    return webUrl(/^[a-z][a-z0-9+.-]*:/i.test(target) ? target : `https://${target}`);
  }
  return webUrl(parsed.toString());
}

/** `value` as an http(s) URL with a host and no whitespace, normalised; null otherwise. */
function webUrl(value: string): string | null {
  if (/\s/.test(value)) return null;
  try {
    const url = new URL(value);
    return /^https?:$/.test(url.protocol) && url.hostname !== '' ? url.toString() : null;
  } catch {
    return null;
  }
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
