/**
 * Addresses that did not play: `playback.open {refused: true}` (`protocol.md` §3.5,
 * `architecture.md` F71).
 *
 * The YouTube in here signs its addresses for whoever asked, as the real one does, so a test can
 * see not only that YouTube was asked again but by whom, and as which client. Asking again as the
 * same person is what F20 measured as useless.
 */

import { afterAll, beforeEach, describe, expect, test } from 'bun:test';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

import { hasCode } from '../src/errors.ts';
import { resetPlayerCache } from '../src/innertube/player.ts';
import { forgetPlayerResponse, getPlayerResponse } from '../src/innertube/player-response.ts';
import { executeAsProducer, refreshIdentity, type Identity, type PlayerClient, type Session } from '../src/innertube/session.ts';
import { madeUnder, openPlayback, type PlaybackDeps } from '../src/playback/resolve.ts';

const VIDEO = 'aqz-KE-bpKQ';
const NEXT = 'dQw4w9WgXcQ';
/** On the air, so what is answered for it is a playlist. */
const LIVE = 'aLiveStream';
/** Made for kids: `VISIONOS` will not play it and `IOS_PRODUCER` does (F72). */
const KIDS = 'madeForKids';

/** Long enough to have come from YouTube (F5). */
const visitorId = (who: string) => who.padEnd(558, '.');

const identity = (who: string): Identity =>
  ({
    context: { client: { clientName: 'MWEB', visitorData: visitorId(who), rolloutToken: `${who} token`, deviceExperimentId: `${who} device` } },
    user_agent: `${who} browser`,
  }) as Identity;

/** A `/player` answer whose addresses name [who] asked. Its 360p floor is `ANDROID`'s alone, as it was. */
function body(who: string, client: string, videoId: string, status = 'OK'): unknown {
  const url = (itag: number) => `https://r1.googlevideo.com/videoplayback?itag=${itag}&c=${client}&who=${encodeURIComponent(who)}&ip=203.0.113.7`;
  if (videoId === LIVE) {
    return {
      playabilityStatus: { status: 'OK' },
      streamingData: { adaptiveFormats: [{ itag: 136, mimeType: 'video/mp4; codecs="avc1.64002a"', height: 1080, url: url(136) }], hlsManifestUrl: `https://manifest.googlevideo.com/live?c=${client}&who=${who}` },
      videoDetails: { videoId, isLive: true },
    };
  }
  if (videoId === KIDS && client === 'VISIONOS') return { playabilityStatus: { status: 'UNPLAYABLE', reason: 'Not here' }, videoDetails: { videoId } };
  return {
    playabilityStatus: { status, ...(status === 'OK' ? {} : { reason: "Sign in to confirm you're not a bot" }) },
    streamingData: {
      adaptiveFormats: [
        { itag: 136, mimeType: 'video/mp4; codecs="avc1.64002a"', width: 1920, height: 1080, fps: 30, bitrate: 4_000_000, url: url(136) },
        { itag: 251, mimeType: 'audio/webm; codecs="opus"', audioQuality: 'AUDIO_QUALITY_MEDIUM', audioSampleRate: 48_000, audioChannels: 2, bitrate: 130_000, url: url(251) },
      ],
      ...(client === 'ANDROID' ? { formats: [{ itag: 18, mimeType: 'video/mp4; codecs="avc1.42001E, mp4a.40.2"', height: 360, url: url(18) }] } : {}),
    },
    videoDetails: { videoId, lengthSeconds: '634' },
  };
}

interface Asked extends Session {
  /** `<client> <video> as <who>`, in order. */
  readonly asked: string[];
  /** What one ask waits for before it is answered, by the same text. */
  readonly held: Map<string, Promise<void>>;
  /** The people YouTube takes for bots. */
  readonly bots: Set<string>;
}

