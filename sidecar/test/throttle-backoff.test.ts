/**
 * 10-minute `RATE_LIMITED` back-off in `openPlayback` (`protocol.md` §4).
 *
 * When a `playback.open` ends in `RATE_LIMITED`, background preloads (queue preloads and
 * hover previews) answer `RATE_LIMITED` straight away without hitting YouTube for 10 minutes.
 * User opens (`preload: false`, `refused: true` included) still walk the ladder, extending
 * the window on another `RATE_LIMITED` and clearing it at once as soon as an open gets through.
 */

import { beforeEach, describe, expect, test } from 'bun:test';

import { hasCode } from '../src/errors.ts';
import { resetPlayerCache } from '../src/innertube/player.ts';
import { forgetStreamAnswers } from '../src/innertube/player-response.ts';
import type { Identity, PlayerClient, Session } from '../src/innertube/session.ts';
import {
  THROTTLE_BACKOFF_MS,
  openPlayback,
  resetThrottleBackoff,
  type PlaybackDeps,
} from '../src/playback/resolve.ts';

const VIDEO_A = 'aqz-KE-bpKQ';
const VIDEO_B = 'dQw4w9WgXcQ';
const VIDEO_C = 'LXb3EKWsInQ';

const visitorId = (who: string) => who.padEnd(558, '.');

const identity = (who: string): Identity =>
  ({
    context: {
      client: {
        clientName: 'MWEB',
        visitorData: visitorId(who),
        rolloutToken: `${who} token`,
        deviceExperimentId: `${who} device`,
      },
    },
    user_agent: `${who} browser`,
  }) as Identity;

function okBody(client: string, videoId: string): unknown {
  const url = (itag: number) =>
    `https://r1.googlevideo.com/videoplayback?itag=${itag}&c=${client}&ip=203.0.113.7`;
  return {
    playabilityStatus: { status: 'OK' },
    streamingData: {
      adaptiveFormats: [
        {
          itag: 136,
          mimeType: 'video/mp4; codecs="avc1.64002a"',
          width: 1920,
          height: 1080,
          fps: 30,
          bitrate: 4_000_000,
          url: url(136),
        },
        {
          itag: 251,
          mimeType: 'audio/webm; codecs="opus"',
          audioQuality: 'AUDIO_QUALITY_MEDIUM',
          audioSampleRate: 48_000,
          audioChannels: 2,
          bitrate: 130_000,
          url: url(251),
        },
      ],
      ...(client === 'ANDROID'
        ? { formats: [{ itag: 18, mimeType: 'video/mp4; codecs="avc1.42001E, mp4a.40.2"', height: 360, url: url(18) }] }
        : {}),
    },
    videoDetails: { videoId, lengthSeconds: '634' },
  };
}

function botCheckBody(videoId: string): unknown {
  return {
    playabilityStatus: {
      status: 'LOGIN_REQUIRED',
      reason: "Sign in to confirm you're not a bot",
    },
    videoDetails: { videoId },
  };
}

interface FakeSession extends Session {
  readonly asked: string[];
  throttled: boolean;
}

function makeSession(throttled = true): FakeSession {
  const asked: string[] = [];
  const own = {
    ...identity('viewer'),
    player: { player_id: 'testplayer', signature_timestamp: 20662, decipher: (url: string) => url },
  };
  const session: FakeSession = {
    asked,
    throttled,
    hasCookie: false,
    get visitorId() {
      return own.context.client.visitorData ?? null;
    },
    innertube: { session: own } as unknown as Session['innertube'],
    async execute(_endpoint, params = {}) {
      const client = (params['client'] ?? 'WEB') as PlayerClient;
      const videoId = String(params['videoId']);
      asked.push(`${client} ${videoId}`);
      return session.throttled ? botCheckBody(videoId) : okBody(client, videoId);
    },
  };
  return session;
}

function makeDeps(session: FakeSession, clock: { now: number }): PlaybackDeps {
  return {
    session,
    // Non-existent path so tier 4 declines immediately without spawning a real yt-dlp.
    ytDlpPath: '__no_such_yt_dlp_binary__',
    refreshIdentity: async () => undefined,
    askStreamServer: async () => 206,
    now: () => clock.now,
  };
}

