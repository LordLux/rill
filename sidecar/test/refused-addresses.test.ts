/**
 * Addresses that did not play: `playback.open {refused: true}` (`protocol.md` §3.5,
 * `architecture.md` F71).
 *
 * The YouTube in here signs its addresses for whoever asked, as the real one does, so a test can
 * see not only that YouTube was asked again but by whom. Asking again as the same person is what
 * F20 measured as useless.
 */

import { beforeEach, describe, expect, test } from 'bun:test';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

import { hasCode } from '../src/errors.ts';
import { resetPlayerCache } from '../src/innertube/player.ts';
import { forgetPlayerResponse, getPlayerResponse } from '../src/innertube/player-response.ts';
import { refreshIdentity, type Identity, type PlayerClient, type Session } from '../src/innertube/session.ts';
import { madeUnder, openPlayback, type PlaybackDeps } from '../src/playback/resolve.ts';

const VIDEO = 'aqz-KE-bpKQ';
const NEXT = 'dQw4w9WgXcQ';

/** Long enough to have come from YouTube (F5). */
const visitorId = (who: string) => who.padEnd(558, '.');

const identity = (who: string): Identity =>
  ({
    context: { client: { clientName: 'MWEB', visitorData: visitorId(who), rolloutToken: `${who} token`, deviceExperimentId: `${who} device` } },
    user_agent: `${who} browser`,
  }) as Identity;

/** A `/player` answer whose addresses name [who] asked. */
function body(who: string, client: string, status = 'OK'): unknown {
  const url = (itag: number) => `https://r1.googlevideo.com/videoplayback?itag=${itag}&c=${client}&who=${encodeURIComponent(who)}&ip=203.0.113.7`;
  return {
    playabilityStatus: { status, ...(status === 'OK' ? {} : { reason: "Sign in to confirm you're not a bot" }) },
    streamingData: {
      adaptiveFormats: [
        { itag: 136, mimeType: 'video/mp4; codecs="avc1.64002a"', width: 1920, height: 1080, fps: 30, bitrate: 4_000_000, url: url(136) },
        { itag: 251, mimeType: 'audio/webm; codecs="opus"', audioQuality: 'AUDIO_QUALITY_MEDIUM', audioSampleRate: 48_000, audioChannels: 2, bitrate: 130_000, url: url(251) },
      ],
    },
    videoDetails: { videoId: VIDEO, lengthSeconds: '634' },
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
      return body(who, client, bots.has(who) ? 'LOGIN_REQUIRED' : 'OK');
    },
  };
}

/** The real refresh with only its trip to YouTube replaced. Each one is somebody new. */
function newcomers(...names: string[]): Pick<PlaybackDeps, 'refreshIdentity'> & { minted: () => number } {
  let minted = 0;
  return {
    minted: () => minted,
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
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as second`, `ANDROID ${VIDEO} as second`]);
  });

  test('with nobody new to be had it still asks again, as who it was', async () => {
    const session = newSession();
    await openPlayback({ session, ytDlpPath }, { videoId: VIDEO });
    const again = await openPlayback({ session, ytDlpPath, ...newcomers() }, { videoId: VIDEO, refused: true });

    expect(whoFor(again)).toEqual(['first', 'first']);
    expect(session.asked).toEqual([`VISIONOS ${VIDEO} as first`, `VISIONOS ${VIDEO} as first`]);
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

test('the real server: the flag reaches the ladder, and whoever asks next is a newcomer', async () => {
  // MUTATION: leave `refused` out of `openParams` in `rpc/server.ts`, or have `refreshIdentity` keep
  // the old context, and the third answer is signed for the first person.
  //
  // Over `tools/fake-live`: youtubei.js, the session, the handler and the ladder are the shipped
  // ones, and the addresses name the rollout token they were asked for with.
  const video = { id: 'fakeRefuse1', title: 'Refused', announced: null, starts: 0, file: { id: 'anOrdinary0', seconds: 120 } };
  const child = spawn('bun', ['--preload', join(import.meta.dir, '../../tools/fake-live/youtube.ts'), join(import.meta.dir, '../src/main.ts')], {
    env: { ...process.env, FAKE_LIVE_VIDEOS: JSON.stringify([video]), YT_DLP_PATH: 'yt-dlp-does-not-exist', SIDECAR_LOG_LEVEL: 'info' },
  });
  let log = '';
  child.stderr.on('data', (chunk) => (log += String(chunk)));
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();

  let id = 0;
  async function askedBy(params: Record<string, unknown> = {}): Promise<string | null> {
    id += 1;
    child.stdin.write(`${JSON.stringify({ id, method: 'playback.open', params: { videoId: video.id, preload: true, ...params } })}\n`);
    for (;;) {
      const { value, done } = await lines.next();
      if (done) throw new Error(`the sidecar ended:\n${log}`);
      const answer = JSON.parse(value as string) as { id?: number; result?: { variants: Array<{ videoUrl: string }> }; error?: unknown };
      if (answer.id !== id) continue;
      if (!answer.result) throw new Error(JSON.stringify(answer.error));
      return new URL(answer.result.variants[0]!.videoUrl).searchParams.get('who');
    }
  }

  try {
    const first = await askedBy();
    expect(first).toBeTruthy();
    expect(await askedBy()).toBe(first);
    const second = await askedBy({ refused: true });
    expect(second).toBeTruthy();
    expect(second).not.toBe(first);

    // Ended rather than killed: the last lines of the log are still on their way.
    child.stdin.end();
    await once(child, 'close');
    expect(log).toMatch(/fakeRefuse1: its addresses did not play \(fexp=51000001,51000002, \d+ s old\); asking again as someone new/);
    expect(log).toContain('fakeRefuse1: the new addresses are signed for the same IP address');
    // The viewer's own address is compared and never written down.
    expect(log).not.toContain('203.0.113.7');
  } finally {
    child.kill();
  }
  // The first `bun run` of a checkout takes a while to read youtubei.js.
}, 120_000);
