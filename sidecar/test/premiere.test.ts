/**
 * Premieres — a video that exists, is fine, and has not started.
 *
 * **These use inline payloads rather than fixtures, deliberately.** The corpus
 * rule is that fixtures are *captured* with `parse: false` (CLAUDE.md, and F2 on
 * why parsed objects make a useless corpus), and there is no premiere in it —
 * capturing one means a whole-corpus refresh against a live account with a
 * premiere in reach. Hand-writing a file into `fixtures/` to fill the gap would
 * quietly turn the corpus into a mixture of captured and invented responses,
 * which is worse than the gap: every later reader would have to know which is
 * which. So the shapes below are written here, minimal and labelled, and the
 * corpus stays honest.
 *
 * What that costs is real and worth stating: these pin the *rule* against the
 * shapes YouTube is documented and observed to use, not against a response
 * anyone captured. A layout that moves the field somewhere none of the three
 * branches look would pass here and fail in the app.
 */

import { afterEach, beforeEach, describe, expect, spyOn, test } from 'bun:test';
import { premiereStartMs } from '../src/parser/premiere.ts';
import { parsePlayer } from '../src/parser/player.ts';
import { mapClassicVideo } from '../src/parser/items.ts';
import { retryModeFor } from '../src/errors.ts';

/** 2026-08-22T15:00:00Z, the premiere in the bug report. */
const START_SECONDS = 1787670000;
const START_MS = START_SECONDS * 1000;

describe('premiereStartMs', () => {
  test('reads upcomingEventData.startTime, wherever it is buried', () => {
    expect(premiereStartMs({ upcomingEventData: { startTime: String(START_SECONDS) } })).toBe(
      START_MS,
    );
    // Nested arbitrarily deep — the tile shape differs per renderer generation.
    expect(
      premiereStartMs({
        contents: [{ richItemRenderer: { content: { videoRenderer: { upcomingEventData: { startTime: START_SECONDS } } } } }],
      }),
    ).toBe(START_MS);
  });

  test('reads the /player offline slate', () => {
    expect(
      premiereStartMs({
        playabilityStatus: {
          status: 'LIVE_STREAM_OFFLINE',
          liveStreamability: {
            liveStreamabilityRenderer: {
              offlineSlate: {
                liveStreamOfflineSlateRenderer: { scheduledStartTime: String(START_SECONDS) },
              },
            },
          },
        },
      }),
    ).toBe(START_MS);
  });

  test('reads the microformat ISO timestamp', () => {
    expect(
      premiereStartMs({
        microformat: {
          playerMicroformatRenderer: {
            liveBroadcastDetails: { startTimestamp: '2026-08-22T15:00:00Z' },
          },
        },
      }),
    ).toBe(Date.parse('2026-08-22T15:00:00Z'));
  });

  test('milliseconds are not multiplied a second time', () => {
    // Nothing observed sends these, and that is exactly why the guard is here: a
    // value already in milliseconds would otherwise become a date in the year
    // 58,000 and still look like a plausible number all the way to the UI.
    expect(premiereStartMs({ upcomingEventData: { startTime: START_MS } })).toBe(START_MS);
  });

  test('an ordinary payload has no premiere, and that is not a failure', () => {
    expect(premiereStartMs({ videoDetails: { videoId: 'abc', title: 'x' } })).toBeNull();
    expect(premiereStartMs(null)).toBeNull();
    expect(premiereStartMs([])).toBeNull();
  });
});

