#!/usr/bin/env bun
import { spawnSync } from 'node:child_process';
import { readdir, readFile, mkdir, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parsePlaylistMembership } from './actions/playlist.ts';
import { parseComments } from './parser/comments.ts';
import { parseFeed } from './parser/feed.ts';
import { parsePlaylistPage } from './parser/playlist.ts';
import { parseChannelAbout, parseChannelPage, parseChannelSearch, parseChannelTab } from './parser/channel.ts';
import { parseVideoDetail } from './parser/video.ts';
import { parsePlayer } from './parser/player.ts';
import { chooseAudio } from './playback/audio-tracks.ts';
import { rankAudio } from './playback/resolve.ts';
import type {
  ArtistPanel,
  ChannelAbout,
  ChannelHeader,
  ChannelPage,
  ChannelTabResult,
  Chip,
  CommentsResult,
  FeedItem,
  PlaylistMembershipResult,
  PostItem,
  Shelf,
  PlaylistResult,
  PlaybackSource,
  SignedUrl,
  VideoDetail,
  VideoItem,
} from './types.ts';
import { logger } from './log.ts';

const log = logger('corpus');

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../..');
const FIXTURES = join(ROOT, 'sidecar/fixtures');
const CORPUS = join(ROOT, 'corpus');

/**
 * Chips carry two things that must not reach a committed corpus.
 *
 * The token is base64 protobuf with the session's context baked in — the same
 * long blob repeats across every chip of a response, which is what gives it
 * away as per-session rather than per-chip. The label is a taste profile:
 * "Japanese Music", "Music Arrangements" are derived from watch history.
 *
 * `scope` and `selected` are contract fields and pass through untouched, as
 * does the "All" chip's identity — the app keys its unfiltered state off that
 * label, so genericising it would erase the selection semantics the corpus
 * exists to pin down. An empty token is that same "no filter" signal rather
 * than session data, so it also survives as-is.
 */
function sanitiseChip() {
  let category = 0;
  return (chip: Chip): Chip => {
    const isAllChip = chip.label === 'All';
    if (!isAllChip) category += 1;
    const suffix = isAllChip ? 'ALL' : String(category);
    return {
      ...chip,
      label: isAllChip ? 'All' : `Category ${category}`,
      token: chip.token ? `CHIP_TOKEN_${suffix}` : chip.token,
    };
  };
}

/**
 * Placeholders are indexed by item position.
 *
 * An unindexed corpus cannot fail the bug worth catching: a mapper that
 * assigned every item the same title passes against 24 items that all read
 * "Sanitised Title". Indexing also pins field-to-item alignment, so a mapper
 * that pairs item 3's title with item 4's channel shows up as a mismatch.
 */
function sanitiseItem(item: FeedItem, index: number): FeedItem {
  const n = index + 1;
  const seq = String(n).padStart(3, '0');
  const sanitised = { ...item } as Record<string, unknown>;

  // Ids are replaced outright, never truncated. A `F_` prefix plus 8 of a video
  // id's 11 characters leaves a search space small enough to brute force, and
  // the surviving prefix combined with the tile's visible metadata identifies
  // the video anyway. `UC`-prefixed channel ids are worse — 8 characters of a
  // channel id is close to the whole distinguishing part.
  if (sanitised.id) sanitised.id = `${ID_PREFIX[String(sanitised.kind)] ?? 'item'}_${seq}`;
  if (sanitised.channelId) sanitised.channelId = `chan_${seq}`;
  // MixItem.seedVideoId is a video id like any other — replaced, indexed to
  // the tile. `startParams` is an opaque click-target token; it is currently a
  // YouTube-wide constant and identifies nobody, but it is replaced rather than
  // kept for the same reason continuations are: the corpus is a shape
  // reference, and a token copied verbatim is a token nobody reviewed.
  if (sanitised.seedVideoId) sanitised.seedVideoId = `vid_${seq}`;
  if (sanitised.startParams) sanitised.startParams = 'START_PARAMS';

  if (sanitised.title) sanitised.title = `Sanitised Title ${n}`;
  // Free text from an arbitrary uploader — the same reasoning as `title`, and
  // a pre-existing gap: this field shipped without an exporter branch, so it
  // was passing every real snippet straight into the corpus until the first
  // re-export after it landed exercised the auditor for the first time.
  if (sanitised.descriptionSnippet) sanitised.descriptionSnippet = `Sanitised Snippet ${n}`;
  if (sanitised.channelName) sanitised.channelName = `Sanitised Channel ${n}`;
  // ChannelItem carries the channel's own name here rather than in
  // `channelName`. Branch added before a re-export that includes channel tiles
  // ships real names without anyone noticing.
  if (sanitised.name) sanitised.name = `Sanitised Channel ${n}`;
  // A mix subtitle is a track/artist list — "Daft Punk, Todd Terje, and more" —
  // which is the same taste profile the chip labels leak.
  if (sanitised.subtitle) sanitised.subtitle = `Sanitised Subtitle ${n}`;
  // Public, but not the point of the corpus — same call as `title`. First hit
  // 2026-08-27: no fixture had ever produced a `ChannelItem` before the search
  // filter fix that let real ones through.
  if (sanitised.subscriberText) sanitised.subscriberText = `Sanitised Subscribers ${n}`;

  if (sanitised.thumbnailUrl) sanitised.thumbnailUrl = `https://fake.url/img${n}.jpg`;
  if (sanitised.avatarUrl) sanitised.avatarUrl = `https://fake.url/avatar${n}.jpg`;
  if (sanitised.channelAvatarUrl) sanitised.channelAvatarUrl = `https://fake.url/avatar${n}.jpg`;
  return sanitised as unknown as FeedItem;
}

