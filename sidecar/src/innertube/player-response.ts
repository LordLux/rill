/**
 * The shared `/player` response.
 *
 * Two consumers need this call for different reasons and would otherwise each
 * make it:
 *
 *   - `video.info` needs the duration. A `/next` response does not carry one —
 *     it is only in `videoDetails.lengthSeconds`.
 *   - `playback.open` needs the formats.
 *
 * Opening a video does both, so without a cache every video open is two
 * `/player` round trips against an endpoint that is neither cheap nor
 * unmetered. One call, one entry, both consumers.
 *
 * The TTL is short on purpose. Stream URLs carry their own `expire` (typically
 * ~6 h), but playability is not fixed — a video can be pulled, age-gated, or
 * region-blocked between one open and the next, and a long-lived cache would
 * keep serving the old answer.
 *
 * **Each entry also records which player revision its `signatureTimestamp`
 * was sent for — Task 04 §1.** This module does not act on that; it is read
 * by `resolve.ts`, which is the code that later deciphers `s`/`n` against a
 * specific player and must never do so against a response minted for a
 * different one (hard invariant 2). See `Entry.playerId`.
 */

import { logger } from '../log.ts';
import { parsePlayer } from '../parser/player.ts';
import type { PlayerResult } from '../types.ts';
import { PLAYER_CLIENTS, playerPayload, type PlayerClient, type Session } from './session.ts';

const log = logger('player-response');

const TTL_MS = Number(process.env['SIDECAR_PLAYER_RESPONSE_TTL_MS'] ?? 5 * 60_000);
/** Roughly a queue's worth of preloads plus what the user has open. */
const MAX_ENTRIES = 64;

export type { PlayerClient };

interface Entry {
  result: PlayerResult;
  raw: unknown;
  fetchedAt: number;
  /**
   * The player revision whose `signatureTimestamp` was sent for this fetch —
   * `session.innertube.session.player.player_id` read in the same
   * synchronous tick as the payload that carries it, or `null` if the
   * session had no player at all at that moment (Task 04 §1).
   *
   * This module only records it — it does not act on it. The consumers that
   * decipher against a specific revision (`resolve.ts`) check it against the
   * player they are about to decipher with, and refetch when it does not
   * match. That point-of-use check already covers a stale cache entry, so the
   * revision is deliberately not part of `keyFor`: a second mechanism would
   * add nothing.
   */
  playerId: string | null;
}

const cache = new Map<string, Entry>();
const inFlight = new Map<string, Promise<Entry>>();

/**
 * **The playlist id is part of the identity, not a variant of it — Task 26.**
 *
 * `client:videoId` was already the wrong key, and the mix work is what made
 * that visible rather than what caused it: a `/player` asked with a
 * `playlistId` and one asked without return *different responses* — the former
 * carries `list=` in its `videostatsWatchtimeUrl`, the latter has no such
 * parameter — and both were being served from one entry. Whichever call
 * happened to land first decided what every later caller got, which is the
 * silent kind of wrong.
 *
 * A call with no playlist keeps exactly the old key, so every existing caller
 * still shares one entry and pays for one fetch. `player-response.test.ts`
 * pins that.
 */
function keyFor(videoId: string, client: PlayerClient, playlistId?: string | null): string {
  return playlistId ? `${client}:${videoId}:${playlistId}` : `${client}:${videoId}`;
}

/** Insertion-ordered eviction — oldest key first, which is close enough to LRU here. */
function evictIfFull(): void {
  while (cache.size > MAX_ENTRIES) {
    const oldest = cache.keys().next();
    if (oldest.done) return;
    cache.delete(oldest.value);
  }
}

async function fetchPlayer(
  session: Session,
  videoId: string,
  client: PlayerClient,
  playlistId?: string | null,
): Promise<Entry> {
  // Read in the same synchronous tick as `playerPayload`'s own read of the
  // same object, before the `await` below gives anything else a chance to
  // run — so this can never name a different revision than the one the
  // request's signatureTimestamp actually describes (Task 04 §1).
  const playerId = session.innertube.session.player?.player_id ?? null;

  // `playerPayload` carries the signatureTimestamp. Hard invariant 7: without it
  // YouTube answers UNPLAYABLE — "The page needs to be reloaded." — which reads
  // like a dead or region-locked video and is neither.
  const raw = await session.execute(
    '/player',
    playerPayload(session, videoId, client, playlistId),
  );
  const result = parsePlayer(raw);

  log.debug(
    `${client} ${videoId}: status=${result.playabilityStatus ?? '?'} ` +
      `formats=${result.formats.length} sabrOnly=${result.sabrOnly}`,
  );

  return { result, raw, fetchedAt: Date.now(), playerId };
}

