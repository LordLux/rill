/**
 * A YouTube that runs on this machine, with a few made-up videos that start on time, start late, move
 * to another time, have a trailer, or are on already, and ordinary ones whose addresses are refused
 * (`videos.ts`).
 *
 * Preloaded into the **real** sidecar (`bun --preload tools/fake-live/youtube.ts sidecar/src/main.ts`),
 * where it replaces `fetch`. Everything from the parser to the resolve ladder is then the code the app
 * ships, which is the point: the app's own `fake_sidecar.ts` answered `isLive: true` for a stream that
 * had started, the real one never did, and both suites were green (`architecture.md` F70).
 *
 * The answers are cut down from a recording of a real scheduled stream (2026-12-23) to the fields the
 * sidecar reads, with invented names and ids. Nothing leaves the machine: an address it does not know
 * is refused.
 *
 * `FAKE_LIVE_MEDIA`: where the pictures and the stream are (`stream.ts`). Without it the addresses go
 * nowhere, which is enough for a test with no player.
 * `FAKE_LIVE_VIDEOS`: JSON, replaces the list in `videos.ts`.
 */

import { fileSizes, videos, type FakeFile, type FakeVideo, type When } from './videos.ts';

// Bun reads `.env` by itself, and a developer's holds a real session cookie.
delete process.env['YT_COOKIE'];

const media = process.env['FAKE_LIVE_MEDIA'] ?? 'http://127.0.0.1:9';
const all: FakeVideo[] = process.env['FAKE_LIVE_VIDEOS'] ? (JSON.parse(process.env['FAKE_LIVE_VIDEOS']) as FakeVideo[]) : videos;

/** Each video's clock starts when it is first listed or asked for, so a slow start shifts nothing. */
const began = new Map<string, number>();
function beginning(video: FakeVideo): number {
  if (!began.has(video.id)) began.set(video.id, Date.now());
  return began.get(video.id)!;
}

/** How often the player was asked about each video. */
const asks = new Map<string, number>();

function reached(video: FakeVideo, when: When): boolean {
  if (typeof when === 'number') return Date.now() - beginning(video) >= when;
  return (asks.get(video.id) ?? 0) > when.asks;
}
const isOn = (video: FakeVideo) => reached(video, video.starts);

/** The trailer on the waiting page, where YouTube puts it, or nothing if there is none or no more. */
function errorScreen(video: FakeVideo): unknown {
  const { trailer } = video;
  if (!trailer || (trailer.withdrawn !== undefined && reached(video, trailer.withdrawn))) return {};
  // One protobuf field: a text or a message by its length, a number as a varint.
  const varint = (value: number): number[] => (value < 128 ? [value] : [(value & 127) | 128, ...varint(value >>> 7)]);
  const field = (id: number, content: string | number[] | number): number[] => {
    if (typeof content === 'number') return [...varint(id * 8), ...varint(content)];
    const bytes = typeof content === 'string' ? [...Buffer.from(content, 'utf8')] : content;
    return [...varint(id * 8 + 2), ...varint(bytes.length), ...bytes];
  };
  // The trailer's own player answer. The waiting video's id is in it too, and earlier (6.8.1).
  const answer = [
    ...field(2, field(1, 0)),
    ...field(4, field(2, field(2, `${media}/${trailer.id}-720.mp4`))),
    ...field(6, field(8, field(1, video.id))),
    ...field(11, [...field(1, trailer.id), ...field(15, 'A trailer'), ...field(16, trailer.seconds)]),
  ];
  return { ypcTrailerRenderer: { playerResponse: Buffer.from(answer).toString('base64url'), fullVideoMessage: run('Trailer') } };
}

/** Who asks, and as which client. */
interface Asker {
  who: string;
  client: string;
}

