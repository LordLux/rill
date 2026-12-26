/**
 * `channel.get` / `channel.tab` / `channel.about` / `channel.search` — Task 42 §2,
 * `protocol.md` §3.3b. The requests; `parser/channel.ts` reads what comes back.
 *
 * Every parameter is checked before any request (`BAD_REQUEST`), and all four read with
 * the browse session, so the subscribe state and members-only tiles are the viewer's.
 */

import { RpcError } from '../errors.ts';
import type { Session } from '../innertube/session.ts';
import {
  isSupportedTabParams,
  paramsFromToken,
  parseChannelAbout,
  parseChannelPage,
  parseChannelSearch,
  parseChannelTab,
} from '../parser/channel.ts';
import { get, str, type Json } from '../parser/tree.ts';
import type { ChannelAbout, ChannelPage, ChannelTabResult, FeedItem } from '../types.ts';

const CHANNEL_ID = /^UC[\w-]{22}$/;
/** The hosts a channel link may be on; anything else is not a YouTube link. */
const YOUTUBE_HOST = /^(www\.|m\.)?youtube\.com$/i;

/** A `UC…` id, or `BAD_REQUEST`. */
export function checkChannelId(value: string, method: string): string {
  if (!CHANNEL_ID.test(value)) throw new RpcError('BAD_REQUEST', `${method}: 'channelId' is not a channel id`);
  return value;
}

/** A link on youtube.com, normalised to https, or `BAD_REQUEST`. */
export function checkChannelUrl(value: string): string {
  let url: URL;
  try {
    url = new URL(/^https?:\/\//i.test(value) ? value : `https://${value}`);
  } catch {
    throw new RpcError('BAD_REQUEST', "channel.get: 'url' is not a link");
  }
  if (!YOUTUBE_HOST.test(url.hostname)) throw new RpcError('BAD_REQUEST', "channel.get: 'url' is not a YouTube link");
  url.protocol = 'https:';
  return url.toString();
}

/** Whether a failed request was YouTube answering 404 (an unknown handle, F67). */
function isNotFound(error: unknown): boolean {
  return error instanceof Error && /status code 404\b/.test(error.message);
}

/** A channel link → its channel id and optional tab params (F67: `/@x`, `/@x/videos`, `/channel/UC…`, `/c/…`, `/user/…`). */
async function resolveUrl(session: Session, url: string): Promise<{ channelId: string; params: string | null }> {
  let resolved: Json;
  try {
    resolved = (await session.execute('/navigation/resolve_url', { url })) as Json;
  } catch (error) {
    if (isNotFound(error)) throw new RpcError('NOT_FOUND', 'This channel does not exist.');
    throw error;
  }
  const browseId = str(get(resolved, 'endpoint', 'browseEndpoint', 'browseId'));
  if (browseId === null || !CHANNEL_ID.test(browseId)) {
    throw new RpcError('BAD_REQUEST', 'channel.get: that link is not a channel');
  }
  const params = str(get(resolved, 'endpoint', 'browseEndpoint', 'params'));
  return { channelId: browseId, params };
}

export async function getChannel(session: Session, input: { channelId: string | null; url: string | null }): Promise<ChannelPage> {
  const resolved = input.channelId !== null ? { channelId: input.channelId, params: null } : await resolveUrl(session, input.url!);
  const params = resolved.params !== null && isSupportedTabParams(resolved.params) ? resolved.params : null;
  const body = params !== null ? { browseId: resolved.channelId, params } : { browseId: resolved.channelId };
  const raw = (await session.execute('/browse', body)) as Json;
  return parseChannelPage(raw, resolved.channelId);
}

export async function getChannelTab(
  session: Session,
  input: { channelId: string; params: string | null; continuation: string | null },
): Promise<ChannelTabResult> {
  const { channelId, continuation } = input;
  // A sort sub-menu's chip stands for a params reload, not a continuation (protocol.md §3.3b).
  const params = continuation !== null ? paramsFromToken(continuation) : input.params;
  if (continuation !== null && params === null) {
    const raw = (await session.execute('/browse', { continuation })) as Json;
    return parseChannelTab(raw, { channelId, continuation: true });
  }
  if (params === null) throw new RpcError('BAD_REQUEST', "channel.tab requires 'params' or 'continuation'");
  const raw = (await session.execute('/browse', { browseId: channelId, params })) as Json;
  return parseChannelTab(raw, { channelId, continuation: false });
}

export async function getChannelAbout(session: Session, input: { token: string }): Promise<ChannelAbout> {
  const raw = (await session.execute('/browse', { continuation: input.token })) as Json;
  return parseChannelAbout(raw);
}

export async function searchChannel(
  session: Session,
  input: { channelId: string; params: string | null; query: string | null; continuation: string | null },
): Promise<{ items: FeedItem[]; continuation: string | null }> {
  const { channelId, params, query, continuation } = input;
  if (continuation !== null) {
    const raw = (await session.execute('/browse', { continuation })) as Json;
    return parseChannelSearch(raw, { channelId, continuation: true });
  }
  if (query === null || params === null) {
    throw new RpcError('BAD_REQUEST', "channel.search requires 'params' and a 'query' on its first page");
  }
  const raw = (await session.execute('/browse', { browseId: channelId, params, query })) as Json;
  return parseChannelSearch(raw, { channelId, continuation: false });
}