function newSession(): Asked {
  const asked: string[] = [];
  const held = new Map<string, Promise<void>>();
  const bots = new Set<string>();
  const own = { ...identity('first'), player: { player_id: 'testplayer', signature_timestamp: 20662, decipher: (url: string) => url } };
  return {
    asked,
    held,
    bots,
    hasCookie: false,
    get visitorId() {
      return own.context.client.visitorData ?? null;
    },
    innertube: { session: own } as unknown as Session['innertube'],
    async execute(_endpoint, params = {}) {
      const client = (params['client'] ?? 'WEB') as PlayerClient;
      // Read before the wait, as youtubei.js does: a request keeps who it was sent as.
      const who = own.context.client.visitorData!.replace(/\.+$/, '');
      const line = `${client} ${String(params['videoId'])} as ${who}`;
      asked.push(line);
      await held.get(line);
      return body(who, client, String(params['videoId']), bots.has(who) ? 'LOGIN_REQUIRED' : 'OK');
    },
  };
}

/** `<client> <who>`, as the stream server reads it off an address. */
const askerOf = (address: string) => {
  const query = new URL(address).searchParams;
  return `${query.get('c')} ${query.get('who')}`;
};

interface Outside extends Pick<PlaybackDeps, 'refreshIdentity' | 'askStreamServer'> {
  minted: () => number;
  /** Whose addresses the stream server refuses, by [askerOf]. */
  readonly refused: Set<string>;
  /** Whose it was asked about, in order. */
  readonly shown: string[];
}

/**
 * The two trips a refused open makes, replaced: the real refresh's to YouTube, where each one is
 * somebody new, and the one to the stream server.
 */
function newcomers(...names: string[]): Outside {
  let minted = 0;
  const refused = new Set<string>();
  const shown: string[] = [];
  return {
    minted: () => minted,
    refused,
    shown,
    askStreamServer: async (address) => {
      shown.push(askerOf(address));
      return refused.has(askerOf(address)) ? 403 : 206;
    },
    refreshIdentity: (session) =>
      refreshIdentity(session, async () => {
        const name = names[minted];
        minted += 1;
        if (name === undefined) throw new Error('offline');
        return identity(name);
      }),
  };
}

const whoFor = (source: { variants: Array<{ videoUrl: string; audioUrl: string | null }> }) =>
  source.variants.flatMap((v) => [v.videoUrl, v.audioUrl]).map((url) => new URL(url!).searchParams.get('who'));
const askersOf = (source: { variants: Array<{ videoUrl: string; audioUrl: string | null }> }) =>
  source.variants.flatMap((v) => [v.videoUrl, v.audioUrl]).map((url) => askerOf(url!));

beforeEach(() => {
  resetPlayerCache();
  forgetPlayerResponse();
});

