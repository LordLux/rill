/**
 * Channel pages — Task 42 §2, `protocol.md` §3.3b, `architecture.md` F67. Offline.
 *
 * Three layers: synthetic trees built from the shapes F67 measured (they always run),
 * the anonymous captures in `fixtures/channel-*.json` (they run where a capture exists;
 * `src/fixtures.ts` declares them), and the RPC server's parameter checks, which must
 * answer `BAD_REQUEST` before any request is made.
 */

import { describe, expect, test } from 'bun:test';
import { spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import * as readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { getChannel } from '../src/channel/service.ts';
import type { Session } from '../src/innertube/session.ts';
import {
  fillOwner,
  isSupportedTabParams,
  paramsFromToken,
  parseChannelAbout,
  parseChannelPage,
  parseChannelSearch,
  parseChannelTab,
  tabSlugFromParams,
} from '../src/parser/channel.ts';
import { unwrapRedirect } from '../src/parser/links.ts';
import type { ChannelPage, ShelfItem, VideoItem } from '../src/types.ts';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIXTURES = join(HERE, '..', 'fixtures');
const hasFixture = (name: string) => existsSync(join(FIXTURES, `${name}.json`));
const fixture = (name: string): unknown => JSON.parse(readFileSync(join(FIXTURES, `${name}.json`), 'utf8'));

const CHANNEL = 'UCsynthetic000000000000a';

/** A tab's params: field 2 (`0x12`) is the tab's path, as YouTube writes it. */
function params(slug: string): string {
  return Buffer.concat([Buffer.from([0x12, slug.length]), Buffer.from(slug, 'latin1'), Buffer.from([0xf2, 0x06, 0x00])]).toString('base64');
}

const icon = (name: string) => ({ sources: [{ clientResource: { imageName: name } }] });
const ytIcon = (name: string) => ({ sources: [{ customImageSource: { youtubeIconSource: { clientResource: { icon: name } } } }] });

function header(options: { marks?: string[]; parts?: unknown[]; actions?: unknown; noAttribution?: boolean } = {}) {
  return {
    pageHeaderRenderer: {
      pageTitle: 'Synthetic Channel',
      content: {
        pageHeaderViewModel: {
          title: {
            dynamicTextViewModel: {
              text: {
                content: 'Synthetic Channel',
                attachmentRuns: (options.marks ?? []).map((mark) => ({ startIndex: 17, length: 0, element: { type: { imageType: { image: icon(mark) } } } })),
              },
            },
          },
          image: { decoratedAvatarViewModel: { avatar: { avatarViewModel: { image: { sources: [{ url: 'https://i.example.test/avatar.jpg', width: 160, height: 160 }] } } } } },
          metadata: {
            contentMetadataViewModel: {
              metadataRows: [
                {
                  metadataParts: options.parts ?? [
                    { text: { content: '@synthetic' } },
                    {
                      text: {
                        content: '17M8K',
                        attachmentRuns: [{ startIndex: 3, length: 0, element: { type: { imageType: { image: ytIcon('YTICON_OUTLINE_VIDEO_S24') } } } }],
                      },
                      leadingIcon: ytIcon('YTICON_OUTLINE_PERSON2_S24'),
                      accessibilityLabel: '17 million subscribers, 8K videos',
                    },
                  ],
                },
              ],
            },
          },
          actions: options.actions ?? {
            flexibleActionsViewModel: {
              actionsRows: [{ actions: [{ buttonViewModel: { title: 'Subscribe', onTap: { innertubeCommand: { modalEndpoint: { modal: { button: { signInEndpoint: {} } } } } } } }] }],
            },
          },
          description: {
            descriptionPreviewViewModel: {
              description: { content: 'A synthetic description' },
              rendererContext: { commandContext: { onTap: { innertubeCommand: { continuationCommand: { token: 'ABOUT_TOKEN_SYNTHETIC_0000000' } } } } },
            },
          },
          ...(options.noAttribution
            ? {}
            : { attribution: { attributionViewModel: { text: { content: ' example.test' }, suffix: { content: 'and 2 more links' } } } }),
          banner: { imageBannerViewModel: { image: { sources: [{ url: 'https://i.example.test/banner.jpg', width: 2560, height: 424 }] } } },
        },
      },
    },
  };
}

const tile = (id: string, extra: Record<string, unknown> = {}) => ({
  richItemRenderer: {
    content: {
      lockupViewModel: {
        contentId: id,
        contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
        metadata: { lockupMetadataViewModel: { title: { content: `Synthetic video ${id}` }, ...extra } },
        contentImage: { thumbnailViewModel: { image: { sources: [{ url: `https://i.example.test/${id}.jpg`, width: 480, height: 270 }] } } },
      },
    },
  },
});

function tab(slug: string, selected: boolean, content: unknown = null, title = slug) {
  return { tabRenderer: { title, selected, endpoint: { browseEndpoint: { browseId: CHANNEL, params: params(slug) } }, ...(selected ? { content } : {}) } };
}

function page(tabs: unknown[], headerNode: unknown = header()) {
  return {
    header: headerNode,
    metadata: { channelMetadataRenderer: { externalId: CHANNEL, title: 'Synthetic Channel' } },
    contents: { twoColumnBrowseResultsRenderer: { tabs } },
  };
}

const grid = (items: unknown[], extra: Record<string, unknown> = {}) => ({ richGridRenderer: { contents: items, ...extra } });

const searchTab = { expandableTabRenderer: { title: 'Search', selected: false, endpoint: { browseEndpoint: { browseId: CHANNEL, params: 'SEARCH_PARAMS' } } } };

// ---------------------------------------------------------------------------

describe('tabs are named by their params', () => {
  test('the path inside the params names the tab, whatever the title says', () => {
    expect(tabSlugFromParams(params('streams'))).toBe('streams');
    const parsed = parseChannelPage(page([tab('featured', true, { sectionListRenderer: { contents: [] } }, 'Startseite'), tab('streams', false, null, 'Live'), searchTab]), CHANNEL);
    expect(parsed.tabs.map((t) => t.kind)).toEqual(['home', 'live']);
    expect(parsed.tabs[0]!.title).toBe('Startseite');
    expect(parsed.searchParams).toBe('SEARCH_PARAMS');
  });

  test('Shorts is dropped silently; Store and an unknown path are dropped and listed', () => {
    const parsed = parseChannelPage(
      page([tab('videos', true, grid([])), tab('shorts', false), tab('store', false, null, 'Store'), tab('somethingnew', false, null, 'New')]),
      CHANNEL,
    );
    expect(parsed.tabs.map((t) => t.kind)).toEqual(['videos']);
    expect(parsed.droppedTabs).toEqual(['Store', 'New']);
  });

  test('the response already holds the default tab, and with no Home that is the first one', () => {
    const parsed = parseChannelPage(page([tab('videos', true, grid([tile('vid00000001')])), searchTab]), CHANNEL);
    expect(parsed.firstTab?.kind).toBe('videos');
    expect(parsed.firstTab?.items).toHaveLength(1);
  });

  test('a pasted tab link forwards supported tab params to /browse and ignores dropped ones', async () => {
    expect(isSupportedTabParams(params('videos'))).toBe(true);
    expect(isSupportedTabParams(params('shorts'))).toBe(false);
    expect(isSupportedTabParams(params('store'))).toBe(false);

    const calls: { endpoint: string; body: Record<string, unknown> }[] = [];
    const fakeSession = (resolvedParams: string | null) =>
      ({
        execute: async (endpoint: string, body: Record<string, unknown>) => {
          calls.push({ endpoint, body });
          if (endpoint === '/navigation/resolve_url') {
            return { endpoint: { browseEndpoint: { browseId: CHANNEL, ...(resolvedParams ? { params: resolvedParams } : {}) } } };
          }
          const videosSelected = body['params'] === params('videos');
          return page([
            tab('featured', !videosSelected, { sectionListRenderer: { contents: [] } }, 'Home'),
            tab('videos', videosSelected, grid([tile('vid00000001')]), 'Videos'),
          ]);
        },
      }) as unknown as Session;

    const videosPage = await getChannel(fakeSession(params('videos')), { channelId: null, url: 'https://www.youtube.com/@synthetic/videos' });
    expect(calls[1]).toEqual({ endpoint: '/browse', body: { browseId: CHANNEL, params: params('videos') } });
    expect(videosPage.firstTab?.kind).toBe('videos');

    calls.length = 0;
    const shortsPage = await getChannel(fakeSession(params('shorts')), { channelId: null, url: 'https://www.youtube.com/@synthetic/shorts' });
    expect(calls[1]).toEqual({ endpoint: '/browse', body: { browseId: CHANNEL } });
    expect(shortsPage.firstTab?.kind).toBe('home');
  });
});

describe('the header', () => {
  test('each count is named by the icon before it, with the units only in the label', () => {
    const { header: h } = parseChannelPage(page([tab('featured', true, null)]), CHANNEL);
    expect(h).toMatchObject({
      channelId: CHANNEL,
      name: 'Synthetic Channel',
      handle: '@synthetic',
      subscriberCountText: '17M',
      videoCountText: '8K',
      countsLabel: '17 million subscribers, 8K videos',
      firstLinkText: 'example.test',
      moreLinksText: 'and 2 more links',
      avatarUrl: 'https://i.example.test/avatar.jpg',
      bannerUrl: 'https://i.example.test/banner.jpg',
    });
  });

  test('a pronouns part between the handle and the counts changes nothing', () => {
    const parts = [
      { text: { content: '@synthetic' } },
      { text: { content: 'they/them' } },
      {
        text: { content: '10511', attachmentRuns: [{ startIndex: 3, length: 0, element: { type: { imageType: { image: ytIcon('YTICON_OUTLINE_VIDEO_S24') } } } }] },
        leadingIcon: ytIcon('YTICON_OUTLINE_PERSON2_S24'),
      },
    ];
    const { header: h } = parseChannelPage(page([tab('featured', true, null)], header({ parts })), CHANNEL);
    expect([h.handle, h.subscriberCountText, h.videoCountText]).toEqual(['@synthetic', '105', '11']);
  });

  test('a Topic channel: no handle, a video count only, no subscribe button', () => {
    const parts = [{ text: { content: '553' }, leadingIcon: ytIcon('YTICON_OUTLINE_VIDEO_S24'), accessibilityLabel: '553 videos' }];
    const { header: h } = parseChannelPage(page([tab('featured', true, null)], header({ parts, actions: {}, noAttribution: true })), CHANNEL);
    expect(h).toMatchObject({ handle: null, subscriberCountText: null, videoCountText: '553', canSubscribe: false, isSubscribed: false, firstLinkText: null });
  });

  test('the marks are images in the title, verified and artist', () => {
    expect(parseChannelPage(page([tab('featured', true, null)], header({ marks: ['CHECK_CIRCLE_FILLED'] })), CHANNEL).header).toMatchObject({ isVerified: true, isArtistChannel: false });
    expect(parseChannelPage(page([tab('featured', true, null)], header({ marks: ['AUDIO_BADGE'] })), CHANNEL).header).toMatchObject({ isVerified: false, isArtistChannel: true });
  });

  test('anonymously the button is a sign-in prompt: there is one, and it is off', () => {
    expect(parseChannelPage(page([tab('featured', true, null)]), CHANNEL).header).toMatchObject({ canSubscribe: true, isSubscribed: false });
  });

  test('signed in, the subscribe view model is resolved through the entity store, as the artist panel is', () => {
    const actions = { flexibleActionsViewModel: { actionsRows: [{ actions: [{ subscribeButtonViewModel: { stateEntityStoreKey: 'SUB_KEY' } }] }] } };
    const raw = {
      ...page([tab('featured', true, null)], header({ actions })),
      frameworkUpdates: { entityBatchUpdate: { mutations: [{ entityKey: 'SUB_KEY', payload: { subscriptionStateEntity: { subscribed: true } } }] } },
    };
    expect(parseChannelPage(raw, CHANNEL).header).toMatchObject({ canSubscribe: true, isSubscribed: true });
  });

  test('the About token is the continuation behind the description', () => {
    expect(parseChannelPage(page([tab('featured', true, null)]), CHANNEL).aboutToken).toBe('ABOUT_TOKEN_SYNTHETIC_0000000');
  });

  test('with no description, the About token is the one behind "and N more links"', () => {
    const h = header() as { pageHeaderRenderer: { content: { pageHeaderViewModel: Record<string, unknown> } } };
    const vm = h.pageHeaderRenderer.content.pageHeaderViewModel;
    delete vm['description'];
    vm['attribution'] = {
      attributionViewModel: {
        text: { content: ' example.test' },
        suffix: {
          content: 'and 2 more links',
          commandRuns: [{ onTap: { innertubeCommand: { showEngagementPanelEndpoint: { engagementPanel: { continuationCommand: { token: 'LINKS_ABOUT_TOKEN_000000' } } } } } }],
        },
      },
    };
    expect(parseChannelPage(page([tab('featured', true, null)], h), CHANNEL).aboutToken).toBe('LINKS_ABOUT_TOKEN_000000');
  });

  test('a subscribe button of an unmeasured shape is still a button, and an unsubscribe-only one is on', () => {
    const withAction = (action: unknown) => header({ actions: { flexibleActionsViewModel: { actionsRows: [{ actions: [action] }] } } });
    const subscribe = { buttonViewModel: { onTap: { innertubeCommand: { subscribeEndpoint: { channelIds: [CHANNEL] } } } } };
    const unsubscribe = { buttonViewModel: { onTap: { innertubeCommand: { unsubscribeEndpoint: { channelIds: [CHANNEL] } } } } };
    expect(parseChannelPage(page([tab('featured', true, null)], withAction(subscribe)), CHANNEL).header).toMatchObject({ canSubscribe: true, isSubscribed: false });
    expect(parseChannelPage(page([tab('featured', true, null)], withAction(unsubscribe)), CHANNEL).header).toMatchObject({ canSubscribe: true, isSubscribed: true });
  });

  test('a header that is not a pageHeaderViewModel costs the details, not the page', () => {
    const raw = {
      header: { c4TabbedHeaderRenderer: { channelId: CHANNEL, title: 'Synthetic Channel', banner: { thumbnails: [{ url: 'https://i.example.test/banner.jpg', width: 2560, height: 424 }] } } },
      metadata: {
        channelMetadataRenderer: {
          externalId: CHANNEL,
          title: 'Synthetic Channel',
          description: 'From the metadata',
          vanityChannelUrl: 'http://www.youtube.com/@synthetic',
          avatar: { thumbnails: [{ url: 'https://i.example.test/avatar.jpg', width: 900, height: 900 }] },
        },
      },
      contents: { twoColumnBrowseResultsRenderer: { tabs: [tab('videos', true, grid([tile('vid00000001')]))] } },
    };
    const parsed = parseChannelPage(raw, CHANNEL);
    expect(parsed.header).toMatchObject({
      channelId: CHANNEL,
      name: 'Synthetic Channel',
      handle: '@synthetic',
      avatarUrl: 'https://i.example.test/avatar.jpg',
      bannerUrl: 'https://i.example.test/banner.jpg',
      descriptionSnippet: 'From the metadata',
      subscriberCountText: null,
      canSubscribe: false,
    });
    expect(parsed.tabs.map((t) => t.kind)).toEqual(['videos']);
    expect(parsed.firstTab?.items).toHaveLength(1);
  });
});

describe('a channel that is not there', () => {
  test('an ERROR alert and no contents is NOT_FOUND, with YouTube’s sentence', () => {
    const raw = { header: header(), alerts: [{ alertRenderer: { type: 'ERROR', text: { simpleText: 'This channel does not exist.' } } }] };
    expect(() => parseChannelPage(raw, CHANNEL)).toThrow(expect.objectContaining({ code: 'NOT_FOUND', message: 'This channel does not exist.' }));
  });

  test('a page without tabs and without that alert is an upstream failure, not a missing channel', () => {
    expect(() => parseChannelPage({ header: header() }, CHANNEL)).toThrow(expect.objectContaining({ code: 'UPSTREAM_ERROR' }));
  });
});

describe('a tab', () => {
  const chip = (text: string, token: string, selected = false) => ({ chipViewModel: { text, selected, tapCommand: { innertubeCommand: { continuationCommand: { token } } } } });

  test('Latest/Popular/Oldest on a plain chip bar are sorts', () => {
    const content = grid([tile('vid00000001')], { header: { chipBarViewModel: { chips: [chip('Latest', 'TOK_LATEST_000000000000', true), chip('Popular', 'TOK_POPULAR_00000000000')] } } });
    const result = parseChannelTab(page([tab('videos', true, content)]), { channelId: CHANNEL, continuation: false });
    expect(result.chips).toEqual([
      { label: 'Latest', token: 'TOK_LATEST_000000000000', selected: true, role: 'sort' },
      { label: 'Popular', token: 'TOK_POPULAR_00000000000', selected: false, role: 'sort' },
    ]);
  });

  test('beside a sort sheet, the plain chips are filters and the sheet’s entries the sorts', () => {
    const entry = (title: string, token: string, isSelected = false) => ({
      listItemViewModel: { title: { content: title }, ...(isSelected ? { isSelected } : {}), rendererContext: { commandContext: { onTap: { innertubeCommand: { commandExecutorCommand: { commands: [{ continuationCommand: { token } }] } } } } } },
    });
    const sheetChip = {
      chipViewModel: {
        text: 'Latest',
        tapCommand: { innertubeCommand: { showSheetCommand: { panelLoadingStrategy: { inlineContent: { sheetViewModel: { content: { listViewModel: { listItems: [entry('Latest', 'TOK_LATEST_000000000000', true), entry('Oldest', 'TOK_OLDEST_000000000000')] } } } } } } } },
      },
    };
    const content = grid([], { header: { chipBarViewModel: { chips: [sheetChip, chip('Members only', 'TOK_MEMBERS_00000000000')] } } });
    const result = parseChannelTab(page([tab('videos', true, content)]), { channelId: CHANNEL, continuation: false });
    expect(result.chips.map((c) => `${c.label}:${c.role}:${c.selected}`)).toEqual(['Latest:sort:true', 'Oldest:sort:false', 'Members only:filter:false']);
  });

  test('a sort sub-menu is a params reload, carried in an opaque token', () => {
    const content = {
      sectionListRenderer: {
        contents: [],
        subMenu: { channelSubMenuRenderer: { sortSetting: { sortFilterSubMenuRenderer: { subMenuItems: [{ title: 'Newest', selected: true, navigationEndpoint: { browseEndpoint: { params: 'SORT_PARAMS' } } }] } } } },
      },
    };
    const [sort] = parseChannelTab(page([tab('playlists', true, content)]), { channelId: CHANNEL, continuation: false }).chips;
    expect(sort).toMatchObject({ label: 'Newest', selected: true, role: 'sort' });
    expect(paramsFromToken(sort!.token)).toBe('SORT_PARAMS');
    expect(paramsFromToken('4qmFsgSOMECONTINUATION')).toBeNull();
  });

  test('a channel’s own tiles get the channel’s id, name and avatar', () => {
    const result = parseChannelTab(page([tab('videos', true, grid([tile('vid00000001')]))]), { channelId: CHANNEL, continuation: false });
    expect(result.items[0]).toMatchObject({ channelId: CHANNEL, channelName: 'Synthetic Channel', channelAvatarUrl: 'https://i.example.test/avatar.jpg' });
  });

  test('a continuation page has no header, so only the id is filled', () => {
    const raw = { onResponseReceivedActions: [{ appendContinuationItemsAction: { continuationItems: [tile('vid00000002')] } }] };
    const result = parseChannelTab(raw, { channelId: CHANNEL, continuation: true });
    expect(result.kind).toBeNull();
    expect(result.items[0]).toMatchObject({ channelId: CHANNEL, channelName: '' });
  });

  test('a tile that names a channel keeps it', () => {
    const other: VideoItem = { ...(parseChannelTab(page([tab('videos', true, grid([tile('vid00000003')]))]), { channelId: CHANNEL, continuation: false }).items[0] as VideoItem), channelId: 'UCsomeoneelse00000000000', channelName: 'Someone' };
    const [kept] = fillOwner([other], { channelId: CHANNEL, name: 'Synthetic Channel', avatarUrl: null });
    expect(kept).toMatchObject({ channelId: 'UCsomeoneelse00000000000', channelName: 'Someone' });
  });

  // The metadata rows measured 2026-12-22 on the F67 captures: what a playlist tile's first
  // part says and links to is different on a channel's own tabs and on search.
  const linkTo = (content: string, browseId: string, startIndex = 0) => ({ startIndex, length: content.length, onTap: { innertubeCommand: { browseEndpoint: { browseId } } } });
  const playlistTile = (parts: { content: string; commandRuns?: unknown[] }[], type = 'PLAYLIST') => ({
    richItemRenderer: {
      content: {
        lockupViewModel: {
          contentId: 'PLsynthetic01',
          contentType: `LOCKUP_CONTENT_TYPE_${type}`,
          metadata: { lockupMetadataViewModel: { title: { content: 'Synthetic list' }, metadata: { contentMetadataViewModel: { metadataRows: [{ metadataParts: parts.map((part) => ({ text: part })) }] } } } },
        },
      },
    },
  });
  const listOn = (slug: string, node: unknown) => parseChannelTab(page([tab(slug, true, grid([node]))]), { channelId: CHANNEL, continuation: false }).items[0];

  test('a channel’s own playlist is by the channel, not by the type label its tile links', () => {
    const item = listOn('playlists', playlistTile([{ content: 'Playlist', commandRuns: [linkTo('Playlist', CHANNEL)] }]));
    expect(item).toMatchObject({ kind: 'playlist', channelId: CHANNEL, channelName: 'Synthetic Channel' });
  });

  test('a show or a podcast is by the channel, never by a video title or "View full podcast"', () => {
    const show = listOn('playlists', playlistTile([{ content: 'Title of its first video' }], 'SHOW'));
    const podcast = listOn('podcasts', playlistTile([{ content: 'View full podcast', commandRuns: [linkTo('View full podcast', 'VLPLsynthetic01')] }], 'PODCAST'));
    for (const item of [show, podcast]) expect(item).toMatchObject({ channelId: CHANNEL, channelName: 'Synthetic Channel' });
  });

  test('Home: a video that links this channel without naming it is named; one with no channel is not claimed', () => {
    const row = (nodes: unknown[]) => ({ sectionListRenderer: { contents: [{ itemSectionRenderer: { contents: [{ shelfRenderer: { title: { simpleText: 'Videos' }, content: { horizontalListRenderer: { items: nodes } } } }] } }] } });
    const linked = tile('vid00000001', { image: { decoratedAvatarViewModel: { onTap: { innertubeCommand: { browseEndpoint: { browseId: CHANNEL } } } } } });
    const content = row([linked.richItemRenderer.content, tile('vid00000002').richItemRenderer.content]);
    const [shelf] = parseChannelTab(page([tab('featured', true, content)]), { channelId: CHANNEL, continuation: false }).shelves;
    expect(shelf!.items[0]).toMatchObject({ channelId: CHANNEL, channelName: 'Synthetic Channel' });
    expect(shelf!.items[1]).toMatchObject({ channelId: null, channelName: '' });
  });

  test('a playlist by another channel, or by several, is not claimed', () => {
    const other = 'UCsomeoneelse00000000000';
    const theirs = listOn('playlists', playlistTile([{ content: 'Someone', commandRuns: [linkTo('Someone', other)] }]));
    expect(theirs).toMatchObject({ channelId: other, channelName: 'Someone' });
    const album = listOn('releases', playlistTile([{ content: 'Someone, Synthetic Channel', commandRuns: [linkTo('Someone', other), linkTo('Synthetic Channel', CHANNEL, 9)] }], 'ALBUM'));
    expect(album).toMatchObject({ channelId: null, channelName: 'Someone, Synthetic Channel' });
  });

  test('a tab path that is also a property of every object is not a tab', () => {
    expect(isSupportedTabParams(params('constructor'))).toBe(false);
    const parsed = parseChannelPage(page([tab('videos', true, grid([])), tab('constructor', false, null, 'Odd')]), CHANNEL);
    expect(parsed.tabs.map((t) => t.kind)).toEqual(['videos']);
    expect(parsed.droppedTabs).toEqual(['Odd']);
  });

  test('Home’s rows link to a playlist, to another tab of this channel, or nowhere', () => {
    const shelf = (title: string, endpoint: unknown) => ({
      itemSectionRenderer: { contents: [{ shelfRenderer: { title: { runs: [{ text: title }] }, endpoint, content: { horizontalListRenderer: { items: [tile(`v${title.padEnd(10, '0')}`).richItemRenderer.content] } } } }] },
    });
    const content = {
      sectionListRenderer: {
        contents: [
          shelf('A', { browseEndpoint: { browseId: 'VLPLsynthetic' } }),
          shelf('B', { browseEndpoint: { browseId: CHANNEL, params: 'TAB_PARAMS' } }),
          shelf('C', { showEngagementPanelEndpoint: {} }),
          shelf('D', { browseEndpoint: { browseId: 'UCsomeoneelse00000000000', params: 'X' } }),
        ],
      },
    };
    const result = parseChannelTab(page([tab('featured', true, content)]), { channelId: CHANNEL, continuation: false });
    expect(result.shelves.map((s) => s.link)).toEqual([
      { playlistId: 'PLsynthetic', tabParams: null },
      { playlistId: null, tabParams: 'TAB_PARAMS' },
      null,
      null,
    ]);
  });

  test('Posts: every post, a poll dropped, the continuation kept', () => {
    const post = (id: string, attachment?: unknown) => ({
      backstagePostThreadRenderer: { post: { backstagePostRenderer: { postId: id, authorText: { runs: [{ text: 'Synthetic Channel' }] }, contentText: { runs: [{ text: 'text' }] }, ...(attachment ? { backstageAttachment: attachment } : {}) } } },
    });
    const content = {
      sectionListRenderer: {
        contents: [
          {
            itemSectionRenderer: {
              contents: [
                post('Ugx1'),
                post('Ugx2', { pollRenderer: {} }),
                post('Ugx3'),
                { continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: 'POSTS_CONTINUATION_00000' } } } },
              ],
            },
          },
        ],
      },
    };
    const result = parseChannelTab(page([tab('posts', true, content)]), { channelId: CHANNEL, continuation: false });
    expect(result.items.map((item) => (item as { id: string }).id)).toEqual(['Ugx1', 'Ugx3']);
    expect(result.continuation).toBe('POSTS_CONTINUATION_00000');
  });
});

