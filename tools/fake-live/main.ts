/**
 * The real app on the made-up YouTube (`youtube.ts`): a stream that starts while someone waits for it,
 * or a stream server that refuses the addresses, whenever either is wanted.
 *
 *     rill build                                  # first, and after changing the app
 *     bun tools/fake-live/main.ts                 # its home page, one video per case
 *     bun tools/fake-live/main.ts fakeLate000     # straight to that one
 *
 * Runs a copy of the release build that differs in two places. Its sidecar is this checkout's, over the
 * made-up YouTube. Its product name is another word of the same length, which gives it settings and a
 * sign-in of its own: the real ones are never opened. Needs `ffmpeg` on PATH.
 */

import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startStream } from './stream.ts';
import { videos } from './videos.ts';

const root = join(import.meta.dir, '..', '..');
const release = join(root, 'app', 'build', 'windows', 'x64', 'runner', 'Release');
const folder = join(root, 'app', 'build', 'fake-live');
const app = join(folder, 'app');
const exe = join(app, 'rill.exe');

const open = process.argv[2];
if (open !== undefined && !videos.some((video) => video.id === open)) {
  console.error(`There is no "${open}". The videos are:\n${videos.map((video) => `  ${video.id}  ${video.title}`).join('\n')}`);
  process.exit(1);
}
if (!existsSync(join(release, 'rill.exe'))) {
  console.error('There is no release build to copy. Run `rill build` first.');
  process.exit(1);
}
const roaming = process.env['APPDATA'];
if (!roaming) throw new Error('APPDATA is not set');

// Not under `app`: something written there every second keeps the analyser busy, and the lint gate never ends.
const files = new Map(videos.flatMap((video) => video.trailer ?? video.file ?? []).map((file) => [file.id, file]));
const stream = startStream(join(tmpdir(), 'rill-fake-live'), videos.map((video) => video.id), [...files.values()], new Map(videos.map((video) => [video.id, video.refuses ?? 0])));
// Awaited below; without this a failure before then ends the process with no message of its own.
stream.catch(() => {});

rmSync(app, { recursive: true, force: true });
cpSync(release, app, { recursive: true, filter: (from) => !/[\\/](sidecar|rill\.exe\.WebView2)$/.test(from) });

// `path_provider` names the settings folder after the product name in the executable.
const image = readFileSync(exe);
const wide = (text: string) => Buffer.from(`${text}\0`, 'utf16le');
const key = image.indexOf(wide('ProductName'));
const name = key < 0 ? -1 : image.indexOf(wide('rill'), key);
if (name < 0 || name - key > 64) throw new Error('rill.exe does not say its product name where it used to; refusing to run on the real settings');
wide('fake').copy(image, name);
writeFileSync(exe, image);

const settings = join(roaming, 'dev.lordlux', 'fake');
rmSync(settings, { recursive: true, force: true });
mkdirSync(settings, { recursive: true });
// Neither has anything to do with this, and both would go to the network.
writeFileSync(join(settings, 'shared_preferences.json'), JSON.stringify({ 'flutter.update_auto': false, 'flutter.ytdlp_choice': 'declined' }));

const compiled = Bun.spawnSync(['bun', 'build', '--compile', '--outfile', join(app, 'sidecar', 'dist', 'sidecar.exe'), join(import.meta.dir, 'sidecar.ts')], {
  cwd: join(root, 'sidecar'),
  stdout: 'ignore',
  stderr: 'inherit',
});
if (!compiled.success) throw new Error('the sidecar did not compile');

const { address, stop } = await stream;
const { YT_COOKIE: _, ...inherited } = process.env;
const running = Bun.spawn([exe], {
  cwd: app,
  env: {
    ...inherited,
    LOCALAPPDATA: join(folder, 'local'),
    YT_DLP_PATH: 'no-yt-dlp-here',
    RILL_LOG_CAPTURE: '0',
    FAKE_LIVE_MEDIA: address,
    ...(open === undefined ? {} : { RILL_OPEN_VIDEO: open }),
  },
  stdio: ['ignore', 'inherit', 'inherit'],
});
console.error(`fake-live: running, pid ${running.pid}; close the window to stop`);
await running.exited;
await stop();
process.exit(0);