/**
 * A shelf (`todo.md` 111), sanitised. Its title is as much the account's as a chip
 * label — "Because you watched …" names a video — so it is indexed and replaced.
 * `category` and `index` are the sidecar's own closed set and a position; the
 * tiles go through the item sanitiser, numbered on from the page's own grid tiles
 * so no id repeats within a page.
 */
function sanitiseShelves(shelves: Shelf[], firstIndex: number): Shelf[] {
  let next = firstIndex;
  return shelves.map((shelf, shelfIndex) => ({
    ...shelf,
    title: shelf.title === null ? null : `Sanitised Title ${shelfIndex + 1}`,
    // A "view all" names a real playlist or a channel tab's params (Task 42): both replaced.
    link:
      shelf.link === null
        ? null
        : {
            playlistId: shelf.link.playlistId === null ? null : `list_${String(shelfIndex + 1).padStart(3, '0')}`,
            tabParams: shelf.link.tabParams === null ? null : `TAB_PARAMS_${shelfIndex + 1}`,
          },
    items: shelf.items.map((item) => {
      const index = next++;
      return item.kind === 'post' ? sanitisePost(item, index) : sanitiseItem(item, index);
    }),
  }));
}

/**
 * A community post. The text is free text from an arbitrary author, the link
 * carries the post's own id, and the author is a channel: all replaced, indexed.
 * `publishedText` and `likeCountText` are display strings (the first is kept
 * real like every other age; the second is a public count, replaced anyway).
 */
function sanitisePost(post: PostItem, index: number): PostItem {
  const n = index + 1;
  const seq = String(n).padStart(3, '0');
  return {
    ...post,
    id: `post_${seq}`,
    authorName: `Sanitised Author ${n}`,
    authorChannelId: post.authorChannelId === null ? null : `chan_${seq}`,
    authorAvatarUrl: post.authorAvatarUrl === null ? null : `https://fake.url/avatar${n}.jpg`,
    text: post.text === null ? null : `Sanitised Post Text ${n}`,
    images: post.images.map((image, i) => ({
      imageUrl: `https://fake.url/post${n}-${i + 1}.jpg`,
      imageFullUrl: image.imageFullUrl === null ? null : `https://fake.url/post${n}-${i + 1}-full.jpg`,
    })),
    // Numbered past the page's tiles so its id cannot repeat one of theirs.
    video: post.video === null ? null : (sanitiseItem(post.video, 10_000 + index) as VideoItem),
    likeCountText: post.likeCountText === null ? null : `Sanitised Likes ${n}`,
    postUrl: post.postUrl === null ? null : `https://fake.url/post/${n}`,
  };
}

const ID_PREFIX: Record<string, string> = {
  video: 'vid',
  mix: 'mix',
  playlist: 'list',
  channel: 'chan',
};

/**
 * Continuations are the same base64 session protobuf as the chip tokens, up to
 * 5.6 KB of it, and none of it is contract data.
 *
 * A contract test asserting continuation shape should assert "non-empty
 * string"; if one ever needs a realistic length, pad this filler rather than
 * keeping a real token. Session protobuf does not belong in a public repo to
 * preserve a shape nothing asserts yet.
 */