describe('playback.open {refused: true}', () => {
  const ytDlpPath = 'yt-dlp-does-not-exist';

  test('without it, asking again answers the same addresses, which is why Try again did not help', async () => {
    const session = newSession();
    const people = newcomers('second');
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO });
    const again = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO });

    expect(whoFor(again)).toEqual(['first', 'first']);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as first`]);
    expect(people.minted()).toBe(0);
    // MUTATION: check every open, and every video waits for a request it does not need.
    expect(people.shown).toEqual([]);
  });

  test('with it, YouTube is asked again by someone new', async () => {
    // MUTATION: drop `forgetStreamAnswers()` in `askAsSomeoneNew` and the refused addresses come
    // back out of the cache; drop the refresh and they are asked for by the same person.
    const session = newSession();
    const people = newcomers('second');
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO });
    const again = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });

    expect(whoFor(again)).toEqual(['second', 'second']);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as first`, `VISIONOS ${VIDEO} as second`]);
    // And from there on it is that person's answers that are kept.
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO });
    expect(session.asked).toHaveLength(2);
    expect(people.minted()).toBe(1);
  });

  test('what was preloaded for the next video goes with it: it was the person who was refused', async () => {
    // MUTATION: forget this video's answers alone, and the next video opens on refused addresses.
    const session = newSession();
    const people = newcomers('second');
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO });
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT, preload: true });
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });
    const next = await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT });

    expect(whoFor(next)).toEqual(['second', 'second']);
  });

  test('an answer still on the wire is neither joined nor kept', async () => {
    // MUTATION: drop the `inFlight.get(key) === request` test around the cache write, and the old
    // person's answer, landing last, is what the next open gets.
    const session = newSession();
    const people = newcomers('second');
    const line = `VISIONOS ${NEXT} as first`;
    let answer = () => {};
    session.held.set(line, new Promise((resolve) => (answer = resolve)));
    const slow = openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT, preload: true });
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });

    // Not joined: this one does not wait for the slow answer.
    expect(whoFor(await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT }))).toEqual(['second', 'second']);
    answer();
    await slow;
    expect(whoFor(await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT }))).toEqual(['second', 'second']);
  });

  test('the answers a watch is reported through stay', async () => {
    // MUTATION: clear the whole cache instead, and the report asks the signed-in session again.
    const session = newSession();
    await getPlayerResponse(session, VIDEO, 'WEB');
    await openPlayback({ session, ytDlpPath, ...newcomers('second') }, { videoId: VIDEO, refused: true });
    await getPlayerResponse(session, VIDEO, 'WEB');

    expect(session.asked.filter((line) => line.startsWith('WEB '))).toHaveLength(1);
  });

  test('the new identity is the one retry: a refusal of it is believed', async () => {
    // MUTATION: drop `identityIsNew` in `tierVisionOs` and a throttled connection, which refuses
    // everybody, gets two more requests for a third person out of every refused open.
    const session = newSession();
    session.bots.add('second');
    const people = newcomers('second', 'third');
    const failure = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true }).then(
      () => null,
      (error: unknown) => error,
    );

    expect(hasCode(failure, 'RATE_LIMITED')).toBe(true);
    expect(people.minted()).toBe(1);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as second`, `IOS_PRODUCER ${VIDEO} as second`, `ANDROID ${VIDEO} as second`]);
  });

  test('with nobody new to be had it still asks again, as who it was', async () => {
    const session = newSession();
    await openPlayback({ session, ytDlpPath }, { videoId: VIDEO });
    const again = await openPlayback({ session, ytDlpPath, ...newcomers() }, { videoId: VIDEO, refused: true });

    expect(whoFor(again)).toEqual(['first', 'first']);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as first`, `VISIONOS ${VIDEO} as first`]);
  });

  test('a newcomer who is refused too makes way for another, before mpv has to meet it', async () => {
    // MUTATION: answer the newcomer's addresses unchecked, as this did until 2026-12-24.
    const session = newSession();
    const people = newcomers('second', 'third', 'fourth');
    people.refused.add('VISIONOS second');
    const again = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });

    expect(askersOf(again)).toEqual(['VISIONOS third', 'VISIONOS third']);
    expect(people.shown).toEqual(['VISIONOS second', 'VISIONOS third']);
    expect(people.minted()).toBe(2);
  });

  test('only a 403 is a refusal: on anything else mpv has the last word', async () => {
    // MUTATION: take every status but 206 for one, and a stream server that is slow or down costs
    // three identities and the quality.
    const answers: Array<() => Promise<number>> = [async () => 404, async () => 503, async () => Promise.reject(new Error('timed out'))];
    for (const askStreamServer of answers) {
      resetPlayerCache();
      forgetPlayerResponse();
      const people = newcomers('second', 'third');
      const again = await openPlayback({ session: newSession(), ytDlpPath, ...people, askStreamServer }, { videoId: VIDEO, refused: true });

      expect(askersOf(again)).toEqual(['VISIONOS second', 'VISIONOS second']);
      expect(people.minted()).toBe(1);
    }
  });
});

