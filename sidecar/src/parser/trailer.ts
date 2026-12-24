/**
 * The host's trailer on a stream that has not started: its video id, and nothing else.
 *
 * YouTube ships the trailer's own player answer inside the stream's, at
 * `playabilityStatus.errorScreen.ypcTrailerRenderer.playerResponse`, as a protobuf in base64url
 * text with the trailer's stream addresses in it. **Those addresses go no further than this
 * file** (hard invariant 2): the app opens the id through `playback.open` like any other video.
 *
 * The id is read by its path: field 11 is that answer's `videoDetails`, and field 1 in it the
 * `videoId`. Measured on one stream's 31 answers, 2026-12-23 (`architecture.md` F70). The waiting
 * stream's own id is in there as well, and earlier, so the first thing that looks like an id is
 * the wrong one.
 *
 * Null for no trailer and for anything that does not read exactly like that.
 */

import { messageOf } from '../errors.ts';
import { logger } from '../log.ts';
import { decodeBase64Url, readMessage } from './protobuf.ts';
import { get, str, type Json } from './tree.ts';

const log = logger('parser/trailer');

const VIDEO_DETAILS = 11;
const VIDEO_ID = 1;

/** What a field holds, if the message has exactly one of it and it is not a number. */
function only(message: Buffer, field: number): Buffer {
  const found = readMessage(message).filter((entry) => entry.field === field);
  if (found.length !== 1 || !found[0]!.bytes) throw new Error(`expected one field ${field}, found ${found.length}`);
  return found[0]!.bytes;
}

export function trailerVideoId(body: Json): string | null {
  const encoded = str(get(body, 'playabilityStatus', 'errorScreen', 'ypcTrailerRenderer', 'playerResponse'));
  if (encoded === null) return null;
  try {
    const id = only(only(decodeBase64Url(encoded), VIDEO_DETAILS), VIDEO_ID).toString('latin1');
    if (!/^[\w-]{11}$/.test(id)) throw new Error('that is not a video id');
    if (id === str(get(body, 'videoDetails', 'videoId'))) throw new Error("that is the stream's own id");
    return id;
  } catch (error) {
    // The reason and never the content: the message holds stream addresses.
    log.warn(`a trailer that could not be read: ${messageOf(error)}`);
    return null;
  }
}
