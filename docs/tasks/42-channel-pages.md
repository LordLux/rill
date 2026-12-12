# Task 42: Channel pages (todo 61), wired everywhere a channel appears, plus two small fixes first

Two PRs, in this order:

- **Part A** (§A): two small fixes, todos 87 and 119.
- **Part B** (§1 to §7): the channel page.

Merge Part A before starting Part B, or branch Part B off it.

**Read first:**

- `CLAUDE.md`: hard invariants 1, 4 and 6; the DTO block; the identity-change rule; the focus-group and accessibility notes.
- `docs/todo.md` items 61, 87, 119 and 59 (its owner link).
- `docs/protocol.md`: §3 and the errors table.
- In `sidecar/src/types.ts`:
  - `Shelf`, `ShelfCategory`, `PostItem` and `FeedItem`, which Task 37 built and this task reuses;
  - the `channelId` and `authorChannelId` fields.
- The playlist page, as the model for a page in the content navigator (`app/lib/ui/pages/playlist.dart`, and its controller).
- `SubscribeButton`.
- `artist_panel_card.dart`, `post_card.dart` and `media_tile.dart`.
- `LinkifiedText` in `app/lib/ui/pages/watch.dart`, which today opens every link in the browser.

---

## Part A: two small fixes (their own PR)

### A1. Todo 87: the developer-only semantics dump

Its removal was due on 2026-11-28.

1. **Check first.** Before removing it, do the check item 87 asks for: if an `AXTree` error was seen since, make sure F51 explains it. If one is unexplained, report it instead of removing the dump.
2. **Then remove the dev-build default.** `RILL_SEMANTICS_DUMP` runs only with `=1`. Remove the sentences about the default in `docs/configuration.md` and in `CLAUDE.md`'s accessibility notes.
3. **Delete item 87.**

### A2. Todo 119: the stream link on screen, and a retry worth trying

1. **No stream link on screen.**
   - The "This video would not open" slate says what failed in plain words, without the URL.
   - The URL goes to the log only.
   - Every place that logs a `googlevideo` URL writes the `ip=` value as `ip=<redacted>`, through one helper.
   - **Test:** an error carrying a URL never reaches the slate's text, and the logged line has no IP.
   - **Mutation:** put the raw error back on the slate, and the test fails.
2. **The experiment item 119 proposes.** When an open fails with `mpv could not open the stream`:
   - restart the sidecar once (`RpcClient.restart()`, which already restores the cookie);
   - open the video once more;
   - log `rill: open failed; sidecar restarted; retry ok` or `… retry failed`;
   - do this once per video per session, never in a loop;
   - mind item 96: a restart forgets open playback sessions.

   Test it with the fake engine. Update item 119 to say the next occurrence will show which half was stuck.

---

## Part B: the channel page

**The user will design the page's look himself, afterwards.** Build a **plain, complete layout** that has everything listed in §3, and keep the look simple. Put the effort into the data layer, the wiring and the behaviour, and keep the widgets thin, so he can restyle them without touching the logic.

### 1. Measure first

Report this before building anything.

**The channels.** Capture `/browse {browseId: UC…}` raw (`parse: false`) and anonymously, for:

- a large creator with Home, Videos, Live, Playlists and Posts tabs;
- a music artist's channel (Releases);
- an auto-generated "Topic" channel;
- a channel with podcasts;
- a small channel with few tabs;
- a channel that no longer exists.

Keep the captures in the ignored fixtures folder. No raw response is ever committed; the commit hook refuses them.

**Find out, for each:**

1. **The header:**
   - name, handle, avatar, banner;
   - the verified and artist marks;
   - subscriber count, video count;
   - the description's start;
   - the links summary;
   - the subscribe button's state, which needs sign-in (see 8).