describe('when everybody is refused as VISIONOS', () => {
  const ytDlpPath = 'yt-dlp-does-not-exist';
  const everybody = (): Outside => {
    const people = newcomers('second', 'third', 'fourth', 'fifth');
    for (const who of ['first', 'second', 'third', 'fourth']) people.refused.add(`VISIONOS ${who}`);
    return people;
  };

  test('three are tried, and the last of them asks as another client', async () => {
    // MUTATION: take the `IOS_PRODUCER` tier out and nothing plays: STREAM_UNAVAILABLE. Or have
    // `/player`'s `OK` believed (drop the check), and the ladder never leaves tier 1.
    const session = newSession();
    const people = everybody();
    const source = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });

    expect(askersOf(source)).toEqual(['IOS_PRODUCER fourth', 'IOS_PRODUCER fourth']);
    expect(source.transport).toBe('plain');
    expect(session.asked).toEqual([
      `VISIONOS ${VIDEO} as second`,
      `VISIONOS ${VIDEO} as third`,
      `VISIONOS ${VIDEO} as fourth`,
      `IOS_PRODUCER ${VIDEO} as fourth`,
    ]);
    expect(people.shown).toEqual(['VISIONOS second', 'VISIONOS third', 'VISIONOS fourth', 'IOS_PRODUCER fourth']);
  });

  test('the next video opens as that client at once, with nobody new and nothing checked', async () => {
    // MUTATION: drop `turnedAway` and it is answered with addresses that do not play, every time.
    const session = newSession();
    const people = everybody();
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });
    const checked = people.shown.length;
    const next = await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT });

    expect(askersOf(next)).toEqual(['IOS_PRODUCER fourth', 'IOS_PRODUCER fourth']);
    expect(people.minted()).toBe(3);
    expect(people.shown).toHaveLength(checked);
    // `VISIONOS` is still asked, once: what a video is (a premiere, live) and its captions are its answer's.
    expect(session.asked.slice(-2)).toEqual([`VISIONOS ${NEXT} as fourth`, `IOS_PRODUCER ${NEXT} as fourth`]);
  });

  test('a live stream stays with VISIONOS: they are served its playlist', async () => {
    // MUTATION: decline by who asks alone, and a live stream goes to a client nobody tried one on.
    const session = newSession();
    const deps = { session, ytDlpPath, ...everybody(), fetchText: async () => 'not a playlist, so it is opened whole' };
    await openPlayback(deps, { videoId: VIDEO, refused: true });
    const live = await openPlayback(deps, { videoId: LIVE });

    expect(live.transport).toBe('hls');
    expect(askerOf(live.variants[0]!.videoUrl)).toBe('VISIONOS fourth');
    expect(session.asked).not.toContain(`IOS_PRODUCER ${LIVE} as fourth`);
  });

  test('a video VISIONOS will not play does not make it forgotten', async () => {
    // MUTATION: drop `turnedAway.add` from `mint` in `tierVisionOs`. Its retry brings somebody new for
    // any answer that is not OK, and the next video is answered with addresses nobody has checked.
    const session = newSession();
    const people = everybody();
    people.refused.add('VISIONOS fifth');
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });
    const kids = await openPlayback({ session, ytDlpPath, ...people }, { videoId: KIDS });
    const next = await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT });

    expect(askersOf(kids)).toEqual(['IOS_PRODUCER fifth', 'IOS_PRODUCER fifth']);
    expect(askersOf(next)).toEqual(['IOS_PRODUCER fifth', 'IOS_PRODUCER fifth']);
  });

  test('and somebody who is let in has the full ladder back, for every video after that', async () => {
    // MUTATION: remember the refusal by the session and not by who was refused.
    const session = newSession();
    const people = everybody();
    await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });
    const again = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });
    const next = await openPlayback({ session, ytDlpPath, ...people }, { videoId: NEXT });

    expect(askersOf(again)).toEqual(['VISIONOS fifth', 'VISIONOS fifth']);
    expect(askersOf(next)).toEqual(['VISIONOS fifth', 'VISIONOS fifth']);
  });

  test('somebody let in meanwhile is not remembered as the one who was refused', async () => {
    // MUTATION: remember whoever the session is by the time the stream server has answered.
    const session = newSession();
    const people = newcomers('second', 'third', 'fourth', 'fifth');
    for (const who of ['second', 'third', 'fourth']) people.refused.add(`VISIONOS ${who}`);
    let other: Promise<unknown> | null = null;
    const askStreamServer = async (address: string) => {
      // While this answer is waited for, another video is refused as well, and the fifth is let in.
      if (askerOf(address) === 'VISIONOS fourth') await (other ??= openPlayback(deps, { videoId: NEXT, refused: true }));
      return people.askStreamServer!(address);
    };
    const deps: PlaybackDeps = { session, ytDlpPath, ...people, askStreamServer };
    await openPlayback(deps, { videoId: VIDEO, refused: true });

    expect(askersOf(await openPlayback(deps, { videoId: NEXT }))).toEqual(['VISIONOS fifth', 'VISIONOS fifth']);
  });

  test('with nobody new to be had it does not ask three times as the same one', async () => {
    // MUTATION: drop `isNew` from the loop's condition.
    const session = newSession();
    const people = newcomers();
    people.refused.add('VISIONOS first');
    const source = await openPlayback({ session, ytDlpPath, ...people }, { videoId: VIDEO, refused: true });

    expect(askersOf(source)).toEqual(['IOS_PRODUCER first', 'IOS_PRODUCER first']);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as first`, `IOS_PRODUCER ${VIDEO} as first`]);
  });

  /** A yt-dlp that is refused like everybody else and does not say so, which is what the real one did. */
  const folder = mkdtempSync(join(tmpdir(), 'refused-ytdlp-'));
  afterAll(() => rmSync(folder, { recursive: true, force: true }));
  function refusedYtDlp(): string {
    const windows = process.platform === 'win32';
    const script = join(folder, 'stub.mjs');
    const binary = join(folder, windows ? 'stub.cmd' : 'stub.sh');
    const url = 'https://r1.googlevideo.com/videoplayback?itag=18&c=VISIONOS&who=yt-dlp';
    writeFileSync(script, `process.stdout.write(JSON.stringify({ duration: 634, url: '${url}', vcodec: 'avc1.42001E', acodec: 'mp4a.40.2', height: 360 }));`);
    writeFileSync(binary, windows ? `@echo off\r\n"${process.execPath}" "${script}" %*\r\n` : `#!/bin/sh\nexec "${process.execPath}" "${script}" "$@"\n`);
    chmodSync(binary, 0o755);
    return binary;
  }

  test('no tier hands on an address that is refused, yt-dlp and the 360p floor included', async () => {
    // MUTATION: take `unlessRefused` off any of the three and its refused address is the answer.
    const session = newSession();
    const people = everybody();
    for (const asker of ['IOS_PRODUCER fourth', 'VISIONOS yt-dlp', 'ANDROID fourth']) people.refused.add(asker);
    const failure = await openPlayback({ session, ytDlpPath: refusedYtDlp(), ...people }, { videoId: VIDEO, refused: true }).then(
      () => null,
      (error: unknown) => error,
    );

    expect(hasCode(failure, 'STREAM_UNAVAILABLE')).toBe(true);
    expect(people.shown.slice(3)).toEqual(['IOS_PRODUCER fourth', 'VISIONOS yt-dlp', 'ANDROID fourth']);
  });
});