function sanitiseContinuation(continuation: string | null, index: number): string | null {
  return continuation === null ? null : `CONTINUATION_TOKEN_${index + 1}`;
}

/**
 * A `VideoDetail`, sanitised, so the Flutter contract test has one to check.
 *
 * `VideoDetail` was the one DTO the corpus did not cover, and it is the one
 * where being uncovered costs most: it is the payload the watch page is built
 * out of, and a field added here and not mirrored in `app/lib/domain` is dropped
 * by `fromJson` in silence — nothing throws, the field is simply absent.
 *
 * `related` keeps the same per-item sanitisation the feeds get, so the tiles a
 * watch page ships are audited by exactly the rule that audits a home feed
 * rather than by a second copy of it.
 */
function sanitiseVideoDetail(detail: VideoDetail): VideoDetail {
  return {
    ...detail,
    id: 'vid_001',
    title: 'Sanitised Title 1',
    // A description is free text from an arbitrary uploader — links, handles,
    // and on a personalised page sometimes the viewer's own locale formatting.
    // Replaced wholesale rather than truncated.
    description: 'Sanitised Description 1',
    channelName: 'Sanitised Channel 1',
    channelId: 'chan_001',
    channelAvatarUrl: 'https://fake.url/avatar1.jpg',
    subscriberText: detail.subscriberText === null ? null : 'Sanitised Subscribers 1',
    likeText: detail.likeText === null ? null : 'Sanitised Likes 1',
    trailerVideoId: detail.trailerVideoId === null ? null : 'vid_002',
    related: detail.related.map(sanitiseItem),
    // Song credits name real recordings and real performers, and the cover is
    // a real Google image id — all four replaced, none truncated. Indexed so a
    // mapper that gives every track the same value cannot pass.
    music: detail.music.map((track, index) => ({
      title: `Sanitised Title ${index + 1}`,
      artist: track.artist === null ? null : `Sanitised Artist ${index + 1}`,
      album: track.album === null ? null : `Sanitised Album ${index + 1}`,
      coverUrl: track.coverUrl === null ? null : `https://fake.url/cover${index + 1}.jpg`,
    })),
    // A chapter's label is the uploader's free text, usually "Artist – Song".
    // Indexed for the same reason the tracks are. `startSeconds` is a number,
    // which the auditor does not walk, and identifies nothing.
    chapters: detail.chapters.map((chapter, index) => ({
      ...chapter,
      title: `Sanitised Title ${index + 1}`,
      thumbnailUrl: chapter.thumbnailUrl === null ? null : `https://fake.url/img${index + 1}.jpg`,
    })),
    relatedContinuation: sanitiseContinuation(detail.relatedContinuation, 0),
    commentsContinuation: sanitiseContinuation(detail.commentsContinuation, 1),
  };
}

/**
 * The artist panel (Task 21 §3), sanitised the same way an item is:
 * `channelId`/`mixPlaylistId` are ids (reuses the item shapes so
 * `corpus.test.ts` needs no bespoke pattern for either), `name`/`avatarUrl`/
 * `subscriberText`/`description` reuse the shapes those fields already have
 * on other DTOs, and `handle`/`videoCountText` are the two genuinely new
 * string fields this panel introduces.
 */
function sanitiseArtistPanel(panel: ArtistPanel): ArtistPanel {
  return {
    ...panel,
    channelId: 'chan_001',
    name: 'Sanitised Channel 1',
    handle: panel.handle === null ? null : '@sanitised_handle_1',
    avatarUrl: 'https://fake.url/avatar1.jpg',
    backdropUrl: panel.backdropUrl === null ? null : 'https://fake.url/backdrop1.jpg',
    subscriberText: panel.subscriberText === null ? null : 'Sanitised Subscribers 1',
    videoCountText: panel.videoCountText === null ? null : 'Sanitised Videos 1',
    description: panel.description === null ? null : 'Sanitised Description 1',
    mixPlaylistId: panel.mixPlaylistId === null ? null : 'mix_001',
    // The shelf holds real videos, so it goes through the same per-item
    // sanitiser the surrounding results do. `backgroundColor` and
    // `baseBackgroundColor` ride the spread untouched on purpose: they are
    // YouTube's own palette for a public channel, identify nobody, and
    // replacing them would cost the corpus the one field a colour
    // regression could ever be caught by.
    shelfItems: panel.shelfItems.map(sanitiseItem),
  };
}

import type { Comment, CommentText } from './types.ts';

