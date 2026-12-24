/** The videos the made-up YouTube has (`youtube.ts`), and when each one starts. */

/** In ms after a video was first listed or asked for; or after how many asks, for a test, where a clock is a race. */
export type When = number | { asks: number };

export interface FakeVideo {
  id: string;
  title: string;
  /** The announced start, in ms on that clock. Null: never announced. */
  announced: number | null;
  /** When it is really on. */
  starts: When;
  /** At `at` the host announces another time. */
  moved?: { at: number; to: number };
  trailer?: FakeTrailer;
  /** The asks that get no answer, counted from 1. For a test. */
  unanswered?: number[];
  /** Not a stream at all, but a video that is a file. */
  file?: FakeFile;
  /** How many people the stream server turns away as `VISIONOS` before one it lets have the file (F71). */
  refuses?: number;
  /** And as any other client. */
  refusesEveryClient?: true;
}

export interface FakeFile {
  id: string;
  seconds: number;
  /** Taller than wide, which the first real trailer was. */
  upright?: boolean;
}

/** What the host shows meanwhile: a video of its own, gone again at `withdrawn` or at the start. */
export interface FakeTrailer extends FakeFile {
  withdrawn?: When;
}

/** The sizes a file comes in, best first. Even ones, or the encoder refuses them. */
export const fileSizes = ({ upright }: FakeFile) =>
  [720, 360].map((height) => ({ width: 2 * Math.round((upright ? (height * 9) / 16 : (height * 16) / 9) / 2), height }));

const SECOND = 1000;
const ordinary = { announced: null, starts: 0, file: { id: 'anOrdinary0', seconds: 120 } };

/** What the home page of a run in the app offers (`main.ts`). */
export const videos: FakeVideo[] = [
  { id: 'fakeOnTime0', title: 'Starts on time, in 45 seconds', announced: 45 * SECOND, starts: 45 * SECOND },
  { id: 'fakeLate000', title: 'The host is a minute late', announced: 45 * SECOND, starts: 105 * SECOND },
  { id: 'fakeEarly00', title: 'The host is on two minutes early', announced: 180 * SECOND, starts: 60 * SECOND },
  { id: 'fakeMoved00', title: 'Moved to a minute later', announced: 60 * SECOND, starts: 120 * SECOND, moved: { at: 40 * SECOND, to: 120 * SECOND } },
  { id: 'fakeTrailer', title: 'Starts in the middle of its trailer', announced: 45 * SECOND, starts: 45 * SECOND, trailer: { id: 'itsTrailer0', seconds: 90, upright: true } },
  { id: 'fakeTeaser0', title: 'A short trailer, withdrawn before the start', announced: 100 * SECOND, starts: 100 * SECOND, trailer: { id: 'itsTeaser00', seconds: 15, withdrawn: 60 * SECOND } },
  { id: 'fakeAlready', title: 'On already', announced: null, starts: 0 },
  { id: 'fakeRefuse1', title: 'Refused once: plays with new addresses', ...ordinary, refuses: 1 },
  { id: 'fakeRefuse2', title: 'Refused twice: plays with the second new ones', ...ordinary, refuses: 2 },
  { id: 'fakeRefuse4', title: 'Refused four times: plays as another client', ...ordinary, refuses: 4 },
  { id: 'fakeRefuse9', title: 'Refused every time, as every client', ...ordinary, refuses: 999, refusesEveryClient: true },
];
