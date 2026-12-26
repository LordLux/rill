#!/usr/bin/env bun
/**
 * Names-only dump of a channel page as the signed-in account sees it — Task 42
 * §1.8, `bun run channel-shape <label> <channel>`, where the channel is an `@handle`, a
 * link or a `UC…` id.
 *
 * Reads `YT_COOKIE`, checks the session is really signed in (`verifyAuth`: a
 * degraded cookie is anonymous to YouTube and would measure nothing), then
 * fetches the channel's header page, every tab it offers except Store and
 * Shorts, and its About panel, and writes the names-only shape of each
 * (`parser/channel-shape.ts` has what is and is not written) to
 * `%TEMP%\rill-channel-shape-<label>-<time>.txt`. The path goes to stderr.
 *
 * `<label>` is yours (`subscribed`, `not-subscribed`): the file names no channel.
 * Run it once on a channel you subscribe to and once on one you do not, then read
 * both files before you send them.
 */

import { writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createSession, verifyAuth } from './innertube/session.ts';
import { logger } from './log.ts';
import { channelTarget, renderChannelShape, tabSlugFromParams } from './parser/channel-shape.ts';
import { get, isObject, str, type Json } from './parser/tree.ts';

const log = logger('channel-shape');

const SKIPPED_TABS = new Set(['store', 'shorts', 'courses', 'membership']);

async function main(): Promise<number> {
  const [label, target] = process.argv.slice(2);
  if (!label || !target || !/^[a-z0-9-]{1,40}$/.test(label)) {
    log.error('usage: bun run channel-shape <label> <channel>');
    log.error('  <label>    subscribed or not-subscribed: whether you are subscribed to it (a-z, 0-9, -)');
    log.error('  <channel>  a handle (with its @, quote it in PowerShell), a channel link, or a UC… id');
    if (label && !target) log.error(`for example: bun run channel-shape subscribed ${channelTarget(label)}`);
    return 64;
  }
  const cookie = process.env.YT_COOKIE;
  if (!cookie) {
    log.error('YT_COOKIE is not set: this dump is of the signed-in view');
    return 1;
  }
  const session = await createSession({ clientType: 'WEB', cookie });
  const { state } = await verifyAuth(session);
  if (state !== 'authenticated') {
    log.error(`session is ${state}, not signed in: nothing written`);
    return 1;
  }

  let browseId: string | null = /^UC[\w-]{22}$/.test(target) ? target : null;
  if (browseId === null) {
    const resolved = (await session.execute('/navigation/resolve_url', { url: channelTarget(target) })) as Json;
    browseId = str(get(resolved, 'endpoint', 'browseEndpoint', 'browseId'));
    if (browseId === null || !browseId.startsWith('UC')) {
      log.error('that link did not resolve to a channel');
      return 1;
    }
  }

  const sections: { label: string; raw: Json | null; error?: string }[] = [];
  const fetch = async (sectionLabel: string, params: Record<string, unknown>): Promise<Json | null> => {
    try {
      const raw = (await session.execute('/browse', params)) as Json;
      sections.push({ label: sectionLabel, raw });
      return raw;
    } catch (error) {
      sections.push({ label: sectionLabel, raw: null, error: error instanceof Error ? error.name : 'unknown' });
      return null;
    }
  };

  const home = await fetch('header page', { browseId });
  const tabs = get(home, 'contents', 'twoColumnBrowseResultsRenderer', 'tabs');
  if (Array.isArray(tabs)) {
    for (const [index, tab] of tabs.entries()) {
      if (!isObject(tab)) continue;
      const renderer = get(tab, 'tabRenderer');
      const params = str(get(renderer, 'endpoint', 'browseEndpoint', 'params'));
      if (!params || get(renderer, 'selected') === true) continue;
      const slug = tabSlugFromParams(params) ?? `tab${index}`;
      if (SKIPPED_TABS.has(slug)) continue;
      await fetch(`tab ${slug}`, { browseId, params });
    }
  }

  // The About panel: the continuation behind the header description's "more".
  const description = get(home, 'header', 'pageHeaderRenderer', 'content', 'pageHeaderViewModel', 'description');
  const token = JSON.stringify(description ?? null).match(/"continuationCommand":\{"token":"([^"]+)"/)?.[1];
  if (token) await fetch('about', { continuation: token });

  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '');
  const path = join(tmpdir(), `rill-channel-shape-${label}-${stamp}.txt`);
  writeFileSync(path, renderChannelShape(sections), 'utf8');
  log.info(`channel shape written: ${path} — read it before you send it`);
  return 0;
}

process.exit(await main());