function sanitiseCommentText(text: CommentText, index: number): CommentText {
  return {
    content: `Sanitised Comment Text ${index + 1}`,
    styleRuns: text.styleRuns ? [{ startIndex: 0, length: 10, weightLabel: 'FONT_WEIGHT_MEDIUM' }] : undefined,
    commandRuns: text.commandRuns ? [{ startIndex: 0, length: 10, url: 'https://fake.url', videoId: 'vid_001', startTimeSeconds: 120 }] : undefined,
  };
}

function sanitiseComment(comment: Comment, index: number): Comment {
  const seq = String(index + 1).padStart(3, '0');
  return {
    ...comment,
    id: `cmt_${seq}`,
    authorName: `Sanitised Author ${index + 1}`,
    authorAvatarUrl: `https://fake.url/avatar${index + 1}.jpg`,
    authorChannelId: comment.authorChannelId ? `chan_${seq}` : null,
    text: sanitiseCommentText(comment.text, index),
    likeCount: comment.likeCount ? `Sanitised Likes ${index + 1}` : null,
    repliesContinuation: comment.repliesContinuation ? `CONTINUATION_TOKEN_${seq}` : null,
    replyParams: comment.replyParams ? 'REPLY_PARAMS' : null,
    deleteParams: comment.deleteParams ? 'DELETE_PARAMS' : null,
    // The vote blobs carry the comment id, the video id and the account's
    // channel id in a protobuf, so none of them can travel. Presence is kept
    // because the corpus asserts on it; the value is not.
    // Prefixed `COMMENT_` for a reason worth keeping: the first version used
    // `LIKE_PARAMS`, which is eleven characters of `[A-Za-z0-9_]` — exactly a
    // video id's shape — and `corpus.test.ts`'s forbidden-shape layer flagged
    // all twenty of them as a leaked video id. A placeholder has to be
    // unmistakably a placeholder.
    likeParams: comment.likeParams ? 'COMMENT_LIKE_PARAMS' : null,
    unlikeParams: comment.unlikeParams ? 'COMMENT_UNLIKE_PARAMS' : null,
    dislikeParams: comment.dislikeParams ? 'COMMENT_DISLIKE_PARAMS' : null,
    undislikeParams: comment.undislikeParams ? 'COMMENT_UNDISLIKE_PARAMS' : null,
    // `myRating` rides through untouched — it is a closed set of three, not
    // identity. That it survives the sanitiser is the whole reason the corpus
    // can assert on it.
  };
}

/** One comments page, sanitised — a single rule for the top-level fixtures and the viewer-state pair. */
function sanitiseCommentsResult(parsed: CommentsResult, continuationIndex: number) {
  return {
    ...parsed,
    chips: parsed.chips?.map(sanitiseChip()),
    items: parsed.items.map(sanitiseComment),
    continuation: sanitiseContinuation(parsed.continuation, continuationIndex),
    createParams: parsed.createParams ? 'CREATE_PARAMS' : null,
  };
}

/**
 * The save dialog's rows, sanitised. Every playlist id and title is the
 * account's own and is replaced; `WL` survives because it is the fixed public id
 * of Watch Later, not identity, and the contract tests need to find that row.
 * `removeToken` names a real video id and playlist, so it is a placeholder.
 */
function sanitiseMembership(result: PlaylistMembershipResult): PlaylistMembershipResult {
  return {
    // Watch Later and the first three others: the number of playlists an account has,
    // and how many of them are private, are the account's own and say more about it
    // than any test needs. (The capture this was taken from had 38.)
    playlists: result.playlists.slice(0, 4).map((row, index) => ({
      ...row,
      id: row.id === 'WL' ? 'WL' : `list_${String(index + 1).padStart(3, '0')}`,
      title: `Sanitised Title ${index + 1}`,
      removeToken: row.removeToken === null ? null : 'REMOVE_TOKEN',
    })),
  };
}

/**
 * The pair of captures taken with the account in *known* states
 * (`capture-viewer-state.ts`), as sanitised corpus files the contract tests can
 * assert against on a checkout that has no fixtures. Named `viewer-state-*` and
 * indexed on their own so adding them renumbers nothing that was already here.
 * A machine without `fixtures/viewer-state/` leaves the committed files alone.
 */