describe('IOS_PRODUCER, which youtubei.js does not know', () => {
  /** One request through [executeAsProducer], with [answer] for YouTube. */
  async function ask(answer: Response): Promise<{ url: string; headers: Headers; body: Record<string, unknown>; said: unknown }> {
    const real = globalThis.fetch;
    let sent: [string, RequestInit] | null = null;
    globalThis.fetch = Object.assign(async (url: string, init: RequestInit) => ((sent = [url, init]), answer), real) as typeof fetch;
    try {
      const context = identity('first').context;
      Object.assign(context.client, { browserName: 'Chrome', browserVersion: '120.0', configInfo: { appInstallData: 'a browser' } });
      const said = await executeAsProducer(context, '/player', { videoId: VIDEO, client: 'IOS_PRODUCER' });
      const [url, init] = sent!;
      return { url, headers: new Headers(init.headers), body: JSON.parse(init.body as string) as Record<string, unknown>, said };
    } finally {
      globalThis.fetch = real;
    }
  }

  test('is asked as the person the session is, on another device', async () => {
    // MUTATION: send a context of its own, and a new identity would change nothing here.
    const { url, headers, body: sent, said } = await ask(Response.json({ answered: true }));

    expect(url).toStartWith('https://www.youtube.com/youtubei/v1/player?');
    expect(sent['videoId']).toBe(VIDEO);
    const { client } = sent['context'] as { client: Record<string, unknown> };
    expect(client).toMatchObject({ clientName: 'IOS_PRODUCER', visitorData: visitorId('first'), rolloutToken: 'first token', deviceExperimentId: 'first device' });
    for (const browser of ['browserName', 'browserVersion', 'configInfo']) expect(client).not.toHaveProperty(browser);
    expect(headers.get('x-goog-visitor-id')).toBe(visitorId('first'));
    expect(headers.has('cookie')).toBe(false);
    // Our own field, which YouTube has no business with.
    expect(sent).not.toHaveProperty('client');
    expect(said).toEqual({ answered: true });
  });

  test('an HTTP error is an error, and the ladder goes on', async () => {
    // MUTATION: drop the `ok` check, and an error page is read as an answer with nothing in it.
    const failure = await ask(new Response('{}', { status: 400 })).then(
      () => null,
      (error: unknown) => error,
    );
    expect(hasCode(failure, 'UPSTREAM_ERROR')).toBe(true);
  });
});

