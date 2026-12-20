/**
 * The names-only shape of a channel page: Task 42 §1.8, a measurement
 * instrument. Nothing in the sidecar calls it; `src/channel-shape.ts` does, for a
 * signed-in account this repository cannot capture.
 *
 * It answers "how does a signed-in channel header carry the subscribe and
 * notification state, and do members-only items appear". A raw response must
 * never leave the machine, so the output is built from an allow-list and holds
 * nothing else:
 *
 *   written   renderer, view-model and entity key names, as a path; enum-shaped
 *             values under enum-shaped keys (`BADGE_MEMBERS_ONLY`,
 *             `NOTIFICATIONS_ACTIVE`); booleans (`subscribed=true`); a state
 *             index, an integer below 100 under a key ending `stateId`, because
 *             the classic bell toggle says which of its `states[]` is on with
 *             `currentStateId` and nothing else; how many times each line occurred
 *   never     any other string (a title, a name, a handle, an id, a URL, a
 *             token, a description), any number, anything under the
 *             response-context block (visitor data lives there)
 *
 * A boolean cannot name anyone, and an enum is a constant of YouTube's, not the
 * viewer's. That is the whole argument for what is allowed, so a new rule here
 * has to be one of those two or it does not go in. `channel-shape.test.ts` feeds
 * it a tree full of identifying strings and fails if one comes out.
 */

import type { Json } from './tree.ts';

/** `BADGE_STYLE_TYPE_MEMBERS_ONLY`, `SPONSORSHIP_STAR`: upper snake case, never prose. */
const ENUM_VALUE = /^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)*$/;
/** Keys whose value is an enum. */
const ENUM_KEY = /(style|icon|imageName|iconName|type|state|variant|layout|kind|appearance|status|size|target|surface)$/i;
/**
 * Never an enum, whatever it looks like: an id, a URL, a token or params can be
 * upper case. (A name is kept out by ENUM_KEY instead, which names `imageName` and
 * `iconName` and no other `…Name`: a channel called `ABC` is upper snake case too.)
 */
const EXCLUDED_KEY = /(id|url|params?|token|tracking|key|data|text|title|label|content)$/i;
/** The one number written: an index into a toggle's `states[]`. */
const STATE_ID_KEY = /stateId$/i;
/** A path segment: a key that names a renderer, a view model, an entity or a command. */
const NAMED_KEY = /(Renderer|ViewModel|Model|Entity|Command|Endpoint|Action|Payload)$/;

/** In two pieces, as in `tools/check-text-files.ts`: the whole key in a tracked file reads as a raw capture. */
const RESPONSE_CONTEXT = 'response' + 'Context';
const SKIPPED = new Set([RESPONSE_CONTEXT, 'trackingParams', 'loggingDirectives', 'clickTrackingParams']);
const MAX_DEPTH = 60;
const MAX_PATH = 8;

/** One response's lines, `path [leaf]`, with their counts, in first-seen order. */
export function channelShapeLines(raw: Json): Map<string, number> {
  const lines = new Map<string, number>();
  const add = (line: string) => lines.set(line, (lines.get(line) ?? 0) + 1);

  function walk(node: Json, path: readonly string[], depth: number): void {
    if (depth > MAX_DEPTH || node === null || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const child of node) walk(child, path, depth + 1);
      return;
    }
    const here = path.slice(-MAX_PATH).join(' > ') || '(root)';
    for (const [key, value] of Object.entries(node)) {
      if (SKIPPED.has(key)) continue;
      if (typeof value === 'boolean') {
        add(`${here}  ${key}=${value}`);
      } else if (typeof value === 'string') {
        if (ENUM_KEY.test(key) && !EXCLUDED_KEY.test(key) && ENUM_VALUE.test(value)) add(`${here}  ${key}=${value}`);
      } else if (typeof value === 'number') {
        if (STATE_ID_KEY.test(key) && Number.isInteger(value) && value >= 0 && value < 100) add(`${here}  ${key}=${value}`);
      } else if (value !== null && typeof value === 'object') {
        if (NAMED_KEY.test(key)) {
          const next = [...path, key];
          add(next.slice(-MAX_PATH).join(' > '));
          walk(value, next, depth + 1);
        } else {
          walk(value, path, depth + 1);
        }
      }
    }
  }

  walk(raw, [], 0);
  return lines;
}

/** The whole dump: one section per labelled response. */
export function renderChannelShape(sections: readonly { label: string; raw: Json | null; error?: string }[]): string {
  const out: string[] = [
    '# rill channel shape (Task 42 §1.8): names, enums and booleans only.',
    '# No title, name, handle, id, URL, token, description or number is written.',
    '',
  ];
  for (const { label, raw, error } of sections) {
    out.push(`== ${label} ==`);
    if (error !== undefined) {
      out.push(`  (request failed: ${error})`);
    } else if (raw !== null) {
      for (const [line, count] of channelShapeLines(raw)) out.push(count > 1 ? `${line}  ×${count}` : line);
    }
    out.push('');
  }
  return `${out.join('\n')}\n`;
}

/**
 * A tab's slug from its `params`, without trusting the localised title: the
 * params are a base64 protobuf whose first field is the tab's path segment
 * (`videos`, `streams`, `playlists`). Null when it does not decode that way.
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