async function exportViewerState(): Promise<void> {
  const dir = join(FIXTURES, 'viewer-state');
  let present: string[];
  try {
    present = await readdir(dir);
  } catch {
    log.info('no fixtures/viewer-state/ on this machine — its corpus files are left as committed');
    return;
  }
  const load = async (file: string): Promise<unknown> => JSON.parse(await readFile(join(dir, file), 'utf8'));
  const write = (name: string, value: unknown) =>
    writeFile(join(CORPUS, `viewer-state-${name}.json`), JSON.stringify(value, null, 2), 'utf8');

  for (const phase of ['before', 'after', 'disliked']) {
    if (!present.includes(`watch-${phase}.json`)) continue;
    const detail = parseVideoDetail(await load(`watch-${phase}.json`), `viewer-state-${phase}`);
    await write(`video-detail-${phase}`, sanitiseVideoDetail(detail));
  }
  for (const phase of ['before', 'after']) {
    if (!present.includes(`membership-${phase}.json`)) continue;
    await write(`membership-${phase}`, sanitiseMembership(parsePlaylistMembership(await load(`membership-${phase}.json`))));
  }
  for (const [index, name] of ['comments-before', 'comments-after', 'comments-after-anonymous', 'comments-disliked'].entries()) {
    if (!present.includes(`${name}.json`)) continue;
    await write(name, sanitiseCommentsResult(parseComments(await load(`${name}.json`), `viewer-state-${name}`), 40 + index));
  }
  log.info('exported the viewer-state corpus files');
}

async function main() {
  await mkdir(CORPUS, { recursive: true });
  const files = (await readdir(FIXTURES)).filter(
    (file) => file.endsWith('.json') && !file.startsWith('player-') && file !== 'manifest.json',
  );

  for (const [fileIndex, file] of files.entries()) {
    const name = file.replace(/\.json$/, '');
    // A channel page is not a feed; `exportChannels` reads those through the channel parser.
    if (file.startsWith('channel-')) continue;
    const raw = JSON.parse(await readFile(join(FIXTURES, file), 'utf8'));

    if (file.startsWith('comments')) {
      const result = sanitiseCommentsResult(parseComments(raw, name), fileIndex);
      await writeFile(join(CORPUS, file), JSON.stringify(result, null, 2), 'utf8');
      log.info(`exported sanitised ${file}`);
      continue;
    }

    // Shelves are `feed.home`'s alone: every other surface keeps a shelf's tiles in
    // `items`, so its corpus file carries no `shelves` key at all.
    const isHome = name.startsWith('home');
    const { shelves, ...parsed } = parseFeed(raw, name, undefined, { shelves: isHome });

    const result = {
      ...parsed,
      chips: parsed.chips.map(sanitiseChip()),
      items: parsed.items.map(sanitiseItem),
      ...(isHome ? { shelves: sanitiseShelves(shelves, parsed.items.length) } : {}),
      continuation: sanitiseContinuation(parsed.continuation, fileIndex),
      artistPanel: parsed.artistPanel ? sanitiseArtistPanel(parsed.artistPanel) : null,
    };

    await writeFile(join(CORPUS, file), JSON.stringify(result, null, 2), 'utf8');
    log.info(`exported sanitised ${file}`);
    
    // Also export VideoDetail for watch responses
    if (file === 'watch.json') {
      const { parseVideoDetail } = await import('./parser/video.ts');
      // For testing, we mock the player response if parseVideoDetail needs it, but watch.json has it in the tree
      const detail = parseVideoDetail(raw);
      if (detail) {
        // Sanitize detail
        const sanitisedDetail = {
          ...detail,
          id: 'vid_001',
          title: 'Sanitised Title 1',
          channelName: 'Sanitised Channel 1',
          channelId: 'chan_001',
          channelAvatarUrl: 'https://fake.url/avatar1.jpg',
          related: detail.related.map(sanitiseItem),
          relatedContinuation: sanitiseContinuation(detail.relatedContinuation, fileIndex),
          commentsContinuation: sanitiseContinuation(detail.commentsContinuation, fileIndex + 1),
        };
        await writeFile(join(CORPUS, 'video-detail.json'), JSON.stringify(sanitisedDetail, null, 2), 'utf8');
        log.info(`exported sanitised video-detail.json`);
      }
    }
  }

  // The watch fixture twice: once as the sidebar feed above, once as the
  // `VideoDetail` the watch page actually renders. Same capture, two DTOs, and
  // the second one had no corpus coverage at all until now.
  const watch = join(FIXTURES, 'watch.json');
  if (files.includes('watch.json')) {
    const detail = parseVideoDetail(JSON.parse(await readFile(watch, 'utf8')), 'video-detail');
    await writeFile(
      join(CORPUS, 'video-detail.json'),
      JSON.stringify(sanitiseVideoDetail(detail), null, 2),
      'utf8',
    );
    log.info('exported sanitised video-detail.json');
  }

  await exportPlaylistGet(files);
  await exportChannels(files);
  await exportViewerState();
  await exportPlaybackSource();

  audit();
}