2. **The tabs:** their titles, the `params` or endpoint that opens each, and which ones exist on which channel.
3. **The Home tab's sections:** their renderers, titles, items, and any "play all" or "view all" link. Check whether they fit Task 37's `Shelf` and `ShelfCategory`.
4. **Videos and Live:** the grid, the sort chips (Latest, Popular, Oldest), and the continuations.
5. **Playlists, Releases and Podcasts:** the items, and any sort or filter.
6. **Posts:** which post kinds appear (text, image, several images, a poll, a shared video), and which of them `PostItem` already covers.
7. **The rest:**
   - **About:** where the full description, links and stats come from (the "more" panel's continuation, say);
   - **Search within a channel:** the endpoint, and how the query is passed;
   - **Handles:** turning an `@handle` or a channel URL into a channel id (`navigation/resolve_url`, or what works);
   - **A channel that does not exist:** how YouTube says so. That is `NOT_FOUND`'s job, if the answer is structural.
8. **Signed in.** You cannot sign in, so give the user a names-only dump switch, as in Task 37 (renderer names, styles and flags, never titles, ids or URLs). He runs it on one channel he is subscribed to and one he is not. It shows how the header carries the subscribe and notification state, and whether members-only items appear.

### 2. The sidecar

- **Specify the methods in `protocol.md` before writing them.** A likely shape, which §1 decides:
  - `channel.get {channelId? | url?}` returns the channel id, the header and the tab list;
  - `channel.tab {channelId, tab, sort?, continuation?}` returns the sections (reusing `Shelf`), the items (`FeedItem` or `PostItem`), the chips and the continuation;
  - `channel.about {channelId}`;
  - `channel.search {channelId, query, continuation?}`.
- **Restate every new DTO everywhere it lives:**
  - `protocol.md`;
  - `types.ts`;
  - `CLAUDE.md`'s DTO block;
  - the Dart models;
  - the corpus sanitiser.

  Add sanitised corpus entries; `contract-docs.test.ts` keeps the docs honest.
- **Tabs this app does not show** (Store, Courses, and anything unknown) are dropped and listed in the log + snackbar. They are never a dead tab.
- **The usual rules:**
  - tolerant parsing, so an unknown renderer drops a row, not the page (invariant 4);
  - renderer trees stay in the sidecar (invariant 6);
  - parameters are validated before any I/O (`BAD_REQUEST`);
  - a channel that does not exist answers `NOT_FOUND`, if §1 shows a structural answer.

### 3. The page (a plain layout; the user restyles it later)

- **Where it lives.** A page in the content navigator, like the playlist page. Back returns, and the top bar and window buttons stay visible.
- **One page per channel in a row.** Opening a channel whose page is directly under the current watch page goes back to that page instead of stacking a second copy of it. Its tab and scroll position are kept, as in Task 36's watch-page rule. Different channels stack normally.
- **The header:**
  - the banner and avatar;
  - name, handle, the verified or artist mark;
  - subscribers and videos;
  - the description's start, with a **more** button that opens About;
  - the first link plus "and N more", which also opens About;
  - **`SubscribeButton`**, reused as it is, with Task 31's identity rules.
- **Tabs:** whatever §1 found, minus Shorts and the dropped ones, in YouTube's order, with **a search field** in the tab bar.
  - **Home:** the sections as titled rows, reusing the home feed's shelf rows. "View all" opens the matching tab or playlist.
  - **Videos and Live:** a grid with the sort chips, paging as you scroll.
  - **Playlists, Releases and Podcasts:** playlist tiles that open the playlist page.
  - **Posts:** `PostCard`. Post kinds it cannot show are skipped and counted in the log, never shown broken.
  - **Search button -> Search Results:** a grid, paging as you scroll.
- **About** (a panel or dialog):
  - the full description, with linkified text;
  - every link;
  - the stats: views, joined, country, and whatever §1 found.
- **Every tile behaves as it does everywhere else:** hover previews, the tile menu, Watch Later and queue buttons, and the members-only pill.
- **States:**
  - each tab has its own loading and error state, with retry following the error's retry mode;
  - a channel that does not exist shows YouTube's answer, with no retry;
  - signed out, the subscribe button is disabled with its "Sign in to…" tooltip.
- **Accessibility:**
  - one focus group each for the header, the tabs and the content, in reading order;
  - every control has a label;
  - 0 `AXTree` errors.

<!-- ### 4. Keeping tabs while you are on the page (the orchestrator's recommendation, for the user to confirm): user has decided not to follow this recommendation as an app user would not know that the data is possibly stale. and it doesn't act like the real yt page, so it would be confusing. It is still here for reference.

- **Load lazily.** Each tab is fetched the first time it is opened, not all at once.
- **Keep what is loaded.** Each tab's items, continuation, sort choice and scroll position stay in memory for as long as the page exists, including while a video is open on top of it. Going back to a tab shows it at once, exactly as it was.
- **No automatic refresh on a tab switch.** A refresh landing while the user looks would move tiles under the cursor, and it doubles the requests YouTube sees. Instead:
  - a **refresh** button (and `F5`) re-fetches the tab being shown;
  - **an identity change** (sign-in, sign-out) re-fetches the header and the tab being shown, and drops the others, per the identity rule;
  - **opening the channel again later,** from elsewhere, fetches it fresh. The cache dies with the page. -->

### 5. Wiring every place a channel appears

Every one of these opens the channel page:

- **Media tiles:** the avatar and the channel-name line. That covers the feed, search, subscriptions, the watch page's rail, the playlist page's rows and the channel page itself. Clicking them must not start the video or its hover preview.
- **The watch page:** the avatar and the channel name.
- **Comments:** the author's avatar and name.
- **Search:** channel results and the artist panel card.
- **Lists of channels:** the all-subscriptions page's rows.
- **The queue:** the channel name in its rows, if one is shown.
- **The playlist page's owner,** which closes todo 59's owner link.
- **Post cards:** the author.
- **The tile menu:** a new **Go to channel** entry.
- **Links in text** (video descriptions, comments, posts, the About panel): channel links (`/@handle`, `/channel/UC…`, `/c/…`, `/user/…`) open the channel page in the app. Put this in one link router that `LinkifiedText` and the others call. If watch and playlist links are not yet routed in the app, the same router may send them to the existing in-app targets. Every other link opens the browser, as today.
- **A pasted channel link** in the search box opens the channel page, as a pasted playlist link already opens the playlist page.

**For every surface:**

- the name or avatar is focusable, with a label Narrator reads ("Go to channel <name>");
- with no channel id it is not clickable at all: never a dead click.

**In the report:** a table of every surface (what is clickable, and the test that covers it), plus how often the channel id was null in practice.

### 6. Tests

**Keep tests independent of the layout.** The user will rebuild the widgets, so widget tests find things by keys and semantics labels, never by tree position or size. Test the logic at the controller level. Document the controller's public API at the top of its file; that is what the user's redesign will sit on.

**What to cover:**

- **The parser,** against the captures (guarded by `hasFixture`) and against synthetic trees:
  - Shorts are dropped;
  - unknown tabs and post kinds are dropped and counted;
  - continuations come through.
- **Contracts:** the contract and corpus checks for every new DTO.
- **The page and its controller:**
  <!-- - a tab is fetched once, then served from memory, with its scroll position kept;
  - refresh re-fetches;
  - an identity change re-fetches; -->
  - "one page per channel in a row" goes back instead of stacking;
  - a channel that does not exist shows no retry.
- **Wiring:** each surface in §5 opens the page with the right id; the link router sends each kind of link to the right place.

**Mutations,** each must fail a test, with the output pasted:

<!-- 1. keep Shorts; -->
<!-- 2. re-fetch a tab on every switch; -->
3. stack a duplicate of the same channel;
4. let a tile's avatar click start the video.

### 7. Hand-off, docs

**Hand-off to the user.** On a release build:

1. Open a channel from every surface in §5, by mouse and by keyboard.
<!-- 2. Visit every tab, scroll Videos past two pages, switch tabs and come back: it is all still there, at the same place. -->
3. Open a video from the channel page, then click the channel name: you go back to the same page, at the same place.
4. Search inside a channel, and open About.
5. Sign out, and check that the subscribe button greys out. Sign in, and check its state.
6. Run the signed-in dump from §1.8 and send it to the agent.
7. Start Narrator after Rill, tab through the page, then send the log, with 0 `AXTree` lines.

**Docs:**

- **`protocol.md`:** the new methods and DTOs.
- **`architecture.md`:** a finding with §1's measurements.
- **`todo.md`:**
  - delete item 61;
  - mark item 59's owner link as done;
  - add an item for post kinds not yet shown, and for any tab left out.
- **Todo numbers** come from the **"Next number" line as it is on disk at that moment**, bumped in the same edit.

---

## Definition of done

- Part A merged: item 87 removed; item 119's slate shows no URL, the logs show no IP, and the retry experiment is logged
- §1's measurements in the report and in a finding
- The channel methods specified, built and guarded
- A plain, complete page, with tab caching as in §4 (or as the user changed it)
- Every §5 surface wired, keyboard included
- Tests and the four mutations in place
- `.\rill check` and `cd sidecar; bun run check` green, raw output pasted
- §7's hand-off given to the user

## Out of scope

- **The visual design:** the user does it after this task.
- Shorts, always.
- The Store, Courses and Membership tabs.
- Joining a membership.
- Voting in polls, and comments on posts.
- The "You" pages (history, your playlists). They are the next task.

## Stop conditions

- **Opening a channel from a handle** needs a request per tile before the click. Report it; resolve on click instead.
- **The subscribe state** can only come from a path that would break the identity rules. Report it.
<!-- - **A Short cannot be told apart** from other items by structure. Report it; never match a title. -->
- **The page needs the root navigator,** or hides the window buttons. Report it.

## Report rules

- Raw command output, never summarised.
- Every file:line you cite must be one you opened in this session.
- Say plainly what you ran and what you handed to the user.
- No raw responses, real titles, ids or channel names from the user's account in commits, tests or docs.
- No AI attribution in commits, issues or PRs.
- Two PRs (Part A, Part B). The release label is the user's call.
