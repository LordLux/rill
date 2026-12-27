/**
 * Links inside YouTube's text: what an address really is, behind the redirect YouTube wraps
 * it in and the "..." it cuts the visible text at.
 */

import { text } from './text.ts';
import { get, isObject, str, type Json } from './tree.ts';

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

/** Text that is an address YouTube cut short: `https://example.test/some/lo...`. */
const CUT_ADDRESS = /^(?:https?:\/\/|www\.)\S*(?:\.\.\.|…)$/i;

/**
 * {@link text}, with every address whole. YouTube shows a long link as its first few dozen
 * characters and `...`, and only the run's endpoint still has the rest: a client that links
 * the text it was given opens an address that does not exist.
 */
export function textWithWholeLinks(value: unknown): string | null {
  const runs = isObject(value) ? value['runs'] : null;
  if (!Array.isArray(runs)) return text(value);
  return text({ runs: runs.map((run) => wholeLink(run as Json)) });
}

function wholeLink(run: Json): Json {
  const shown = str(get(run, 'text'));
  if (shown === null || !CUT_ADDRESS.test(shown)) return run;
  const endpoint = get(run, 'navigationEndpoint');
  const target = str(get(endpoint, 'urlEndpoint', 'url')) ?? str(get(endpoint, 'commandMetadata', 'webCommandMetadata', 'url'));
  const whole = target === null ? null : unwrapRedirect(target);
  return whole === null ? run : { text: whole };
}