/**
 * A `PlaybackSource` with several audio tracks (Task 39), so the app's model is checked against
 * `audioTracks` and `audioTrackId` as the sidecar ships them.
 *
 * **From the committed, hand-built fixture, through the real code**: `parsePlayer` reads the
 * track fields and `xtags`, `rankAudio` and `chooseAudio` pick and list. A raw `/player` capture
 * never reaches the corpus (or the repository) — the commit hook refuses one. The URLs, the
 * session and the track ids and names are placeholders: none identifies anyone, but the corpus is
 * a shape reference and a real stream URL is not one to keep.
 */
async function exportPlaybackSource(): Promise<void> {
  const raw = JSON.parse(await readFile(join(ROOT, 'sidecar/test/data/player-audio-tracks.json'), 'utf8'));
  const response = parsePlayer(raw);
  const choice = chooseAudio(rankAudio(response.formats), null);
  if (choice === null || choice.tracks.length < 2) throw new Error('player-audio-tracks.json lists no tracks');

  const placeholder = new Map(choice.tracks.map((track, index) => [track.id, `track_${String(index + 1).padStart(3, '0')}`]));
  const source: PlaybackSource = {
    sessionId: 'SESSION_ID',
    durationMs: response.durationSeconds === null ? null : response.durationSeconds * 1000,
    startTimestamp: null,
    storyboardTemplate: null,
    posterUrl: null,
    qualityDegraded: false,
    transport: 'plain',
    audioTracks: choice.tracks.map((track, index) => ({ ...track, id: placeholder.get(track.id)!, displayName: `Sanitised Track ${index + 1}` })),
    audioTrackId: choice.audioTrackId === null ? null : placeholder.get(choice.audioTrackId)!,
    variants: [1080, 720].map((height, index) => ({
      videoUrl: `https://fake.url/video${index + 1}` as SignedUrl,
      audioUrl: 'https://fake.url/audio1' as SignedUrl,
      itag: null,
      height,
      fps: 30,
      videoCodec: 'vp9',
      audioCodec: choice.format.codecs ?? 'opus',
    })),
  };
  await writeFile(join(CORPUS, 'playback-source.json'), JSON.stringify(source, null, 2), 'utf8');
  log.info('exported sanitised playback-source.json');
}

/**
 * `playlist.get`'s own answer, sanitised.
 *
 * The loop above runs every fixture through `parseFeed`, so the six
 * `playlist*.json` entries have a feed page's shape and none of them holds what
 * `playlist.get` adds: the title, the count and the header. The app decodes
 * those by hand, and nothing checked that the two sides agree on a single key.
 */
function sanitisePlaylistResult(result: PlaylistResult, index: number): PlaylistResult {
  const header = result.header;
  // Three rows are enough to be a list. More of somebody's private playlist
  // than a shape reference needs is more than belongs in a public repository.
  const items = result.items.slice(0, 3).map((item, position) => sanitiseItem(item, position) as VideoItem);
  return {
    header:
      header === null
        ? null
        : {
            thumbnailUrl: header.thumbnailUrl === null ? null : 'https://fake.url/img1.jpg',
            ownerName: header.ownerName === null ? null : 'Sanitised Channel 1',
            ownerChannelId: header.ownerChannelId === null ? null : 'chan_001',
            ownerAvatarUrl: header.ownerAvatarUrl === null ? null : 'https://fake.url/avatar1.jpg',
            // Kept, as an item's is: a display string the contract passes through.
            viewCountText: header.viewCountText,
            description: header.description === null ? null : 'Sanitised Description 1',
            // `visibility`, `backgroundColor` and `isOwnedByViewer` are the
            // sidecar's own closed set, YouTube's palette and a flag. They are
            // the fields this entry exists to pin, and they identify nobody.
            visibility: header.visibility,
            backgroundColor: header.backgroundColor,
            isOwnedByViewer: header.isOwnedByViewer,
          },
    title: result.title === null ? null : 'Sanitised Title 1',
    // How long somebody's own playlist is is theirs. The number of rows kept
    // says nothing and is still a number where one is expected.
    videoCount: result.videoCount === null ? null : items.length,
    items,
    continuation: sanitiseContinuation(result.continuation, index),
  };
}

