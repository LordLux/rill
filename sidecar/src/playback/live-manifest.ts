/**
 * A live stream's HLS master playlist, read as a quality ladder (`architecture.md` F69).
 *
 * **Why the master itself is not handed to mpv.** FFmpeg's HLS demuxer opens and probes every
 * rendition a master lists, one after the other, before the file counts as open. YouTube lists
 * nine (seven pictures, two sounds), and each one's playlist holds up to an hour of segments,
 * 1 to 4 MB of text. Measured 2026-12-23 through the bundled libmpv: 4 to 20 s for most streams
 * and never within 25 s for two news channels, against the app's 20 s limit. The same streams
 * open in 1 to 4 s from a playlist that lists one picture and its sound.
 *
 * So the master is fetched here and split: one [LiveRendition] per height, each of which becomes
 * a small master of its own (`inlinePlaylist` in `innertube/signed-url.ts`). Picture and sound
 * stay in **one** playlist rather than going out as `videoUrl` and `audioUrl`: FFmpeg then starts
 * both at the same segment. Opened as two files they each pick their own, and a segment that
 * lands between the two reads puts the sound a whole segment off.
 */

/** One picture of a master playlist, with the sound it names. */
export interface LiveRendition {
  /** The `#EXT-X-STREAM-INF` line, verbatim. */
  streamInf: string;
  url: string;
  /** The `#EXT-X-MEDIA` line of its audio group with the URI taken out, or null when muxed. */
  audio: { media: string; url: string } | null;
  itag: number | null;
  height: number;
  fps: number;
  videoCodec: string;
  audioCodec: string;
  bandwidth: number;
}

/** What stands in for the address in [LiveRendition.audio]'s line. */
export const AUDIO_URI_PLACEHOLDER = '{audio}';

function attribute(line: string, name: string): string | null {
  const match = new RegExp(`[:,]${name}=(?:"([^"]*)"|([^",]*))`).exec(line);
  return match?.[1] ?? match?.[2] ?? null;
}

/**
 * The ladder in a master playlist, best first; empty when it is not one we can read.
 *
 * One rendition per height and frame rate, the one with the highest bandwidth: YouTube lists the
 * smallest picture twice, with a poorer sound the first time. A line without a height is skipped
 * and never fails the rest.
 */
export function parseLiveMaster(master: string): LiveRendition[] {
  const lines = master.split(/\r?\n/);
  if (!lines[0]?.startsWith('#EXTM3U')) return [];

  const audioGroups = new Map<string, { media: string; url: string }>();
  for (const line of lines) {
    if (!line.startsWith('#EXT-X-MEDIA:') || attribute(line, 'TYPE') !== 'AUDIO') continue;
    const group = attribute(line, 'GROUP-ID');
    const url = attribute(line, 'URI');
    if (!group || !url) continue;
    // A group with several sounds has a default; without one, the first is what a player takes.
    if (audioGroups.has(group) && attribute(line, 'DEFAULT') !== 'YES') continue;
    audioGroups.set(group, { media: line.replace(url, AUDIO_URI_PLACEHOLDER), url });
  }

  const best = new Map<string, LiveRendition>();
  for (const [index, line] of lines.entries()) {
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    const url = lines.slice(index + 1).find((next) => next !== '' && !next.startsWith('#'));
    const height = Number(/^\d+x(\d+)$/.exec(attribute(line, 'RESOLUTION') ?? '')?.[1]);
    if (!url || !Number.isInteger(height)) continue;

    const group = attribute(line, 'AUDIO');
    const audio = group === null ? null : (audioGroups.get(group) ?? null);
    // It names a sound the playlist does not list: it would play silent.
    if (group !== null && audio === null) continue;

    const codecs = (attribute(line, 'CODECS') ?? '').split(',').map((codec) => codec.trim());
    const rendition: LiveRendition = {
      streamInf: line,
      url,
      audio,
      itag: Number(/\/itag\/(\d+)\//.exec(url)?.[1]) || null,
      height,
      fps: Math.round(Number(attribute(line, 'FRAME-RATE'))) || 30,
      videoCodec: codecs.find((codec) => /^(avc1|vp0?9|av01|hvc1|hev1)/.test(codec)) ?? 'unknown',
      audioCodec: codecs.find((codec) => /^(mp4a|opus|ac-3|ec-3)/.test(codec)) ?? 'unknown',
      bandwidth: Number(attribute(line, 'BANDWIDTH')) || 0,
    };
    const key = `${rendition.height}@${rendition.fps}`;
    const seen = best.get(key);
    if (!seen || rendition.bandwidth > seen.bandwidth) best.set(key, rendition);
  }
  return [...best.values()].sort((a, b) => b.height - a.height || b.fps - a.fps);
}

/** How long the master may take. Past it the caller hands mpv the master as before. */
const MASTER_TIMEOUT_MS = 5_000;

/** Fetch a master playlist's text; throws on anything but a 2xx in time. */
export async function fetchLiveMaster(url: string): Promise<string> {
  const response = await fetch(url, { signal: AbortSignal.timeout(MASTER_TIMEOUT_MS) });
  // The status and nothing else: the address carries the viewer's own IP.
  if (!response.ok) throw new Error(`the live master answered HTTP ${response.status}`);
  return response.text();
}