/** A video that is a file: a trailer opened as one, which is all it is, or an ordinary video. */
function filePlayer(file: FakeFile, videoId: string, title: string, { who, client }: Asker): unknown {
  const length = { approxDurationMs: String(file.seconds * 1000) };
  // Signed for the one who asked, as YouTube's are, and it is by that that they are refused (`stream.ts`).
  const signed = new URLSearchParams({ v: videoId, who, c: client, fexp: '51000001,51000002', ip: '203.0.113.7' });
  return {
    playabilityStatus: { status: 'OK', playableInEmbed: true },
    streamingData: {
      expiresInSeconds: '21540',
      adaptiveFormats: [
        ...fileSizes(file).map((size, index) => (
          { itag: index === 0 ? 136 : 134, mimeType: 'video/mp4; codecs="avc1.4d401f"', ...size, fps: 30, bitrate: size.height * 1700, url: `${media}/${file.id}-${size.height}.mp4?${signed}`, ...length }
        )),
        { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', audioQuality: 'AUDIO_QUALITY_MEDIUM', audioSampleRate: '48000', audioChannels: 2, bitrate: 96_000, url: `${media}/${file.id}-sound.m4a?${signed}`, ...length },
      ],
    },
    videoDetails: { videoId, title, lengthSeconds: String(file.seconds), channelId: CHANNEL.id, author: CHANNEL.name },
  };
}

function announcedSeconds(video: FakeVideo): number {
  const moved = video.moved && Date.now() - beginning(video) >= video.moved.at ? video.moved.to : null;
  return Math.round((beginning(video) + (moved ?? video.announced ?? 0)) / 1000);
}

function clockText(video: FakeVideo): string {
  return new Date(announcedSeconds(video) * 1000).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
}

const run = (text: string) => ({ runs: [{ text }] });
const CHANNEL = { name: 'Fake Live', id: 'UCfakeLiveChannel0000000' };
const picture = (id: string) => ({ thumbnails: [{ url: `${media}/${id}.jpg`, width: 1280, height: 720 }] });

/** Null for an ask that gets no answer. */
function player(video: FakeVideo, asker: Asker): unknown {
  const ask = (asks.get(video.id) ?? 0) + 1;
  asks.set(video.id, ask);
  if (video.unanswered?.includes(ask)) return null;
  if (video.file) return filePlayer(video.file, video.id, video.title, asker);
  const videoDetails = {
    videoId: video.id,
    title: video.title,
    lengthSeconds: '0',
    channelId: CHANNEL.id,
    author: CHANNEL.name,
    isLiveContent: true,
    thumbnail: picture(video.id),
  };
  if (!isOn(video)) {
    const minutes = Math.max(0, Math.round((announcedSeconds(video) * 1000 - Date.now()) / 60_000));
    return {
      playabilityStatus: {
        status: 'LIVE_STREAM_OFFLINE',
        reason: `This live event will begin in ${minutes} minutes.`,
        playableInEmbed: true,
        errorScreen: errorScreen(video),
        liveStreamability: {
          liveStreamabilityRenderer: {
            videoId: video.id,
            offlineSlate: { liveStreamOfflineSlateRenderer: { scheduledStartTime: String(announcedSeconds(video)), canShowCountdown: true } },
            pollDelayMs: '15000',
          },
        },
      },
      videoDetails: { ...videoDetails, isUpcoming: true },
    };
  }
  return {
    playabilityStatus: { status: 'OK', playableInEmbed: true },
    streamingData: { expiresInSeconds: '21540', adaptiveFormats: [], hlsManifestUrl: `${media}/master.m3u8` },
    captions: {
      playerCaptionsTracklistRenderer: {
        captionTracks: [{ baseUrl: `https://www.youtube.com/api/timedtext?v=${video.id}&lang=en`, name: run('English'), vssId: '.en', languageCode: 'en' }],
      },
    },
    videoDetails: { ...videoDetails, isLive: true },
  };
}

/** The watch page. **`isLive` is true while it waits, too**: YouTube's own answer, and what hid F70. */
function next(video: FakeVideo): unknown {
  const on = isOn(video);
  return {
    contents: {
      twoColumnWatchNextResults: {
        results: {
          results: {
            contents: [
              {
                videoPrimaryInfoRenderer: {
                  title: run(video.title),
                  viewCount: { videoViewCountRenderer: video.file ? { viewCount: run('64 views') } : { viewCount: run(on ? '64 watching now' : '23 waiting'), isLive: true } },
                  dateText: { simpleText: video.file ? 'Dec 24, 2026' : on ? 'Started streaming just now' : `Scheduled for ${clockText(video)}` },
                },
              },
              {
                videoSecondaryInfoRenderer: {
                  attributedDescription: { content: 'Nothing here is on YouTube. See tools/fake-live.' },
                  owner: {
                    videoOwnerRenderer: {
                      title: run(CHANNEL.name),
                      navigationEndpoint: { browseEndpoint: { browseId: CHANNEL.id } },
                      thumbnail: picture('avatar'),
                    },
                  },
                },
              },
            ],
          },
        },
      },
    },
    currentVideoEndpoint: { watchEndpoint: { videoId: video.id } },
  };
}

const lengthText = ({ seconds }: FakeFile) => `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;

/** The older tile, which search sends. It has the start as a number. */
function classicTile(video: FakeVideo): unknown {
  return {
    videoRenderer: {
      videoId: video.id,
      title: run(video.title),
      thumbnail: picture(video.id),
      ownerText: { runs: [{ text: CHANNEL.name, navigationEndpoint: { browseEndpoint: { browseId: CHANNEL.id } } }] },
      channelThumbnailSupportedRenderers: { channelThumbnailWithLinkRenderer: { thumbnail: picture('avatar') } },
      ...(video.file
        ? { viewCountText: run('64 views'), lengthText: run(lengthText(video.file)) }
        : isOn(video)
        ? { viewCountText: run('64 watching'), thumbnailOverlays: [{ thumbnailOverlayTimeStatusRenderer: { text: { simpleText: 'LIVE' }, style: 'LIVE' } }] }
        : {
            upcomingEventData: { startTime: String(announcedSeconds(video)), isReminderSet: false },
            badges: [{ metadataBadgeRenderer: { style: 'BADGE_STYLE_TYPE_SIMPLE', label: 'Upcoming' } }],
          }),
    },
  };
}

/** The newer tile, which the feeds and a channel's page send. It has the start only in words. */
function lockupTile(video: FakeVideo, { named = true } = {}): unknown {
  const on = isOn(video);
  const part = (content: string) => ({ text: { content } });
  return {
    lockupViewModel: {
      contentId: video.id,
      contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
      contentImage: {
        thumbnailViewModel: {
          image: { sources: [{ url: `${media}/${video.id}.jpg`, width: 1280, height: 720 }] },
          overlays: [
            {
              thumbnailBottomOverlayViewModel: {
                badges: [{ thumbnailBadgeViewModel: { text: video.file ? lengthText(video.file) : on ? 'LIVE' : 'Upcoming', badgeStyle: `THUMBNAIL_OVERLAY_BADGE_STYLE_${on && !video.file ? 'LIVE' : 'DEFAULT'}` } }],
              },
            },
          ],
        },
      },
      metadata: {
        lockupMetadataViewModel: {
          title: { content: video.title },
          metadata: {
            contentMetadataViewModel: {
              metadataRows: [
                ...(named ? [{ metadataParts: [part(CHANNEL.name)] }] : []),
                { metadataParts: video.file ? [part('64 views')] : on ? [part('64 watching')] : [part('23 waiting'), part(`Scheduled for ${clockText(video)}`)] },
              ],
            },
          },
        },
      },
    },
  };
}

const home = () => ({
  contents: {
    twoColumnBrowseResultsRenderer: {
      tabs: [{ tabRenderer: { selected: true, content: { richGridRenderer: { contents: all.map((video) => ({ richItemRenderer: { content: lockupTile(video) } })) } } } }],
    },
  },
});

/** The channel's page: Home, with all of it in one row, or the Live tab. Its own tiles do not name it (F67). */
function channel(asked: string | undefined): unknown {
  // A tab's params are a protobuf whose first field is the tab's path.
  const params = (path: string) => Buffer.from([0x12, path.length, ...Buffer.from(path)]).toString('base64');
  const live = { browseEndpoint: { browseId: CHANNEL.id, params: params('streams') } };
  const isLive = asked === live.browseEndpoint.params;
  const tiles = all.map((video) => lockupTile(video, { named: false }));
  const row = { title: run('Live streams'), endpoint: live, content: { horizontalListRenderer: { items: tiles } } };
  return {
    header: {
      pageHeaderRenderer: {
        content: {
          pageHeaderViewModel: {
            title: { dynamicTextViewModel: { text: { content: CHANNEL.name } } },
            image: { decoratedAvatarViewModel: { avatar: { avatarViewModel: { image: { sources: picture('avatar').thumbnails } } } } },
          },
        },
      },
    },
    metadata: { channelMetadataRenderer: { externalId: CHANNEL.id, title: CHANNEL.name } },
    contents: {
      twoColumnBrowseResultsRenderer: {
        tabs: [
          {
            tabRenderer: {
              title: 'Home',
              endpoint: { browseEndpoint: { browseId: CHANNEL.id, params: params('featured') } },
              ...(isLive ? {} : { selected: true, content: { sectionListRenderer: { contents: [{ itemSectionRenderer: { contents: [{ shelfRenderer: row }] } }] } } }),
            },
          },
          {
            tabRenderer: {
              title: 'Live',
              endpoint: live,
              ...(isLive ? { selected: true, content: { richGridRenderer: { contents: tiles.map((content) => ({ richItemRenderer: { content } })) } } } : {}),
            },
          },
        ],
      },
    },
  };
}

const search = () => ({
  contents: { twoColumnSearchResultsRenderer: { primaryContents: { sectionListRenderer: { contents: [{ itemSectionRenderer: { contents: all.map(classicTile) } }] } } } },
});

/**
 * What youtubei.js reads to open a session: a device description with who is asking in it, who is
 * someone new every time. 13 is the visitor id, 107 the rollout token.
 */
function sessionData(): string {
  const device: unknown[] = Array.from({ length: 108 }, () => null);
  const who = crypto.randomUUID();
  Object.assign(device, { 0: 'en', 1: 'US', 3: '127.0.0.1', 13: `fakeVisitor${who}`.repeat(12), 14: 'Mozilla/5.0', 15: '1', 16: '2.20261222.00.00', 17: 'Windows', 18: '10.0', 61: ['fake'], 79: 'UTC', 86: 'Fake', 87: '1.0', 103: 'fake', 107: who });
  return `)]}'\n${JSON.stringify([['yt.sw.adr', null, [[device], 'fake-key']]])}`;
}