describe('About', () => {
  test('a redirect link is unwrapped to its target; anything unreadable is left out', () => {
    expect(unwrapRedirect('https://www.youtube.com/redirect?event=channel_description&q=https%3A%2F%2Fexample.test%2Fshop')).toBe('https://example.test/shop');
    expect(unwrapRedirect('https://www.youtube.com/redirect?q=example.test')).toBe('https://example.test/');
    expect(unwrapRedirect('https://example.test/direct')).toBe('https://example.test/direct');
    expect(unwrapRedirect('javascript:alert(1)')).toBeNull();
  });

  test('a redirect target is only shipped when it is an http(s) link with a host', () => {
    const via = (target: string) => unwrapRedirect(`https://www.youtube.com/redirect?q=${encodeURIComponent(target)}`);
    expect(via('javascript:alert(1)')).toBeNull();
    expect(via('data:text/html,hi')).toBeNull();
    expect(via('has space.test')).toBeNull();
    expect(via('http://')).toBeNull();
    expect(via('ftp://example.test/file')).toBeNull();
    expect(via('http://example.test/a b')).toBeNull();
    expect(via('http://example.test/ok')).toBe('http://example.test/ok');
  });

  test('the panel’s strings, with their units', () => {
    const link = (title: string, url: string) => ({ channelExternalLinkViewModel: { title: { content: title }, link: { content: title, commandRuns: [{ onTap: { innertubeCommand: { urlEndpoint: { url } } } }] } } });
    const raw = {
      onResponseReceivedEndpoints: [
        {
          appendContinuationItemsAction: {
            continuationItems: [
              {
                aboutChannelRenderer: {
                  metadata: {
                    aboutChannelViewModel: {
                      description: 'Full description',
                      subscriberCountText: '17M subscribers',
                      videoCountText: '8,053 videos',
                      viewCountText: '1,000 views',
                      joinedDateText: { content: 'Joined Nov 25, 2008' },
                      country: 'Canada',
                      displayCanonicalChannelUrl: 'www.youtube.com/@synthetic',
                      links: [link('Shop', 'https://www.youtube.com/redirect?q=https%3A%2F%2Fexample.test'), link('Broken', 'not a url at all ::')],
                    },
                  },
                },
              },
            ],
          },
        },
      ],
    };
    expect(parseChannelAbout(raw)).toEqual({
      description: 'Full description',
      artistBio: null,
      links: [{ title: 'Shop', url: 'https://example.test/' }],
      subscriberCountText: '17M subscribers',
      videoCountText: '8,053 videos',
      viewCountText: '1,000 views',
      joinedText: 'Joined Nov 25, 2008',
      country: 'Canada',
      canonicalUrl: 'www.youtube.com/@synthetic',
    });
  });
});

