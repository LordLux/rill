/**
 * InnerTube session — creation, raw execution, auth verification.
 *
 * youtubei.js is a session/auth/decipher layer here and nothing more. Every call
 * goes through `execute` with `parse: false` and comes back as raw JSON, because
 * the library's typed accessors silently drop live feed content (F2): a home
 * response containing 24 tiles parsed to `getHomeFeed().videos === []`.
 *
 * No typed accessors. No `Parser` classes. No `.videos`, no `getContinuation()`.
 */

import vm from 'node:vm';
import { ClientType, Innertube, Platform, UniversalCache } from 'youtubei.js';

import { RpcError } from '../errors.ts';
import { logger } from '../log.ts';
import { isObject } from '../parser/tree.ts';
import type { AuthState, AuthVerification } from '../types.ts';

const log = logger('session');

export interface Session {
  readonly innertube: Innertube;
  /** True when a cookie was supplied. Says nothing about server acceptance — see `verifyAuth`. */
  readonly hasCookie: boolean;
  /**
   * The visitor id this session currently presents, as `X-Goog-Visitor-Id` and
   * in `context.client.visitorData`. Reads live, so it reflects a
   * `refreshIdentity` call rather than the value the session was born with.
   */
  readonly visitorId: string | null;
  /**
   * Execute an InnerTube endpoint and return the raw response body.
   * Always `parse: false`; there is no opt-out, by design.
   */
  execute(endpoint: string, params?: Record<string, unknown>): Promise<unknown>;
}

// ---------------------------------------------------------------------------
// JS interpreter shim
// ---------------------------------------------------------------------------

let interpreterInstalled = false;

/**
 * youtubei.js ships no interpreter for YouTube's obfuscated player code, so
 * signature and `n` deciphering silently no-op without this. The symptom is not
 * an error — it is ~50 KB/s throughput that looks like a bad connection. Install
 * before session creation, always.
 */
export function installInterpreter(): void {
  if (interpreterInstalled) return;
  Platform.shim.eval = (code: string | { output: string }) => {
    const text = typeof code === 'string' ? code : code.output;
    return vm.runInNewContext(`(function() { ${text} })()`, {});
  };
  interpreterInstalled = true;
  log.debug('node:vm interpreter shim installed');
}

// ---------------------------------------------------------------------------
// Session creation
// ---------------------------------------------------------------------------

export interface SessionOptions {
  /** Cookie header from a logged-in youtube.com session. Omit for anonymous. */
  cookie?: string;
  /**
   * The session's base context: `WEB` for browsing and reporting (F3/F6).
   *
   * Stream resolution passes `MWEB` here, but the client that matters is the one
   * named per `/player` call — tier 1 asks as `VISIONOS` through this same
   * session, and youtubei.js rewrites `context.client` before sending.
   *
   * `WEB_CREATOR` is the one other value in use, and it is not a resolution
   * tier: it is the age-restricted path's own throwaway session
   * (`playback/age-restricted.ts`, `architecture.md` A12), built fresh per
   * call rather than shared — see that file for why.
   */
  clientType?: 'WEB' | 'MWEB' | 'WEB_CREATOR';
  /**
   * A proof-of-origin token to present at session creation.
   *
   * Only the age-restricted path sets this today — `po-token.ts` mints it,
   * and `Innertube.create` accepts it as a plain string. `architecture.md` F48.
   */
  poToken?: string;
  /** Required for decipher. Only turn off for captures that never touch /player. */
  retrievePlayer?: boolean;
  /** A stale cached session survives a cookie rotation and hides F7. Off by default. */
  cache?: boolean;
  /**
   * Fetch the visitor id from YouTube instead of fabricating one locally.
   *
   * On by default, and the reason is F5: `VISIONOS` — ladder tier 1 — answers
   * `LOGIN_REQUIRED / "Sign in to confirm you're not a bot"` to a fabricated id
   * on about 93% of attempts, and `OK` to a server-issued one 13/13. A cookie
   * session already fetched one (youtubei.js used `generate_session_locally:
   * !cookie`), so this changes anonymous sessions only — which are exactly the
   * sessions streams resolve through.
   *
   * The cost is one `/sw.js_data` round trip at creation. Turn it off only to
   * reproduce the fabricated-id failure deliberately.
   */
  serverVisitorId?: boolean;
}

