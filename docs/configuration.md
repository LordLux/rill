# Environment Variables Configuration

This document lists all the environment variables read across the Rill project (both the sidecar process and the app).

## Sidecar (`sidecar/src/`)

| Variable | File | Purpose |
| --- | --- | --- |
| `YT_COOKIE` | `innertube/auth.ts` | Seeds the browse session's cookie |
| `YT_DLP_PATH` | `capabilities.ts` | Path to yt-dlp binary |
| `YT_DUMP_ASS` | `probe-playback.ts` | Dump generated ASS documents |
| `YT_VIDEO_STANDARD` | `capture.ts`, `probe-playback.ts` | Standard video id for captures/probes |
| `YT_SEARCH_QUERY` | `capture.ts` | Search query for capture runs |
| `YT_ARTIST_QUERY` | `capture.ts` | Artist search query for capture runs |
| `YT_CHANNEL` | `capture.ts` | The `UC…` channel the channel-page stage captures (Task 42); default a large public creator with members-only uploads |
| `YT_CHANNEL_QUERY` | `capture.ts` | The query that stage searches the channel with |
| `YT_VIEWER_VIDEO` | `capture-viewer-state.ts` | Video id for viewer-state captures |
| `YT_VIEWER_COMMENT_VIDEO` | `capture-viewer-state.ts` | Comment video for viewer-state captures |
| `YT_VIEWER_DISLIKED_VIDEO` | `capture-viewer-state.ts` | Disliked video for viewer-state captures |
| `SIDECAR_LOG_LEVEL` | `log.ts` | Sidecar log verbosity |
| `SIDECAR_FEED_SHAPE` | `parser/feed-shape.ts`, `rpc/server.ts` | `1`: for every `feed.home` page (first page, each continuation, each chip), write the page's names-only shape to `%TEMP%\rill-feed-shape-<time>-<n>-<first\|continuation\|chip>.txt` and log its path to stderr (the release log). Renderer names, the parser's verdict per node, shelf header text, badge style/icon/label, enum tokens and a per-launch channel ordinal (`ch3`: first-seen order in this process, not an id). Never a video title, an id, a URL, a thumbnail or anything from the response's context block. A shelf header can itself name a channel or a video ("Because you watched …"), so read a file before sending it. Task 37 §1; measurement only, off by default |
| `SIDECAR_PLAYER_RESPONSE_TTL_MS` | `innertube/player-response.ts` | `/player` response cache TTL override |
| `SIDECAR_PLAYER_TTL_MS` | `innertube/player.ts` | Player-JS/decipher cache TTL override |
| `SIDECAR_STORYBOARD_TTL_MS` | `video/storyboard.ts` | Storyboard cache TTL override |
| `SIDECAR_CAPTIONS_NEGATIVE_TTL_MS` | `captions/service.ts` | Negative caption cache TTL override |
| `FLUTTER_PARENT_PID` | `main.ts` | Flutter parent process PID (auto-set) |

## App (`app/`)

### Runtime overrides