describe('parsePlayer on a premiere', () => {
  const response = {
    playabilityStatus: {
      status: 'LIVE_STREAM_OFFLINE',
      reason: 'Premieres in 9 days',
      liveStreamability: {
        liveStreamabilityRenderer: {
          offlineSlate: {
            liveStreamOfflineSlateRenderer: { scheduledStartTime: String(START_SECONDS) },
          },
        },
      },
    },
    videoDetails: { videoId: 'mYJshNOfv_w', isUpcoming: true, lengthSeconds: '0' },
  };

  test('is flagged upcoming and carries the start time', () => {
    const parsed = parsePlayer(response);
    expect(parsed.isUpcoming).toBe(true);
    expect(parsed.scheduledStartMs).toBe(START_MS);
    expect(parsed.playabilityReason).toBe('Premieres in 9 days');
  });

  test('LIVE_STREAM_OFFLINE alone is enough, without the isUpcoming flag', () => {
    // The two have never been observed apart, and a premiere that reads as an
    // ordinary dead video is the whole bug — so either one is taken as proof.
    const parsed = parsePlayer({
      ...response,
      videoDetails: { videoId: 'mYJshNOfv_w', lengthSeconds: '0' },
    });
    expect(parsed.isUpcoming).toBe(true);
  });

  test('an ordinary response is not upcoming', () => {
    const parsed = parsePlayer({
      playabilityStatus: { status: 'OK' },
      videoDetails: { videoId: 'aqz-KE-bpKQ', lengthSeconds: '634' },
    });
    expect(parsed.isUpcoming).toBe(false);
    expect(parsed.scheduledStartMs).toBeNull();
  });
});

/** One protobuf field: a text or a message by its length, a number as a varint. */
function field(id: number, content: string | Uint8Array | number): Uint8Array {
  const varint = (value: number): number[] => (value < 128 ? [value] : [(value & 127) | 128, ...varint(value >>> 7)]);
  if (typeof content === 'number') return Uint8Array.from([...varint(id * 8), ...varint(content)]);
  const bytes = typeof content === 'string' ? Buffer.from(content, 'utf8') : content;
  return Uint8Array.from([...varint(id * 8 + 2), ...varint(bytes.length), ...bytes]);
}
/** One field of a fixed size, 4 or 8 bytes, which no reader needs and every reader has to step over. */
const fixed = (id: number, size: 4 | 8) => Uint8Array.from([id * 8 + (size === 8 ? 1 : 5), ...new Array<number>(size).fill(0xff)]);
const message = (...parts: Uint8Array[]) => Uint8Array.from(Buffer.concat(parts));

/**
 * The trailer's player answer, laid out as measured on 2026-12-23 with everything in it invented:
 * the stream's own id comes first (6.8.1), then text of the same length, then `videoDetails` (11).
 */