describe('refreshIdentity', () => {
  test('replaces everything a session says about itself, not the visitor id alone', async () => {
    // MUTATION: assign `context.client.visitorData` only, as this did until 2026-12-24.
    const session = newSession();
    const own = session.innertube.session;
    await refreshIdentity(session, async (client) => {
      expect(String(client)).toBe('MWEB');
      return identity('second');
    });

    expect(own.context).toEqual(identity('second').context);
    expect(own.user_agent).toBe('second browser');
    expect(session.visitorId).toBe(visitorId('second'));
  });

  test('a fabricated visitor id is refused, and who it was stays', async () => {
    const session = newSession();
    const fabricated = identity('second');
    fabricated.context.client.visitorData = 'short';

    await expect(refreshIdentity(session, async () => fabricated)).rejects.toThrow('fabricated');
    expect(session.visitorId).toBe(visitorId('first'));
  });

  test('never the signed-in session: its identity is the account (F7)', async () => {
    const session = { ...newSession(), hasCookie: true };
    let asked = false;
    const failure = refreshIdentity(session, async () => {
      asked = true;
      return identity('second');
    });

    await expect(failure).rejects.toThrow('anonymous');
    expect(asked).toBe(false);
  });
});

test('madeUnder reads an address for the log, and survives one that is none', () => {
  expect(madeUnder('https://r1.googlevideo.com/videoplayback?fexp=1,2&ip=203.0.113.7')).toEqual({ fexp: '1,2', ip: '203.0.113.7' });
  expect(madeUnder('data:application/vnd.apple.mpegurl;base64,AA==')).toEqual({ fexp: 'none', ip: null });
  expect(madeUnder(null)).toEqual({ fexp: 'none', ip: null });
});