/**
 * A channel header (Task 42). The channel is public, but every string names it, so all of
 * them are replaced, indexed; the booleans are kept.
 */
function sanitiseChannelHeader(header: ChannelHeader, n: number): ChannelHeader {
  const seq = String(n).padStart(3, '0');
  const or = <T>(value: T | null, replacement: T): T | null => (value === null ? null : replacement);
  return {
    ...header,
    channelId: `chan_${seq}`,
    name: `Sanitised Channel ${n}`,
    handle: or(header.handle, `@sanitised_handle_${n}`),
    avatarUrl: or(header.avatarUrl, `https://fake.url/avatar${n}.jpg`),
    bannerUrl: or(header.bannerUrl, `https://fake.url/banner${n}.jpg`),
    subscriberCountText: or(header.subscriberCountText, `Sanitised Subscribers ${n}`),
    videoCountText: or(header.videoCountText, `Sanitised Videos ${n}`),
    countsLabel: or(header.countsLabel, `Sanitised Counts ${n}`),
    descriptionSnippet: or(header.descriptionSnippet, `Sanitised Snippet ${n}`),
    firstLinkText: or(header.firstLinkText, `Sanitised Link ${n}`),
    moreLinksText: or(header.moreLinksText, `Sanitised More Links ${n}`),
  };
}

/** A tab page: tiles and posts through their own sanitisers, chips and tokens replaced. */
function sanitiseChannelTab(result: ChannelTabResult, index: number): ChannelTabResult {
  const items = result.items.map((item, i) => (item.kind === 'post' ? sanitisePost(item, index + i) : sanitiseItem(item, index + i)));
  return {
    ...result,
    items,
    shelves: sanitiseShelves(result.shelves, index + items.length),
    chips: result.chips.map((chip, i) => ({ ...chip, label: `Category ${i + 1}`, token: `CHIP_TOKEN_${i + 1}` })),
    continuation: sanitiseContinuation(result.continuation, index),
  };
}

function sanitiseChannelPage(page: ChannelPage, index: number): ChannelPage {
  return {
    header: sanitiseChannelHeader(page.header, index),
    tabs: page.tabs.map((tab, i) => ({ ...tab, title: `Sanitised Title ${i + 1}`, params: `TAB_PARAMS_${i + 1}` })),
    droppedTabs: page.droppedTabs.map((_, i) => `Sanitised Tab ${i + 1}`),
    searchParams: page.searchParams === null ? null : 'SEARCH_PARAMS',
    aboutToken: sanitiseContinuation(page.aboutToken, index),
    firstTab: page.firstTab === null ? null : sanitiseChannelTab(page.firstTab, index),
  };
}

function sanitiseChannelAbout(about: ChannelAbout, n: number): ChannelAbout {
  const or = (value: string | null, replacement: string): string | null => (value === null ? null : replacement);
  return {
    description: or(about.description, `Sanitised Description ${n}`),
    artistBio: or(about.artistBio, `Sanitised Bio ${n}`),
    links: about.links.map((_, i) => ({ title: `Sanitised Title ${i + 1}`, url: 'https://fake.url' })),
    subscriberCountText: or(about.subscriberCountText, `Sanitised Subscribers ${n}`),
    videoCountText: or(about.videoCountText, `Sanitised Videos ${n}`),
    // A public count, kept like every other viewCountText.
    viewCountText: about.viewCountText,
    joinedText: or(about.joinedText, `Sanitised Joined ${n}`),
    country: or(about.country, `Sanitised Country ${n}`),
    canonicalUrl: or(about.canonicalUrl, `Sanitised Channel Url ${n}`),
  };
}

/**
 * Task 42: one entry per channel method's answer, each through the parser its handler
 * answers with, from the anonymous `channel-*.json` captures (`src/fixtures.ts`).
 */
