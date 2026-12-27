/**
 * Helpers shared by every write action (`protocol.md` §3.4) — `playlist.ts`
 * and `interaction.ts` both need the same two checks, and duplicating them
 * verbatim is how the two drift apart the day one gets a fix the other doesn't.
 */

import { RpcError, messageOf } from '../errors.ts';
import { readLoggedOut, type Session } from '../innertube/session.ts';
import { logger } from '../log.ts';
import { get, str } from '../parser/tree.ts';

const log = logger('action');

/**
 * A write needs a cookie, and says so before spending a round trip.
 *
 * `AUTH_REQUIRED` is `retry: "no"` (§4): the same request will fail the same way
 * until someone logs in. Letting it go upstream instead would come back as an
 * `UPSTREAM_ERROR` — which is `auto`, so the app would back off and retry a
 * write that cannot succeed, four times, behind a spinner.
 *
 * Note what this does *not* claim. A cookie present is not a session accepted
 * (hard invariant 5); a degraded session still fails upstream, and that is
 * `auth.verify`'s job to name, not this one's.
 */
export function requireCookie(session: Session, method: string): void {
  if (session.hasCookie) return;
  throw new RpcError('AUTH_REQUIRED', `${method} needs a signed-in session`);
}

/**
 * Run a call that only means something signed in, and notice when YouTube did not
 * take it as such.
 *
 * A session YouTube has stopped honouring refuses a write in two shapes, measured
 * 2026-12-23 with no cookie and with a made-up one, the same for both:
 *
 *  - `/like/like` and `/subscription/unsubscribe` answer **HTTP 401**;
 *  - `/subscription/subscribe` and `/browse/edit_playlist` answer **HTTP 200** with
 *    a sign-in popup, `loggedOut: true` in the response context and, for
 *    subscribe, no `status` at all — so it used to be reported as done.
 *
 * Both are `AUTH_REQUIRED` here: `retry: "no"`, and what makes the caller measure
 * the session again (`rpc/server.ts`). Anything else upstream is `UPSTREAM_ERROR`.
 * youtubei.js keeps the response body on `info`; its message says only "status
 * code 400", so the body is logged (through `redact.ts`, like every line).
 */
export async function executeSignedIn(
  session: Session,
  endpoint: string,
  params: Record<string, unknown>,
  description: string,
): Promise<unknown> {
  let response: unknown;
  try {
    response = await session.execute(endpoint, params);
  } catch (error) {
    const info = (error as { info?: unknown } | null)?.info;
    const body = typeof info === 'string' ? info.replace(/\s+/g, ' ').trim() : '';
    if (body !== '') log.warn(`${description}: ${body.slice(0, 400)}`);
    if (isUnauthorized(error, body)) throw notHonoured(description, 'HTTP 401');
    throw new RpcError('UPSTREAM_ERROR', `${description}: ${messageOf(error)}`);
  }
  if (readLoggedOut(response) === true) throw notHonoured(description, 'loggedOut=true');
  return response;
}

function notHonoured(description: string, how: string): RpcError {
  log.warn(`${description}: YouTube did not accept the session (${how})`);
  return new RpcError('AUTH_REQUIRED', `${description}: YouTube did not accept the signed-in session`);
}

/** youtubei.js has no status field: it is in the message, and in the body's `error.code`. */
function isUnauthorized(error: unknown, body: string): boolean {
  return /status code 401\b/.test(messageOf(error)) || /"code": ?401\b/.test(body);
}

/**
 * Did the edit take?
 *
 * A handful of these write endpoints answer HTTP 200 with `status:
 * "STATUS_FAILED"` when they refuse — a private playlist, a video that cannot
 * be added, a session the server has stopped honouring. Treating 200 as
 * success is the F7 shape again: an operation that reports fine and did
 * nothing. Not every endpoint here is confirmed to carry a `status` field
 * (some may not), so a response with none is treated as success rather than
 * as `BAD_REQUEST` — `str` answers `null` for a missing field, and this only
 * objects when a `status` is present and says otherwise.
 */
export function assertSucceeded(response: unknown, description: string): void {
  const status = str(get(response, 'status'));
  if (status !== null && status !== 'STATUS_SUCCEEDED') {
    throw new RpcError('UPSTREAM_ERROR', `${description}: YouTube answered ${status}`);
  }
}