/** The answer to one request, or null for an address this does not know. */
function answer(url: URL, body: string | null): { type: string; text: string } | null {
  const json = (value: unknown) => ({ type: 'application/json', text: JSON.stringify(value) });
  if (url.hostname.endsWith('youtube.com') || url.hostname === 'youtubei.googleapis.com') {
    if (url.pathname === '/sw.js_data') return { type: 'application/json', text: sessionData() };
    if (url.pathname === '/iframe_api') return { type: 'text/javascript', text: String.raw`var scriptUrl = 'https:\/\/www.youtube.com\/s\/player\/fa4e11fe\/www-widgetapi.vflset\/www-widgetapi.js';` };
    if (url.pathname === '/api/timedtext') return json({ events: [{ tStartMs: 0, dDurationMs: 3_600_000, segs: [{ utf8: 'A made-up caption.' }] }] });
    if (url.pathname.startsWith('/s/player/')) return { type: 'text/javascript', text: 'var _yt_player={};(function(g){var a={signatureTimestamp:20000,b:1};})(_yt_player);' };
    const endpoint = /^\/youtubei\/v1\/(.+)$/.exec(url.pathname)?.[1];
    if (endpoint === undefined) return null;
    const asked = JSON.parse(body ?? '{}') as { videoId?: string; browseId?: string; params?: string; context?: { client?: { rolloutToken?: string; clientName?: string } } };
    // By the rollout token and not by the visitor id: it is what half a new identity would keep.
    const asker = { who: asked.context?.client?.rolloutToken ?? 'nobody', client: asked.context?.client?.clientName ?? 'none' };
    const video = all.find((candidate) => candidate.id === asked.videoId);
    if (endpoint === 'player' && video) {
      const said = player(video, asker);
      return said === null ? null : json(said);
    }
    const trailer = all.find((candidate) => candidate.trailer?.id === asked.videoId)?.trailer;
    if (endpoint === 'player' && trailer) return json(filePlayer(trailer, trailer.id, 'A trailer', asker));
    if (endpoint === 'config') return json({});
    if (endpoint === 'next' && video) return json(next(video));
    if (endpoint === 'browse') return json(asked.browseId === CHANNEL.id ? channel(asked.params) : home());
    if (endpoint === 'search') return json(search());
  }
  return null;
}