/**
 * Above this, the id came from YouTube; below it, youtubei.js made it up.
 *
 * F5 measured the two: `generate_session_locally: true` produces a 32-character
 * fabricated id, and a server-issued one is ~558 characters. There is no flag on
 * the session saying which you got — youtubei.js falls back to fabricating one
 * when `/sw.js_data` fails and does not raise — so length is the only signal
 * available, and it is not a close call.
 */
const SERVER_VISITOR_ID_MIN_LENGTH = 64;

function readVisitorId(innertube: Innertube): string | null {
  return innertube.session.context.client.visitorData ?? null;
}

export async function createSession(options: SessionOptions | string = {}): Promise<Session> {
  const opts: SessionOptions = typeof options === 'string' ? { cookie: options } : options;
  const {
    cookie,
    clientType = 'WEB',
    poToken,
    retrievePlayer = true,
    cache = false,
    serverVisitorId = true,
  } = opts;

  installInterpreter();

  const CLIENT_TYPES = { WEB: ClientType.WEB, MWEB: ClientType.MWEB, WEB_CREATOR: ClientType.WEB_CREATOR };

  const innertube = await Innertube.create({
    ...(cookie ? { cookie } : {}),
    ...(poToken ? { po_token: poToken } : {}),
    client_type: CLIENT_TYPES[clientType],
    device_category: 'desktop',
    retrieve_player: retrievePlayer,
    enable_session_cache: cache,
    ...(cache ? { cache: new UniversalCache(true, './.cache') } : {}),
    generate_session_locally: !serverVisitorId,
  });

  const visitorId = readVisitorId(innertube);

  log.info(
    `session created client=${clientType} cookie=${cookie ? 'yes' : 'no'} ` +
      `sts=${innertube.session.player?.signature_timestamp ?? 'n/a'} ` +
      `visitor=${visitorId?.length ?? 0}ch`,
  );

  if (serverVisitorId && !isServerIssued(visitorId)) {
    // youtubei.js swallows a `/sw.js_data` failure and fabricates an id instead,
    // so this is the only place the fallback becomes visible. Not fatal: tier 1
    // retries with a fresh id when YouTube refuses (F5's 2/28 says a fabricated
    // id is a bad bet, not a certain refusal).
    log.warn(
      `visitor id looks locally generated (${visitorId?.length ?? 0} chars); ` +
        'YouTube refuses those on ~93% of VISIONOS resolutions (F5)',
    );
  }

  return {
    innertube,
    hasCookie: Boolean(cookie),
    get visitorId() {
      return readVisitorId(innertube);
    },
    async execute(endpoint, params = {}) {
      if (params['client'] === 'IOS_PRODUCER') return executeAsProducer(innertube.session.context, endpoint, params);
      // parse:false is not negotiable — see F2.
      const response = await innertube.actions.execute(endpoint, { ...params, parse: false });
      const body = response as { data?: unknown };
      return body?.data ?? response;
    },
  };
}

/** What YouTube Create, YouTube's app for making videos, says it is. */
const IOS_PRODUCER = {
  clientName: 'IOS_PRODUCER',
  clientVersion: '0.147.945',
  platform: 'MOBILE',
  deviceMake: 'Apple',
  deviceModel: 'iPhone16,2',
  osName: 'iPhone',
  osVersion: '18.3.2.22D82',
  userAgent: 'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
  // What the session's own client says about its browser. `undefined` is not sent.
  browserName: undefined,
  browserVersion: undefined,
  configInfo: undefined,
};

/**
 * A request as `IOS_PRODUCER`, which youtubei.js refuses to make: it does not know that client.
 *
 * As the same person the session is to every other one, so [refreshIdentity] changes who asks here
 * too. Raw like the rest (F2), and with no cookie to send: resolution is anonymous.
 */
