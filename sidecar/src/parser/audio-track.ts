/**
 * What an adaptive audio format says about its track — Task 39, `architecture.md` F65.
 *
 * Two sources, read together. `audioTrack` (`id`, `displayName`, `audioIsDefault`, and
 * `isAutoDubbed` on an AI dub) names the track; `xtags` says what kind it is (`acont`:
 * `original`, `dubbed`, `dubbed-auto`) and its language (`lang`). `xtags` arrives twice and
 * the two agreed on every format measured: as plain text in the URL (`acont=original:lang=en-US`)
 * and as a base64url protobuf field on the format, which is the only copy on an `ANDROID`
 * response, whose adaptive formats carry no URL at all. The URL is read first, the field after.
 *
 * Hard invariant 4 in miniature: nothing here throws. A malformed `xtags` is no `xtags`.
 */

import type { PlayerAudioTrack } from '../types.ts';
import { decodeBase64Url, readMessage } from './protobuf.ts';
import { isObject, str, type JsonObject } from './tree.ts';

/** `acont=original:lang=en-US` → `{acont: 'original', lang: 'en-US'}`. */
export function parseXtagsText(text: string | null): Record<string, string> | null {
  if (!text) return null;
  const out: Record<string, string> = {};
  for (const part of text.split(':')) {
    const equals = part.indexOf('=');
    if (equals <= 0) continue;
    out[part.slice(0, equals)] = part.slice(equals + 1);
  }
  return Object.keys(out).length > 0 ? out : null;
}

/** The `xtags` query parameter of a format's address: a plain URL, or a `signatureCipher`'s `url`. */
function xtagsFromAddress(address: string | null): Record<string, string> | null {
  if (!address) return null;
  try {
    const url = /^https?:\/\//i.test(address) ? new URL(address) : new URL(new URLSearchParams(address).get('url') ?? '');
    return parseXtagsText(url.searchParams.get('xtags'));
  } catch {
    return null;
  }
}

/**
 * The format's own `xtags` field: base64url protobuf, a repeated message (field 1) of
 * `{1: key, 2: value}` strings. Anything that does not read as exactly that answers null.
 */
export function decodeXtagsField(encoded: string | null): Record<string, string> | null {
  if (!encoded) return null;
  try {
    const out: Record<string, string> = {};
    for (const entry of readTexts(decodeBase64Url(encoded))) {
      if (entry.field !== 1) continue;
      let key: string | null = null;
      let value: string | null = null;
      for (const part of readTexts(entry.bytes)) {
        if (part.field === 1) key = part.bytes.toString('utf8');
        if (part.field === 2) value = part.bytes.toString('utf8');
      }
      if (key) out[key] = value ?? '';
    }
    return Object.keys(out).length > 0 ? out : null;
  } catch {
    return null;
  }
}

/** A message of texts and messages only, which is all `xtags` holds; a number in it throws. */
function readTexts(message: Buffer): Array<{ field: number; bytes: Buffer }> {
  return readMessage(message).map(({ field, bytes }) => {
    if (!bytes) throw new Error('a number where a text belongs');
    return { field, bytes };
  });
}

/**
 * The track an adaptive audio format belongs to, or null when it names none (a single-track
 * video's formats carry no `audioTrack` at all, measured on `dQw4w9WgXcQ`).
 */
export function parseAudioTrack(entry: JsonObject, address: string | null): PlayerAudioTrack | null {
  const track = entry['audioTrack'];
  if (!isObject(track)) return null;
  const id = str(track['id']);
  if (!id) return null;

  const xtags = xtagsFromAddress(address) ?? decodeXtagsField(str(entry['xtags']));
  // `isAutoDubbed` is on the AI dubs and on nothing else; it stands in for a missing `xtags`.
  const content = xtags?.['acont'] ?? (track['isAutoDubbed'] === true ? 'dubbed-auto' : null);

  return {
    id,
    displayName: str(track['displayName']),
    isDefault: track['audioIsDefault'] === true,
    content,
    language: xtags?.['lang'] ?? null,
  };
}