export interface PlayerRequestOptions {
  /**
   * Ignore any cached or in-flight answer and ask YouTube again.
   *
   * For ladder tier 1's `LOGIN_REQUIRED` retry: the point of the retry is that
   * the session now carries a different visitor id, and both the cached refusal
   * and a request already on the wire were made under the old one.
   */
  refresh?: boolean;

  /**
   * The playlist this watch belongs to, for `playback.report` (Task 26).
   *
   * Only the reporting path sets it. The resolution ladder deliberately does
   * not: a mix changes nothing about which streams exist, and asking with one
   * would split the resolve cache by playlist and buy a second `/player` round
   * trip per open for nothing.
   */
  playlistId?: string | null;
}

/**
 * The parsed `/player` response for this video and client, from cache when
 * fresh.
 *
 * Concurrent callers for the same key share one request — `video.info` and
 * `playback.open` racing on the same video open is the common case, not the
 * edge case.
 */
export async function getPlayerResponse(
  session: Session,
  videoId: string,
  client: PlayerClient,
  options: PlayerRequestOptions = {},
): Promise<PlayerResult> {
  return (await getPlayerEntry(session, videoId, client, options)).result;
}

/**
 * As `getPlayerResponse`, but also exposes the raw body for fixture capture
 * and the player revision the response was minted under (Task 04 §1) — for a
 * caller that is about to decipher formats from it and has to know whether
 * that revision still matches the player it will decipher with.
 */
export async function getPlayerEntry(
  session: Session,
  videoId: string,
  client: PlayerClient,
  options: PlayerRequestOptions = {},
): Promise<{ result: PlayerResult; raw: unknown; playerId: string | null }> {
  const key = keyFor(videoId, client, options.playlistId);

  if (options.refresh) {
    cache.delete(key);
  } else {
    const cached = cache.get(key);
    // Never "it has not started yet" from memory: that stops being true at a moment of the host's
    // choosing, and a waiting screen asks again well inside the TTL (F70).
    if (cached && !cached.result.isUpcoming && Date.now() - cached.fetchedAt < TTL_MS) return cached;

    const pending = inFlight.get(key);
    if (pending) return pending;
  }

  const request = fetchPlayer(session, videoId, client, options.playlistId)
    .then((entry) => {
      // Only if it is still ours, like the slot below: an answer that lands after a `refresh` or a
      // `forgetStreamAnswers` was asked for by the identity those replaced, and would be served in
      // place of the newer one until it ran out.
      if (inFlight.get(key) === request) {
        cache.set(key, entry);
        evictIfFull();
      }
      return entry;
    })
    .finally(() => {
      // Only if it is still ours. A `refresh` call replaces the entry for a key
      // that may already have a request on the wire, and the older one settling
      // must not clear the newer one's slot — that would leave the next caller
      // starting a third request instead of joining the second.
      if (inFlight.get(key) === request) inFlight.delete(key);
    });

  inFlight.set(key, request);
  return request;
}

/** The answer held for this video, however old, for a log line about it. Never for playing. */
export function heldPlayerResponse(videoId: string, client: PlayerClient): { result: PlayerResult; fetchedAt: number } | null {
  return cache.get(keyFor(videoId, client)) ?? null;
}

/**
 * Drop every answer a player could be sent to the addresses of, for every video.
 *
 * For addresses the stream server refused (`architecture.md` F71): it is who asked that YouTube
 * refuses, not the video, so what a preload cached for the next one was refused with it. `WEB`
 * answers stay. They are the browse session's, and carry the addresses a watch is reported to.
 *
 * An answer still on the wire is dropped too: nobody joins it, and it is not cached when it lands.
 */
export function forgetStreamAnswers(): void {
  for (const answers of [cache, inFlight]) {
    for (const key of answers.keys()) {
      if (!key.startsWith('WEB:')) answers.delete(key);
    }
  }
}

/** Test seam, and the hook `playback.close` will use to release a video's entry. */
export function forgetPlayerResponse(videoId?: string): void {
  if (videoId === undefined) {
    cache.clear();
    return;
  }
  for (const client of PLAYER_CLIENTS) {
    cache.delete(keyFor(videoId, client));
    // Playlist-scoped entries for the same video (Task 26). Dropping only the
    // bare key would leave a mix's reporting response cached after the video it
    // belongs to was explicitly forgotten — the one thing this function exists
    // to prevent, just one key along.
    const scoped = `${client}:${videoId}:`;
    for (const key of cache.keys()) {
      if (key.startsWith(scoped)) cache.delete(key);
    }
  }
}