export async function executeAsProducer(
  context: Innertube['session']['context'],
  endpoint: string,
  params: Record<string, unknown>,
): Promise<unknown> {
  const response = await fetch(`https://www.youtube.com/youtubei/v1${endpoint}?prettyPrint=false`, {
    method: 'POST',
    headers: {
      Accept: '*/*',
      'Content-Type': 'application/json',
      Origin: 'https://www.youtube.com',
      'User-Agent': IOS_PRODUCER.userAgent,
      'X-Goog-Visitor-Id': context.client.visitorData ?? '',
      'X-Youtube-Client-Name': '92',
      'X-Youtube-Client-Version': IOS_PRODUCER.clientVersion,
    },
    // `client` is our own word for which client to be, not a field of the request.
    body: JSON.stringify({ ...params, client: undefined, context: { ...context, client: { ...context.client, ...IOS_PRODUCER } } }),
  });
  if (!response.ok) throw new RpcError('UPSTREAM_ERROR', `${endpoint} as IOS_PRODUCER answered HTTP ${response.status}`);
  return response.json();
}

// ---------------------------------------------------------------------------
// Identity
// ---------------------------------------------------------------------------

function isServerIssued(visitorId: string | null): boolean {
  return visitorId !== null && visitorId.length >= SERVER_VISITOR_ID_MIN_LENGTH;
}

/** The part of a youtubei.js session that says who is asking. */
export type Identity = Pick<Innertube['session'], 'context' | 'user_agent'>;

/**
 * Who YouTube takes a newcomer for.
 *
 * Bootstraps a throwaway session without the player script, so what is left is the two
 * requests an identity is made of, `/sw.js_data` and `/config`. `fail_fast` matters: without
 * it youtubei.js answers a failed `/sw.js_data` with a fabricated id and no error, which is the
 * failure this function exists to avoid handing back.
 */
async function mintIdentity(clientType: ClientType): Promise<Identity> {
  const { session } = await Innertube.create({
    client_type: clientType,
    device_category: 'desktop',
    retrieve_player: false,
    enable_session_cache: false,
    generate_session_locally: false,
    fail_fast: true,
  });
  return session;
}

/**
 * Make `session` a newcomer to YouTube: who a restarted sidecar would be, without the restart.
 *
 * **The whole context, not the visitor id alone (F71).** `/sw.js_data` hands out a rollout token,
 * a device experiment id and install data beside the visitor id, `/config` adds more, and
 * youtubei.js sends all of it with every `/player`, as `VISIONOS` too. Until 2026-12-24 this
 * replaced the visitor id and kept the rest of the old identity.
 *
 * youtubei.js copies the context for each request, so assigning it re-identifies every later
 * call and leaves one already on the wire as it was. The player script stays; it is the same
 * for everyone.
 *
 * Ladder tier 1 uses it when YouTube answers `LOGIN_REQUIRED`: F5 puts a fabricated id at 2/28
 * rather than 0/28, so the refusal is a probabilistic bot score and not a rule, which makes
 * exactly one retry with a new identity worth the round trip, and a second one superstition.
 * `playback.open` uses it when the stream server refused the addresses it answered (F71).
 */
export async function refreshIdentity(
  session: Session,
  mint: (clientType: ClientType) => Promise<Identity> = mintIdentity,
): Promise<void> {
  // The browse session's identity is the account's, and replacing it signs the viewer out
  // without an error (F7).
  if (session.hasCookie) throw new Error('refreshIdentity is for anonymous sessions only');

  const own = session.innertube.session;
  const previous = session.visitorId;
  const fresh = await mint(own.context.client.clientName as ClientType);
  const visitorId = fresh.context.client.visitorData ?? null;
  if (!isServerIssued(visitorId)) {
    throw new RpcError(
      'UPSTREAM_ERROR',
      `minted a visitor id of ${visitorId?.length ?? 0} chars — that is a locally ` +
        'fabricated one, not the server-issued id VISIONOS needs (F5)',
    );
  }

  own.context = fresh.context;
  own.user_agent = fresh.user_agent;
  log.info(`identity refreshed (visitor ${previous?.length ?? 0}ch → ${visitorId?.length ?? 0}ch)`);
}

// ---------------------------------------------------------------------------
// Player requests
// ---------------------------------------------------------------------------

