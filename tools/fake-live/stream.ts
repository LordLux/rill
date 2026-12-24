/**
 * A live HLS stream made on this machine: ffmpeg's test picture, which counts the time in a corner, and
 * a tone. The trailers and the ordinary videos are files, with another picture and a higher tone, so
 * eye and ear can tell.
 *
 * Laid out like YouTube's (sound on its own, one playlist or file a height), because the sidecar and
 * the player treat the two apart. Needs `ffmpeg` on PATH.
 */

import { existsSync, mkdirSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { fileSizes, type FakeFile, type FakeVideo } from './videos.ts';

export interface LiveStream {
  /** What `FAKE_LIVE_MEDIA` is set to. */
  address: string;
  stop(): Promise<void>;
}

/** [videos] says who is turned away from which. */
export async function startStream(folder: string, pictures: readonly string[], files: readonly FakeFile[] = [], videos: readonly FakeVideo[] = []): Promise<LiveStream> {
  rmSync(folder, { recursive: true, force: true });
  mkdirSync(folder, { recursive: true });

  const ffmpeg = Bun.spawn(
    [
      'ffmpeg', '-hide_banner', '-loglevel', 'error', '-re',
      '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30',
      '-re', '-f', 'lavfi', '-i', 'sine=frequency=330:sample_rate=48000',
      '-filter_complex', '[0:v]split=2[a][b];[b]scale=640:360[c]',
      '-map', '[a]', '-map', '[c]', '-map', '1:a',
      '-c:v', 'libx264', '-preset', 'ultrafast', '-tune', 'zerolatency', '-g', '60', '-pix_fmt', 'yuv420p',
      '-b:v:0', '1200k', '-b:v:1', '400k', '-c:a', 'aac', '-b:a', '96k',
      '-f', 'hls', '-hls_time', '2', '-hls_list_size', '30', '-hls_flags', 'delete_segments+independent_segments',
      '-hls_segment_filename', join(folder, '%v-%d.ts'),
      '-master_pl_name', 'master.m3u8',
      '-var_stream_map', 'v:0,agroup:sound,name:720 v:1,agroup:sound,name:360 a:0,agroup:sound,default:yes,name:sound',
      join(folder, '%v.m3u8'),
    ],
    { stdin: 'ignore', stdout: 'ignore', stderr: 'inherit' },
  );

  for (const id of pictures) {
    const hue = [...id].reduce((sum, letter) => sum + letter.charCodeAt(0), 0) % 360;
    Bun.spawnSync(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720', '-vf', `hue=h=${hue}`, '-frames:v', '1', join(folder, `${id}.jpg`)]);
  }

  for (const file of files) {
    const out = (name: string) => ['-t', String(file.seconds), '-movflags', '+faststart', join(folder, `${file.id}-${name}`)];
    const made = Bun.spawnSync(
      [
        'ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc=size=1280x720:rate=30',
        '-f', 'lavfi', '-i', 'sine=frequency=660:sample_rate=48000',
        ...fileSizes(file).flatMap(({ width, height }) => ['-map', '0:v', '-vf', `scale=-2:${height},crop=${width}:${height}`, '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '60', '-pix_fmt', 'yuv420p', ...out(`${height}.mp4`)]),
        '-map', '1:a', '-c:a', 'aac', '-b:a', '96k', ...out('sound.m4a'),
      ],
      { stderr: 'inherit' },
    );
    if (!made.success) throw new Error(`ffmpeg did not make ${file.id}`);
  }

  /** Who has come for each video, in that order. Kept here because a restarted sidecar forgets. */
  const callers = new Map<string, string[]>();
  /** YouTube refuses a person and not a request (F20, F71): the same one is turned away every time. */
  function turnsAway(signed: URLSearchParams): boolean {
    const video = videos.find(({ id }) => id === signed.get('v'));
    const who = signed.get('who');
    if (!video?.refuses || who === null || (signed.get('c') !== 'VISIONOS' && !video.refusesEveryClient)) return false;
    const seen = callers.get(video.id) ?? [];
    if (!seen.includes(who)) callers.set(video.id, [...seen, who]);
    return (seen.includes(who) ? seen.indexOf(who) : seen.length) < video.refuses;
  }

  const server = Bun.serve({
    port: 0,
    hostname: '127.0.0.1',
    async fetch(request) {
      const { origin, pathname, searchParams } = new URL(request.url);
      const name = pathname.slice(1);
      // One folder, plain names: nothing here reaches outside it.
      if (!/^[\w-]+\.(m3u8|ts|jpg|mp4|m4a)$/.test(name)) return new Response(null, { status: 404 });
      const path = join(folder, name);
      if (!existsSync(path)) return new Response(null, { status: 404 });
      if (turnsAway(searchParams)) return new Response(null, { status: 403 });
      // A file is read in parts: the player asks for the picture from wherever the sound is.
      const from = /^bytes=(\d+)-(\d*)$/.exec(request.headers.get('range') ?? '');
      if (/\.(mp4|m4a)$/.test(name)) {
        const file = Bun.file(path);
        const start = Number(from?.[1] ?? 0);
        const end = Math.min(from?.[2] ? Number(from[2]) + 1 : file.size, file.size);
        if (start >= end) return new Response(null, { status: 416, headers: { 'content-range': `bytes */${file.size}` } });
        return new Response(file.slice(start, end), {
          status: from ? 206 : 200,
          headers: { 'accept-ranges': 'bytes', ...(from ? { 'content-range': `bytes ${start}-${end - 1}/${file.size}` } : {}) },
        });
      }
      if (name !== 'master.m3u8') return new Response(Bun.file(path));
      // YouTube's lists whole addresses, and the sidecar takes them as they are.
      const text = (await Bun.file(path).text()).replace(/^([\w-]+\.m3u8)$/gm, `${origin}/$1`).replace(/URI="([\w-]+\.m3u8)"/g, `URI="${origin}/$1"`);
      return new Response(text, { headers: { 'content-type': 'application/vnd.apple.mpegurl' } });
    },
  });

  // Until there are segments to list there is nothing to play.
  const deadline = Date.now() + 20_000;
  while (!existsSync(join(folder, 'master.m3u8')) || !existsSync(join(folder, 'sound.m3u8'))) {
    if (ffmpeg.exitCode !== null) throw new Error(`ffmpeg stopped with ${ffmpeg.exitCode}`);
    if (Date.now() > deadline) throw new Error('ffmpeg wrote no stream in 20 s');
    await Bun.sleep(200);
  }

  return {
    address: `http://127.0.0.1:${server.port}`,
    async stop() {
      ffmpeg.kill();
      await Promise.all([ffmpeg.exited, server.stop(true)]);
      rmSync(folder, { recursive: true, force: true });
    },
  };
}