async function expectRateLimited(run: () => Promise<unknown>): Promise<void> {
  try {
    await run();
    throw new Error('expected RATE_LIMITED, but openPlayback succeeded');
  } catch (error) {
    expect(hasCode(error, 'RATE_LIMITED')).toBe(true);
  }
}

beforeEach(() => {
  resetThrottleBackoff();
  resetPlayerCache();
  forgetStreamAnswers();
});

describe('RATE_LIMITED 10-minute back-off', () => {
  test('a preload while throttled answers RATE_LIMITED immediately with zero /player calls', async () => {
    const clock = { now: 1_000_000 };
    const session = makeSession(true);
    const deps = makeDeps(session, clock);

    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_A }));
    expect(session.asked.length).toBeGreaterThan(0);

    const callsBeforePreload = session.asked.length;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_B, preload: true }));
    // MUTATION: removing the `if (preload && now() < throttledUntil)` guard makes this fail
    // because the preload walks the ladder and calls `/player` for VIDEO_B.
    expect(session.asked.length).toBe(callsBeforePreload);
  });

  test('a user open while throttled (including refused: true) still walks the ladder', async () => {
    const clock = { now: 1_000_000 };
    const session = makeSession(true);
    const deps = makeDeps(session, clock);

    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_A }));
    const afterFirst = session.asked.length;

    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_B }));
    expect(session.asked.length).toBeGreaterThan(afterFirst);

    const afterSecond = session.asked.length;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_C, refused: true }));
    // MUTATION: gating all opens instead of only `preload: true` makes both user opens fail
    // without calling `/player`.
    expect(session.asked.length).toBeGreaterThan(afterSecond);
  });

  test('a user open that gets through ends the throttle window and lets the next preload resolve', async () => {
    const clock = { now: 1_000_000 };
    const session = makeSession(true);
    const deps = makeDeps(session, clock);

    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_A }));

    // Confirm preload is suppressed while throttled.
    const beforeSuppressed = session.asked.length;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_B, preload: true }));
    expect(session.asked.length).toBe(beforeSuppressed);

    // User switches VPN location -> connection is no longer flagged.
    session.throttled = false;
    const source = await openPlayback(deps, { videoId: VIDEO_A });
    expect(source.variants.length).toBeGreaterThan(0);

    // MUTATION: removing `throttledUntil = 0` on success keeps the next preload suppressed
    // for the rest of the 10-minute window.
    const preloaded = await openPlayback(deps, { videoId: VIDEO_B, preload: true });
    expect(preloaded.variants.length).toBeGreaterThan(0);
  });

  test('the 10-minute window runs out on a fake clock, and a further RATE_LIMITED extends it', async () => {
    const clock = { now: 1_000_000 };
    const session = makeSession(true);
    const deps = makeDeps(session, clock);

    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_A }));

    // At 5 minutes, another throttled user open restarts the 10-minute window (to t + 15m).
    clock.now += 5 * 60 * 1000;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_B }));

    // At t + 10m (5m after the second RATE_LIMITED), preloads are still suppressed.
    clock.now += 5 * 60 * 1000;
    session.throttled = false;
    const callsAt10m = session.asked.length;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_C, preload: true }));
    // MUTATION: not updating `throttledUntil` on a further RATE_LIMITED lets this preload
    // through at t + 10m instead of waiting until t + 15m.
    expect(session.asked.length).toBe(callsAt10m);

    // 1 ms before the extended window expires (t + 15m - 1ms): still suppressed.
    clock.now += THROTTLE_BACKOFF_MS - 5 * 60 * 1000 - 1;
    await expectRateLimited(() => openPlayback(deps, { videoId: VIDEO_C, preload: true }));
    expect(session.asked.length).toBe(callsAt10m);

    // At exactly t + 15m: window has expired, preload resolves normally.
    clock.now += 1;
    const preloaded = await openPlayback(deps, { videoId: VIDEO_C, preload: true });
    expect(preloaded.variants.length).toBeGreaterThan(0);
    expect(session.asked.length).toBeGreaterThan(callsAt10m);
  });
});