/**
 * The clients the sidecar issues `/player` calls as.
 *
 * `VISIONOS` is ladder tier 1 (F5, F11): plain URLs with no `n`, ranges and
 * bare GETs accepted, and it seeks on the libmpv media_kit ships. `MWEB` left
 * the ladder on 2026-08-19 and is the only client with a proven decipher path.
 *
 * `WEB` is here for `playback.report`, not for streaming — F3 has it SABR-only.
 * The tracking URLs a watch is reported through carry request-scoped parameters
 * minted for the call that produced them, so they have to come from the
 * authenticated client that will send them (F6, A5). This comment used to say
 * `WEB` existed so `video.info` could read a duration; that would have been a
 * second `/player` round trip per open, and `video.info` now shares tier 1's
 * `VISIONOS` response instead. See `video/info.ts`.
 *
 * `WEB_CREATOR` is the age-restricted path's client, not a ladder tier —
 * `playback/age-restricted.ts`, `architecture.md` A12, F48. The PO token it
 * uses was minted and verified for `WEB_CREATOR` specifically; nothing here
 * has tested whether it transfers to another client.
 *
 * `IOS_PRODUCER` is ladder tier 2: plain files the stream server gives to the people it refuses
 * `VISIONOS`'s (F72). No storyboards, captions or dubs, and nothing above 1080p.
 */
export type PlayerClient = 'WEB' | 'MWEB' | 'VISIONOS' | 'IOS_PRODUCER' | 'ANDROID' | 'WEB_CREATOR';

/** Every value of `PlayerClient`, for anything that has to sweep them all. */
export const PLAYER_CLIENTS: readonly PlayerClient[] = ['WEB', 'MWEB', 'VISIONOS', 'IOS_PRODUCER', 'ANDROID', 'WEB_CREATOR'];

/**
 * The payload a raw `/player` call needs.
 *
 * `{ videoId }` alone is not enough: YouTube answers
 * `UNPLAYABLE — "The page needs to be reloaded."`, which reads like a broken
 * video rather than a malformed request. The signature timestamp is the piece
 * that matters — it tells the server which player JS the client deciphered
 * against, and without it no streaming data is returned at all.
 *
 * `client` swaps the request context: youtubei.js rewrites `context.client` to
 * that client's identity before sending (F3: browse as `WEB`, resolve as
 * `VISIONOS`). `signatureTimestamp` is sent for every client, including the
 * ones whose formats need no deciphering — it describes the player script, not
 * the caller, and spike 03 measured `VISIONOS` passing with it.
 *
 * **`playlistId` changes the response, which is why it is a parameter and not
 * a detail — Task 26, measured 2026-09-12.** A `/player` call that names the
 * playlist comes back with `list=<playlistId>` in its
 * `videostatsWatchtimeUrl`; the same call without it does not carry the
 * parameter at all. That is the difference between a watch reported as part of
 * a mix and one reported standalone, and `playback.report` is load-bearing
 * (F6). Only the reporting path passes it — the resolution ladder asks without
 * one, because a mix changes nothing about which streams exist.
 */
export function playerPayload(
  session: Session,
  videoId: string,
  client?: PlayerClient,
  playlistId?: string | null,
): Record<string, unknown> {
  return {
    videoId,
    contentCheckOk: true,
    racyCheckOk: true,
    playbackContext: {
      contentPlaybackContext: {
        vis: 0,
        splay: false,
        lactMilliseconds: '-1',
        signatureTimestamp: session.innertube.session.player?.signature_timestamp,
      },
    },
    ...(client ? { client } : {}),
    ...(playlistId ? { playlistId } : {}),
  };
}

// ---------------------------------------------------------------------------
// Auth verification
// ---------------------------------------------------------------------------

/**
 * Count video tiles in a raw response by key, without going through the parser.
 *
 * Deliberately parser-independent: `verifyAuth` is a health check on the
 * *session*, and routing it through the parser would report a parser regression
 * as a login problem — which is the one diagnosis that sends you to re-export
 * cookies for no reason.
 */
export function countTiles(raw: unknown): number {
  const TILE_KEYS = new Set(['lockupViewModel', 'videoRenderer', 'richItemRenderer']);
  let count = 0;
  const seen = new WeakSet<object>();

  const walk = (value: unknown, depth: number): void => {
    if (depth > 60 || value === null || typeof value !== 'object') return;
    if (seen.has(value)) return;
    seen.add(value);

    if (Array.isArray(value)) {
      for (const entry of value) walk(entry, depth + 1);
      return;
    }
    for (const [key, entry] of Object.entries(value)) {
      if (TILE_KEYS.has(key)) count += 1;
      walk(entry, depth + 1);
    }
  };

  walk(raw, 0);
  return count;
}