async function exportChannels(files: string[]): Promise<void> {
  if (!files.includes('channel-home.json')) {
    log.info('no channel-home.json on this machine: the channel corpus is left as committed');
    return;
  }
  const load = async (name: string) => JSON.parse(await readFile(join(FIXTURES, name), 'utf8'));
  const page = parseChannelPage(await load('channel-home.json'), null);
  const owner = page.header.channelId;
  const out = async (name: string, value: unknown) => {
    await writeFile(join(CORPUS, name), JSON.stringify(value, null, 2), 'utf8');
    log.info(`exported sanitised ${name}`);
  };
  await out('channel-page.json', sanitiseChannelPage(page, 70));
  for (const [index, tab] of (['videos', 'playlists', 'posts'] as const).entries()) {
    const fixture = `channel-${tab}.json`;
    if (!files.includes(fixture)) continue;
    const result = parseChannelTab(await load(fixture), { channelId: owner, continuation: false });
    await out(`channel-tab-${tab}.json`, sanitiseChannelTab(result, 100 + 50 * index));
  }
  if (files.includes('channel-about.json')) {
    await out('channel-about.json', sanitiseChannelAbout(parseChannelAbout(await load('channel-about.json')), 71));
  }
  if (files.includes('channel-search.json')) {
    const found = parseChannelSearch(await load('channel-search.json'), { channelId: owner, continuation: false });
    await out('channel-search.json', {
      items: found.items.map((item, i) => sanitiseItem(item, 300 + i)),
      continuation: sanitiseContinuation(found.continuation, 72),
    });
  }
}

/**
 * Two entries, both through `parsePlaylistPage`, the function the handler
 * itself answers with: a first page of a playlist the viewer owns (a header,
 * with `visibility` and `isOwnedByViewer` in a known state), and a continuation
 * (no header).
 *
 * **The continuation entry is a first-page capture parsed as a continuation.**
 * No continuation response has been captured, and one cannot be added without
 * a full capture run (`fixtures.ts`). What it pins is the answer's shape for a
 * continuation, which is what the app decodes; it says nothing about how a real
 * continuation body is walked.
 */
async function exportPlaylistGet(files: string[]): Promise<void> {
  const entries = [
    { fixture: 'playlist-private-owned.json', out: 'playlist-get-first.json', isContinuation: false },
    { fixture: 'playlist-public-anon.json', out: 'playlist-get-continuation.json', isContinuation: true },
  ];
  for (const [index, entry] of entries.entries()) {
    if (!files.includes(entry.fixture)) {
      log.info(`no ${entry.fixture} on this machine: corpus/${entry.out} is left as committed`);
      continue;
    }
    const raw = JSON.parse(await readFile(join(FIXTURES, entry.fixture), 'utf8'));
    const page = parsePlaylistPage(raw, entry.isContinuation, entry.fixture);
    await writeFile(join(CORPUS, entry.out), JSON.stringify(sanitisePlaylistResult(page, 60 + index), null, 2), 'utf8');
    log.info(`exported sanitised ${entry.out}`);
  }
}

/**
 * Run the auditor the export exists to satisfy, and fail if it fails.
 *
 * `corpus.test.ts` is a closed world: every string in `corpus/` must match the
 * synthetic shape its field is supposed to have, so a DTO field added without a
 * matching branch above ships real data and turns the suite red. That is the
 * design working — but only if someone runs it. On 2026-09-04 this export ran
 * after the last `bun run check` of a session, and the session was reported
 * green while the auditor was red. The export had broken the suite that
 * validates it, and the failure surfaced in a file nobody had touched.
 *
 * So the export runs it itself, rather than trusting the next person to. It is
 * spawned here rather than only chained in `package.json` because the direct
 * invocation — `bun run src/export-contract-corpus.ts` — is the one that
 * actually gets typed, and a script-level `&&` does nothing for it.
 */
function audit(): void {
  log.info('running the corpus auditor over what was just exported…');
  const result = spawnSync('bun', ['test', 'test/corpus.test.ts'], {
    cwd: join(ROOT, 'sidecar'),
    stdio: ['ignore', 'inherit', 'inherit'],
  });

  if (result.error) {
    // Not fatal by itself, but it must not read as a pass: the corpus is
    // written and unverified, which is exactly the state this guards against.
    log.error(
      `could not run the corpus auditor (${result.error.message}). ` +
        'The corpus is exported but UNVERIFIED — run `bun test test/corpus.test.ts`.',
    );
    process.exit(1);
  }

  if (result.status !== 0) {
    log.error(
      'the corpus auditor is RED against the corpus just exported. A new DTO field ' +
        'almost certainly needs a branch in this file and a shape in SANITISED_SHAPE — ' +
        'until then `corpus/` may contain real capture data. Do not commit it.',
    );
    process.exit(result.status ?? 1);
  }

  log.info('corpus auditor green');
}

main().catch((error: unknown) => {
  // `.catch(console.error)` printed the error and exited 0, so a failed export
  // was indistinguishable from a successful one to anything downstream.
  log.error(`export failed: ${error instanceof Error ? error.stack : String(error)}`);
  process.exit(1);
});
