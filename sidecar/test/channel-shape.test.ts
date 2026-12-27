import { describe, expect, test } from 'bun:test';
import { channelShapeLines, channelTarget, renderChannelShape, tabSlugFromParams } from '../src/parser/channel-shape.ts';

// A tree whose every identifying string is written to look as much like an enum
// as it can, because those are the ones an allow-list would let through by mistake.
const SECRETS = ['ABC_CHANNEL', 'UCABCDEFGHIJKLMNOPQRSTUV', 'HTTPS_LINK', 'TOKEN_ABC', 'My Video Title', '@handle', '1234567'];

// The response-context key in two pieces, as tools/check-text-files.ts does: whole, it reads as a capture.
const tree = {
  ['response' + 'Context']: { serviceTrackingParams: [{ value: 'VISITOR_DATA' }], loggedIn: true },
  header: {
    pageHeaderRenderer: {
      pageTitle: 'ABC_CHANNEL',
      content: {
        pageHeaderViewModel: {
          title: { dynamicTextViewModel: { text: { content: 'My Video Title' } } },
          channelName: 'ABC_CHANNEL',
          handleText: '@handle',
          actions: {
            flexibleActionsViewModel: {
              actionsRows: [
                {
                  actions: [
                    {
                      subscribeButtonViewModel: {
                        subscribeButtonStyle: 'SUBSCRIBE_BUTTON_STYLE_DEFAULT',
                        channelId: 'UCABCDEFGHIJKLMNOPQRSTUV',
                        isSubscribed: true,
                        stateEntityStoreKey: 'TOKEN_ABC',
                        onTap: { innertubeCommand: { browseEndpoint: { browseId: 'UCABCDEFGHIJKLMNOPQRSTUV', params: 'TOKEN_ABC' } } },
                      },
                    },
                  ],
                },
              ],
            },
          },
          url: 'HTTPS_LINK',
          subscriberCount: 1234567,
          notificationToggle: {
            subscriptionNotificationToggleButtonRenderer: { currentStateId: 3, states: [{ stateId: 2 }, { stateId: 1234567 }] },
          },
          iconName: 'NOTIFICATIONS_ACTIVE',
        },
      },
    },
  },
  frameworkUpdates: {
    entityBatchUpdate: { mutations: [{ payload: { subscriptionStateEntity: { key: 'TOKEN_ABC', subscribed: true } } }] },
  },
};

describe('channel shape dump', () => {
  const text = renderChannelShape([{ label: 'subscribed', raw: tree }]);

  test('writes no identifying string, number or response-context value', () => {
    for (const secret of SECRETS) expect(text).not.toContain(secret);
    expect(text).not.toContain('VISITOR_DATA');
    expect(text).not.toContain('loggedIn');
  });

  test('keeps renderer names, enums under enum keys, and booleans', () => {
    expect(text).toContain('pageHeaderRenderer > pageHeaderViewModel');
    expect(text).toContain('subscribeButtonViewModel  isSubscribed=true');
    expect(text).toContain('subscribeButtonStyle=SUBSCRIBE_BUTTON_STYLE_DEFAULT');
    expect(text).toContain('iconName=NOTIFICATIONS_ACTIVE');
    expect(text).toContain('subscriptionStateEntity  subscribed=true');
  });

  test('keeps a toggle’s small state index and no other number', () => {
    expect(text).toContain('subscriptionNotificationToggleButtonRenderer  currentStateId=3');
    expect(text).toContain('subscriptionNotificationToggleButtonRenderer  stateId=2');
    expect(text).not.toContain('stateId=1234567');
  });

  test('counts repeated lines instead of repeating them', () => {
    const lines = channelShapeLines({ items: [{ badgeViewModel: { badgeStyle: 'BADGE_MEMBERS_ONLY' } }, { badgeViewModel: { badgeStyle: 'BADGE_MEMBERS_ONLY' } }] });
    expect(lines.get('badgeViewModel  badgeStyle=BADGE_MEMBERS_ONLY')).toBe(2);
  });

  test('a failed request is a line, not a missing section', () => {
    expect(renderChannelShape([{ label: 'tab posts', raw: null, error: 'Error' }])).toContain('== tab posts ==\n  (request failed: Error)');
  });
});

describe('tabSlugFromParams', () => {
  test('reads the path segment out of a tab’s params', () => {
    expect(tabSlugFromParams('EgZ2aWRlb3PyBgQKAjoA')).toBe('videos');
    expect(tabSlugFromParams('EgdzdHJlYW1z8gYECgJ6AA%3D%3D')).toBe('streams');
    expect(tabSlugFromParams('EglwbGF5bGlzdHPyBgQKAkIA')).toBe('playlists');
  });

  test('answers null for anything else', () => {
    expect(tabSlugFromParams('not base64 at all!')).toBeNull();
    expect(tabSlugFromParams('')).toBeNull();
  });
});

test('a channel can be named by its handle, with or without the @, by a link or by its id', () => {
  expect(channelTarget('@synthetic')).toBe('https://www.youtube.com/@synthetic');
  expect(channelTarget('synthetic_')).toBe('https://www.youtube.com/@synthetic_');
  expect(channelTarget('www.youtube.com/@synthetic')).toBe('https://www.youtube.com/@synthetic');
  expect(channelTarget('https://www.youtube.com/c/Synthetic')).toBe('https://www.youtube.com/c/Synthetic');
  expect(channelTarget('UCsynthetic000000000000a')).toBe('https://www.youtube.com/channel/UCsynthetic000000000000a');
});