test('the real server: the flag reaches the ladder, whoever asks next is a newcomer, and then another client', async () => {
  // MUTATION: leave `refused` out of `openParams` in `rpc/server.ts`, or have `refreshIdentity` keep
  // the old context, and the third answer is signed for the first person. Send `IOS_PRODUCER` through
  // youtubei.js, and the last video does not open: it refuses the name.
  //
  // Over `tools/fake-live`: youtubei.js, the session, the handler and the ladder are the shipped
  // ones, and the addresses name the client and the rollout token they were asked for with.
  const ordinary = { title: 'Refused', announced: null, starts: 0, file: { id: 'anOrdinary0', seconds: 120 } };
  const video = { id: 'fakeRefuse1', ...ordinary };
  const never = { id: 'fakeRefuse4', ...ordinary };
  const shown: string[] = [];
  const streams = Bun.serve({
    port: 0,
    hostname: '127.0.0.1',
    fetch(request) {
      const signed = new URL(request.url).searchParams;
      shown.push(`${signed.get('v')} ${signed.get('c')} ${request.headers.get('range')}`);
      return new Response(null, { status: signed.get('v') === never.id && signed.get('c') === 'VISIONOS' ? 403 : 206 });
    },
  });
  const child = spawn('bun', ['--preload', join(import.meta.dir, '../../tools/fake-live/youtube.ts'), join(import.meta.dir, '../src/main.ts')], {
    env: {
      ...process.env,
      FAKE_LIVE_VIDEOS: JSON.stringify([video, never]),
      FAKE_LIVE_MEDIA: `http://127.0.0.1:${streams.port}`,
      YT_DLP_PATH: 'yt-dlp-does-not-exist',
      SIDECAR_LOG_LEVEL: 'info',
    },
  });
  let log = '';
  child.stderr.on('data', (chunk) => (log += String(chunk)));
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();

  let id = 0;
  async function askedBy(params: Record<string, unknown> = {}, client = 'VISIONOS'): Promise<string | null> {
    id += 1;
    child.stdin.write(`${JSON.stringify({ id, method: 'playback.open', params: { videoId: video.id, preload: true, ...params } })}\n`);
    for (;;) {
      const { value, done } = await lines.next();
      if (done) throw new Error(`the sidecar ended:\n${log}`);
      const answer = JSON.parse(value as string) as { id?: number; result?: { variants: Array<{ videoUrl: string }> }; error?: unknown };
      if (answer.id !== id) continue;
      if (!answer.result) throw new Error(JSON.stringify(answer.error));
      const signed = new URL(answer.result.variants[0]!.videoUrl).searchParams;
      expect(signed.get('c')).toBe(client);
      return signed.get('who');
    }
  }

  try {
    const first = await askedBy();
    expect(first).toBeTruthy();
    expect(await askedBy()).toBe(first);
    const second = await askedBy({ refused: true });
    expect(second).toBeTruthy();
    expect(second).not.toBe(first);

    const last = await askedBy({ videoId: never.id, refused: true }, 'IOS_PRODUCER');
    expect(last).toBeTruthy();
    expect(last).not.toBe(second);
    // The way every player asks: a request for two bytes would have been served (F71).
    expect(shown).toEqual([
      'fakeRefuse1 VISIONOS bytes=0-',
      ...Array.from({ length: 3 }, () => 'fakeRefuse4 VISIONOS bytes=0-'),
      'fakeRefuse4 IOS_PRODUCER bytes=0-',
    ]);

    // Ended rather than killed: the last lines of the log are still on their way.
    child.stdin.end();
    await once(child, 'close');
    expect(log).toMatch(/fakeRefuse1: its addresses did not play \(fexp=51000001,51000002, \d+ s old\); asking again as someone new/);
    expect(log).toContain('fakeRefuse1: the new addresses are signed for the same IP address');
    // The viewer's own address is compared and never written down.
    expect(log).not.toContain('203.0.113.7');
  } finally {
    child.kill();
    await streams.stop(true);
  }
  // The first `bun run` of a checkout takes a while to read youtubei.js.
}, 120_000);
