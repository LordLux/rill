/** The videos the made-up YouTube has (`youtube.ts`), and when each one starts. */

export interface FakeVideo {
  id: string;
  title: string;
  /** The announced start, in ms after this video was first listed or asked for. Null: never announced. */
  announced: number | null;
  /** When it is really on, on the same clock; or after how many asks, for a test, where a clock is a race. */
  starts: number | { asks: number };
  /** At `at` the host announces another time. */
  moved?: { at: number; to: number };
}

const SECOND = 1000;

/** What the home page of a run in the app offers (`main.ts`). */
export const videos: FakeVideo[] = [
  { id: 'fakeOnTime0', title: 'Starts on time, in 45 seconds', announced: 45 * SECOND, starts: 45 * SECOND },
  { id: 'fakeLate000', title: 'The host is a minute late', announced: 45 * SECOND, starts: 105 * SECOND },
  { id: 'fakeEarly00', title: 'The host is on two minutes early', announced: 180 * SECOND, starts: 60 * SECOND },
  { id: 'fakeMoved00', title: 'Moved to a minute later', announced: 60 * SECOND, starts: 120 * SECOND, moved: { at: 40 * SECOND, to: 120 * SECOND } },
  { id: 'fakeAlready', title: 'On already', announced: null, starts: 0 },
];