/** The addresses mpv and the pictures use; the sidecar reads the master from here itself. */
const isLocal = (url: URL) => url.hostname === '127.0.0.1' || url.hostname === 'localhost';

const real = globalThis.fetch;
globalThis.fetch = Object.assign(async (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
  const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url);
  if (isLocal(url) && process.env['FAKE_LIVE_MEDIA']) return real(input, init);
  if (isLocal(url) && url.pathname === '/master.m3u8') return new Response(master(), { headers: { 'content-type': 'application/vnd.apple.mpegurl' } });
  const sent = init?.body ?? (input instanceof Request ? await input.clone().text() : null);
  const body = typeof sent === 'string' ? sent : sent ? new TextDecoder().decode(sent as Uint8Array) : null;
  const known = answer(url, body);
  if (process.env['FAKE_LIVE_TRACE']) process.stderr.write(`fake-live: ${known ? 'answered' : 'REFUSED'} ${url.hostname}${url.pathname}\n`);
  if (known === null) return new Response('fake-live does not know this address', { status: 404 });
  return new Response(known.text, { headers: { 'content-type': known.type } });
}, real) as typeof fetch;

/** The master a test gets, in the shape of YouTube's: sound apart from the picture, two heights. */
function master(): string {
  return [
    '#EXTM3U',
    '#EXT-X-INDEPENDENT-SEGMENTS',
    `#EXT-X-MEDIA:URI="${media}/sound.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES`,
    '#EXT-X-STREAM-INF:BANDWIDTH=1200000,CODECS="mp4a.40.2,avc1.4D401F",RESOLUTION=1280x720,FRAME-RATE=30,AUDIO="234"',
    `${media}/720.m3u8`,
    '#EXT-X-STREAM-INF:BANDWIDTH=400000,CODECS="mp4a.40.2,avc1.42C01E",RESOLUTION=640x360,FRAME-RATE=30,AUDIO="234"',
    `${media}/360.m3u8`,
    '',
  ].join('\n');
}