| Variable | File | Purpose |
| --- | --- | --- |
| `RILL_STREAM_LAVF_O` | `data/playback/engine.dart` | Replaces the mpv stream-lavf-o option string |
| `RILL_MPV_LOG` | `data/playback/mpv_log.dart` | Path: write the players' mpv log to this file (the shell's are `shell0`, `shell1`, … so the two sides of a swap can be told apart). `RILL_MPV_LOG_CLOCK=1` also logs `audio-pts`, `time-pos` and `avsync` for each (the seam and the swapped-in player's A/V offset); they change every frame, so a run with them on measures the seam, not the load |
| `RILL_LOG_FILE` | `data/log_capture.dart` | Override the release log path |
| `RILL_LOG_CAPTURE` | `windows/runner/log_capture.cpp` | Set to `0` to disable release log capture |
| `RILL_LOG_TEST` | `main.dart` | Enable test logging |
| `RILL_OPEN_VIDEO` | `main.dart` | Open a specific video on launch |
| `RILL_SEEK_TO_END` | `main.dart` | Seek to end on open |

### Probes (measurement entrypoints, not wired in)

| Variable | File | Purpose |
| --- | --- | --- |
| `RILL_AUTH_PROBE` | `main.dart`, `ui/auth_probe.dart` | Launch the auth probe |
| `RILL_COOKIE_DUMP` | `data/auth/cookie_jar_dump.dart` | `1`: log the whole WebView2 cookie jar, every domain, at startup and after each sign-in and sign-out (`cookie-dump [...]:` lines). Names, domains and flags only; the value never leaves the native side |
| `RILL_SESSION_PROBE` | `main.dart`, `ui/session_probe.dart` | Comma-separated minutes: compare the stored session with the WebView2 jar, let the WebView renew it, and ask YouTube at each of those minutes whether the unrenewed copy still works. `compare` stops after the comparison; `renew` runs and times the app's own renewal; `restore` runs the sign-in part of a launch with the sidecar restarted in the middle, and **stores the renewed cookie**, which the others do not. Names and verdicts only. Set `WEBVIEW2_USER_DATA_FOLDER` to a build's `rill.exe.WebView2` to use the jar somebody signed into there |
| `RILL_AUDIO_PROBE` | `main.dart` | Launch audio delay probe |
| `RILL_AUDIO_PROBE_VERBOSE` | `main.dart` | Verbose audio probe output |
| `RILL_AUDIO_PROBE_VIDEO` | `main.dart` | Video id for audio probe |
| `RILL_AUDIO_PROBE_OUT` | `main.dart` | Output path for audio probe |
| `RILL_AUDIO_PROBE_NO_AWAKE` | `ui/audio_delay_probe.dart` | Skip awake step in audio probe |
| `RILL_DEBUG_DEAD_AUDIO` | `data/playback/engine.dart` | `1` swaps every audio URL for one that cannot connect: the video opens without sound and the "No sound" notice shows (issue #22). Measurement only |
| `RILL_VIDEO_ADD_PROBE` | `main.dart` | Measure a quality switch done as `video-add` on the playing file (`ui/video_add_probe.dart`, `todo.md` 103): silent, real ladder, writes a JSON file and exits |
| `RILL_VIDEO_ADD_PROBE_LOCAL` | `ui/video_add_probe.dart` | A folder with `v1.webm`, `v2.webm`, `a.webm`: runs the probe on local files with the new quality's first byte held 3 s, which is the slow switch that exposes a clock sent backwards |
| `RILL_VIDEO_ADD_PROBE_DUAL` | `ui/video_add_probe.dart` | With `RILL_VIDEO_ADD_PROBE=1`: two real engines on one 2160p60 video, one alone, both playing, then the second on standby; prints dropped frames, CPU, GPU decode and the standby's swap seeks (`todo.md` 109) |
| `RILL_SECOND_PLAYER` | `main.dart` | `0` turns the second player off: a quality switch uses the in-place switch only (`architecture.md` §2.16) |
| `RILL_SWAP_FIRST_LEAD_MS`, `RILL_SWAP_REAIM_LEAD_MS`, `RILL_SWAP_TRIGGER_MS`, `RILL_SWAP_SEEK_TIMEOUT_MS` | `data/playback/swapping_engine.dart` | How far past the clock the standby is aimed (5000), the lead of a re-aim (2500), how many ms before the clock reaches the target the swap begins (30), and how long the standby gets to finish one seek before the switch is made in place (10000). The first three are also read by the spike |
| `RILL_STANDBY_PROBE` | `ui/standby_probe.dart` | A count: with `RILL_OPEN_VIDEO=<id>`, once the video plays, that many quality switches back to back (the best rung and the next distinct one, alternating, 5 s apart) through the real second player, then exit. The numbers are in the app's own log and `RILL_MPV_LOG` |
| `RILL_VIDEO_ADD_PROBE_SWAP` | `ui/swap_spike.dart` | With `RILL_VIDEO_ADD_PROBE=1`: the second-player spike (todo 109): a standby opened paused and swapped in, in an `Offstage` and a stacked layout; prints the seam (silence, clock step), black frames and memory. `RILL_VIDEO_ADD_PROBE_SWAP_ONLY=offstage,under,<scenario>` narrows it; `RILL_SWAP_FIRST_LEAD_MS` (5000), `RILL_SWAP_REAIM_LEAD_MS` (2500) and `RILL_SWAP_TRIGGER_MS` (30) set the aim and the trigger |
| `RILL_VIDEO_ADD_PROBE_EXPIRY` | `ui/video_add_probe.dart` | A folder with `v1.webm` and `a.webm`: runs the real engine against a server that cuts the connections and refuses new requests, and prints how far short a cut-off file ends and whether a seek after the expiry ever finishes (`todo.md` 107) |
| `RILL_VIDEO_ADD_PROBE_VIDEO` | `ui/video_add_probe.dart` | Video id for the `video-add` probe (default a 4K60 one with vp9, av01 and avc1 rungs) |
| `RILL_VIDEO_ADD_PROBE_OUT` | `ui/video_add_probe.dart` | Output path for the `video-add` probe |
| `RILL_LAUNCH_PROBE` | `main.dart`, `ui/player/launch_probe.dart` | Launch the launch probe |
| `RILL_LAUNCH_PROBE_OUT` | `ui/player/launch_probe.dart` | Output path for launch probe |
| `RILL_FEXP_PROBE` | `ui/player/launch_probe.dart` | Feature experiment probe |
| `RILL_CAPTIONS_PROBE` | `ui/player/captions_probe.dart` | Launch the captions probe |
| `RILL_CAPTIONS_MEDIA` | `ui/player/captions_probe.dart` | Media file for captions probe |
| `RILL_CONTROLS_PROBE` | `ui/player/controls_probe.dart` | Launch the controls probe |
| `RILL_SEMANTICS_PROBE` | `ui/semantics_probe.dart` | Scripted run with semantics on (turned on after the first paint and once the window has the keyboard, and left alone if the platform already did; the log line says which); count `Failed to update ui::AXTree` per step in the release log (`architecture.md` F51). `RILL_SEMANTICS_PROBE_VIDEO=<id>` picks the video, `RILL_SEMANTICS_PROBE_PLAYLIST=<id>` the playlist whose page it walks. Step `2-open-video` also opens the quality menu while the video loads and logs `loading-menu CAUGHT the load` or `loading-menu RACED PAST the load` (a run that raced past proved nothing about that menu) |
| `RILL_FOCUS_PROBE` | `ui/focus_probe.dart` | `feed` or `watch`: walk Tab through the real app and log each stop, with `OFFSCREEN` and `NAMELESS` markers. `RILL_FOCUS_PROBE_STOPS`, `RILL_FOCUS_PROBE_REVERSE=1`, `RILL_FOCUS_PROBE_VIDEO=<id>`, `RILL_FOCUS_PROBE_DWELL=<ms>` (wait at each stop and log whether the player bar is still up). `hover` sweeps a mouse pointer over the feed, watch page and miniplayer; `openclick` rests the pointer on a tile (`RILL_FOCUS_PROBE_AT=<x>,<y>` as window fractions), clicks it and waits. `RILL_FOCUS_PROBE_SIZE=1700x950` resizes first. Semantics are on in every mode (`architecture.md` F52) |
| `RILL_KEY_DIAG` | `ui/key_diag.dart` | `1`: log every key press with what has focus (`keydiag:` lines), plus app-lifecycle and window-focus changes. For "the keyboard stopped working": presses that keep appearing mean the app is receiving keys; presses that stop mean the window lost keyboard focus |
| `RILL_FOCUS_PROBE=monkey` | `ui/focus_probe.dart` | A screen reader's hands, at random: presses allow-listed nodes from the semantics tree (never like/subscribe/vote/delete), scrolls, Tabs, opens videos, and logs every step (`MONKEY n: …`) so an `AXTree` error's preceding steps are in the same log. `RILL_MONKEY_SEED=<n>`, `RILL_MONKEY_STEPS=<n>`. About 1 run in 20 reproduced an error (`architecture.md` F51) |
| `RILL_FOCUS_PROBE=scrollchange` | `ui/focus_probe.dart` | Scrolls the watch page into its comments, Tabs deep into it, then opens another video; eight times |
| `RILL_FOCUS_PROBE=videochange` | `ui/focus_probe.dart` | Keyboard on a control, then Shift+N twice and a new video; logs whether the `t` shortcut still works and what has focus after each (`SHORTCUT …`, `TAB …`) |
| `RILL_SEMANTICS_DUMP` | `ui/semantics_probe.dart` | **`1` turns it on; unset and `0` are both off.** (It was on by default in a dev build until 2026-12-15, while the `AXTree` hunt ran — `todo.md` 87, closed.) While semantics are on (it follows a screen reader, and forces them on only for `=1` — holding a handle from the first frame broke Narrator started after the app, 2026-10-23), the whole semantics tree (with node ids) written once a second to `%TEMP%\rill-semantics-ring-<n>.txt`, the last 300 seconds kept (`RILL_SEMANTICS_DUMP_KEEP=<seconds>`), nothing logged per dump. Also writes `%TEMP%\rill-semantics-changes.txt`: every node that appears or disappears, frame by frame, with label, tooltip, size and parent (about the last 4 MB) — a node that lives a few frames is invisible to the once-a-second dumps. An `AXTree` error names only a node id; find that id in the file written at that moment (`architecture.md` F51) |
| `RILL_ZOOM_PROBE` | `main.dart`, `ui/zoom_probe.dart` | Task 41, release build: `survey` (bars and black levels on test videos), `perf` (drops, UI stalls and CPU with and without scanning), `all`, `isolate`, or `feature` (the zoom itself over test videos; `app/tool/capture_window.ps1 -Log <log> -Out <dir>` takes its pictures). Never reports a watch to YouTube; writes a JSON file and exits (`architecture.md` F66) |
| `RILL_ZOOM_PROBE_OUT`, `_VIDEOS`, `_PERF`, `_SECONDS`, `_MPV` | `ui/zoom_probe.dart` | Output path; comma-separated ids for `survey`; `id:label:itag;…` for `perf`; seconds a `perf` phase lasts (30); `name=value,…` mpv properties set first |
| `RILL_PROBE_PHASES` | `probe_comments.dart` | Phases for comments probe |
| `RILL_PROBE_OUT` | `probe_comments.dart` | Output path for comments probe |

### Compile-time (dart-define)

| Variable | File | Purpose |
| --- | --- | --- |
| `RILL_VERSION` | `data/update/update_config.dart` | App version string |
| `RILL_UPDATE_FEED` | `data/update/update_config.dart` | Update manifest URL |
| `RILL_UPDATE_PUBKEY` | `data/update/update_config.dart` | Ed25519 public key for manifest verification |
| `RILL_UPDATE_ASSET_PREFIX` | `data/update/update_config.dart` | Asset download URL prefix |

### Debug player

| Variable | File | Purpose |
| --- | --- | --- |
| `NY_MODE` | `main.dart`, `ui/debug_player.dart` | Debug player mode |
| `NY_TRACK` | `ui/debug_player.dart` | Debug player track |
| `NY_OPTIONS` | `ui/debug_player.dart` | Debug player options |
| `NY_VIDEO_ID` | `ui/debug_player.dart` | Debug player video id |
| `NY_OUT` | `ui/debug_player.dart` | Debug player output path |
| `NY_RUN` | `ui/debug_player.dart` | Debug player run config |
| `NY_HWDEC` | `ui/debug_player.dart` | Debug player hwdec setting |
| `NY_LOGLEVEL` | `ui/debug_player.dart` | Debug player log level |

### Other

| Variable | File | Purpose |
| --- | --- | --- |
| `YT_COOKIE` | `main.dart` | Cookie for the app process |
| `PROBE_SCENARIO` | `ui/player/audio_mode_probe.dart` | Audio mode probe scenario |
| `LOCALAPPDATA` | `data/update/`, `data/ytdlp/` | Windows local app data path |
| `PATH` | `data/ytdlp/ytdlp_paths.dart` | System PATH for finding yt-dlp |
| `FLUTTER_TEST` | `ui/smtc_controller.dart`, etc. | Dart test environment flag |

## Fake live streams (`tools/fake-live/`)

`tools/fake-live/main.ts`, the app's `scheduled_start_test.dart` and the sidecar's `refused-addresses.test.ts` set these; only the made-up YouTube reads them.

| Variable | File | Purpose |
| --- | --- | --- |
| `FAKE_LIVE_MEDIA` | `youtube.ts` | Address of the local pictures and stream (`stream.ts`). Unset: they point nowhere, which does for a test without a player |
| `FAKE_LIVE_VIDEOS` | `youtube.ts` | JSON list that replaces the videos in `videos.ts` |
| `FAKE_LIVE_TRACE` | `youtube.ts` | `1`: log every request on stderr, answered or refused |