// ---------------------------------------------------------------------------
// The captures (fixtures/channel-*.json; src/fixtures.ts declares them)
// ---------------------------------------------------------------------------

describe.skipIf(!hasFixture('channel-home'))('the captured channel', () => {
  const pageOf = (): ChannelPage => parseChannelPage(fixture('channel-home') as never, null);

  test('the header reads whole', () => {
    const { header: h } = pageOf();
    expect(h.channelId).toMatch(/^UC[\w-]{22}$/);
    expect(h.handle).toMatch(/^@/);
    expect(h.subscriberCountText).not.toBeNull();
    expect(h.videoCountText).not.toBeNull();
    expect(h.countsLabel).not.toBeNull();
    expect(h.avatarUrl).not.toBeNull();
    expect(h.canSubscribe).toBe(true);
  });

  test('Home is rows, Shorts is gone, and no tab is a dead one', () => {
    const parsed = pageOf();
    expect(parsed.firstTab?.kind).toBe('home');
    expect(parsed.firstTab!.shelves.length).toBeGreaterThan(0);
    expect(parsed.tabs.map((t) => t.kind)).toContain('videos');
    expect(parsed.tabs.every((t) => t.params.length > 0)).toBe(true);
    expect(parsed.aboutToken).not.toBeNull();
    expect(parsed.searchParams).not.toBeNull();
  });
});