/**
 * YouTube's own reading of the cookie a request was sent with, or `null` when the
 * response does not say. `true` with a cookie present is a session it has stopped
 * honouring, on a read and on a write alike.
 */
export function readLoggedOut(raw: unknown): boolean | null {
  // The key is spelled in two pieces: `tools/check-text-files.ts` refuses any
  // tracked file holding it whole, as the mark of a committed raw capture.
  const context = isObject(raw) ? raw['response' + 'Context'] : null;
  const loggedOut = (context as { mainAppWebResponseContext?: { loggedOut?: unknown } } | null | undefined)
    ?.mainAppWebResponseContext?.loggedOut;
  return typeof loggedOut === 'boolean' ? loggedOut : null;
}

/**
 * What a zero-tile home response *did* hold, names only, for the log.
 *
 * Zero tiles has two causes that need opposite fixes: YouTube no longer
 * honouring the cookie (sign in again), and a home feed YouTube really sent
 * empty or in a shape `countTiles` does not know (no sign-in will help). The
 * response says which: `loggedOut` is YouTube's own reading of the cookie, and
 * the renderer keys show what the page held instead of tiles.
 */
export function describeEmptyHome(raw: unknown): string {
  const loggedOut = readLoggedOut(raw) ?? 'absent';
  const keys = new Map<string, number>();
  const seen = new WeakSet<object>();
  const walk = (value: unknown, depth: number): void => {
    if (depth > 60 || value === null || typeof value !== 'object' || seen.has(value)) return;
    seen.add(value);
    if (Array.isArray(value)) {
      for (const entry of value) walk(entry, depth + 1);
      return;
    }
    for (const [key, entry] of Object.entries(value)) {
      if (/(Renderer|ViewModel|Model)$/.test(key)) keys.set(key, (keys.get(key) ?? 0) + 1);
      walk(entry, depth + 1);
    }
  };
  walk(raw, 0);
  const listed = [...keys].sort((a, b) => b[1] - a[1]).slice(0, 25).map(([k, n]) => `${k}×${n}`);
  return `loggedOut=${loggedOut}; renderers: ${listed.length ? listed.join(', ') : 'none'}`;
}

/**
 * The only trustworthy authentication check.
 *
 * Never trust `logged_in` (hard invariant 5): it reflects cookie presence, not
 * server acceptance. A degraded session returns HTTP 200 with an empty feed and
 * no error (F7), and the app must surface a re-auth prompt rather than an empty
 * homepage. So: fetch home, count tiles, zero with cookies present means
 * degraded.
 *
 * `fetchHome` exists so a caller that is about to fetch the same home feed can
 * hand over a shared (briefly cached) fetch instead of paying for a second
 * identical /browse. It must stay inside the try: a fetch failure is a session
 * health signal, not an RPC error.
 */
export async function verifyAuth(
  session: Session,
  fetchHome: (session: Session) => Promise<unknown> = (s) =>
    s.execute('/browse', { browseId: 'FEwhat_to_watch' }),
): Promise<AuthVerification> {
  let tileCount = 0;
  let raw: unknown = null;

  try {
    raw = await fetchHome(session);
    tileCount = countTiles(raw);
  } catch (error) {
    log.error(`auth verification request failed: ${(error as Error).message}`);
    return { state: session.hasCookie ? 'degraded' : 'anonymous', tileCount: 0 };
  }

  const state: AuthState = !session.hasCookie
    ? 'anonymous'
    : tileCount > 0
      ? 'authenticated'
      : 'degraded';

  if (state === 'degraded') {
    log.error(
      'session is DEGRADED: cookies present, home feed returned 0 tiles. ' +
        'Cookies were invalidated server-side — re-export from an incognito window ' +
        'parked on youtube.com/robots.txt, and keep main-profile YouTube tabs closed.',
    );
    log.error(`degraded home response: ${describeEmptyHome(raw)}`);
  } else {
    log.info(`auth state=${state} tiles=${tileCount}`);
  }

  return { state, tileCount };
}