describe("a waiting stream's trailer", () => {
  const STREAM = 'mYJshNOfv_w';
  const TRAILER = 'tr4iler-_00';
  const ADDRESS = 'https://r1.googlevideo.com/videoplayback?expire=1&itag=136';
  const before = [
    field(1, field(1, 'visitor \u{1F3AC}\u00ff\u00fe')),
    field(2, field(1, 0)),
    field(4, field(2, field(2, ADDRESS))),
    field(6, field(8, field(1, STREAM))),
    fixed(9, 8),
    fixed(9, 4),
    field(10, field(1, 'Azerbaijani')),
  ];
  const details = field(11, message(field(1, TRAILER), field(15, 'A trailer'), field(16, 38)));
  const after = [field(21, 2 ** 31 - 1), field(69, 'end')];
  const whole = message(...before, details, ...after);

  const waiting = (playerResponse: unknown, more: object = {}) => ({
    playabilityStatus: {
      status: 'LIVE_STREAM_OFFLINE',
      errorScreen: { ypcTrailerRenderer: { playerResponse, fullVideoMessage: { runs: [{ text: 'Trailer' }] } } },
    },
    videoDetails: { videoId: STREAM, isUpcoming: true },
    ...more,
  });
  const trailerOf = (bytes: Uint8Array) => parsePlayer(waiting(Buffer.from(bytes).toString('base64url'))).trailerVideoId;

  // One that cannot be read is logged, and these make hundreds.
  const logged: string[] = [];
  let stderr: ReturnType<typeof spyOn>;
  beforeEach(() => {
    logged.length = 0;
    stderr = spyOn(process.stderr, 'write').mockImplementation((chunk: unknown) => logged.push(String(chunk)) > 0);
  });
  afterEach(() => stderr.mockRestore());

  test("is its id: not the stream's own, and not the first text of the right length", () => {
    expect(trailerOf(whole)).toBe(TRAILER);
  });

  test('padded or not, in either base64 alphabet', () => {
    const plain = Buffer.from(whole).toString('base64');
    const urlSafe = plain.replace(/\+/g, '-').replace(/\//g, '_');
    // Both alphabets are in play, or this proves nothing.
    expect(urlSafe).not.toBe(plain);
    for (const text of [plain, urlSafe, urlSafe.replace(/=+$/, '')]) {
      expect(parsePlayer(waiting(text)).trailerVideoId).toBe(TRAILER);
    }
  });

  test('most have none, and that is an ordinary answer', () => {
    for (const errorScreen of [undefined, {}, { ypcTrailerRenderer: {} }]) {
      expect(parsePlayer(waiting(null, { playabilityStatus: { status: 'LIVE_STREAM_OFFLINE', errorScreen } })).trailerVideoId).toBeNull();
    }
  });

  test('anything unexpected is no trailer, and never a throw', () => {
    for (const text of [null, 7, {}, '', '!!!', 'AAAA', 'WgtBQkM', '\u00ff\u00fe']) {
      expect(parsePlayer(waiting(text)).trailerVideoId).toBeNull();
    }
    const cases: Record<string, Uint8Array> = {
      'no videoDetails': message(...before, ...after),
      'two of them': message(...before, details, details, ...after),
      'a number in their place': message(...before, field(11, 5), ...after),
      'no id in them': message(...before, field(11, field(15, 'A trailer')), ...after),
      'two ids': message(field(11, message(field(1, TRAILER), field(1, TRAILER)))),
      'an id that is not one': message(field(11, field(1, 'https://a.b'))),
      'an id of another length': message(field(11, field(1, `${TRAILER}0`))),
      "the stream's own id": message(field(11, field(1, STREAM))),
      'a kind of field that no longer exists': message(details, Uint8Array.from([13 * 8 + 3])),
    };
    for (const [name, bytes] of Object.entries(cases)) expect(trailerOf(bytes), name).toBeNull();
  });

  test('cut off or damaged anywhere, it is the right id, another id or none, and never a throw', () => {
    for (let length = 0; length < whole.length; length++) {
      expect([TRAILER, null]).toContain(trailerOf(whole.slice(0, length)));
    }
    for (let at = 0; at < whole.length; at++) {
      const damaged = Uint8Array.from(whole);
      damaged[at] = 0xff;
      expect(trailerOf(damaged) ?? TRAILER).toMatch(/^[\w-]{11}$/);
    }
    // It says so in the log, and quotes nothing: there are stream addresses in there.
    expect(logged.length).toBeGreaterThan(0);
    for (const line of logged) expect(line).toMatch(/could not be read: [a-z', \d]+\n$/);
  });

  test('only while it waits: a film that is not bought has a trailer in the same place', () => {
    const text = Buffer.from(whole).toString('base64url');
    const film = { playabilityStatus: { ...waiting(text).playabilityStatus, status: 'UNPLAYABLE' }, videoDetails: { videoId: STREAM } };
    expect(parsePlayer(film).isUpcoming).toBe(false);
    expect(parsePlayer(film).trailerVideoId).toBeNull();
  });
});

describe('a premiere tile', () => {
  test('carries its start time so a card can offer a reminder without a /player call', () => {
    const item = mapClassicVideo({
      videoId: 'mYJshNOfv_w',
      title: { runs: [{ text: 'Ado - Utattemita Live Movie' }] },
      ownerText: { runs: [{ text: 'Ado' }] },
      upcomingEventData: { startTime: String(START_SECONDS), isReminderSet: false },
    });
    expect(item?.premiereAtMs).toBe(START_MS);
  });

  test('an ordinary tile has none', () => {
    const item = mapClassicVideo({
      videoId: 'aqz-KE-bpKQ',
      title: { runs: [{ text: 'Big Buck Bunny' }] },
      ownerText: { runs: [{ text: 'Blender' }] },
    });
    expect(item?.premiereAtMs).toBeNull();
  });
});

describe('VIDEO_UPCOMING', () => {
  test('is `no`, because retrying cannot beat a clock', () => {
    // Not `user` like STREAM_UNAVAILABLE: a *Try again* button on a premiere can
    // only fail for the next nine days, and the UI has a date and a reminder to
    // offer instead.
    expect(retryModeFor('VIDEO_UPCOMING')).toBe('no');
  });
});