describe.skipIf(!hasFixture('channel-videos'))('the captured Videos tab', () => {
  test('every tile is the channel’s, with sorts and a next page', () => {
    const owner = parseChannelPage(fixture('channel-home') as never, null).header.channelId;
    const result = parseChannelTab(fixture('channel-videos') as never, { channelId: owner, continuation: false });
    expect(result.kind).toBe('videos');
    expect(result.items.length).toBeGreaterThan(0);
    expect(result.items.filter((item: ShelfItem) => item.kind === 'video' && item.channelId !== owner)).toEqual([]);
    expect(result.chips.some((chip) => chip.role === 'sort')).toBe(true);
    expect(result.continuation).not.toBeNull();
  });
});

describe.skipIf(!hasFixture('channel-posts'))('the captured Posts tab', () => {
  test('posts, some with pictures, and a next page', () => {
    const result = parseChannelTab(fixture('channel-posts') as never, { channelId: CHANNEL, continuation: false });
    expect(result.kind).toBe('posts');
    expect(result.items.length).toBeGreaterThan(0);
    expect(result.items.every((item) => item.kind === 'post')).toBe(true);
    expect(result.continuation).not.toBeNull();
  });
});

describe.skipIf(!hasFixture('channel-about'))('the captured About panel', () => {
  test('stats with units, and links that are no longer redirects', () => {
    const about = parseChannelAbout(fixture('channel-about') as never);
    expect(about.videoCountText).toMatch(/\d/);
    expect(about.links.length).toBeGreaterThan(0);
    expect(about.links.every((link) => !/youtube\.com\/redirect/.test(link.url))).toBe(true);
  });
});

