/**
 * Text, thumbnail and number extraction.
 *
 * YouTube expresses the same string four different ways depending on the
 * renderer generation:
 *
 *   { runs: [{ text: 'a' }, { text: 'b' }] }   classic, segmented
 *   { simpleText: 'ab' }                        classic, plain
 *   { content: 'ab' }                           view-based
 *   'ab'                                        occasionally just the string
 *
 * Every reader below accepts all four and returns `string | null`.
 */

import { asArray, deepFind, get, isObject, num, str, walk, type Json, type JsonObject } from './tree.ts';

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

/** Flatten any of YouTube's text shapes into a plain string, or null. */
export function text(value: unknown): string | null {
  if (typeof value === 'string') return str(value);
  if (!isObject(value)) return null;

  const runs = value['runs'];
  if (Array.isArray(runs)) {
    const joined = runs
      .map((run) => (isObject(run) ? (typeof run['text'] === 'string' ? run['text'] : '') : ''))
      .join('');
    const trimmed = str(joined);
    if (trimmed) return trimmed;
  }

  return (
    str(value['simpleText']) ??
    str(value['content']) ??
    str(value['text']) ??
    str(value['label']) ??
    str(get(value, 'accessibility', 'accessibilityData', 'label'))
  );
}

/**
 * A channel id reachable from `node` — `browseEndpoint.browseId` shaped like a
 * channel. View-based tiles hang it off `commandRuns`, classic ones off
 * `navigationEndpoint`; searching by shape covers both and whatever comes next.
 */
export function channelIdFrom(node: Json): string | null {
  const endpoint = deepFind(node, (candidate) => {
    const browseId = get(candidate, 'browseEndpoint', 'browseId');
    return typeof browseId === 'string' && /^UC[\w-]{20,}$/.test(browseId);
  });
  return endpoint ? str(get(endpoint, 'browseEndpoint', 'browseId')) : null;
}

// ---------------------------------------------------------------------------
// Images
// ---------------------------------------------------------------------------

interface ImageSource {
  url: string;
  width: number;
}

/**
 * Best image URL under `node`, preferring the widest source.
 *
 * Handles `thumbnail.thumbnails[]` (classic) and `image.sources[]` (view-based),
 * at any depth, so callers can hand over a whole tile subtree.
 */