describe.skipIf(!hasFixture('channel-search'))('the captured search', () => {
  test('results, each naming the channel, and a next page', () => {
    const result = parseChannelSearch(fixture('channel-search') as never, { channelId: CHANNEL, continuation: false });
    expect(result.items.length).toBeGreaterThan(0);
    expect(result.items.every((item) => item.kind !== 'video' || item.channelId !== null)).toBe(true);
    expect(result.continuation).not.toBeNull();
  });
});

describe.skipIf(!hasFixture('channel-missing'))('the captured missing channel', () => {
  test('is NOT_FOUND', () => {
    expect(() => parseChannelPage(fixture('channel-missing') as never, 'UCzzzzzzzzzzzzzzzzzzzzzz')).toThrow(expect.objectContaining({ code: 'NOT_FOUND' }));
  });
});

// ---------------------------------------------------------------------------
// The server checks every parameter before it makes a request
// ---------------------------------------------------------------------------

describe('channel.* parameters', () => {
  async function call(requests: { method: string; params: unknown }[]): Promise<{ id: number; error?: { code: string } }[]> {
    const child = spawn('bun', [join(HERE, '..', 'src', 'main.ts')], { env: { ...process.env, YT_COOKIE: '' } });
    const rl = readline.createInterface({ input: child.stdout! });
    const answers: { id: number; error?: { code: string } }[] = [];
    const done = new Promise<void>((resolve) => {
      rl.on('line', (line) => {
        const frame = JSON.parse(line);
        if (typeof frame.id === 'number') answers.push(frame);
        if (answers.length === requests.length) resolve();
      });
    });
    requests.forEach((request, i) => child.stdin!.write(`${JSON.stringify({ id: i + 1, ...request })}\n`));
    await done;
    child.kill();
    return answers.sort((a, b) => a.id - b.id);
  }

  test('a bad request is answered BAD_REQUEST, before any network', async () => {
    const answers = await call([
      { method: 'channel.get', params: {} },
      { method: 'channel.get', params: { channelId: 'not-a-channel' } },
      { method: 'channel.get', params: { url: 'https://example.test/@someone' } },
      { method: 'channel.get', params: { channelId: CHANNEL, url: 'https://www.youtube.com/@x' } },
      { method: 'channel.tab', params: { channelId: CHANNEL } },
      { method: 'channel.about', params: {} },
      { method: 'channel.search', params: { channelId: CHANNEL, params: 'SEARCH_PARAMS' } },
    ]);
    expect(answers.map((answer) => answer.error?.code)).toEqual(Array(7).fill('BAD_REQUEST'));
  }, 30_000);
});