export function bestImageUrl(node: Json): string | null {
  const sources: ImageSource[] = [];

  walk(node, (candidate) => {
    for (const key of ['thumbnails', 'sources'] as const) {
      const list = candidate[key];
      if (!Array.isArray(list)) continue;
      for (const entry of list) {
        if (!isObject(entry)) continue;
        const url = str(entry['url']);
        if (!url) continue;
        // Channel avatars (`yt3.ggpht.com`) arrive protocol-relative — `//host/…`
        // — where video thumbnails do not. Measured on a search channel result
        // 2026-08-27: rejecting these left every `ChannelItem.avatarUrl` empty.
        if (/^\/\//.test(url)) sources.push({ url: `https:${url}`, width: num(entry['width']) ?? 0 });
        else if (/^https?:\/\//.test(url)) sources.push({ url, width: num(entry['width']) ?? 0 });
      }
    }
    return true;
  });

  if (sources.length === 0) return null;
  // Zero-width entries are unlabelled originals; keep them only if nothing else exists.
  const widest = sources.reduce((best, current) => (current.width > best.width ? current : best));
  return widest.url;
}

// ---------------------------------------------------------------------------
// Durations and counts
// ---------------------------------------------------------------------------

const DURATION_SEP = '[.,\\u00A0\\u202F\\u2009\\u0027 ]';
const DURATION_PATTERN = new RegExp(
  `^(?:\\d{1,3}(:[0-5]\\d){1,2}|(?:\\d{1,3}(?:${DURATION_SEP}\\d{3})+|\\d{4,})(:[0-5]\\d){2})$`,
);

/**
 * "10:02" → 602, "1:02:03" → 3723, "0:15" → 15, "1,000,000:00:00" → 3600000000.
 * Anything else → null.
 */
export function durationToSeconds(value: unknown): number | null {
  const raw = text(value);
  if (!raw || !DURATION_PATTERN.test(raw)) return null;

  const seconds = raw
    .split(':')
    .map((part) => Number(part.replace(/\D/g, '')))
    .reduce((total, part) => total * 60 + part, 0);
  return Number.isSafeInteger(seconds) ? seconds : null;
}

/** True when a badge/overlay string is a duration rather than a label. */
export function looksLikeDuration(value: string): boolean {
  return DURATION_PATTERN.test(value);
}

/** "1,234 videos" → 1234, "50 videos" → 50, "Mix" → null. */
export function countFromText(value: unknown): number | null {
  const raw = text(value);
  if (!raw) return null;
  const match = /(\d[\d,.\s]*)/.exec(raw);
  if (!match?.[1]) return null;
  const digits = match[1].replace(/[^\d]/g, '');
  if (digits === '') return null;
  const parsed = Number(digits);
  return Number.isFinite(parsed) ? parsed : null;
}

/**
 * The exact number behind a view-count string — or `null` when the string is
 * already rounded and the exact number is therefore *not recoverable*.
 *
 * **This is deliberately not [countFromText], and must not become it.** That
 * one strips every non-digit, which is right for "1,234 videos" and actively
 * wrong here: it turns `"1.8M views"` into **18**. A view count is the one
 * metadata string YouTube routinely ships pre-rounded, so a parser for it has
 * to be able to answer "I cannot tell you".
 *
 * What it accepts is a **plain grouped integer**: at most three leading digits,
 * then groups of exactly three, separated consistently. Two guards do the
 * refusing, and each exists because of a real string shape:
 *
 *   - **A letter immediately after the number** means a magnitude marker, in
 *     any script: `"1.8M views"`, and `"182万回視聴"` (Japanese, where 万 is
 *     10,000 — stripping non-digits would answer 182 for 1.82 million).
 *   - **A separator followed by a digit, left over after grouping**, means the
 *     groups were not thousands: German `"1,8 Mio. Aufrufe"` matches only `"1"`
 *     and leaves `",8 …"`, which would otherwise be read as 1.
 *
 * The point of both is that a *wrong* number here is worse than no number: it
 * would be shortened and displayed as fact. `null` simply means the caller
 * shows YouTube's own string, which is what it did before this existed.
 *
 * Never used where a raw integer is available — `videoViewCountRenderer`
 * carries `originalViewCount`, and that is preferred wherever it exists.
 */
export function exactCountFromText(value: unknown): number | null {
  const raw = text(value);
  if (!raw) return null;

  const start = raw.search(/\d/);
  if (start < 0) return null;

  // Thousands separators vary by locale: comma, dot, apostrophe, and several
  // flavours of space (French uses a narrow no-break one).
  const SEP = '[.,\u00A0\u202F\u2009\u0027 ]';
  // Grouped thousands ("4,642,098") *or* a bare run of digits ("10625"). The
  // grouped form needs at least one group: without the `+`, a bare "10625"
  // matched as "106" and left "25 views", which neither guard below catches —
  // it starts with a digit, not a letter or a separator — so it answered 106.
  // Some locales do not group four- or five-digit numbers at all, so a bare
  // run is a real shape, not only an edge case.
  const token = new RegExp(`^(?:\\d{1,3}(?:${SEP}\\d{3})+|\\d+)`).exec(raw.slice(start));
  if (!token?.[0]) return null;

  const rest = raw.slice(start + token[0].length);

  // Belt and braces for the case above: a number that continues past the token
  // was not read whole, and a truncated number is the one outcome that must not
  // escape this function.
  if (/^\d/.test(rest)) return null;

  // A magnitude marker in any script — "1.8M", "182万".
  if (/^\p{L}/u.test(rest)) return null;
  // Grouping that did not come out in threes — "1,8 Mio.".
  if (new RegExp(`^${SEP}\\d`).test(rest)) return null;

  const digits = token[0].replace(/\D/g, '');
  if (digits === '') return null;
  const parsed = Number(digits);
  return Number.isFinite(parsed) ? parsed : null;
}

/** Classifies a metadata string as a view count. "22K views", "1.2M watching". */
export function isViewCountText(value: string): boolean {
  return /\b(view|views|watching|waiting)\b/i.test(value) || /^\d+(?:\.\d+)?[KMB]$/i.test(value);
}

/** Classifies a metadata string as a publish date. "1 hour ago", "Streamed 2 days ago". */
export function isPublishedText(value: string): boolean {
  return /\bago\b/i.test(value) || /^(streamed|premiered|scheduled|live)\b/i.test(value);
}

// ---------------------------------------------------------------------------
// Badges
// ---------------------------------------------------------------------------

/**
 * **A fact with a DTO field of its own does not also travel as a label.**
 *
 * That is the whole convention, and it is why `labels` below excludes live and
 * Shorts. Both used to be pushed into `labels` and then filtered back out by
 * each mapper individually — redundant, and with a hole in it: a fourth mapper
 * that forgot the filter would ship `badges: ["LIVE"]` beside `isLive: true`
 * and nothing would say so. The filter is gone; the flags are the only route.
 */
export interface BadgeScan {
  /** Non-duration, non-live, non-Shorts, non-members labels: "4K", "New", "Upcoming". */
  labels: string[];
  durationSeconds: number | null;
  /** Ships as `VideoItem.isLive`. Never as a `"LIVE"` entry in `badges[]`. */
  isLive: boolean;
  /** Ships as `VideoItem.isShort` (Task 21 §1). Never as `"SHORTS"` in `badges[]`. */
  isShort: boolean;
  /**
   * The `♪` YouTube draws on a music video's duration badge — `imageName:
   * "MUSIC"` on the badge's own icon, not its text. Only ever seen on
   * `thumbnailBadgeViewModel` (view-based) in the corpus; classic tiles carry
   * no equivalent icon field, so this stays false for them.
   */
  hasMusicNote: boolean;
  /**
   * Members-only content — ships as `VideoItem.isMembersOnly`, never as a
   * `"Members only"` entry in `badges[]`.
   *
   * **Keyed on `style`, never on the label**, and that is the whole point:
   * `label` is localised (this account browses `tz=Europe.Rome`) while
   * `BADGE_STYLE_TYPE_MEMBERS_ONLY` is not — the same trap the verified badge
   * documents in `protocol.md`. Measured live 2026-09-09 on the watch page for
   * `rAWLNJoE5_Y`:
   *
   * ```json
   * {"metadataBadgeRenderer": {
   *    "icon": {"iconType": "SPONSORSHIP_STAR"},
   *    "style": "BADGE_STYLE_TYPE_MEMBERS_ONLY",
   *    "label": "Members only"}}
   * ```
   *
   * The icon is read as a second route because a view-based tile carries an
   * icon where it may carry no style — the same asymmetry `hasMusicNote`
   * already deals with. The classic shape above was confirmed live on the watch
   * page (2026-09-09); a view-based tile's is a `badgeViewModel`
   * (`badgeStyle: BADGE_MEMBERS_ONLY`, `iconName: SPONSORSHIP_STAR`), measured on
   * the home feed 2026-11-10 (`architecture.md` F61) and read in `scanBadges`.
   */
  isMembersOnly: boolean;
  /**
   * A tile YouTube marks as promoted — ships as `VideoItem.isPromoted`, never as a
   * label. Read from a `badgeViewModel`'s `badgeStyle` (`BADGE_PROMOTED`), which is not
   * localised; measured 2026-11-13 on the watch page's related list.
   */
  isPromoted: boolean;
  /**
   * A 24/7 radio/music station — ships as `VideoItem.isStation`, alongside
   * `isLive: true` rather than instead of it, and never as a `"STATION"`
   * entry in `badges[]`.
   *
   * F22 (`architecture.md`): first measured from the `ANDROID` client, which
   * reasoned (wrongly) that `MWEB`/`WEB` were unaffected; then observed live
   * on the plain `youtube.com` web client flipping from `"LIVE"` to
   * `"STATION"` mid-session with nothing on the viewer's end changing. So
   * this is a rollout any client can receive at any time, not a fixed
   * per-client split — the label is read on its own merits, never gated on
   * which client answered.
   *
   * **Its `badgeStyle` is `THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE`** — the same
   * style an ordinary live badge carries. An earlier version of this note said
   * it carried no `LIVE`-ish style at all; that was never checked against a
   * real response, and it was wrong (confirmed live 2026-09-11, `h4hy2Gn-FVE`).
   * `consider` below checks the `"STATION"` label *before* the generic
   * style-based LIVE match for exactly this reason — checking the style first
   * would classify every station as an ordinary live tile and never reach the
   * label at all, which is what shipped for one round.
   */
  isStation: boolean;
}

const LIVE_LABEL = /^(live|live now|in diretta)$/i;
/** See {@link BadgeScan.isStation}. Checked before the generic style-based LIVE match — its `badgeStyle` is `THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE` too. */
const STATION_LABEL = /^station$/i;
const SHORTS_LABEL = /^shorts$/i;

/** `thumbnailBadgeViewModel.icon.sources[].clientResource.imageName === 'MUSIC'`. */
function badgeHasMusicIcon(badge: JsonObject): boolean {
  const sources = asArray(get(badge, 'icon', 'sources'));
  return sources.some((source) => str(get(source, 'clientResource', 'imageName')) === 'MUSIC');
}

/**
 * YouTube's own membership glyph, on a badge that may carry no `style`.
 *
 * Checked in both spellings a badge icon uses: `icon.iconType` (classic) and
 * `icon.sources[].clientResource.imageName` (view-based).
 */
function badgeHasMembersIcon(badge: JsonObject): boolean {
  if (str(get(badge, 'icon', 'iconType')) === MEMBERS_ICON) return true;
  const sources = asArray(get(badge, 'icon', 'sources'));
  return sources.some((source) => str(get(source, 'clientResource', 'imageName')) === MEMBERS_ICON);
}

const MEMBERS_STYLE = /MEMBERS_ONLY/i;
/** `BADGE_PROMOTED` — see {@link BadgeScan.isPromoted}. */
const PROMOTED_STYLE = /PROMOTED/i;
const MEMBERS_ICON = 'SPONSORSHIP_STAR';

/**
 * Sweep every badge-ish node in a tile and split it into duration, live/Shorts
 * flags, the music-note icon and display labels. Covers `thumbnailBadgeViewModel`
 * (view-based), `metadataBadgeRenderer` (classic) and
 * `thumbnailOverlayTimeStatusRenderer`.
 */
export function scanBadges(node: Json): BadgeScan {
  const labels: string[] = [];
  let durationSeconds: number | null = null;
  let isLive = false;
  let isStation = false;
  let isShort = false;
  let isMembersOnly = false;
  let isPromoted = false;

  /**
   * `membersIcon` is the badge's own `SPONSORSHIP_STAR`, decided by the caller.
   *
   * It is a *parameter* rather than something the sweep sets afterwards, and
   * that is what keeps this locale-independent. Deciding it out here and
   * striking the label later meant the label had already been pushed, so it had
   * to be removed by matching `/members only|solo membri/` — which covered two
   * languages and would have drawn a green pill *and* a grey "Réservé aux
   * membres" pill for everyone else. Now neither shape ever pushes it, and no
   * pattern over localised text exists to be incomplete.
   */
  const consider = (value: string | null, style: string | null, membersIcon = false): void => {
    // **Members first, and before the empty-value guard.** A members badge can
    // be an icon with no text at all on a view-based tile, and returning early
    // on a null label would drop the one signal it carries.
    if (membersIcon || (style !== null && MEMBERS_STYLE.test(style))) {
      isMembersOnly = true;
      return;
    }
    if (!value) return;
    if (looksLikeDuration(value)) {
      durationSeconds ??= durationToSeconds(value);
      return;
    }
    // **Station before the generic LIVE check, and it has to be.** Confirmed
    // live 2026-09-11 against a real search result for `h4hy2Gn-FVE`: the
    // badge's `text` is `"STATION"` but its `badgeStyle` is
    // `THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE` — it *does* carry a `LIVE`-ish
    // style, which the doc here previously said it did not. Checking the
    // generic style-based LIVE match first swallowed every station: `isLive`
    // was set and this returned before the label was ever read against
    // `STATION_LABEL`, so `isStation` stayed false in production while every
    // synthetic test (built from the wrong assumption) kept passing. A station
    // is live too (see BadgeScan.isStation) — set alongside isLive, never
    // instead of it, so duration/sort behaviour is unaffected.
    if (STATION_LABEL.test(value)) {
      isLive = true;
      isStation = true;
      return;
    }
    if (LIVE_LABEL.test(value) || (style !== null && /LIVE/i.test(style))) {
      isLive = true;
      return;
    }
    if (SHORTS_LABEL.test(value) || (style !== null && /SHORTS/i.test(style))) {
      isShort = true;
      return;
    }
    if (!labels.includes(value)) labels.push(value);
  };

  let hasMusicNote = false;

  walk(node, (candidate) => {
    const badge = candidate['thumbnailBadgeViewModel'];
    if (isObject(badge)) {
      consider(text(badge['text']), str(badge['badgeStyle']), badgeHasMembersIcon(badge));
      if (badgeHasMusicIcon(badge)) hasMusicNote = true;
    }

    const metadataBadge = candidate['metadataBadgeRenderer'];
    if (isObject(metadataBadge)) {
      consider(
        text(metadataBadge['label']),
        str(metadataBadge['style']),
        badgeHasMembersIcon(metadataBadge),
      );
    }

    // **`badgeViewModel` — read for the members marker only, never for a label.**
    // Measured 2026-11-10 on the signed-in home feed (Task 37, `architecture.md`
    // F61): a members-only `lockupViewModel` carries
    // `{badgeStyle: 'BADGE_MEMBERS_ONLY', iconName: 'SPONSORSHIP_STAR'}` in a
    // `badgeViewModel` — a different spelling of style and icon from both shapes
    // above, and outside `contentImage`. 39 of 39 members tiles had it and the
    // parser flagged none. Passing a null label is what keeps the other
    // `badgeViewModel`s (`BADGE_DEFAULT`, `BADGE_PROMOTED`) from becoming new
    // pills: `consider` returns on an empty value after the members check.
    const viewModelBadge = candidate['badgeViewModel'];
    if (isObject(viewModelBadge)) {
      if (PROMOTED_STYLE.test(str(viewModelBadge['badgeStyle']) ?? '')) isPromoted = true;
      consider(
        null,
        str(viewModelBadge['badgeStyle']),
        str(viewModelBadge['iconName']) === MEMBERS_ICON || badgeHasMembersIcon(viewModelBadge),
      );
    }

    const timeStatus = candidate['thumbnailOverlayTimeStatusRenderer'];
    if (isObject(timeStatus)) {
      consider(text(timeStatus['text']), str(timeStatus['style']));
    }

    return true;
  });

  return { labels, durationSeconds, isLive, isStation, isShort, hasMusicNote, isMembersOnly, isPromoted };
}

const VERIFIED_STYLE = 'BADGE_STYLE_TYPE_VERIFIED';
const VERIFIED_ARTIST_STYLE = 'BADGE_STYLE_TYPE_VERIFIED_ARTIST';

export interface OwnerBadgeScan {
  isVerified: boolean;
  isArtistChannel: boolean;
}

/**
 * The channel-level verified checkmark and "Official Artist Channel" badge
 * (Task 21 §2). Both are `metadataBadgeRenderer`, under `ownerBadges` on a
 * classic video/channel tile — but keyed on `style` rather than that wrapper
 * key, since `officialCardViewModel`'s title carries the same badge under a
 * different shape entirely, and `style` is the one thing constant across
 * both generations.
 *
 * Not folded into `scanBadges`: that function's `metadataBadgeRenderer`
 * branch reads `label`, which an owner badge never sets (only `tooltip`/
 * `accessibilityData.label` — both localised, and deliberately not read
 * here). Sharing one walk would mean every owner-badge node also passing
 * through `consider()` with a null label, which is harmless but couples two
 * unrelated extraction rules for no reason.
 */
export function scanOwnerBadges(node: Json): OwnerBadgeScan {
  let isVerified = false;
  let isArtistChannel = false;

  walk(node, (candidate) => {
    const badge = candidate['metadataBadgeRenderer'];
    if (isObject(badge)) {
      const style = str(badge['style']);
      if (style === VERIFIED_STYLE) isVerified = true;
      else if (style === VERIFIED_ARTIST_STYLE) isArtistChannel = true;
    }
    return true;
  });

  return { isVerified, isArtistChannel };
}

/**
 * Whether the tile offers Watch Later / Add to queue.
 *
 * View-based tiles express this as `playlistEditEndpoint { playlistId: 'WL' }`
 * and `addToPlaylistCommand { listType: …QUEUE }` inside the hover overlay;
 * classic tiles use `thumbnailOverlayToggleButtonRenderer` with the same
 * endpoints underneath. Matching on the endpoints covers both.
 */
export function scanTileActions(node: Json): { canWatchLater: boolean; canAddToQueue: boolean } {
  let canWatchLater = false;
  let canAddToQueue = false;

  walk(node, (candidate) => {
    const playlistEdit = candidate['playlistEditEndpoint'];
    if (isObject(playlistEdit) && str(playlistEdit['playlistId']) === 'WL') {
      canWatchLater = true;
    }

    const addToPlaylist = candidate['addToPlaylistCommand'];
    if (isObject(addToPlaylist)) {
      const listType = str(addToPlaylist['listType']) ?? '';
      if (/QUEUE/i.test(listType)) canAddToQueue = true;
      if (/WATCH_LATER/i.test(listType)) canWatchLater = true;
    }

    const iconName = str(candidate['iconName']);
    if (iconName === 'WATCH_LATER') canWatchLater = true;
    if (iconName !== null && /ADD_TO_QUEUE/i.test(iconName)) canAddToQueue = true;

    return true;
  });

  return { canWatchLater, canAddToQueue };
}

/**
 * Every id-ish field a tile might carry, tried in contract order:
 * `content_id`, `video_id`, `videoId`. Never key on a single field name.
 */
export function tileId(node: Json): string | null {
  if (!isObject(node)) return null;
  for (const key of ['content_id', 'contentId', 'video_id', 'videoId', 'playlist_id', 'playlistId']) {
    const value = str(node[key]);
    if (value) return value;
  }
  return null;
}

/** Same order, but searching the whole subtree — for renderers that bury the id. */
export function deepTileId(node: Json): string | null {
  for (const key of ['content_id', 'contentId', 'video_id', 'videoId']) {
    const holder = deepFind(node, (candidate) => str(candidate[key]) !== null);
    if (holder) {
      const value = str(holder[key]);
      if (value) return value;
    }
  }
  return null;
}

/** Flatten `contentMetadataViewModel.metadataRows[].metadataParts[].text` to strings. */
export function metadataRowTexts(contentMetadata: Json): string[][] {
  const rows = asArray(get(contentMetadata, 'metadataRows'));
  return rows.map((row) =>
    asArray(get(row, 'metadataParts'))
      .map((part) => text(get(part, 'text')))
      .filter((value): value is string => value !== null),
  );
}

const VIEW_UNIT = /\b(views?|watching|waiting)\b/i;

/**
 * The classic playlist row's one-line summary: `videoInfo.runs` reading
 * `"84K" • "3d ago"`. It is what an owned playlist and Watch Later ship in
 * place of `viewCountText` / `publishedTimeText`, and it carries no label at
 * all, so the count is recognised by shape and the unit is supplied here.
 * 327 of 327 captured rows have exactly this layout (2026-10-07).
 */
export function videoInfoTexts(videoInfo: Json): { viewCountText: string | null; publishedText: string | null } {
  const runs = asArray(get(videoInfo, 'runs'))
    .map((run) => str(get(run, 'text'))?.trim() ?? null)
    .filter((value): value is string => value !== null);
  const count = runs.find((run) => VIEW_UNIT.test(run) || /^\d[\d.,]*\s?[KMB]?$/i.test(run)) ?? null;
  return {
    viewCountText: count === null || VIEW_UNIT.test(count) ? count : `${count} ${count === '1' ? 'view' : 'views'}`,
    publishedText: runs.find(isPublishedText) ?? null,
  };
}

/**
 * A lockup's view count, as a string that says what it counts.
 *
 * A playlist row ships the bare number ("622K") beside a play icon, and the
 * unit only in the part's `accessibilityLabel` ("622 thousand views"). Every
 * other surface ships "622K views", so the unit is put back here rather than
 * leaving one DTO field with two meanings. The label also classifies a count
 * too small to carry a magnitude ("532"), which `isViewCountText` cannot tell
 * from any other number. Measured 2026-10-07.
 */
export function lockupViewCountText(contentMetadata: Json): string | null {
  for (const row of asArray(get(contentMetadata, 'metadataRows'))) {
    for (const part of asArray(get(row, 'metadataParts'))) {
      const value = text(get(part, 'text'));
      if (value === null) continue;
      if (VIEW_UNIT.test(value)) return value;
      const unit = VIEW_UNIT.exec(str(get(part, 'accessibilityLabel')) ?? '')?.[0];
      if (unit) return `${value} ${unit.toLowerCase()}`;
      if (isViewCountText(value)) return value;
    }
  }
  return null;
}
