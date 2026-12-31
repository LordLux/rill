# Architecture — Native Windows YouTube Client

**Status:** Accepted, verified by spike 2026-08-01
**Scope:** Desktop YouTube client for Windows. No browser engine rendering UI.

This document records decisions, not deliberation. Rejected alternatives are in
the appendix so they are not accidentally revived. Every claim in "Verified
findings" was measured, not assumed.

| F37 | **`FractionallySizedBox` inside an unconstrained `Row` throws an infinite width constraint exception.** A flex container like `Row` gives non-flex children unbounded horizontal space. A fractional box asks for a percentage of infinity, resulting in a layout crash. Fixed in `feed_skeleton.dart` by wrapping the fractional bar in an `Expanded` widget. A circular avatar `Container` there was also given a fixed `width` to prevent layout assertion failures. | Measured 2026-09-20 via `flutter test` which red-screened on `feed_skeleton_test.dart`'s matrix of screen widths. |

**The guard names its failures now, and the first thing it named was a
regression rather than the flake — 2026-09-21.** Within minutes of the change
it reported `rpc_client_test.dart: killing the Flutter process leaves no
orphaned sidecar`, which turned out to be **0/8 in isolation, not flaky at
all**: a `package:flutter/foundation.dart` import added to
`data/rpc/client.dart` for `kDebugMode` had broken
`test/orphan_test_helper.dart`, which imports that file and runs on the plain
Dart VM where `dart:ui` does not exist. The helper failed to *compile* and the
test failed with `Helper should print SIDECAR_PID` behind two hundred lines of
framework errors — a message pointing nowhere near the cause. Same shape as the
`animated_vector_gen` trap: a package re-exports `dart:ui` and drags the
framework into a host that has none. Fixed with the `assert` trick, and
`sidecar_lookup_test.dart` now asserts in one line that `client.dart` imports no
Flutter. **The orphan test is not the original flake**: 5/5 after the fix and
4/4 under contention.

**F38, chased again 2026-09-21 and not reproduced — and the guard was the
reason it could not be.** One `rill check` reported `680 tests, 1 not passing`
and an immediate re-run reported 0, with nothing changed between. The failure
could not be named, because `test_suite_guard.dart` counted failures and
printed only the **count** — "1 not passing" was the whole of the output. It now
names each one (suite plus test name, and says explicitly when the failure is a
synthesised load/`setUpAll`/`tearDownAll` rather than a test's own), so the next
occurrence is diagnosable in one line instead of by bisection. Not reproduced in
**nine** runs afterwards: three of `flutter test`, four of the guard, and two of
the guard under deliberate CPU contention (two concurrent `bun test` runs),
contention being the obvious suspect since F19 records machine load moving
timings here by 30×. F38's own `try`/`catch` is still in place in
`subscribe_button.dart` and `media_tile.dart`, and a sweep of every other
`removeListener` in `app/lib` found none with the same exposure — the remaining
two (`comment_composer.dart`, `topbar.dart`) remove listeners from objects they
own and dispose themselves. So: cause still unknown, the instrument that would
identify it is fixed, and the standing advice is to read the guard's named
output rather than re-run until green. Two *new* instances of the same class
were found by inspection in that sweep and guarded before they could bite — a
`setState` in a `Focus.onFocusChange` and a `ValueNotifier` written from a
`MouseRegion.onExit`, both of which fire while a list row is being unmounted.

| F38 | **The Flutter test framework's tear-down sequence disposes `ScrollPosition`s before the widgets that observe them.** A widget's `dispose()` that unconditionally calls `_scrollPosition?.removeListener()` will crash the entire test suite during `(tearDownAll)` if the position was unmounted first, because the framework throws an assertion. Fixed in `subscribe_button.dart` and `media_tile.dart` by wrapping the listener removal in a `try-catch` block. | Measured 2026-09-20 during flaky suite failures (e.g. `player_shell_test.dart` crashing post-test). |

| F39 | **A comment's vote is one field of three and four server-supplied blobs; the client's own model was the part that drifted.** `engagementToolbarStateEntityPayload.likeState` carries `TOOLBAR_LIKE_STATE_LIKED`, `_DISLIKED` and `_INDIFFERENT` — a closed set on one field — so `Comment.myRating` replaces `isLiked` for the reason `VideoDetail.myRating` already had: two booleans admit liked-and-disliked, which YouTube cannot produce. Voting needs no constructed token: `engagementToolbarSurfaceEntityPayload` ships `likeCommand`, `unlikeCommand`, `dislikeCommand` and `undislikeCommand`, each an opaque blob for `comment/perform_comment_action` — the same endpoint as delete, exactly as `types.ts` predicted — so the trap that made a *video*'s like/dislike `target` shape wrong does not apply. **Their presence is not permission:** all four are on anonymous pages too, the `heartActiveTooltip` mistake (F33) in a new place, so the buttons gate on `auth.isSignedIn`. **`_DISLIKED` had never been in a fixture**, so a reader that dropped it was indistinguishable from a correct one — an unvoted comment and a disliked one both read `'none'`. `capture:viewer-state dislike` is its own phase, because a dislike is independent of the before/after pair and folding it in would mean rebuilding the whole after-state to re-prove one vote. **And the app gate stayed green across the rename**: `contract_test.dart` had strict-key groups for `VideoDetail` and `CaptionTrack` only, and its generic corpus loop reads `items` as `FeedItem`s, so a comments page passed through untouched — the model kept a defaulted `isLiked` the sidecar no longer sent, which at runtime reads as "nobody has voted on anything". `Comment` has a group now. | Measured 2026-09-20/21, signed in. Four blobs on 20 of 20 comments of a signed-in page and 20 of 20 of an anonymous one. `_DISLIKED` found by paging a thread's replies to a comment the account had disliked; the top-level capture is `fixtures/viewer-state/comments-disliked.json` (1 of 5), asserted against the capture manifest as oracle. All four transitions driven live through `rateComment` as two round trips — `unlike`→`like` and `undislike`→`dislike` — each verified by re-reading the page, ending with **zero account drift**. The two thumbs had been bare `Icon`s, drawn but not pressable, on every comment in the app; the thumb-down was a hardcoded outline. Widget tests mutation-checked (3). |

---

## 1. Verified findings

These were established empirically. Do not re-litigate them without re-running
the spike; do not assume they still hold six months from now.

| # | Finding | Evidence |
| --- | --- | --- |
| F1 | `WEB` + cookie auth returns the full personalised home feed | 24 `lockupViewModel`, 54 `richItemRenderer`, 21 `chipCloudChipRenderer`, 1 `continuationItemRenderer` in the raw response |
| F2 | **youtubei.js drops content during parsing.** The raw response has items the typed accessors do not expose | `getHomeFeed().videos` returned 0 against a raw response containing 24 tiles; `ParsingError: Type mismatch, got RelatedChipCloud expected …` |
| F3 | `WEB` player responses are SABR-only, defined over adaptive formats only. `MWEB` still returns plain adaptive URLs — **but not on every request, as of 2026-08-02** | `WEB` → `SABR-ONLY`; `MWEB` → 41 adaptive formats, max 2160p (2026-08-01). **Amended 2026-08-02:** one `MWEB` `/player` response in ~17 live suite runs came back **SABR-only**, while 12/12 controlled calls in the same hour were plain (`ANDROID_VR` was 12/12 plain alongside them). One response, not a flip — but "MWEB still returns plain adaptive URLs" is now a statement about *most* responses rather than all of them, and a bucketed rollout is exactly what this looks like from outside. The live tripwire therefore samples three times per run: **one** SABR-only sample warns and is recorded, **two or more of the three** fails the suite — at that point most requests are SABR-only and tier 2 is effectively gone whatever the third does. Every run is appended to `sidecar/tripwire-mweb-sabr.ndjson` (gitignored, machine-local), because a rollout is a rate and a rate needs the denominator: this sighting was 1 response in ~17, which is indistinguishable from noise without one. **What it costs today: ladder tier 2 only.** Tier 1 is `ANDROID_VR` and is unaffected, which is the whole reason the reorder mattered more than it looked |
| F4 | `MWEB` streams at full speed with the `n` parameter deciphered | itag 315 (VP9 2160p) + itag 258, 4.0 MB/s sustained across 3 runs. **The rate is per-format pacing, not a property of `MWEB`:** F11 measured 4.02 MB/s on the same itag 315 from `ANDROID_VR`, and 2.11 MB/s on itag 401 — each almost exactly 2× realtime for that format's own bitrate. Bounded and open-ended requests come back identical to two decimal places, so request shape costs nothing either. Read F4 as "the deciphered `n` is not throttled", which is all it was ever evidence for |
| F5 | **`ANDROID_VR` is refused without a GVS PO Token.** A server-issued visitor id is no longer sufficient. | Amended 2026-08-18: The refusal that previously tracked the visitor id (and was fixed by a server-issued one) has been superseded. YouTube completed a rollout (fexp=51946838 was the A/B flag, tracked in F20) requiring a GVS PO token for all `ANDROID_VR` adaptive formats and most progressive ones. Without a token, the API omits the `url` and `signatureCipher` fields entirely from the adaptive formats. |
| F6 | Watch history reporting from the authenticated `WEB` session lands | 183 history entries readable; target video present after reporting. **Confirmed 2026-09-12:** Verified still landing correctly after the VISIONOS migration, visitor-id updates, and login shipping (Task 25 §6). |
| F7 | Cookie sessions degrade **silently** — auth endpoints return empty shells while the client still reports `logged_in: true` | Home + history both returned 0 items with no error, after browser-side cookie rotation |
| F8 | No moving-thumbnail media in the feed. Storyboards are present | 0 mp4/webm URLs; `PlayerStoryboardSpec` with a resolved template URL. **Read it narrowly:** it says a feed *response* ships no preview media, not that hover previews cannot be video — §2.6 resolves a stream through `playback.open` instead, which F8 says nothing about |
| F9 | A SABR-only `WEB` response still carries a working itag 18 progressive stream, as does `ANDROID` | Amended 2026-08-18: `ANDROID_VR` is dead for progressive formats without a PO token. The floor shifts to the `ANDROID` client's itag 18, which still streams cleanly. Amended 2026-12-24: `ANDROID` had none for either video tried (F71). |
| F10 | **`MWEB` stream URLs refuse open-ended range requests; `ANDROID_VR` URLs accept them.** ffmpeg opens every HTTP stream with `Range: bytes=0-`, so a deciphered `MWEB` URL cannot be handed to libmpv directly | `c=MWEB` itag 315: HTTP 403 on `bytes=0-` at offsets 0, 100 MB and 1000 MB; HTTP 206 on `bytes=0-1048575`. `c=ANDROID_VR` itag 401 (via yt-dlp): 206 on both. mpv plays the `ANDROID_VR` URL and 403s on the `MWEB` one. Both URLs carry `rqh=1`, so the client — not that parameter — is the discriminator. Confirmed against ffmpeg's `libavformat/http.c`: the Range header is emitted as `Range: bytes=<off>-` whenever no explicit Range header is set, the request is not a POST, and an offset, end offset, or seekability is in play. Open-ended by construction. `seekable=0` suppresses the header entirely but a bare GET is also refused (403), so it is not a workaround. **Refined 2026-08-01:** bounding the request does not fix it either, it relocates the failure. With `--stream-lavf-o=request_size=1048576` the open succeeds, 1 MB chunks return 206 and mpv plays for ~7 s — then the mid-file seek asks for `Range: bytes=583998372-585046947` and gets **403 on both the video and the audio URL**, ending playback. Reproduced 4/4 across default, 32 MiB, 8 MiB and disabled readahead, so it is the reposition rather than an accumulated-volume ceiling — though with default readahead a purely sequential run also 403s at ~128 MB, matching "the boundary shifted as requests accumulated". `initial_request_size` alone behaves the same |
| F11 | **`VISIONOS` URLs clear F10 end to end.** `ANDROID_VR` is no longer viable | Amended 2026-08-18: `ANDROID_VR` requires a PO token. `VISIONOS` (Client ID 101, native in youtubei.js 18.0.0) streams adaptive formats up to 2160p cleanly with open-ended ranges (`HTTP 206` on `Range: bytes=0-`), requiring no cipher and no PO token. Amended 2026-12-24: no longer for every identity (F71). |
| F12 | **`request_size` is absent from media_kit's bundled libmpv.** Confirmed against the artefact, not the pin | Measured 2026-08-01, **corrected against the real artefact 2026-08-02.** Upstream merged it as `request_size` (with `initial_request_size`), **not** `max_request_size` — that was the mailing-list name and appears nowhere in the tree. Commit by Niklas Haas, Feb 2026: absent from `release/8.0`, present in `release/8.1` and `release/9.0`, so **FFmpeg 8.1 is the floor**. The system mpv used for F10/F11 is v0.41.0-244-gaf9c81fa1 / FFmpeg N-123099-g862338fe3 (libavformat 62.10.101) and has it. **The pin was recorded wrongly.** `20241021` / `0f78584` is the `main` branch of `media-kit/media-kit`, which has never been published. The version a project actually resolves — `media_kit_libs_windows_video` **1.0.11**, latest on pub.dev since 2025-03-24 — downloads `mpv-dev-x86_64-20230924-git-652a1dd.7z` from the **archived** `libmpv-win32-video-build`, tag `2023-09-24`. Archive MD5 `a832ef24…` matches the value in the package's own `windows/CMakeLists.txt`, so the artefact inspected is byte-identical to what CMake fetches at build time. It unpacks to a bare `libmpv-2.dll`: **mpv v0.36.0-403-g652a1dd907, FFmpeg n6.0, libavformat 60.3.100, `MPV_CLIENT_API_VERSION` 2.1** — Sept 2023, ~29 months before the commit, not 16. `request_size` and `initial_request_size` occur **0 times** in its string table; the same scan finds 3 and 1 in both the system mpv and shinchiro 20260610, which is the control that validates the scan. The `main` pin (mpv v0.39.0-179 / FFmpeg N-117622, Lavf 61.9.100, API 2.3) also has **0** — so moving the pin to `main` would not deliver the option either. The Dec 2025 repo activity is `libmpv-win32-**audio**-cmake` (`20251213`); the video repo's newest release is still Oct 2024. **Superseded in effect by F13:** nothing the app does depends on `request_size` |
| F13 | **The shipped libmpv seeks `ANDROID_VR` streams with no options at all. F11's seek failure is an FFmpeg regression, not a property of the stream** | Measured 2026-08-02 through the libmpv **client API** — the C entry points media_kit's FFI binds — driving three real `libmpv-2.dll` artefacts against spike 03's check 4: four seeks 300 → 60 → 500 → 120 s, position asserted **past** target, itag 401 + 251 merged, `vo=gpu`, `hwdec=auto`. mpv v0.36.0-403 / FFmpeg **n6.0**, the build 1.0.11 actually ships: **4/4 with no `stream-lavf-o` whatsoever, reproduced across 5 runs**, and 4/4 on itag 315. mpv v0.39.0-179 / FFmpeg N-117622 (the `main` pin): 4/4 baseline. mpv v0.41.0-744 / FFmpeg N-124930, Lavf 62.19.101 (shinchiro 20260610): **0/4 baseline, reproduced 3/3**, position frozen at exactly 300.0 / 60.0 / 500.0 / 120.0 — F11's signature — and 4/4 once `request_size=1048576,short_seek_size=1048576` is set. The soft-seek regression therefore entered between Lavf 61.9.100 (Oct 2024) and 62.10.101 (Mar 2026); `request_size` is its workaround, not a requirement for `ANDROID_VR`. F11's "0/4 without `request_size`" is correct **for the FFmpeg it was measured on** and does not generalise downward. All runs hardware-decoded via `d3d11va` on both AV1 and VP9, audio track loaded and tracking, 6.6–17.3 s CPU per 40 s run. **Trap worth naming:** the 2023 build *accepts* `stream-lavf-o=request_size=…`, returns success, echoes it back from the property, and ignores it. Option acceptance is not evidence of support — only the binary is |
| F14 | **A server-issued visitor id survives reuse. It is session-scoped, not per-open** | Measured 2026-08-02, the open question spike 03 left behind. One id minted once, then used for `ANDROID_VR` `/player` resolutions in two phases — 10 rounds 5 s apart, then 18 rounds 2 min apart: **28/28 `OK`, 28 adaptive formats to 2160p, over 37.9 minutes**, no degradation and no failure. A freshly minted id was run against the same session in the same minute as a control and also passed 28/28, so nothing here is a rate limit masquerading as an aged id — the failure mode spike 03 spent a whole run chasing. **This is a lower bound: the id never stopped working, so the real lifetime is unmeasured above 38 minutes and 28 uses.** What it settles is the design question — mint at session creation and keep it, rather than paying a round trip per open. A mint costs ~170 ms (`/sw.js_data`, no player, no config), so the `LOGIN_REQUIRED` retry is cheap when it does fire: measured against three deliberately fabricated-id sessions, all three were refused and all three were rescued by one retry. One id, one machine, one video (`aqz-KE-bpKQ`), one session |
| F15 | **F13 transfers through `media_kit`. The seek result, the artefact and the option hedge all hold through the Dart binding and the ANGLE render path** | Measured 2026-08-02 from the first Flutter build (`app/`, release, Windows). The built app loads exactly F12's artefact: CMake fetches `mpv-dev-x86_64-20230924-git-652a1dd.7z` (MD5 `a832ef24…`), and the DLL beside the `.exe` reports mpv **v0.36.0-403-g652a1dd907 / FFmpeg n6.0**, with `mpv_client_api_version()` **2.1** read at runtime. Rescanned per hard invariant 8 against *that* file rather than the pub cache: `request_size` and `initial_request_size` **0** occurrences, `stream-lavf-o` 1 as the scan's control. One addition to F12: `short_seek_size` occurs **1** time — it is an older FFmpeg HTTP option n6.0 does have — so of the two values spike 05 set together, one is real here and one is inert. Nothing depends on it; `mpv-options.ts` sets only `request_size`. **Seeks: 4/4 with no options set, 5/5 runs** (itag 401 + 251, positions past every target, never equal to it), plus 4/4 on itag 315 through `flutter run -d windows` in debug. **`stream-lavf-o` is reachable**: `(player.platform as NativePlayer).setProperty(…)` before `open()`, echoed back by `getProperty` and still set after 40 s of playback, 4/4 seeks under it. Acceptance is still not support — this is the build whose string table has the option zero times — and **media_kit discards mpv's return code** (`setProperty` calls `mpv_set_property_string` and ignores it), so read-back is the only Dart-side signal and it is a weak one. §2.4's two-URL design is supported: `player.setAudioTrack(AudioTrack.uri(…))` issues `audio-add … select`, the `--audio-file` equivalent, but only *after* a file is loaded and the demuxer reports a duration. Every run: `track-list/count` 2, `aid` 1, `audio-codec` opus, a/v sync 0.04–8 ms. **Trap of its own:** `getProperty` is a blocking FFI call on the UI isolate and can sit on mpv's core lock through a seek — one 6.4 s freeze was recorded, and it manufactured a false 0/4-style "frozen at exactly 300.0" reading before the harness was corrected to time each check from when its seek was issued |
| F16 | **Hardware decode survives the ANGLE path, but as `d3d11va-copy`, and 2160p60 does not present. The decoder properties disagree with each other; only the control settles it** | Measured 2026-08-02, same machine and GPU as F11/F13 (Intel Graphics, driver 31.0.101.4953), so the comparison is clean. media_kit_video's Windows controller sets `vo=libmpv` and `hwdec=auto` itself (`VideoControllerConfiguration`). mpv logs `Using hardware decoding (d3d11va-copy)` on **both** codecs — copy-back, where F11 and F13 got plain `d3d11va` under `vo=gpu`. On AV1 the properties contradict themselves: `hwdec-current` reads `d3d11va-copy` while `video-codec` and `current-tracks/video/decoder-desc` both read `libdav1d`, a software decoder. **The `hwdec=no` control is what settles it**: same track, same build, **166.2 s of CPU instead of 44.6 s**, and the output format changes `nv12` → `yuv420p`. VP9 the same shape, 114.6 s vs 43.7 s, and visibly degraded without it (1205 drops, 787 ms out of sync). So hardware decode is real and F11's conclusion that AV1 needs no special treatment still holds — the two codecs land within noise of each other. **What is new is presentation.** Over a 32 s uninterrupted window at 2160p60: **310–563 frames dropped by the VO** (2 runs each codec), accruing steadily at 10–17/s rather than as a startup burst, with `decoder-frame-drop-count` **0** throughout — 16–29% of frames never reach the screen. At **1920×1080@60, same codecs, same everything: 0 drops** (itag 399 and 303). This is the ANGLE presentation path failing to sustain 4K60 on an iGPU, not a property of media_kit playback. The Q1 seek runs show the same rate between seeks; their low totals are only because mpv resets the counters on every seek. CPU figures include the Flutter engine and are **not** comparable one-to-one with F13's 6.6–17.3 s from a bare libmpv host — the 1080p control burns 34.7 s while dropping nothing, so most of the number is a fixed floor |
| F17 | **Windows orphan prevention: the sidecar watches the parent PID and self-exits.** The earlier conclusion that a bidirectional heartbeat was required was wrong; `TerminateProcess` does skip user-mode cleanup, but the sidecar can poll instead | **Amended 2026-08-04:** Windows Job Objects are the correct kernel-level solution. They successfully kill the child when the job handle closes, but our specific Dart FFI implementation closed the handle prematurely during normal operation. This was a bug in the implementation attempt — a handle lifecycle issue — not a flaw in the Job Object mechanism itself, which remains the ideal long-term fix. As a fallback, the sidecar is passed the parent PID via `FLUTTER_PARENT_PID` and polls it every 3s via `process.kill(pid, 0)`. This leaves an orphan window of up to 3 s during which a killed parent's sidecar still holds cookies and a live session. The `rpc_client_test.dart` orphan test was modified with a 3.5s tolerance to accommodate the polling interval, and `runInShell: false` was used to ensure the tested Dart process is genuinely killed instead of just its shell wrapper. **Re-measured 2026-08-06, and the picture is better than recorded here.** That orphan test had been carrying `skip: Platform.isWindows` with the reason "Failing on Windows" — on Windows-only software, meaning it had never once run, and every report claiming it passed was reporting a skip. It was un-skipped and it passes, 5/5. Mutation testing then established that **two independent mechanisms** each close the orphan on their own, measured by disabling one and leaving the other: with the PID watch disabled the sidecar still exits, and with every pipe handler disabled (and the event loop pinned open so it cannot simply drain) the 3 s PID poll still gets it. So the up-to-3 s orphan window above is the **worst case, not the normal one** — it applies only if the stdin pipe path fails, and in this configuration it does not. That last point contradicts the F16-era claim that `TerminateProcess` leaves stdin EOF unpropagated: with only `stdin.on('end')` and `rl.on('close')` alive, the sidecar still exits. The likely reconciliation is a shell wrapper holding the pipe's write end open in the original repro — `kill_test2.dart` still spawns with `runInShell: true` while the real test uses `false` — but that was **not** tested, so treat the divergence as unexplained rather than resolved. The test's fixed 3.5 s sleep is now a poll with a 12 s deadline: fast when the pipe wins, patient when the watch does, and no longer ~500 ms from going red on a loaded machine. The assertion is unchanged. |
| F18 | **The resume delay is not a seek re-sync, and it is not the audio track running late. Pause/resume and seeking are two different mechanisms, and the long-pause penalty is intermittent** | Measured 2026-08-07 through `app/lib/ui/audio_delay_probe.dart` against the release build, real account, itag 315 (VP9 2160p60) + opus, on the machine of F11/F13/F16. Every figure is read from mpv via `observeProperty`, which fetches on mpv's event thread — no `getProperty` polling, per hard invariant 9. **Milliseconds from `play()`/`seek()` until `time-pos` passes the resume point, n=10 each:** resume after a **2 s** pause — min 59, med 170, max 232; after **30 s** — min 113, med 284, max 485; after **5 min** — min 290, med 596, max 1573; **seek +60 s** — min 796, med 2600, max 4609; **seek −60 s** — min 359, med 1758, max 4965. **The 5-minute arm is bimodal**, which a median hides: five samples at 290–427 ms, indistinguishable from the 30 s arm, and five at 765–1573 ms. Two further samples from an earlier run were both slow (1472, 1895), making 7 of 12. So this is a **~1 s penalty that either fires or does not**, seen only after long pauses and never once at 2 s or 30 s — not a delay that grows smoothly with idle time. **Audio never lags video.** A detector watching for `audio-pts` frozen while `time-pos` advances — which is what the reported symptom would look like — fired **0 times in 52 samples**; wherever both clocks are measurable they cross the resume point within 1 ms. What a user experiences as late audio is the whole player taking up to 1.5 s to start. **Seeks and resumes have different fingerprints.** Seeks are ~95% `core-idle` (med 2458 ms of 2600) — mpv waiting on data after repositioning. Long-pause resumes never touch `core-idle` or `paused-for-cache` at all, and the demuxer cache is **9–21 s full** at the moment of resume. So the resume penalty is not data starvation, and `cache-secs` / `demuxer-readahead-secs` would raise a buffer that is already full and unused. **Idle connections do die, but off the critical path.** At `--msg-level=all=v`, every long-pause resume with a full log window shows `[ffmpeg] https: Will reconnect at <offset> in 0 second(s), error=I/O error` — 6 of 8 samples, the other two truncated. It always arrives **after** playback has already resumed (+300 to +900 ms past the moment `time-pos` moved), because mpv restarts out of the cache it still holds and ffmpeg only finds the dead socket when the demuxer next reaches for bytes. Every observed reconnect offset (49.9, 71.5, 72.2, 87.3, 88.5 MB) tracks the ~20 Mbps **video** stream; **no reconnect was ever observed on the audio URL** in 8 long-pause resumes. So `multiple_requests=1` also targets something that is not the bottleneck. **What co-occurs with the slow resumes** is an `[ao/wasapi] OnPropertyValueChanged` on the output device, present in every sample — but it too lands at or after the resume moment (+2 to +415 ms past it), so it is a correlate and not a demonstrated cause. **The cause is not isolated.** **Method limits, stated rather than left as gaps:** `demuxer-cache-state` describes **one** demuxer and a two-URL setup has two — mpv exposes nothing for the external audio track, so the log is the only per-track evidence and "video has frames buffered while audio has none" is not directly measurable. `audioResumeMs` is unreliable wherever `audio-pts` sat >0.05 s ahead of `time-pos` when the pause began, since the detector then trips on a pre-pause value (shows as a large negative); it affected 2 of 10 five-minute samples and every backward seek, and those rows are excluded rather than quietly kept. **Lever availability, scanned rather than assumed** (hard invariant 8, and `strings` is not on this machine — its absence returns 0 for everything, which reads exactly like a missing option, so the scan carries controls): in the shipped `libmpv-2.dll`, `audio-wait-open`, `cache-secs`, `demuxer-readahead-secs`, `multiple_requests`, `reconnect`, `reconnect_delay_max` and `audio-stream-silence` are all **present**, while `request_size` is **absent** — reproducing F12/F15 on this same artefact, which is what says the scanner works. **No playback option was changed.** Three of the four candidate levers are ruled out by the evidence above rather than by trial, and setting the fourth on a correlation would be the same mistake in a different coat. **Amended 2026-08-11, and this supersedes an amendment of 2026-08-10 that was confounded.** Wiring `player.stream.error` in — mpv reports socket failures there, distinct from its log — identified the mechanism, and extending the pause ladder corrected the magnitudes. **The cause is an idle-killed connection to the *video* stream.** On resume, `tcp: ffurl_read returned 0xffffd8ba` (`WSAECONNRESET`) arrives close to playback starting: of the **15** samples taken after `player.stream.error` was instrumented, **13** show the error and **10 of those 13** resume within ~300 ms of it. (An earlier count of "15 of 16" was wrong — four of the samples it included predate the instrumentation and could not have shown an error at all.) The delay is the dead socket being discovered, or the reconnect and refill behind it — not buffering: `paused-for-cache` is **0 in all 75 samples** and the demuxer cache is 9–15 s full at every resume. **Audio never dies.** Reconnect offsets (34.0, 46.8, 49.6, 71.8, 88.5, 97.3 MB) all track the ~20 Mbps video stream and rise with position; **no audio-URL reconnect was ever observed**, at 5, 15 or 30 minutes. A fix would need to cover video only. **Corrected magnitudes, machine held awake, default options** — the 2026-08-10 figures of 2790 and 5756 ms came from the one run where the machine was left free to idle, which is a 2–4× effect on its own and must not be compared against: **2 s** med 170 (n=10); **30 s** med 284 (n=10); **5 min** med 596, range 290–1573 (n=10); **15 min** med 768, range 541–1529 (n=5); **30 min** 974 and 2298 (n=2). **It plateaus rather than growing** — doubling the idle from 15 to 30 minutes stays in the same band. Left free to idle, the same 15-minute pause gives 2790 and 5756 (n=2), so **the machine's own power state during the pause matters more than the length of the pause**. **Every candidate lever is ruled out, three of them by experiment rather than by argument.** `reconnect` is **already enabled by default** — setting `reconnect=0` made the `Will reconnect` line vanish, and with reconnection disabled entirely a resume still took 1120 ms, so the wait is upstream of it. `reconnect_delay_max` has no backoff to shorten: the log already reads *"in 0 second(s)"*. `reconnect_streamed` applies to non-seekable inputs and these are seekable with range support (F11). `rw_timeout=300000`, tested **alone**, n=5, identical conditions: median **2063 ms against the baseline's 768** — worse, and it never bounded the read it was aimed at (first error still at 690–2434 ms, never near the 300 ms cap), so it does not govern this wait. `cache-secs` / `demuxer-readahead-secs` raise a buffer that is already full and never drained. **No option was applied to the app.** **Honest edges.** The coupling is 10/13, not universal — one baseline sample resumed slowly (1262 ms) with no socket error and no reconnect at all, so the dead connection is the usual cause and not the only one. At 30 minutes the coupling loosens further: one sample errored 1467 ms *after* a 974 ms resume, another errored at 82 ms and still took 2298 ms, so the delay is sometimes detection and sometimes reconnect-and-refill. n=2 at 30 minutes and n=5 at 15, on one machine, one video, one codec pair. **So the state of it: 0.5–1.5 s occasionally with the machine awake, 1–2.3 s at half an hour, 2.8–5.8 s when the machine is left to idle — cause identified, no available lever fixes it, documented and left alone.** That is a limitation to be aware of, not polish |
| F19 | **A mode change does not touch the video output. A quality switch does — it rebuilds the texture and costs 0.55–12 s before the picture moves, which is a stall and is why the automatic stepper stays out of scope** | Measured 2026-08-12 through `RILL_CONTROLS_PROBE=1` against the release build, `aqz-KE-bpKQ` (22-rung ladder, 7 distinct height+fps rows), two full runs on the machine of F11/F13/F16/F18. **Modes: `VideoController.id` is unchanged across all four transitions** — theatre on, fullscreen on, fullscreen off, theatre off — in both runs (`2016289986736` and `2337064972400` throughout their runs), with playback continuing across them (position 4.5 → 12.7 s) and no second `engine.open`. Task 16's stop condition, "a mode change tears down the video texture", does **not** fire: the player lives above the `Navigator` and a mode change moves the controls, not the surface. **The baseline has to be taken after a settle, and this is the trap**: media_kit frees and recreates the texture ~1 s after an open, once the video's real size is known (`Free Texture` → `Create Texture` → `VideoOutput.Resize` to 3840×2160), so a baseline read at the first frame reports every later comparison as a rebuild — the first version of this probe did exactly that and called four unchanged ids "REBUILT". **Fullscreen restores the window exactly.** `GetWindowPlacement`'s `rcNormalPosition` read either side of a fullscreen round trip: `[10, 10, 1290, 730]` → `[0, 0, 2560, 1080]` (the whole monitor, borderless) → `[10, 10, 1290, 730]`. Read from Win32 rather than from the fake, because `flutter test` has no window and can only assert that the window was *asked*. **A quality switch, by contrast, does rebuild the texture** — every one logs `Free Texture` / `Create Texture` with a new id and a resize to the new dimensions. That is the media reopen, not the mode, and it is what §3.5 permits: no `playback.open` is issued, so the RPC session, the history entry and the report cadence carry on. **Cost, n=14 (7 rungs × 2 runs), stepping down the ladder while playing:** the `switchQuality` call returns in **306–743 ms**, but what a viewer waits for is the picture moving again — **551, 577, 672, 1130, 1925, 2833, 3072, 5074, 5243, 5285, 5702, 11676, 11874, 11954 ms; median 4073, range 0.55–12.0 s.** **The long tail does not track the rung**: 480p was 1925 ms in one run and 11676 ms in the other, and each run had two samples near 11.9 s at different rungs — so this is intermittent, 3 of 14 above 11.6 s, not "low rungs are slower". It is consistent with **F18** rather than additional to it: a switch is a reopen plus a seek back, F18 measured seeks alone at 0.8–4.6 s, and the seek dominates. **What that settles for automatic quality stepping** (out of scope in task 16, and this is the evidence for keeping it there): a stepper reacting to sustained frame drops would spend 1–12 s of visible stall per step, on a machine where F16 says the only step worth making is 2160p60 → 1080p60. Choosing once at open costs nothing and buys the same thing. One video, one machine, one sample per rung per run. **Amended 2026-08-12 — the stall is not a frozen UI, and the two were being read as one thing.** The app blocking and the video not moving are different durations, and they were measured separately after the app was reported as freezing during a switch. A persistent frame callback recording **wall-clock** gaps between frames is the instrument — no frames are produced while the UI isolate is blocked, so the largest gap across a switch *is* the freeze, and it has to be wall clock rather than the frame timestamp Flutter passes, which is the vsync the frame was scheduled for and hides exactly the delay being looked for. **On an idle machine the frame loop is not blocked at all**: worst gap **17, 18, 18, 19, 22, 23, 24 ms** across the seven switches of one run — one frame each, indistinguishable from ordinary playback. So the 1–12 s above is the picture not moving while the controls stay live, and not the app being unresponsive. **The first pass at this said otherwise and was confounded, in the same way F18's 2026-08-10 figures were.** It reported 19–650 ms (median 148), and that run was taken while a full `flutter test` suite was compiling and running on the same machine — it measured contention for the CPU, not the switch. Recorded rather than deleted because the confound is the finding: two runs of the same instrument differ by 30× on machine load alone, so any future "the app freezes" number is worthless without stating what else was running. **A second correction from the same run, and this one was a real bug**: `time-pos` reaches the seek target as soon as mpv *accepts* the seek, not when it decodes there — one switch reported the target at **448 ms** and did not move past it until **5343 ms**. Anything keyed on "position is at or past where we were" therefore fires in the middle of the stall; the black cover over the switch waits for strictly *past* it, which is the predicate this finding's own resume figures were measured with. **Re-measured 2026-09-17, because `bitsdojo_window` now owns the frame too** (`BDW_CUSTOM_FRAME`, alongside `Win32WindowChrome`'s own borderless fullscreen, so two things touch the window). Same probe (`RILL_CONTROLS_PROBE=1`, `aqz-KE-bpKQ`), a profile build, one run, now also reading `GWL_STYLE` — a restored rectangle with a changed style would be a native title bar coming back, which the bounds alone cannot see. **The round trip still restores exactly:** `rcNormalPosition` `[640, 160, 1920, 880]` → `[0, 0, 2560, 1080]` → `[640, 160, 1920, 880]`, and the style `0x16cf0000` → `0x96000000` → `0x16cf0000`. `setFullscreen` saves the style it finds rather than assuming one, which is why bitsdojo's frame comes back intact. `VideoController.id` was unchanged across all four transitions, with playback continuing (5.1 → 13.2 s). Quality switches, 7 samples: 353–11 627 ms until the picture moved, worst frame gap 18–29 ms — inside the range above, and the UI isolate still never blocks. **One thing this run surfaced that the measurement did not cause:** the process ended with `0xC0000602` (fail-fast) after the probe's `exit(0)`, and the Application log holds four earlier `0xc0000602` crashes of the release build in `coremessaging.dll` (2026-09-09 and 09-10, before bitsdojo). Not investigated here; `docs/todo.md` tracks it |
| F20 | **Failing launches were the rollout of the PO token requirement.** The A/B flag was `fexp=51946838` | Amended 2026-08-18: F20 is resolved and was never a bug. The 26.7% failure rate was the rollout share of `fexp=51946838`, which mandated GVS PO tokens for `ANDROID_VR`. The rollout is now at 100%. The re-minting workaround only worked because it randomly drew unflagged buckets, which no longer exist. Re-minting is now retired (escape rate is 0%). Amended 2026-12-24: the same signature is back, on `VISIONOS` and under `52227522` (F71). | Measured 2026-08-13 through `RILL_LAUNCH_PROBE=1`, **20 consecutive launches of the release build**, one process each, `aqz-KE-bpKQ`. **Rate: 5/20 = 25%** (the 2/6 that prompted this is consistent with it; F11's ~2/20 is not, and see below). Every failure is identical: tier 1 resolves normally (22 variants, itag 315), mpv logs `ffmpeg: https: HTTP error 403 Forbidden` → `stream: Failed to open …` → `finished playback, loading failed (reason 4)`, and the app waits **21.7–21.9 s** before saying anything — that is `MediaKitEngine.open`'s 20 s audio-attach guard (§4) plus ~1.8 s of resolution, not a hang. Successful launches settle in 2.0–2.9 s (median 2.3), so the two populations do not overlap at all. **The URL is not dead, and mpv did not fail to open it — it opened it and was told no.** The same URL answers `Range: bytes=0-1` with **206** from the app's own probe, from `curl`, and from Bun's `fetch`. Isolated with one variable: `curl` against the failing URL, **open-ended → 403, bounded → 206, bare GET → 403**, and **5/5 over 40 s** plus a repeat six minutes later. So the refusal is **persistent for that URL**, not a window in time. **This is F10's signature on the client F10 said was clear.** F10 recorded open-ended refusal as a property of `c=MWEB` URLs, and F11 measured `ANDROID_VR` at 28/28 `206` and treated the two 403 sightings as "a refusal window rather than an unlucky request". Both readings need amending: what is observed here is not a window, it is a *particular URL* that will never accept the only request shape ffmpeg makes. **Re-resolving does not recover — but the first reading of *why* was wrong and is corrected here.** Two `playback.open` calls return the **byte-identical URL** (5/5 in the app, 10/10 standalone), and this was initially written down as YouTube answering deterministically. It is not: `innertube/player-response.ts` holds a TTL'd `/player` cache keyed by video and client, and both calls were served from it. So what was measured is the sidecar's own cache doing exactly its job, and it says **nothing** about what YouTube would return. The observation that survives is narrower and still useful: **a naive retry cannot recover, because it never reaches YouTube.** **Measured since: a cache-bypassing re-resolve does not recover either.** With `SIDECAR_PLAYER_RESPONSE_TTL_MS=0` the retry genuinely reaches YouTube and comes back with a **different** URL — 8/8 — and **0/8 of them play**; every rung of the new mint is refused exactly like the old one (48/48 `403`). So the bucket is sticky to something that survives a fresh `/player`, and a retry *within the same session* can never escape it. What is left untested is whether a **new session** — a new visitor id — lands outside the bucket. That is now the only candidate recovery, and it is a much bigger hammer than a retry: F14's whole point is that the visitor id is minted once per session and reused. The user-visible shape is therefore 22 s of nothing, then "This video would not open" over a *Try again* that re-resolves the same dead URL and fails the same way 22 s later. **The discriminator is a YouTube experiment flag, and it separates the two populations perfectly.** Diffing every query parameter of the failing URLs against the healthy ones — 12 failures and 13 successes across two independent 20-launch runs — finds exactly one that separates them: **`fexp=51946838`, present in 12/12 failures and 0/13 successes.** Its neighbour `51946837` appears only on successes (2/13) and `52089683` on everything, so this is one arm of a live A/B bucket rather than noise. Everything else is either constant across both populations (`c`, `itag`, `rqh`, `sparams`, `svpuc`, `vprv`, `mime`, `clen`, `ip`, host, `mvi`, …) or unique per request by construction (`ei`, `id`, `sig`, `lsig`, `spc`, `bui`, `expire`, `met`) — **and the latter must not be read as discriminating**, which the first pass of this analysis did: a set-disjointness test flags every unique-per-request parameter, so only low-cardinality ones can carry signal. `pcm2cms`, which looked promising on a sample of one, appears in both populations. So the cause is **in the mint, decided server-side, before the app sees anything**: URLs stamped with this experiment refuse ffmpeg's request shape for their whole lifetime. That also explains the shape of everything above — the rate is the bucket size, the refusal is persistent because the URL was minted that way, and it covers the entire response rather than one format. **The whole mint is poisoned, not one URL.** On a failing launch every distinct rung is refused — 2160p, 1440p, 1080p, 720p, 480p and 360p all answer the open-ended range with `403` — and so does the **audio** URL from the same resolution (`403` open-ended, `206` bounded). This kills the obvious cheap fix before it was built: **declining down `variants[]` has nowhere healthy to go.** It also corrects the reading that "audio is never the one that 403s": mpv only ever *reports* the video URL because that is the one it opens first, and it never reaches the audio track at all. **The bucket is assigned per *session*, and that is measured rather than inferred.** Twelve launches, each resolving twelve times through the one session the app mints at startup — the same video six times with the `/player` cache disabled, plus six *different* videos, because a flag constant across repeats of one video but varying across different ones would be per-video and the first arm alone would misread that as a session property. **The flag was constant across all twelve resolutions in 12/12 launches — 144 resolutions, zero variation within a launch — and varied between launches, 5/12 flagged.** So a session lands in the bucket when it is created and carries it for its whole life; it is not per request and not per video. That single fact explains every other observation at once: why all rungs of a mint are poisoned, why a cache-bypassed re-resolve still fails (same session), and why the rate is what it is — **33% is the share of *sessions* in the bucket, not the share of requests**. It also means the reproduction gap was a design flaw in the standalone probe rather than a mystery: a script that mints a fresh session per run and resolves once samples the bucket once per run and then throws the session away, which is a different experiment from the app's one-session-many-resolutions.

**The reproduction gap is closed, and the difference was the binary.** Every probe that failed to reproduce ran `bun run src/…`; the app runs the **compiled `dist/sidecar.exe`**. Driving that binary over its own NDJSON RPC — one process per session, exactly as the app does, importing none of the sidecar's modules — flags **6/20 sessions**, against 5/12 in-app and 0/32 for every in-process script. So the bucketing keys on something that differs between a compiled Bun binary and `bun run` — TLS fingerprint and header ordering are the obvious candidates and neither is confirmed — and *not* on the session's client type, its lifetime, the video, the request, the machine or the IP, all of which were held constant across the two populations. The practical consequence is larger than the curiosity: the bucket can now be sampled from a script in seconds per session, so anything that needs many flagged sessions no longer needs to launch Flutter.

**What is not explained: which property of the binary the bucketing keys on.** The obvious reading of the gap — that a short-lived session never gets sampled into the bucket while a long-lived one carries it — was tested directly and is **dead**: one standalone session resolving 20 times across 8 videos over 230 s was flagged **0/20**. With the earlier fresh-session runs that is **0/32** standalone against 5/12 in-app, using the same code, the same `clientType: 'MWEB'`, the same machine and the same IP. So the bucket is decided at session creation, and something about how the app's session is minted differs from a bare `createSession` in a script in a way not yet named. The app remains the only instrument that can sample this. The correlation and the per-session scope stand on 45 launches; what *assigns* the bucket does not.

**What is not explained, and the honest edge of this finding: it does not reproduce outside the app.** Resolving the same video standalone through the same code — 20 fresh URLs, **95 open-ended requests** across single-resolve, double-resolve and repeat-request designs — produced **zero** refusals. Five hypotheses were tested and are dead: the second `/player` that `video.info` issues for the same video does **not** poison the first one's URLs (0/10); the open-ended form is **not** single-use (4 consecutive per URL, 20/20 `206`); `pcm2cms=yes`, absent from 4 of the 5 failing URLs and present on healthy ones, is **not** the discriminator — failure #4 carried it, and a larger sample puts it in both populations; the session's `clientType` is **not** it either (`MWEB`, the app's own, 0/12); and falling back to another variant cannot help, because every rung of a poisoned mint is refused. Everything else in the query string differs per request by construction (`ei`, `id`, `sig`, `spc`, `expire`, `mt`, `bui`, `cps`, `initcwndbps`). Same edge host (`rr7---sn-fpoq-hm2z`) on both populations. **Re-minting the session is an independent draw, which is the middle of the three possible answers and the one that decides the fix.** Driving the compiled sidecar 90 times — one process, one session, one resolve each — flags **24/90 = 26.7%**, and immediately replacing each flagged session clears it **18/24 = 75%** of the time. An independent draw at that base rate predicts 73.3%, so within this sample the replacement carries **no memory of the session it replaced**: the assignment is not sticky to the client, the machine or the IP, all of which were constant across all 90 mints. That rules out both of the other outcomes — it does not escape reliably (so a single re-mint is not a cure) and it does not never escape (so the fix is not a loop). **What it implies for a detect-and-re-mint fix, arithmetic rather than opinion**: with a cap of 1 re-mint the residual failure rate is 0.267² = **7.1%**, with 2 it is **1.9%**, with 3 it is **0.5%** — against 26.7% today. The flag is in the URL the sidecar already holds, so detection costs nothing; each re-mint costs one session creation (~170 ms, F14) plus one `/player`. **Built and measured end to end, 2026-08-13.** 30 launches of the release build, paced 10 s apart, `LOGIN_REQUIRED` in **0/30** so the run is not throttled: **failures 1/30 = 3.3%** against 26.7% before, predicted 1.9%. Re-mints needed: **23 launches none, 4 one, 3 two** — 7/30 = 23.3% needing at least one, against the ~27% base rate. The one failure exhausted both attempts and fell through to fast-fail, surfacing in 3.97 s. A successful open still costs nothing extra (median 2.44 s, against 2.34 s before the retry existed). n=30, so 1/30 carries a wide interval — it is consistent with 1.9% rather than a confirmation of it. **The pacing is part of the experiment, not incidental**: an unpaced 30-launch run an hour earlier tripped YouTube's anti-bot throttle (18/30 `LOGIN_REQUIRED — Sign in to confirm you're not a bot`) after ~180 anonymous resolutions in an hour, and that run measures rate limiting rather than the fix. The retry now stops on a throttle signal instead of spending re-mints against a limit that is already refusing. n=24 flagged sessions for the escape rate, one machine, one video, one afternoon; the independence is consistent with that sample rather than established, and a rate that is really a slow-moving server-side rollout would look identical over ninety mints taken in ten minutes.

**One fix was made, and it is about the symptom rather than the cause.** The 21.8 s was the guard waiting for a duration that the 403 had already ruled out, so `MediaKitEngine.open` now races the duration wait against `player.stream.error` with the timeout kept as the backstop for a stream that is merely slow. Measured over 20 launches on the fixed build: **failures settle in 1.72–1.95 s** instead of 21.7–21.9, which is *faster than a successful open* (2.1–2.5 s). The user still cannot watch the video — nothing here fixes that — but they find out in under two seconds instead of staring at a black rectangle for twenty. **The variant fallback that was the other candidate is not worth building**, and that is a measurement rather than a judgement: every rung of a poisoned mint is refused. **The next step is a decision rather than an experiment:** whether to spend a capped re-mint on the 26.7%, at the residual rates above. Rate across three runs of 20: **5, 7 and 8 of 20 — 20/60, 33%.** One machine, one video, one afternoon |

**F18 has no earlier conclusion to correct.** This investigation was opened on the
understanding that Task 04 had measured the delay on seeks and concluded it was
inherent to mpv re-syncing an external audio track. It did not. `docs/tasks/04-
player-revision-safety.md` is the player-revision race and the `yt-dlp` stderr
pipe deadlock, and the word *audio* does not appear in it; a search of `docs/`,
`docs/tasks/` and all six task reports finds no audio-delay finding anywhere. The
only a/v datum previously on record is F15's `a/v sync 0.04–8 ms` in steady
state, which F18 does not contradict — F18 is about the transition, not the
steady state. Recorded here because "the documented conclusion does not exist" is
itself worth not re-discovering.

**Amended 2026-08-10 — a second finding that was not one.** This section previously
recorded that the player does not survive the machine sleeping while paused. That
was **wrong, and the error was mine**. Two probe processes did exit mid-run on
2026-08-07 with an orderly `VideoOutput: Free Texture` / `~VideoOutput` and no
Dart stack, and neither was killed. The attribution to standby does not survive
checking:

- **No crash.** The Windows Application log has no `Application Error`, no
  Windows Error Reporting entry, nothing for `rill.exe`. Both processes exited
  cleanly.
- **No power transition.** Modern Standby entries and exits that day were at
  10:27, 11:20 and 11:32 local; the deaths were at **11:57:55** and **12:04:35**
  local — nothing within twenty minutes of either.
- **The timing argument was an artefact of a timezone mistake.** "Died 21 minutes
  in, standby is 20 minutes" compared the probe's **UTC** log timestamps against
  a **local** clock, and Rome is UTC+2 in August.
- **It does not reproduce.** A deliberate attempt — two 15-minute pauses, thirty
  minutes, `SetThreadExecutionState` explicitly *not* held — ran to completion
  and exited normally.

The wakelock mechanism cited is real: media_kit's `Video` widget releases its
wakelock when playback pauses
(`media_kit_video-1.3.1/lib/src/video/video_texture.dart:346`). It is simply not
what killed these two processes, and **no app behaviour was changed on the
strength of it**. The cause of those two exits is **unknown**; the probe now
carries the instruments to catch a third (see below).

Also learned while chasing it, and worth not re-deriving: `VideoOutput: Free
Texture` is **not** a teardown signal on its own. The reproduction run freed and
recreated its texture mid-run — `Free Texture` → `ANGLESurfaceManager: Direct3D
Feature Level: 11_0` → `Create Texture`, with `VideoController.id` changing from
`2981946491712` to `2982224235824` — and playback carried on. Only the
`~VideoOutput` destructor is the end.

**What is observable, for whatever needs it later.** media_kit exposes more than
Flutter's lifecycle: `VideoController.id` and `.rect` are `ValueNotifier`s and
`id` changes when the output is rebuilt, which is the hook a recovery would hang
on; `player.stream.error` carries mpv's failures; `player.stream.audioDevice(s)`
carries device changes. Flutter's `AppLifecycleListener` also works on Windows —
the reproduction run logged `inactive` → `resumed` twice. What does *not* exist
is a device-loss callback: there is no "your texture just died" event, only the
`id` change after the fact.

**Parked as cosmetic, 2026-08-11 — a ~1 ms stale-audio blip after a seek.**
Observed by hand on both machines: when audio and video come back after a seek,
roughly a millisecond of audio from the *pre-seek* position plays first, then
everything is normal. Rate is informal — "about 2 times out of 30", the user's
own estimate and explicitly rough. It is unrelated to everything F18 measures:
that is start *latency*, this is a stale sample already decoded. The likely
mechanism is residue in the audio output path being drained before the post-seek
samples arrive, possibly a flush racing the resume, and the two-URL design gives
it room — the external audio track is a second demuxer with its own buffers.

**Not investigated, deliberately, and the reason is measurability rather than
laziness.** `audio-pts` observations arrive at ~10–20 ms granularity, so a 1 ms
artefact will not move the property at all; the existing traces cannot confirm or
deny it. Establishing it needs audio loopback capture and waveform comparison
against the source — a new rig, not a probe flag. Against that cost: the artefact
is three orders of magnitude smaller than the 0.8–4.6 s seek latency this same
finding already records as a limitation, and the one available lever
(`audio-buffer`, present in the artefact) would trade the residue for less output
headroom, which is exactly what the slower machine cannot spare.

Worth revisiting **only** if it becomes frequent, or on the way into Phase 2 —
where a muxed DASH stream has no second demuxer, so the bridge may dissolve it
without anyone touching it.

**Measurement gap on F13 — closed 2026-08-02.** F13 was taken through the libmpv
client API against the real shipped DLL, not through `media_kit` inside a Flutter
app, because the measuring machine had no Flutter SDK, Visual Studio or CMake at
the time. The reasoning offered then — seeking is decided in ffmpeg's
stream/demuxer layer, not the video output, so `vo=gpu` here versus `vo=libmpv`
there should not change it — turned out to be right, but it is no longer what
the finding rests on: **F15** measured the same four seeks through media_kit's
Dart binding and ANGLE render path, 4/4 across five runs plus a debug run, on the
same DLL. What the ANGLE path *does* change is the decoder, not the seek: see
**F16**. Still one video (`aqz-KE-bpKQ`), one machine, one GPU.
| F21 | **The `ANDROID` client response fundamentally breaks the sidecar parser.** | Measured 2026-09-10. While spoofing `ANDROID` returns the same conceptual data, its API responses heavily use protobuf arrays or mobile-specific JSON renderers (like `compactVideoRenderer`, native carousels, or Android ad blocks). The sidecar is explicitly built around `MWEB`/Desktop JSON vocabulary (`src/parser/vocabulary.ts`); encountering these undocumented renderers causes the parser to safely skip them, resulting in empty/broken feeds. Thus, `MWEB` remains strictly superior for stable metadata scraping. |
| F22 | **YouTube issues `"STATION"` badges for 24/7 radio streams, it is not `ANDROID`-exclusive, it is a live rollout rather than a fixed per-client difference, and its `badgeStyle` says `LIVE` too.** | Measured 2026-09-10 on DECO*27's channel. First measured on the `ANDROID` client only, against `MWEB`, with `MWEB` returning `"LIVE"` — reasoned from that pair alone that `WEB`/`MWEB` were unaffected and the regex needed no change. Same day, same channel: a user on the plain `youtube.com` web client (not `ANDROID`, not a spoofed client) saw `"LIVE"` that morning and `"STATION"` later the same session, with nothing on their end changing in between — YouTube flipped it under them. So this is not "some clients say STATION, some say LIVE"; it is a label YouTube can move to any client, mid-session, without warning. That rules out any fix that keys on which client is asking (there is no stable answer), which is why the fix introduces a distinct `STATION_LABEL` regex in `src/parser/text.ts` instead — a label match holds regardless of who serves it or when it changes. **That first fix shipped wrong anyway, for a second reason** — confirmed live 2026-09-11 against a real search result for `h4hy2Gn-FVE`: the badge's `text` is `"STATION"` but its `badgeStyle` is `THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE`, the same style an ordinary live badge carries. `scanBadges`'s generic style-based LIVE check ran first, classified the badge as live, and returned before the label was ever read — so `isStation` stayed `false` in production while a synthetic test built on the untested assumption "no LIVE-ish style accompanies it" kept passing. Fixed by checking `STATION_LABEL` before the style-based LIVE match. F21's `ANDROID` parser findings are unrelated and still stand. |
| F24 | **A mix is a sliding window with no continuation, its panel is not a renderer, and `isInfinite` lies.** `protocol.md` §3.3's specified `mix.start` shape was wrong in three independent ways | Measured live 2026-09-12, `WEB`, anonymous and authenticated. **Shape.** `/next {playlistId[, videoId]}` returns the panel as a **bare object** at `contents.twoColumnWatchNextResults.playlist.playlist` — no wrapping renderer key, so `isRendererKey`'s `Renderer`/`ViewModel`/`Model` suffix test cannot see it and the walker descends through it as ordinary JSON, interleaving its rows with the related rail's (45 items for a page whose panel holds 25). `playlistPanelRenderer` occurs **zero times**, for a mix *and* for an ordinary `PL…` playlist. **No continuation exists**: zero occurrences of `"continuation"` anywhere in the response. **`index`/`playlistIndex` are ignored** — the server resolves position from `videoId` and corrects the caller (seed at `index: 24` → `currentIndex: 0`). **Window.** At most 25 items of history and *exactly* 24 of lookahead around the anchor: index 0 → 25 items, 10 → 35, 23 → 48, 24 → 49, capping at 50 from index 25 on. So extension is re-anchoring, and a client that accumulates (anchor on its last item, append the tail) grows +24 per fetch with **zero duplicates** — verified to 217 items over 8 hops on two different radios. **Every mix is finite and `isInfinite` is `true` on all of them**, including curated `RDCLAK…` lists that exhaust at ~51 items (lookahead tapering 24 → 2 → 0); an auto radio exhausted at ~169. Two distinguishable endings: an empty tail, and an anchor the server no longer places in the sequence (`indexOf === -1`, a re-seeded window) — which is why `mix.extend` answers `{items[], exhausted}` rather than a bare list. **Sub-types do not diverge**: `RD`, `RDMM`, `RDAMVM`, `RDEM`, `RDCLAK` share panel location, lookahead, extension and termination; `RDAMVM<id>` was byte-identical to `RD<id>`. (`RDWS…`/`RDP…`/`RDKOO…` seen in the feed are **not** sub-types — they are `RD` + an 11-character video id beginning with capitals.) **No auth needed, heavy personalisation**: anonymous always returns a full panel, but the same ids opened anonymously and signed-in at the same moment shared 2/25 (`RD`, `RDAMVM`), 1/25 (`RDMM`) and 7/25 (`RDEM`) — while curated `RDCLAK…` was **25/25 identical**. That is the evidence behind "do not cache mix contents". **A plain watch page carries no mix**: `/next {videoId}` with no `playlistId` has no panel, and the video's own `RD<id>` appears nowhere in the body; the `RD…` ids present belong to other videos' radios in the related rail. So `mix.start` is not redundant for the watch-page entry path. |
| F25 | **`playback.report` was reporting every mix watch as a standalone watch**, because `list=` rides on the `/player` request rather than on the ping | Measured 2026-09-12. A `WEB` `/player` asked with a `playlistId` returns `videostatsWatchtimeUrl` carrying `list=<playlistId>`; the same call without one carries no `list` parameter at all (watchtime params `cl,docid,ei,fexp,ns,plid,el,len,of,subscribed,uga,vm` versus the same plus `list`). `playback/report.ts` called `getPlayerResponse(browse, videoId, 'WEB')` with no playlist, so the context was never requested and could not be added at ping time. Fixed by carrying the playlist id on the playback session (`playback.report` takes a `sessionId` and nothing else, so the session is the only thing that still knows by report time) and into the `/player` request. **The `/player` cache key `client:videoId` was already wrong** for the same reason and independently of mixes: it served one entry for two responses that genuinely differ, so whichever caller landed first decided what the other got. The key now includes the playlist id, with a call carrying none keeping exactly the old key — verified by test that sequential and concurrent no-playlist callers still share one fetch, and that an explicit `null` keys identically to an absent one (mutation-checked: keying `null` distinctly costs every ordinary watch a second `/player` round trip). The resolution ladder deliberately still asks without a playlist id — a mix changes nothing about which streams exist. |
| F26 | **Signed in, a mix tile's advertised video is not reliably the first item unless the tile's own click-target `params` is sent** — decided 2026-09-14 to always open on it | Measured 2026-09-14. Every mix tile carries the song it advertises in three agreeing places — the thumbnail's video id, the tile's click target `watchEndpoint.videoId`, and (for `RD<11>` auto radios only) the playlist id's suffix; `RDMM…`/`RDGMEM…` have no suffix, so the click target is the source. First item is the advertised video: `{playlistId}` alone 1/3; `{playlistId, videoId}` 86/90, with the misses clustered in one session (a Hoshimachi Suisei mix opened on a Daft Punk track absent from its window); `{playlistId, videoId, params}` 114/114 including replay on a fresh session; signed out, bare `videoId` 9/9 — so personalisation is what overrides the seed. `params` was the same constant (`OALAAQE%3D`) on every tile sampled. **Decision and why:** a tile titled and thumbnailed after one song must open on that song — not confusing a user who clicked expecting it, and consistent across opens — so `MixItem` carries `seedVideoId`/`startParams` from the tile, `mix.start` sends both, and the sidecar enforces seed-first on top (move to front if present; prepend from the same response's watch page if that page is the seed; else retry once). `protocol.md` §3.3 has the rule. |
| F27 | **The `0xC0000602` fail-fast in `coremessaging.dll` is an order-of-teardown bug in `flutter_inappwebview_windows_plugin`.** | Read 2026-09-17 with WinDbg from one minidump (release build, pid 15384, the 2026-09-09 17:41 crash, process 25 s old). The faulting stack runs `ucrtbase!execute_onexit_table` inside `flutter_inappwebview_windows_plugin` → a `Compositor` `Release` → `dcomp!Compositor::Destroy` → `coremessaging!…EnumerateItems` → `Cn::FailFast::IndexOutOfRange`. So it is a static destructor at DLL unload, after the app has shut down. The static is `InAppWebViewManager::compositor_` (`inline static`, 0.6.0 `in_app_webview_manager.h`), created when the plugin registers — **every launch, whether or not a webview is ever opened**. **It was thought intermittent, and was not** (measured 2026-10-01, n = 20 each, release build, window closed with `WM_CLOSE` about 10 s after it appeared, exit code read from the launcher's last log line): before the fix **20 of 20** closes ended `CRASHED with code 0xC0000602`; the Application log's four events (2026-09-09 04:01, 04:17, 17:41; 2026-09-10 18:40) were simply the ones noticed. Only the 17:41 crash was ever read; the other three were presumed the same, and this machine has no `cdb.exe`, so no second stack was read 2026-10-01 either — the identical 20 of 20 code is the evidence, not a stack. **Fixed 2026-10-01:** `flutter_inappwebview_windows` is vendored at 0.6.0 in `third_party/` with one line, `compositor_ = nullptr;` in `~InAppWebViewManager()` (marked `rill patch (F27)`), which releases it at plugin teardown while the engine can still serve the release. After it, **20 of 20** closes exited `0x00000000` and wrote no dump. The other statics in that manager (`graphics_context_`, `rohelper_`, `dispatcher_queue_controller_`) were left alone and are evidently harmless. **Why not upgrade:** 0.7.0-beta.3 keeps the static and works around the same crash with a leaked `AddRef` (its comment: "fix for KernelBase.dll RaiseFailFastException when app is closing"), and `flutter_inappwebview` 6.1.5 pins `^0.6.0`, so taking it needs a `dependency_overrides` entry that also moves `flutter_inappwebview_platform_interface` from 1.3.0+1 to the pre-release 1.4.0-beta.3. **Not taken:** `TerminateProcess` after engine shutdown, which skips every DLL's cleanup. An upstream issue is drafted in `third_party/flutter_inappwebview_windows.upstream-issue.md`; drop the vendored copy once a stable release fixes the teardown. **Cost before the fix:** a logged crash event on every close; nothing the app writes was lost, since everything had already run. |
| F28 | **The 2026-09-17 engine abort (`0xC0000409` in `flutter_windows.dll`) is a race in `media_kit_video` 1.3.1's texture resize**, not the engine's | Read 2026-09-17 from the full dump of that crash (pid `0x133F4`, release build; the user was moving the pointer over home-page tiles, a live one among them). Stack: `flutter::TextureLayer::Paint` → `FlutterWindowsTextureRegistrar::PopulateTexture` → `media_kit_video_plugin` → `std::_Xout_of_range` → `__C_specific_handler_noexcept` → `terminate` → the engine's own `abort` (`FAST_FAIL_FATAL_APP_EXIT`). The source (`windows/video_output.cc`, `VideoOutput::Resize`): the new texture is registered and its id assigned to the member `texture_id_` *outside* `textures_mutex_`, and only then inserted into `textures_`; the raster thread's populate callback — still serving the *old* texture in the frame being painted — reads the member, not its own id, and calls `textures_.at(texture_id_)`. A paint that lands between the two steps throws, and a C++ exception cannot cross the engine's `noexcept` boundary. `Resize` runs whenever the decoded size changes, which an adaptive live stream does on its own — consistent with the hover over a live tile, not proven by it. **Evidence, three independent routes, 2026-09-17.** (1) The two unsymbolised plugin frames, disassembled in a build of the same unmodified source: `+0xb2fe` returns into a function that locks the mutex, tests `texture_id_`, calls `surface_manager_->Read()`, FNV-hashes `texture_id_` into an `unordered_map` and, on a miss, throws `"invalid unordered_map<K, T> key"` — the H/W callback, instruction for instruction; `+0xd887` returns from the `std::function` thunk that calls it. (2) A Gemini 3.1 Pro agent given only the unmodified source, this stack and a two-line description of the app — nothing about when it happened — named the same line (`video_output.cc:317`) and the same interleaving. A second agent given the source alone did not find it (it reported four other problems; `todo.md` item 35). (3) **Reproduced deterministically**: with the window widened by two injected sleeps (20 ms at the top of the H/W callback, 50 ms between `RegisterTexture` and the insert) and resizes driven by `RILL_CONTROLS_PROBE`'s quality switches, upstream 1.3.1 aborted `0xC0000409` on the first switch in **3 of 3** runs, every dump showing this stack; the patched plugin with the *same* sleeps finished all 7 switches in **3 of 3**, each switch getting a new texture and resuming playback. **Fixed** by vendoring 1.3.1 into `third_party/media_kit_video` (a path `dependency_overrides` entry): the callback looks up with `find` and returns `nullptr` on a miss, and `Resize` publishes `texture_id_` only after the insert, under the lock — so an in-flight paint of the old texture skips a frame instead of aborting. 2.0.1 (the latest, 2025-12-02) still has the race, and no upstream issue names it. The old texture's own descriptor is deliberately *not* returned: `SetSize` has already destroyed the surface its handle names. |
| F29 | **Comments are view-based and live in the entity store, not the renderer tree.** Every other parser walks a nested DOM; comments decouple the tree from the data. The response tree holds only `commentThreadRenderer` → `commentViewModel.commentViewModel` containing string keys (like `commentKey` and `sharedKey`). The actual data (author, text, likes, reply count) ships in a separate dictionary: `frameworkUpdates.entityBatchUpdate.mutations[]`. The parser has to resolve these keys to extract a comment. `commentEntityPayload` holds the unique facts per comment, while `commentSharedEntityPayload` deduplicates static localisation strings across all comments (like "View all replies"). Mutations arrive in the same response as the threads that reference them, so they do not need to be accumulated across pages. An unresolvable key means the data is missing and the comment must be skipped silently. | Measured 2026-09-17 against a live `/next` continuation for comments. Renumbered from F27 on 2026-09-18: it collided with the coremessaging finding above. |
| F30 | **A reply list is a tree that the UI shows flat, its load-more control is a button, and the count it advertises is not the list.** Level-1 replies are the response's top-level items; a reply-to-a-reply (`replyLevel` 2) is nested in its parent's `replies.commentRepliesRenderer.subThreads`; and the "Show more replies" token is `button.buttonRenderer.command.continuationCommand.token`, not the `continuationEndpoint` shape a page of threads uses. The parser read neither, so nested replies vanished and a 962-reply thread listed 5 with no way to continue. `Comment.replyCount` is a display string that lags removals, and the signed-in and anonymous views of one comment can disagree. | Measured 2026-09-18 on live threads. Advertised 2 / listed 1, with 2 raw `commentThreadRenderer`s (one nested); 962 → 5, 106 → 4, 248 → 7, each with 2–4 button-shaped tokens; after the fix a 106-reply thread pages to 104 unique replies in 10 pages. A comment whose only reply had been removed by someone else advertised 1 signed in (its replies token returned zero renderers) and 0 anonymously, at the same moment. `protocol.md` §3.3. |
| F31 | **Comment writes need only the authenticated `WEB` session; their tokens are deterministic; a success is not proof of visibility.** `comment/create_comment`, `comment/create_comment_reply` and `comment/perform_comment_action` (delete) all landed with no attestation field sent. Their opaque params are the video id (and the parent comment id) in a protobuf — byte-identical across sessions, not session-minted — so an earlier reading of one 404 as "the token expired" was wrong: the parent comment was gone. The create response also carries a separate `runAttestationCommand` this process cannot honour; whether skipping it affects spam filtering is unestablished. | Measured 2026-09-18 with live writes on a test account: `STATUS_SUCCEEDED` for post, reply and delete; the comment-box token identical across three sessions; a posted comment visible to an anonymous session. `protocol.md` §3.4. |
| F32 | **A link to a comment (`&lc=`) is the comments token plus one protobuf field.** The `comment-item-section` token on a linked watch URL differs from the plain page's only by `#16 = "<commentId>"` inside the same nested message; a token built that way from the plain one puts the target first, exactly once, and marks it `linkedCommentText: "Highlighted comment"` (server-supplied and localised). A link to a *reply* returns the parent thread first, with the reply in `replies.commentRepliesRenderer.teaserContents` — a shape the parser does not read. | Measured 2026-09-18, anonymous, against a live linked URL: plain and linked tokens decoded and diffed, then the constructed token replayed through `/next`. Not built — `todo.md` item 40. |
| F33 | **A comment's like state and the creator's heart are on their own entity, and the comment's `toolbar` only looks as if it carried them.** `engagementToolbarStateEntityPayload` — `{likeState, heartState}`, keyed by the view model's `toolbarStateKey` — is the only place either lives. `commentEntityPayload.toolbar` holds `heartActiveTooltip` (`"❤ by @creator"`) on **every** comment: it is the tooltip for the hearted *state*, not a sign of one. `likeState` is the viewer's (an anonymous session reads `INDIFFERENT` on all); `heartState` is public and identical in both views. The toolbar ships the count twice — `likeCountLiked` (with the viewer's like in it) and `likeCountNotliked` — and `likeCountA11y` follows whichever the state selects, so a liked comment is displayed with the first. | Measured 2026-09-19, six videos, 120 comments, signed in and anonymous. The parser reported **120 of 120 hearted** (from the tooltip) where the state entity says **4**, and **0** liked where it says 1, 4, 0, 0, 2, 0 per video. The count: a liked comment read `likeCountLiked` 737 / `likeCountNotliked` 736, a11y "737 likes"; the anonymous view of the same comment read 738 / 737, "737 likes". Fixed. The corpus gained `comments-viewer-state.json` (4 liked, 1 hearted) — the first fixture holding either; the earlier ones held neither, which is how an all-green corpus sat on both bugs for weeks. **Incomplete as first shipped:** `heartState` also reads `..._HEARTED_EDITABLE` / `..._UNHEARTED_EDITABLE` in the creator's own view; see F35. |
| F34 | **A thread's replies were built eagerly and died with their row; they are now rows of the one virtualised list, and a thread's state is held by the section, not by a row.** `SliverList.builder` virtualised the threads, but inside one the replies were a plain `Column`, and three things followed. Every loaded reply existed while the thread was expanded, and the thread built a *new* widget per reply on each rebuild (a page arriving, the reply box opening, a delete), so the framework updated all of them each time: ~0.1-0.18 ms per loaded reply, per rebuild. Collapsing and re-expanding a thread mounted every loaded reply in one frame. And the expansion, the loaded replies, the "Show more replies" token and a half-typed reply lived in the thread row's `State`, which the list disposes when the row scrolls out of the viewport, so a thread scrolled away and back was collapsed with its replies gone. Memoising the reply rows fixed the first of the three and nothing else. `comments_section.dart` now flattens the section into one list of rows (a thread, each of its loaded replies, its footer), built lazily by one `SliverList.builder`, keyed by comment id, with a `findChildIndexCallback`. What a thread needs to outlive its row (`_ThreadState`: expansion, replies, token, reply box) and which comments are expanded past four lines are held by the section. **A re-sort or a change of video forgets all of it; a delete forgets the deleted thread's.** A reply box's controllers are disposed the frame after their thread leaves the list, and at once with the section. **What it costs:** the flat list is rebuilt on every build, O(threads + loaded replies), so a whole-section rebuild now grows a little with N (below); and every thread's loaded replies and reply draft are held for as long as the section lives, on screen or not. | Measured 2026-09-19 (before, memoised) and 2026-09-20 (rewrite), release/AOT, 1280x721, the real `CommentsSection` over a synthetic `CommentsSource` with real-sized (88 px) avatars served from loopback and comment lengths taken from a live page (`app/lib/probe_comments.dart`; `app/test/README.md`). **The runs compare like for like at N >= 100:** phase A's scrolling build p50 reads 0.84-0.88 ms at N=100/500/1000 in "before", in "after-1" (memoised) and, at 0.82-0.87, in the rewrite run, so they ran under the same load; "after-2" (memoised, a quiet machine) reads ~0.6x on that control and is left out of the comparisons below. **Top-level list**, N=20/100/500/1000 threads: scrolling at 4000 px/s build p50 0.4-0.9 ms, p99 <= 1.4 ms, unchanged by the rewrite, at most 3 of ~510-560 frames over 8.33 ms and 2 over 16.67 ms (isolated frames of 23 to 149 ms turned up in some of the runs, unexplained); a full sweep of 1000 threads at 20000 px/s leaves **1000 decoded avatars, 29.5 MB** in the image cache (its default cap is 1000 entries, so bounded, and not reduced). **The rewrite's cost:** a whole-section rebuild per frame, build p50 at N=20/100/500/1000, was 1.67/1.65/1.92/1.86 ms before and 1.60/1.60/1.79/1.87 memoised, and is **1.63/1.66/2.26/2.63** now: flat in N up to 100, then +0.4 ms at 500 and +0.8 ms at 1000 threads, from rebuilding the flat list and its key index. A sixth of a frame at the worst, and the price of the rest. **A thread's replies**, M=20/100/500/1000 loaded (before -> memoised -> rewrite): *rebuild of the expanded thread while on screen*, build p50, 2.57/10.28/79.77/183.41 -> 0.50/0.69/1.13/1.81 -> 1.49/0.89/1.88/1.29 ms (memoising took it from ~0.18 ms per loaded reply to ~0.001; the rewrite's is flat in M, at 0.9-1.9 ms, and slower than the memoised `Column` at small M, which skipped the rows and this rebuilds the ~8 on screen, a reading of the numbers and not separately measured); *collapse, then expand again*, worst frame, 8.42/48.53/345.12/663.25 -> 9.07/53.92/328.56/623.80 -> **4.32/2.47/2.56/3.03 ms**; *all M replies arriving in one page* (the app cannot ask for that, YouTube pages 10-23 at a time), worst frame, 12.14/60.09/341.36/673.46 -> 11.76/59.51/641.75/675.07 -> 5.74/2.88/6.04/3.33 ms; *still expanded after scrolling a screen away and back*: false/false/true/true -> false/false/true/true -> **true at all four** (before, true at 500 and 1000 most likely because a thread that tall never left the viewport entirely, an inference). **A click as the app makes it** (12 replies per page, worst build frame) with N already loaded, N=0/12/60/120/240/480: before 8.3/9.9/13.5/25.9/50.3/86.4 ms; memoised 7.2/9.3/6.7/6.9/7.2 (480 not reached; 7.5 on the quiet run); **rewrite 2.7/3.1/2.8/2.7/3.7/2.7 ms, none of 24-43 frames over 16.67 ms**. Phase C was run alone, after the first rewrite run died in it on a probe bug (the list had become lazy, and the harness looked a button up before scrolling to it); that run's two points, 3.3 and 3.5 ms, agree with these within the spread between processes. **Retained:** after expanding and scrolling for 8 s through M loaded replies the image cache holds 40/120/508/1000 decoded avatars (1.2/3.5/15.0/29.5 MB) before and 40/120/140/140 (1.2/3.5/4.1/4.1 MB) now: the eager list decoded every loaded reply's avatar on expand, the lazy one decodes what it builds, and a full sweep of a thread would still reach the cache's 1000-entry cap. **Not measured:** what the retained `_ThreadState`s cost in memory (`Comment` objects, small), scroll anchoring when a thread expands (Task 27 section 7), a live page, real avatar fetch cost, and the running app, in which none of this has been seen. |
| F35 | **Viewer-state fields were checked against whatever state the captured account happened to be in, so a wrong reader passed; three were wrong, one of them the fix for another.** `PlaylistMembership.containsVideo` was `false` for every playlist of every video and `removeToken` always `null`: `containsSelectedVideos` is the string `"ALL"` or `"NONE"` and the parser tested `=== true`, so the save dialog never showed a playlist as holding a video and "remove from playlist" was unreachable from the UI. Its first live run was 2026-09-20 and it worked, with the removal endpoint YouTube supplies for Watch Later (`ACTION_REMOVE_VIDEO_BY_VIDEO_ID`, `removedVideoId`), not the entry id `protocol.md` §3.4 assumed. `Comment.creatorHearted` (F33's fix) missed `TOOLBAR_HEART_STATE_HEARTED_EDITABLE`, which is how the *creator* sees a comment they hearted (`..._UNHEARTED_EDITABLE` when they have not): it was verified on six videos, all seen as a non-creator. **Read correctly:** `VideoDetail.isSubscribed` agrees with the account's full subscription list (1,332 channels over 14 pages) on 34 of 34 single-owner videos, both states present; a collaboration video (`channelId` null, per-channel subscribe flags) is unresolved. `myRating` agrees with the page's own `likeStatus` on 35 of 35, and all three values were seen live (`like`, `dislike`, `none`). **Not viewer state:** `canWatchLater` and `canAddToQueue` are tile capabilities, `true` on every tile measured (24 of 24 signed-in home, 20 of 20 signed-in and 20 of 20 *anonymous* search, 100 of 100 Watch Later), and a feed tile does not say whether its video is already in Watch Later (`isToggled` false on the one of 111 subscription tiles that is; n=1), so that state has to come from the save dialog. | Measured 2026-09-20, signed in: first against the account's own lists as oracles, then with the account put in known states by `capture-viewer-state.ts`, which refuses to write a fixture unless the raw response proves the state, checked by paths of its own rather than the parsers under test. States set: on Big Buck Bunny, like it, subscribe to its channel (Blender) and add it to Watch Later; on a video the account owns, like and heart the account's own comment (hearting is creator-only, and the account owns 7 videos). All of it was reverted and the account reconciled against its subscription list (1,332, unchanged) and Watch Later list (3,200, no Big Buck Bunny); the own comment ends as it began, liked and hearted. Fixtures live in `sidecar/fixtures/viewer-state/`, which `capture.ts` now carries across instead of deleting; the sanitised pair is `corpus/viewer-state-*.json`, asserted in `corpus.test.ts` and, raw, in `viewer-state.test.ts`. Aside: `parseFeed` extracts no continuation from the liked-videos browse (`VLLL`), whose raw response has one (about 4,865 items over 48 pages); the app has no such page. |
| F36 | **A `Stack` hit-tests its children only inside its own bounds, so a child that hangs off a small one is partly unclickable, and a disabled control never shows it.** The tile's 3-dot button (a 48 px tap target) hung off the *title row*, which is one text line, so on a tile with a one-line title the lower half of the button hit nothing. It had never been clicked: `MediaTile.onMore` was wired to nothing (the b0b81db review), so every 3-dot button in the app was drawn disabled. Fixed by hanging the button off the whole text column, which is taller than the button and sets the same offsets: the rectangles of the tile, its title, channel and views lines, and the button itself are identical before and after in ten layouts (standard at two widths, wide, large and shorts, each with a one- and a two-line title), so nothing moved on screen. The menu is `MediaTile.menu`, built by `tileMenuFor`: Add to queue, Save to Watch Later, Save to playlist… (the save dialog Task 25 §5 said this menu opens) and Share (the share dialog) for a video; Copy link alone for a mix or a playlist, which are not videos. The first cut had Add to queue third and ended in Copy link for a video too; the entries were reordered and Share replaced it afterwards. | Measured 2026-09-20 in `flutter test`, whose Ahem font makes the title row 20 px: a tap at the button's centre (y 211) ended its hit path in the tile's background, because the row ended at y 208 and the button spans 187 to 235. `tile_menu_test.dart` taps a point inside the button and below the title in the standard and wide layouts, and fails when the button is hung off the title row again (mutation-checked, with three others). The first cut was not looked at in the running app (no screenshot tool was available); the reworked menu was seen there on 2026-09-20, by the user, who reports that it works. |
| F40 | **1280x720 is YouTube's thumbnail ceiling, the URL a surface ships varies by nearly 3x, and for a square or vertical video most of that frame is baked-in black.** `maxresdefault.jpg` is not bigger than `hq720.jpg` — they are byte-identical — and a `WEB` player response *declares* maxres as 1920 wide while the served bytes are 1278x720, so the declared width lies. Home and subscriptions tiles ship ~720; the **watch page's related rail ships 336**, which fetches as 480x360, and that rail is where queue items come from. Worse for a square or vertical video: its 4:3 `hqdefault` is the art pillarboxed with black, so only the middle 75% of the width is picture. **No available URL fixes this** — a fullscreen audio-only backdrop was upscaling a 360x360 crop ~3.3x, which is why §2.4's artwork is blurred rather than merely fetched larger | Measured 2026-09-22. `maxresdefault` and `hq720` byte-identical at 1280x720 on five videos (`dQw4w9WgXcQ`, `kJQP7kiw5Fk`, `9bZkp7q19f0`, `L-BgxLtMxh0`, `aqz-KE-bpKQ`); `x8PCNqH-Dm8` 404s both, returning a 120x90 placeholder. Widest-per-tile across the corpus: `home.json` and `subscriptions.json` mostly 720, `watch.json` 336 — and that same video's bare `hq720.jpg` fetches 1280x720. The fullscreen pillarbox measured at exactly 75% of width, which is what identifies the source as 4:3 |
| F41 | **The shipped libmpv has no audio-visualization filters, so an audio-reactive visualizer is not possible here.** `lavfi-complex` the *option* is present and accepted, which is hard invariant 8's false positive exactly — the option existing says nothing about the filters existing. Getting them would mean bumping `media_kit_libs_windows_video` off 1.0.11, which reintroduces the F13 seek freeze, so this is closed rather than deferred. **Any visualizer built here is time-driven and must not be presented as reacting to sound** | String-table scan of the shipped `libmpv-2.dll`, 2026-09-22: `showcqt`, `showspectrum`, `showspectrumpic`, `showwaves`, `showwavespic`, `showfreqs`, `avectorscope`, `showvolume`, `ahistogram`, `aphasemeter`, `abitscope`, `astats`, `ebur128`, `volumedetect`, `silencedetect` all absent; `asplit` and `amix` absent too, so the graph could not be built even if a filter existed. Only `aresample`, `aformat`, `anull`, `abuffer`, `abuffersink` are present. `af-metadata` exists but nothing can populate it |
| F42 | **A file loaded with `vid=no` and no audio attached is skipped, so its open never gets a duration.** A variant's video URL is video-only and its audio is a second URL. `vid` is an mpv *option*, so a `vid=no` left by an audio-only track persists into the next load; mpv then finds no stream to select, moves past the file, and `open`'s duration wait runs to its 20 s timeout. That was the 0:00 stall (`todo.md` 43, closed), and it only ever happened in audio-only mode. `377c173` forced video on for every open, which cured it by fetching and decoding video only to drop it; `abbfab4` attaches the audio **at load** instead, through `audio-files`, so the file has a selected stream from the start and the video is never read. **`setProperty('audio-files', '')` does not clear that list** — it sets a list of one empty path, and every later video-mode open failed with `Cannot open file '': Invalid argument`. Clear and add through `change-list` (`clr`, `append`), which also keeps a `;` in a URL from splitting it. A muxed variant has no separate audio, so it still opens with video on and drops it afterwards | Measured 2026-09-24 by `audio_mode_probe.dart` (`PROBE_SCENARIO=open`), one 1080p variant opened three ways, sampled every 250 ms: video forced on then dropped — first audio at 5512 ms, 329 KB to 1.36 MB of video read, a frame decoded; audio at load — 5501 ms, **0 bytes**, no frame; video mode straight after — 5000 ms, 1.36 MB, exactly one audio track in `track-list`. The empty-path failure was caught by that third leg, before it shipped |
| F43 | **A song credited with no art still ships a cover URL, and it points at a stock image.** `videoAttributeViewModel.image.sources[0].url` is `https://www.gstatic.com/youtube/img/watch/yt_music_channel.jpeg`, a grey square with a white note, and nothing structural marks the card: same keys, same shape, and `onTap` is absent from some real covers too. `parser/music.ts` ships `coverUrl: null` for any `gstatic.com` source, so the client falls back to the video's own still, and the audio-only view's click-to-switch between cover and thumbnail went with it — there is only ever one best image. Matched on the host rather than the file name, so a renamed stand-in is caught too; being wrong that way costs a thumbnail where a cover could have been | Measured 2026-09-24, anonymous `/next` on 22 videos: the 6 cards without art all carried that URL, 3,080 bytes with one SHA-256 at `=s1200` and `=s544`; every real cover was on `yt3.googleusercontent.com`. **All six were one song** ("M11 re-arrange and re-mix") credited on six uploads, so this is one observed case, not a survey. A claim that the placeholder's bytes differ per track was not reproduced. Seen in the release build on `Y5u8ZZqFca4`: the video's still, with the song's credits under it |
| F44 | **Flutter's `MouseRegion` hit-testing silently fails inside deep Sliver layouts, and `PointerScrollEvent` is cloned as it bubbles.** This broke `SilkyScroll`'s `HoverStack` completely, causing nested scrollables to scroll simultaneously. Furthermore, because Flutter clones pointer events to translate local coordinates, an `Expando` cannot be used to track event consumption across widgets. The innermost scrollable must track consumption using the event's `timeStamp`, handle the scroll synchronously to outrace Flutter's native desktop scrolling engine, and manually delegate unhandled delta to its ancestor's animator at the edge instead of relying on native bubbling. | Measured 2026-09-26 across the Spike app and the main Rill app. Nested `SilkyScroll` inside a `SliverCrossAxisGroup` perfectly reproduced the `HoverStack` failure. An `Expando` failed to consume the event between inner and outer listeners. Using `PointerSignalResolver` allowed the native `Scrollable` to run first, falling back to choppy native scrolling and breaking edge-forwarding. Tracking consumption via `event.timeStamp.inMicroseconds` and manually invoking `forwardAlwaysMouseWheelDeltaAtEdge` solved all issues flawlessly. |
| F45 | **A real, valid, signed-in cookie alone did not clear the age gate — but read F46 before concluding why.** `docs/todo.md` 54's own hypothesis — "the ladder needs to hand yt-dlp a cookie jar" — was tested directly against the reported video with a real cookie (`yt-dlp --cookies <netscape jar>`, bypassing this app entirely). It still refused: `"This video is age-restricted and YouTube is requiring account age-verification"`, then `"Sorry, this content is age-restricted"`. Cookie extraction itself worked (767 cookies read, the account cookies found and accepted — no rotation warning on the file-based jar), ruling out a missing, wrong, or stale cookie as the cause. **Revised 2026-09-29: the conclusion drawn from this at the time — "Google's own account-level age-verification step, which this app cannot complete" — was this app's own inference, not something YouTube's response says, and F46 found the more likely cause is a missing proof-of-origin token, not the account's verification status.** The measurement here still stands; only the reading of it changed. | Measured 2026-09-28 against `nKVsXpeYbCU`. `--cookies-from-browser` against a live Chrome/Edge profile failed first with `Failed to decrypt with DPAPI` (Chrome's app-bound encryption, unrelated); against a live Firefox-family profile it read 767 cookies but yt-dlp flagged them "no longer valid... rotated in the browser" (this repo's own cookie-rotation note, `CLAUDE.md`, reproducing live); a clean exported `cookies.txt`, read with no rotation warning, reached `[youtube] Found YouTube account cookies` and still ended in the account-verification refusal above. |
| F46 | **YouTube answers an unverified account and a missing proof-of-origin token with the identical message, and the second is fixable.** The same request, signed in, played on youtube.com directly — which an unverified account would not do; a browser satisfies the age check for a reason the InnerTube/yt-dlp path does not. yt-dlp's own maintainers describe the same ambiguity independently: the "confirm your age" / "account age-verification" text appears both for a genuinely unverified account and for a request missing a PO token (a BotGuard attestation that it came from a real client), and nothing in the response distinguishes them — the same shape as F7's `logged_in: true` on a dead cookie, and it is what sent F45's diagnosis the wrong way. Confirmed directly: a local PO-token-generation server (`bgutil-ytdlp-pot-provider`, community-maintained) combined with the same cookie and a specific client selection played the reported video end to end — real formats to 720p, audio included, age gate cleared. **The fix tier 4's reverted cookie change was reaching for is real; it was missing a second ingredient.** Whether that ingredient can be produced in-process (extending `po-token.ts`'s existing seam) rather than through a second bundled server and JS runtime was the open question — F47 answers it. | Measured 2026-09-28–29. `--extractor-args "youtube:player_client=web_creator"` plus `bgutil-ytdlp-pot-provider`'s local HTTP server and the same account cookie returned real adaptive formats (140/251 audio, 134/136/243 video to 720p) for `nKVsXpeYbCU` where the identical cookie alone had refused. A second, unrelated gap surfaced in the same test: yt-dlp's own `n`-parameter JS challenge solver needs `--js-runtimes node` explicitly enabled even when Node.js is present — not evidence for or against the PO-token finding, but worth not conflating with it. |
| F47 | **A PO token mints in-process, under this project's own pinned Bun, with no second server.** `bgutil-ytdlp-pot-provider`'s core (`bgutils-js` + a `jsdom`-shimmed `globalThis`, no real browser) is a plain class with an async method, not inherently a server — the server wrapper exists for yt-dlp's general user base, most of whom have no JS host at all, which does not describe this sidecar. Directly instantiating its `SessionManager` and calling `generatePoToken(videoId)` under `bun run` (Bun 1.1.42, this project's pin) worked unmodified. **Minting is anonymous and per-video** — `generatePoToken('nKVsXpeYbCU')` took no cookie or account and returned a valid 120-byte token — so an in-process minter and the account's cookie are two separate ingredients; the ladder would carry both as plain strings on an ordinary InnerTube call, the same way the browse session already sends its cookie today. Cost profile fits the ladder: BotGuard's own init (fetching YouTube's homepage for `ytcfg`, running the interpreter, minting an integrity token good for 12 hours) is a one-time-per-process ~600 ms; a second video's token, same process, was ~1 ms — mint once, reuse per video for the token's TTL, not per open. **Superseded by F48 on every "open, not settled" point below** — compiled cost, `canvas`, and tier 1 applicability were all measured directly rather than left structurally plausible. | Measured 2026-09-29, scratch probe (not committed): `bun run` against the compiled `bgutil-ytdlp-pot-provider` server's `session_manager.js`, calling `generatePoToken` directly, no HTTP server involved. Import 12,736 ms; `new SessionManager()` instant; first mint (cold BotGuard init + challenge fetch) 594 ms; second mint (different video, same process) 1 ms; both tokens 120 bytes, well-formed base64. |
| F48 | **The four things F47 left open are now measured, and `po-token.ts` ships a real minter — `src/playback/po-token.ts`, `src/playback/age-restricted.ts`.** (1) **`canvas` is exercised, not required, and not carried.** jsdom logs `Not implemented: HTMLCanvasElement's getContext() method` under BotGuard's challenge — so the challenge does call into it — but the resulting token was still accepted server-side (real formats, age gate cleared) via a live yt-dlp round trip; the native `canvas` addon, which does not bundle into `bun build --compile` at all, is simply never installed. (2) **Compiled cost, import and mint separate:** `IMPORT_MS 162.0`, `CONSTRUCT_MS 34.5` (jsdom install), first mint (cold BotGuard init + challenge fetch) `615.2`, second mint (different video, same process) `0.6` — a ~78x import speedup over F47's uncompiled 12.7 s, because that number was almost entirely the transpile step a compiled binary does not pay. (3) **The PO token alone does not clear the gate; the cookie is required alongside it, not instead of a file-based one.** The same manually-extracted token via yt-dlp with the account cookie present cleared the gate; the identical token with no cookie at all answered `Sign in to confirm your age`, unchanged. Confirmed again directly against a raw in-process `/player` call (no yt-dlp): `VISIONOS`, anonymous, with the token attached, answered `LOGIN_REQUIRED` identically with and without it. (4) **`VISIONOS` accepts a `po_token` with no regression, but does not clear an age gate anonymously — by design, not by bug.** An ordinary video resolved normally (32 formats, `OK`, not SABR-only) with the token attached, so the "insurance" plumbing is real; `VISIONOS` carries no cookie (A5) and an age gate needs one, so it was never going to clear this specific gate alone. **What actually clears it:** a fresh, throwaway `WEB_CREATOR` session — cookie and PO token both, as plain in-memory strings, never a file — verified with a raw `/player` call (bypassing yt-dlp entirely): `status: OK`, 7 formats. `WEB_CREATOR` specifically, because the token yt-dlp needed was bound to that client (`po_token=web_creator.gvs+…`); no other client was tested. This is `resolveAgeRestricted` in `age-restricted.ts` — the one narrow, documented exception to the anonymous-resolution rule (A12), tried only after the anonymous ladder has already declined with `AGE_VERIFICATION_REQUIRED` and only when a cookie exists. **Background warm-up works in the compiled binary, unlike the earlier session-warmup attempt** — that one failed because Bun's `bun run` transpile is CPU-bound and single-threaded, so "background" did not exist; a compiled binary has no transpile step, and `PoTokenProvider.warm()`, called fire-and-forget immediately after `event.ready` in `rpc/server.ts`, measurably shortens the first mint: called with no time to run first, a mint costs 540–850 ms (matching (2)'s cold path); by ~1.5 s after `warm()` fires, a mint costs 5–9 ms. `event.ready` itself, compiled, steady-state (disk cache warm — a cold first spawn of the ~120 MB binary can read over a second, an OS/antivirus artifact of file size rather than anything this code does) measured 172–201 ms across ten runs, comfortably under the 500 ms budget `rpc.test.ts` asserts and about 80 ms above the pre-`jsdom`/`bgutils-js` baseline (~100 ms) — the added dependency weight costs `event.ready` something even though nothing in either package executes before it fires. **A `bun build --compile` packaging trap, found and closed:** three files inside `css-tree` (`jsdom`'s transitive dependency) read local JSON via `createRequire(import.meta.url).require(...)`, a pattern Bun's compiler does not statically trace — `bun build --compile` exits 0 either way, and the compiled binary only crashes the moment the code path actually runs, `Cannot find module '../data/patch.json'`. Patched to static `import … with { type: 'json' }` via `bun patch` (`patches/css-tree@3.2.1.patch`, `patchedDependencies` in `package.json`), which survives a clean `bun install`; `css-tree-patch.test.ts` checks the *installed* copy directly, offline, so a future `css-tree` bump silently skipping the patch fails the suite rather than the next release build. | Measured 2026-09-29, against this project's own ported code (`src/playback/po-token.ts`) — not the reference implementation — compiled with `bun build --compile`, and cross-checked live: the compiled minter's token verified via yt-dlp with the account cookie (real formats, age gate cleared) exactly as F46 first showed, and the same mechanism verified again with no yt-dlp involved at all, driving the sidecar's own `session.ts`/`player-response.ts` directly. `event.ready`: 10 runs on the compiled binary after cache warm-up, 172–201 ms; one cold first-spawn read 2108 ms, discarded as a disk-cache artifact and reproduced on the pre-change binary too (1653 ms cold, ~100 ms warm). Cold mint: 4 runs, 542–843 ms. Warm mint (`warm()` fired ≥1.5 s earlier): 3 runs, 4.8–8.7 ms. |
| F49 | **`/player` tolerating a PO token was not evidence the actual stream URL does — it broke real playback for an ordinary video, in production, the day F48 shipped.** F48's tier-1 regression check asked `VISIONOS` for an ordinary video with a token attached and read `status: OK, formats: 32` — a metadata response — and treated that as clearing `openPlayback` to carry a real `PoTokenProvider` into the main ladder "for insurance." It does not: with `botguardPoTokenProvider` wired into `playback.open`'s own `openPlayback` call, a real user's ordinary, non-age-gated video (`Hv_PYlwc2zo`) resolved tier 1 successfully (`/player` again reported `OK`, 18 variants) and then **mpv could not open the resulting signed stream URL at all** — the one with `pot=` appended. Hard invariant 8's exact shape one layer down: an artifact *looking* accepted (a 200-equivalent response) is not evidence the thing built from it works, and the layer that actually has to work is the one nobody re-checked. **Fixed by scope, not by removing the capability:** `playback.open`'s `openPlayback` call no longer passes `poTokens` at all — the anonymous ladder is back to exactly what it was before F48, token-free — while `age-restricted.ts`'s own throwaway `WEB_CREATOR` session keeps using the real minter, because that path *is* verified against a real byte fetch (`network.test.ts`), not just a metadata response, and a real user confirmed it working (`nKVsXpeYbCU`, signed in) before this bug was found. `test/po-token-scope.test.ts` asserts the scope directly, offline: `playback.open`'s ladder call must not contain `poTokens` at all, checked by absence rather than by a default value a source scan cannot see past a dynamic import. **Open:** whether a token could ever safely reach tier 1's actual stream URL — for the "insurance" case F48 wanted — is unknown; nothing about *why* `pot=` breaks a `VISIONOS` `videoplayback` request while a `/player` call tolerates it was investigated, because the fix that mattered immediately was narrowing scope back to the one path already proven end to end. Amended 2026-12-24: over HTTP, a token bound to the video id did a `VISIONOS` address that plays no harm, and one that is refused no good (F72). **Revised 2026-09-30: the single-incident causal claim below is weaker than it reads.** The user who reported it also reports that "`mpv could not open the stream`" on an otherwise-ordinary video is a failure this app has produced before, rarely, unrelated to anything in this session — so one occurrence immediately after a token-bearing tier-1 open is suggestive, not proof; it was never independently reproduced (see the evidence column), and no second failure was collected before the revert shipped. The revert itself is not weakened by this: it was never a fix conditioned on that one incident being the cause, but scope pulled back to what F48 actually verified (a metadata response) after finding that verification never extended to a real stream fetch — the gap is real regardless of whether this particular report was an instance of it. | Reported live, 2026-09-29, by the user running a real build: `Hv_PYlwc2zo` (ordinary video) failed with `Bad state: mpv could not open the stream: Failed to open <url with pot=…>`, immediately after signing in and successfully playing `nKVsXpeYbCU` (age-restricted) — so the age-restricted path worked and the ordinary one broke in the same session, which read as isolating the cause to the token, revised above. Not independently reproduced against mpv itself — the fix was verified the other direction: `openPlayback({ session }, { videoId: 'Hv_PYlwc2zo' })` on the reverted (token-free) code returned a `pot`-free URL, and fetching it directly got a real 206 partial-content response, 1,048,576 bytes. Whether the `pot=`-bearing URL itself would have failed a plain `fetch` the same way it failed mpv was not separately checked, and, per the revision, this exact failure text has occurred before without a token involved. |
| F50 | **A minting failure degrades cleanly today, but only after fixing a coupling that would have taken the whole anonymous ladder down with it — not just the age-restricted retry.** Asked directly: what happens when minting fails — no network at startup, BotGuard's challenge shape changing, the `css-tree` patch lost? Tier 1 (`VISIONOS`) is unaffected by construction (F49): it never calls `mint()` at all any more. The age-restricted path is where the real question was, and the answer, measured against an actually-reverted patch rather than assumed: it degrades to the exact same `AGE_VERIFICATION_REQUIRED` slate a genuine age gate produces (matching the manager's brief — no fallback beyond that slate exists or was asked for), and the sidecar now logs the difference loudly. Three fixes were needed to get there, found by reverting the patch and driving a real compiled sidecar, not by reasoning about the code: (1) `age-restricted.ts` distinguishes "the shared minter itself could not be built" (`log.error`, since every mint on the process fails until this clears) from "one video's mint call failed" (`log.warn`, isolated) — `po-token.ts`'s `mint()`. (2) `rpc/server.ts` used to import `po-token.ts` unconditionally, above the try block, on *every* `playback.open` — ordinary videos included — even though only the age-restricted retry (inside the catch) ever used it; moved inside, so a broken minter can no longer be reached from anywhere but the one path that needs it. (3) The deeper one: `resolve.ts` imported `nullPoTokenProvider` — a runtime value — from `po-token.ts`, purely as a fallback default, which meant `resolve.ts` itself (loaded by *every* `playback.open`, not just age-restricted ones) could not finish evaluating if `po-token.ts`'s module graph (`jsdom` → `css-tree`) threw. Measured directly, compiled, patch reverted: the anonymous ladder crashed on an *ordinary* video with `undefined is not an object (evaluating '(deps.poTokens ?? nullPoTokenProvider).mint')` — the exact silent-success shape the brief warned about, just with a bigger blast radius than asked about. Fixed by importing only `type PoTokenProvider` (erased at compile time) and inlining the fallback. **A Bun quirk that made this easy to under-catch:** a *second* `import()` of a module whose evaluation already threw once does not reject again — it resolves with `undefined` exports, silently. The first `try`/`catch` written around the age-restricted retry's imports assumed a second failed import would throw like the first one (caught by the process-wide `warm()` call at startup) and did not; `botguardPoTokenProvider` is now checked for truthiness explicitly, right after the import, rather than trusted. | Measured 2026-09-30, compiled, against `node_modules/css-tree`'s three files manually reverted to their unpatched (pre-F48) `createRequire` form, then restored afterward and reconfirmed via `bun run check` and a live network run. A real spawned sidecar, signed in: an ordinary video (`aqz-KE-bpKQ`) resolved normally (`OK`, 22 variants, 2160p) with the minter fully broken and only one `ERROR` line at startup — confirms fix (2)+(3). The age-gated video (`nKVsXpeYbCU`) answered `AGE_VERIFICATION_REQUIRED` with the normal ladder-decline message, plus one additional `ERROR` line distinct from the routine per-tier `WARN`s — confirms (1)+(3) together. `test/po-token-scope.test.ts` has three regression tests, each mutation-checked against the pre-fix code to confirm they actually fail without it. |
| F51 | **A Material `Slider` whose semantics are skipped while its `OverlayPortal` child is still visited makes the Windows accessibility bridge reject one update, and then every update after it — the engine's tree freezes and the log fills with `Failed to update ui::AXTree`. Fixed app-side; the root cause is an open Flutter bug.** `docs/todo.md` 37's 2 146 lines were not noise: three probe runs of `RILL_SEMANTICS_PROBE=1` (`ui/semantics_probe.dart`: feed → open a video → theatre on/off → scroll the comments → expand a thread → queue → back, a marker per step) logged **577, 670 and 665** errors, none on the feed and 100–190 per step the moment a video's watch page was up — a steady 10–50 a second, always the same few node ids (`Nodes left pending by the update: 125` 507 times in one run). That shape is the mechanism: the bridge drops an inconsistent update, Flutter believes it was delivered and keeps sending diffs against nodes the engine never received, so each later update touching them fails identically. It is flutter/flutter#190357 ("a `Slider` inside a pushed route serializes an orphan semantics node, permanently freezing the accessibility tree", PR #193372 open when measured): `RenderAnimatedOpacity` skips a child's semantics at opacity 0 while `_RenderTheater` still visits the portal's overlay child, which then serialises with no parent. `Slider` builds an `OverlayPortal` unconditionally (`slider.dart`), so there is no flag to turn it off. **Two app-side ways to hit it, both fixed in the smallest place:** (1) the volume `Slider` sat mounted at width 0 inside a `ClipRect` whenever it was collapsed — nearly always — and its semantics were culled; it is now mounted only while expanded (`_Volume`, `_VerticalVolume`). (2) The control bars hide with `AnimatedOpacity` and the settings menu fades with `Opacity`/`FadeTransition` from 0, both over `Slider`s; each now has `alwaysIncludeSemantics: true`, so the semantics are never skipped. **What did not work, so nobody tries it again:** wrapping the `Slider` in `ExcludeSemantics` plus a hand-written `Semantics` (the portal's child is grafted through the overlay and is still visited — 620 errors, unchanged); unmounting the control bars once hidden (the next portal mount, the theatre toggle, then fails — removal leaves the bridge inconsistent, #182444's shape); and `IgnorePointer(ignoringSemantics: false)`, which is deprecated since 3.8 because `IgnorePointer` no longer drops semantics at all. `Tooltip` is built on the same portal and was ruled out directly (swapping every `ShortcutTooltip` for its child: 645 errors, unchanged). **Not covered:** the vertical-video layout received the same two changes and was not driven live; Narrator has not read the result (`docs/tasks/32` §6 is the user's hand-off). **Re-run the probe on every Flutter pin bump** — once #193372 ships the two workarounds can be reviewed, and a new `Slider` in a faded or clipped subtree will fail the same way without any test noticing. | Bisect, 2026-10-01, release build, per-step counts over a fixed script: excluding the whole page body 650 → 24; the player slot alone → 113; the three scrubber/volume `Slider`s swapped for empty boxes → **0 in every step**; every `ShortcutTooltip` swapped for its child → 645. Single fixes each left errors: collapsed volume `Slider` unmounted → 496 (the first control-bar hide then poisoned the tree at the theatre toggle); `alwaysIncludeSemantics` alone → 657. Both together, plus the settings menu's pair (found by driving `playerMenuProvider` to the caption-style page, whose `Slider`s reproduced it: 622 → 0): **three runs across 15 steps, 0 errors, 0 every step.** `controls.dart` and `settings_menu.dart` carry a one-line pointer here. **Regressed and re-fixed 2026-10-02, and the cause was not a `Slider`: a `Focus` widget added only to *watch* focus.** `Focus` includes a semantics node by default, and one placed above the whole player (the "keep the bar up while anything in it is focused" listener) brought the fault straight back — 1 417 and 1 465 errors a run, none before the controls first hid, the F51 signature exactly. Bisected with three switches in one release build: the app-wide focus ring `Stack` 1 458, the page-content sentinel 1 444, that one `Focus`'s semantics **0**. Every `Focus(canRequestFocus: false, skipTraversal: true)` added as an observer now says `includeSemantics: false`; the probe is what caught it, `flutter test` could not. **Regressed again 2026-10-02, twice more, found only by driving the probe *with Tab presses* (`RILL_SEMANTICS_PROBE=1 RILL_FOCUS_PROBE=watch`, 90 stops) — the semantics probe alone never opened the volume slider or moved focus, so it had been green throughout.** (1) **The volume `Slider` fails whenever it is mounted, not only collapsed**: open on focus or hover, always mounted, mounted after its box finished growing, without its `ClipRect`, without its tooltip, inside a local `Overlay` — 1 800–2 500 errors each, and the local overlay changed the message to `Node N is already pending for creation, cannot be a new child` (one node under two parents, the portal's double visit). The scrubber, in the same bar, never does it. It is no longer a `Slider`: `VolumeBar` (`ui/player/volume_bar.dart`) paints and drives the 0–100 bar itself — arrows, Home/End, drag, tap, and a screen-reader slider with increase/decrease — and has no overlay to double-parent. (2) **`Scrollable.ensureVisible` with a duration** (the focus ring's scroll to the focused control) left `Nodes left pending by the update: N` on every frame of the glide through the comments list: 186–222 errors a run, none with the scroll off, none with `Duration.zero`. It jumps. Bisected with temporary env switches in one release build; **0 errors across 90 Tab stops and every semantics step after both.** **Third regression, 2026-10-02, found with `RILL_SEMANTICS_DUMP=1` (the tree, with ids, once a second): a Material `Tooltip` shown from a control in the player's bar.** The id in the error was a full-window overlay node holding one child labelled with the tooltip's text, present in the dumps for exactly the seconds the errors printed; the errors stopped when the tooltip went. It reproduced in about one probe run in four (`RILL_FOCUS_PROBE=controlhover`), more on a cold start, which is why hover sweeps over the feed and watch page stayed clean. The player's controls (`_ControlIcon`, `_MenuButton`, both volume sliders) now use `ShortcutTooltip(silent: true)`: a `RawTooltip` whose bubble is under `ExcludeSemantics`, so there is no overlay node to orphan; the anchor still carries the label (`semanticsTooltip`), and every control already has its own. Other tooltips are Material and have not failed. 7 clean probe runs of 7 afterwards, against 3 of 5 before — evidence, not proof. **Two more causes after that, found from the user's ring dumps.** (1) The bar's click-absorbing `GestureDetector(onTap: (){})` was also a semantic tap node that *merged* its descendants, which is where a control's tooltip overlay was grafted; it now has `excludeFromSemantics: true` and the tree under the bar is flat. (An `ExcludeSemantics` around the tooltip is **wrong**: it removes the control, not the bubble — the dump showed the bar's buttons gone.) (2) **Entering fullscreen** moved the bar from the page into the fullscreen layer in one frame. The bar and its anchors carry `GlobalKey`s (`playerControlsBarKey`, `settingsMenuAnchorKey`, …), so Flutter *reparents* them with their render objects and their **semantics nodes** (the dump showed the same ids, #271–#290, on both sides), and the bridge cannot take a node that changes parent inside one update: `Nodes left pending by the update`. `PlayerLayerGate` (`player/view_mode.dart`) now unmounts the side being left in one frame and mounts the side being entered in the next, as fresh nodes. A/B on the real app (`RILL_FOCUS_PROBE=controlhover RILL_FOCUS_PROBE_FULLSCREEN=1`, enter fullscreen, hover every control, leave): **gate bypassed 4 runs of 4 with ~1 500 errors each; gate on, 0 of 4.** Any other `GlobalKey` that can move between two mount points in one frame will do the same. Also tried and found *not* to be the cause: the Back button's fade, tile hover actions, queue-row removal, the rail fades (each given `alwaysIncludeSemantics` anyway, which is harmless). |

**F51 addendum (2026-10-05): the player's tooltips are drawn in the tree, not in an overlay.** A user's long session logged `Nodes left pending … 402` for five seconds; `RILL_SEMANTICS_DUMP`'s change log showed node 402 as a bare, childless, full-window child of the root — the tooltip's `OverlayEntry`, whose bubble is `ExcludeSemantics` and whose semantics Flutter 3.44 grafts under its *anchor* (`traversalParentIdentifier`). While the watch page churned the anchor's subtree, the graft was orphaned. `_SilentTooltip` (`ui/widgets/shortcut_tooltip.dart`) is now a `Stack` bubble above the control with no overlay at all; probes (`controlhover` windowed and fullscreen, `monkey`) log zero `AXTree` errors. Material tooltips elsewhere (feed tile hover buttons) still use an overlay and share the risk in principle.

**F51 addendum (2026-10-23): a Narrator started after the app was a second cause, and no probe could see it.** `RILL_SEMANTICS_DUMP` was on by default in a dev build from 2026-10-06 and *forced semantics on* at startup. The bridge then received every node from the first frame; a Narrator started afterwards got none of that history, and the first update that referred to a node it had never been given was rejected, and then every one after it. Measured with the same session and the same steps: **332 `Failed to update ui::AXTree` errors with the dump forcing semantics, 0 with it following the platform.** The dump now follows the platform's semantics and forces them only for `RILL_SEMANTICS_DUMP=1`. Both probes turn accessibility on themselves at startup, so they have the same blind spot: a clean probe run says nothing about a Narrator that starts second, and only a person starting Narrator after the app checks it. Dev-build sessions between 2026-10-06 and 2026-10-23 with Narrator started after the app are therefore explained by this, not by the Slider/overlay causes above (`todo.md` 87, closed).

**F51 addendum (2026-11-04): `RILL_SEMANTICS_PROBE=1` fails when the user starts it with `.\rill open` and Narrator is on, on the pre-engine build as much as on this branch, and almost never when it is started any other way, so it says nothing about a change; normal use with Narrator was clean.** Counts, Narrator on. Started by the user with `.\rill open`: the branch build failed 6 of 6 (145 to 751 `AXTree` errors, one run ending in a crash) and the pre-engine build failed 2 of 2 (145 and 165; `1b2bcbc` copied over the release folder). Started by the user with `Start-Process -NoNewWindow -Wait` on the exe: the pre-engine build failed 1 of 3 (736 errors), the branch build 0 of 1. Started from a tool shell, or from a Windows Terminal window a tool opened: about 60 runs across the pre-engine build, `34395c3` and the head, none failed (27 with Narrator on); before those, 8 of 13 failed between 12:56 and 13:55, and the same binary failed once and passed twice. A failing run logs its first error about 110 ms after `probe: semantics on` (16:57:32.81 and .92), as the window appears and takes the foreground, and then every update after it; the four crash dumps all fault at `flutter_windows.dll+0x3a9fa`, a read at null+0x48 inside the engine's own accessibility code. The probe forces semantics on before the platform asks for them (the 2026-10-23 blind spot), so a screen reader that attaches to the window as it opens is handed a partial tree. **Normal use is the check, and it was clean:** no probe flag, Narrator on, 0 errors in the user's own two sessions (the second with four quality switches: three second-player swaps and one fallback) and in a session of mine (three switches, theatre, fullscreen, Back with the miniplayer). **Not explained:** why the user's `.\rill open` fails nearly every time and the same build started from a tool shell does not. A commit-by-commit bisect that looked conclusive earlier was one run per commit and proves nothing. **Changed 2026-11-08 and measured: 3 runs of 3 clean (0 `AXTree` errors, `probe: done`, exit code 0), Narrator started first, the probe started by `.\rill.bat open` in the Terminal panel's shell (the launch that failed 6 of 6 and 2 of 2 on 2026-11-04); each logged `semantics on (by the platform)`, so these runs never forced them. Not covered: Narrator started after the app, and the user's own terminal on a different day (the failure was intermittent for some launches).** The probe now turns semantics on only after the first paint and once the app's lifecycle is `resumed` (the window has the keyboard), plus 500 ms, and not at all when the platform already enabled them; its first line says `by the platform` or `forced by the probe`. The orchestrator's reading was that a window started from a tool shell does not get the foreground, so a screen reader attaches late. This tests that reading; it is not a finding until the user's launch is clean or is not.

| F52 | **Tab order was whatever the widget tree happened to be, and four surfaces were out of the keyboard's reach entirely — measured with `FocusManager.primaryFocus` after real Tab presses (`test/focus_traversal_test.dart`, `focus_watch_page_test.dart`), not read off the code.** The order is now stated in `ui/focus_surface.dart`: title bar (menu, back), rail, search, top-bar actions (account), then the page; the window buttons are **not** in the walk. A tile is its own group (the tile, its Add to queue, its menu) — one flat reading order walked every button across a row of the grid before the next row — and the watch page numbers its columns: player controls, metadata and actions, comments, **then** the rail (queue, related), because reading order alone put the whole rail between the player and the Like button. **Found, not assumed:** (1) a media tile was a bare `GestureDetector`, so Tab never stopped on one and a video could not be opened from the keyboard; it is now a `FocusableActionDetector` with a focus ring drawn only for keyboard focus. (2) The miniplayer sits above the `Navigator`, and Tab never leaves a route's scope for the root's, so its buttons were unreachable; **F6** (Windows' "next pane") moves focus in and back. (3) `PlayerShortcuts` is a global `HardwareKeyboard` handler, which runs before the focus tree, so Space on a Tab-focused button paused the video and the button never saw it; Space now yields to a control the keyboard walked onto (`highlightMode == traditional`) and **only then** — a click followed by Space still pauses, and `k` pauses either way. (4) The hidden control bars were focusable (now `ExcludeFocus` while hidden, and any key wakes them — otherwise the first Tab after they hide could never find them again). **What Flutter already did:** `showDialog`, the login route and `MenuAnchor` trap Tab and give focus back to the opener on their own — the explicit restore lines in the account menu and the tile menu are belt-and-braces (deleting them leaves the tests green); the only restore that is load-bearing, and mutation-proven, is `_FullscreenPlayer`'s. What *was* missing was the move-in: the account menu (a bare `OverlayEntry`: no scope, no focus), the tile and subscribe menus (focus stayed on the button), and the login page (no Escape). Search suggestions follow the combobox pattern instead: the field keeps focus, the tiles are `ExcludeFocus`, the first Escape closes the dropdown and the second releases the field. | Tab walks asserted: shell 11 stops in order; feed shell → chips → tile by tile (23 stops) and back with Shift+Tab; watch page by anchor order and rail contiguity. Overlays, each tested for focus-in / Tab-stays-in / Escape / focus-returns: account menu, search suggestions, tile menu, subscribed menu, login page, save dialog, share dialog. Shortcuts: `k`/`m`/`f`/Space never fire with the search field focused; `k` fires with a button focused; Space presses a Tab-focused Mute; Space after a click pauses. Mutations, each reverted: search group removed → the shell order test fails; `ExcludeFocus` off → "a hidden bar is a Tab stop nobody can see" fails; the account menu not taking focus on open → fails; `_FullscreenPlayer`'s restore deleted → fails (focus stays on the player's own button). **Second pass, 2026-10-02, from walking the real feed and watch page with `RILL_FOCUS_PROBE` and from Tabbing by hand.** (1) **No control drew any indication of focus**, so every stop looked like "nothing selected" — the filter chips included, which *were* reached and only looked skipped. One app-wide `FocusRing` (`ui/focus_ring.dart`) now draws a 2 px ring around whatever has keyboard focus, never after a click and never around a text field; a tile opts out (`RinglessFocusNode`) because its own border has to grow with its hover animation. The same widget scrolls the focused control into view: Flutter's traversal did not, in this app, and the probe logged stops 2 700 px off screen. **A tile's opt-out is from the ring only:** until 2026-10-14 it skipped the scroll as well, so Tab brought each tile in by Flutter's minimum and left it against the edge of the page, while a comment kept its 60 px. (2) **The ghost stops were `SelectionArea`/`SelectableText`** — title, channel, views, date, comment text — now `NoTabSelectionArea`. A bare `Focus` is itself a Tab stop (the `_RevealOnHoverOrFocus` wrapper was one, in front of every Copy-link button): an observer is `canRequestFocus: false, skipTraversal: true`. (3) **A control that exists only while something has focus cannot be reached from the keyboard**: the comment box's Cancel and Comment buttons vanished the moment Tab moved onto them (the field lost focus, they unmounted, focus snapped back — a loop); the queue's Remove button and the volume slider were the same, and open on focus now. (4) The hover-only Watch Later / Add to queue buttons are `ExcludeFocus`; the 3-dot menu has the same actions. (5) Order: player, queue, metadata, comments, related (`WatchFocusOrder`), with the composer before the sort chips and each comment, tile and channel tile its own group — one flat reading order sorted every button in a row of a grid, or in a thread, by position. The queue is explicitly ordered (header, Clear, collapse, then each row's item, Remove, handle), and the handle takes Up/Down to reorder (`ArrowKeyClaim` stops the player's seek and volume taking the arrows first). (6) Opening a page from the keyboard lands focus on its content (`PageWrapper`, via a zero-size sentinel asked for the *real* "next stop", not the first node in the tree; the watch page waits for its player to exist). (7) The control bar stays up while anything in it, or a submenu, has keyboard focus; the settings menu takes focus when opened by keyboard and holds it across page changes. (8) The search-filters options and the description's "Show more" and links were bare `GestureDetector`s / `TextSpan`s — `KeyboardTap`, and invisible focus targets laid over each link's range for links that are on screen. (9) A tile with keyboard focus lifts like hover and starts its preview, but does not draw the hover buttons. **Third pass, 2026-10-02, from screenshots of the ring and a hand walk.** (a) **The ring took the shape of the control** instead of a fixed rounded rectangle: `ringStyleFor` reads the nearest `InkWell`/Material button's `customBorder`, then `borderRadius`, then a circle, so a pill is a pill, a one-sided radius stays one-sided and an icon button is a circle; `FocusRingShape` supplies a shape for widgets with none (`KeyboardTap`, the pills' `customBorder`, the share dialog's circles) and an `inflate`, `-1` for a full-bleed row (menus, queue rows) whose ring outside it showed the panel as a gap. (b) **The hidden control bar made every walk start at the queue.** It was `ExcludeFocus` while hidden, but Tab runs in the same key event that wakes the bar, so traversal found it still excluded and skipped the whole player; it is now focusable while hidden and focus reaching it shows it. (c) **A disabled control cannot hold focus**, so disabling a comment's vote buttons while the vote was in flight threw the keyboard to the previous comment; they stay enabled and ignore the press. (d) Order: sort chips before the comment box (as drawn), Subscribe and the actions row, then the description, then comments, then related. (e) **A click moves keyboard focus to the control under it, and to nothing else** (`FocusRing`; **narrowed 2026-10-23** — it used to take the *nearest* control when nothing was under the pointer, so a click on the background put Tab and a screen reader somewhere the user had not asked for; now a click on the background takes focus off the control that had it, as a browser does, so Space pauses instead of pressing a button the user last touched, and Tab starts over from the top). Only a click counts (a drag does nothing), the control must be in the **hit-test path** at the pointer and not merely drawn under it (a button beneath a menu panel is not), the smallest such control wins, and it applies only when the click itself left focus alone (a dialog or menu that took it keeps it, as does a text field). Focus set after a pointer event leaves the highlight mode on "touch", so no ring is drawn, and the next Tab carries on from there. **Space presses a focused control only while its ring shows, and after a click it pauses; exactly one of the two acts** (`keyboardFocusHandlesActivate`, 2026-10-23): a key the player handles still reaches the focus tree, so with both acting a clicked Like was pressed by the same Space that paused the video. For a click-focused control the handler takes focus off it and applies the change at once (`applyFocusChangesIfNeeded`) before the tree sees the key; Flutter would defer it to a microtask. The arrows (`focusClaimsArrows`) belong to a focused slider however it got focus. `T` and Esc do nothing off the watch page, since theatre now outlives leaving it. **Not verified by eye:** the shapes as drawn, the tile lift, and a video whose description has links, in the real app — only by test and by the walk. `labeledTapTargetGuideline` on the feed and the watch page found three unlabeled controls (the tile's 3-dot button, the queue's collapse button, the video's click surface); the miniplayer's play and close buttons were unnamed too, found by the focus walk instead because neither test scenario shows the miniplayer, and all five are named now (`semanticLabel`, not a tooltip: nothing above the `Navigator` has an `Overlay`). **Narration pass, 2026-10-03 (Windows Narrator, from the user).** A screen reader says what the semantics tree holds, and a `Text`, an `Icon(semanticLabel:)`, a `Tooltip` and the button's own label each add to it: rail items, the Share / Save / Watch Later / More pills and the volume bar were each read two or three times. **The rule: a control is named once, on the node that has the tap and the focus, and its pictures are `ExcludeSemantics`.** A label on a wrapper *around* a `ListTile` or an `InkWell` never reaches that node (it builds its own); put it on a child that merges up (the tile's `title`) or wrap the `InkWell` itself. `Tooltip(excludeFromSemantics: true)` / `ShortcutTooltip(announce: false)` where the control already says the same thing. Tiles are narrated by `MediaTile._narration`: **kind, title, author, then the length last** (`Video` / `Music Video` / `Live` / `Station` / `Short` / `Playlist`; a mix says no kind, its title already begins "Mix"), and a duration is *said as a duration* (`ui/spoken.dart`: "12 minutes and 50 seconds long", never "twelve fifty"). The scrubber and the clock read "N minutes of M minutes", not a percentage. Queue rows: the row's name on its title, Remove ("Remove <title> from queue") and the reorder handle ("Reorder <title>", hint: arrow keys) are `container: true` nodes of their own — merged, the handle read the whole row. The share dialog names itself "Share", skips the not-yet-wired Windows button, and reads the link as "Copy link", not its URL. Checked in the semantics tree (`test/narration_test.dart`, `RILL_SEMANTICS_DUMP`); **not** checked by ear — Narrator itself has not been run. **Fourth pass, 2026-10-02: keyboard navigation is a state, and a click ends it.** Flutter's highlight mode treats the *mouse* as keyboard-like (`traditional`), so a click drew the ring, scrolled the page to the clicked control, lifted tiles and revealed hover-only buttons. `KeyboardNavigation` (`ui/focus_ring.dart`, installed in `main`) pins `FocusManager.highlightStrategy`: **on at Tab, off at any pointer down, off at Escape** (which also unfocuses). Everything keyboard-only reads `KeyboardNavigation.active` — the ring, the scroll-to-focus, the tile lift and preview, the control bar waking on focus, the volume slider opening on focus, the queue's Remove button, the comment's Copy link. A click still moves *invisible* focus to the control under the pointer (so Tab continues from there; the closest-control rule that stood here was narrowed 2026-10-23, see (e) below), but nothing is drawn or scrolled. Tested with a mouse-kind pointer (`TestPointer` taps are touch and prove nothing here); `focus_followups_test.dart`. **Fifth pass, 2026-12-23: a change of video threw the focus out of the player**, onto the account button, whose menu the next Space or Enter then opened; in fullscreen it fell to the bare scope, with nothing selected. Measured control by control on the real `WatchPage`. (1) The *seek bar* is disabled while a video loads, so it lost the focus every time, by (c) of the third pass. It stays focusable through a load now, and still looks, acts and reads as disabled (`ScrubberBar.focusable`). (2) *Play* was built anew when *Previous* came as *Next* went, which is every change in a queue of two; one neighbour coming or going by itself never moved it. It has a `FocusNode` of its own in the player's state now, as the speaker has: such a node keeps the focus when its button is built anew, also in the bar a portrait video has. (3) *A video that will not open* disables play and the seek bar, and that is enough by itself: with both neighbours in place the focus went from play to *Previous*, where Space leaves the video. *Try again* takes it where the slate has one, by the rule *Play trailer* had (`_SlateButton`, only inside its own scope: the page under the fullscreen player draws the same slate), and otherwise the speaker. (4) A control that goes altogether (*Next* at the end of the queue, the captions button at every change, *Try again* once it is pressed) hands over to play, from where the focus goes on to *Try again* if the video then fails. **`_keepKeyboard` (`player/controls.dart`) does the handing over, and whatever else takes a control off the player has to call it.** It looks right after the frame that did so, before Flutter has moved the focus, so nothing outside has it in between. It acts after a click too, which leaves the focus on the control unseen, where Enter still presses it. It keeps out of an open menu, a scope of its own, and of the queue inside the fullscreen player, where the focus falls back to the row. Tests: `focus_watch_page_test.dart`, "the focus, as the next video opens", on the page and in fullscreen, each piece shown to matter by taking it out. |
| F53 | **Google's "Don't ask again on this device" lives in one cookie, `SMSV @ accounts.google.com`, and sign-out now keeps it.** Sign-out used to empty the whole WebView2 jar, so every sign-in after one looked like a new device and asked for 2-step verification again (`todo.md` 57). It now deletes only the cookies that sign somebody in — `kSignOutCookieNames` in `data/auth/youtube_cookies.dart`, matched by name **and** domain. **The session set, as measured:** `SID`, `HSID`, `SSID`, `APISID`, `SAPISID`, `__Secure-1PSID`, `__Secure-3PSID`, `__Secure-1PAPISID`, `__Secure-3PAPISID` on each of `.youtube.com`, `.google.com` and `.google.it`; `SIDCC`, `__Secure-1PSIDCC`, `__Secure-3PSIDCC`, `__Secure-1PSIDTS`, `__Secure-3PSIDTS`, `__Secure-1PSIDRTS`, `__Secure-3PSIDRTS` on `.google.com`; `__Secure-1PSIDTS`, `__Secure-3PSIDTS` on `.youtube.com`; and Google's login on `accounts.google.com`: `LSID`, `__Host-1PLSID`, `__Host-3PLSID`, `__Host-GAPSTS`. `LOGIN_INFO` is deleted too, unmeasured, because the reader knows it (`kSessionCookies`). **Kept:** `SMSV`, `ACCOUNT_CHOOSER`, plus what an anonymous visitor has anyway (`__Host-GAPS`, `OTZ`, `__Secure-ENID`, `NID`, `PREF`, the `VISITOR_*` family). **Three decisions inside that.** (1) `.google.it` is the viewer's country domain, so the rule matches `google.<country>` by shape; listing the measured one would leave every other viewer's session behind. (2) `ACCOUNT_CHOOSER` and `__Host-GAPSTS` exist only in a signed-in jar and neither signs anyone in by itself. `__Host-GAPSTS` goes with the login it belongs to. `ACCOUNT_CHOOSER` **stays, by the user's decision (2026-10-06)**: it is the account picker's list, so the next sign-in offers the addresses used here before and still asks for the password. It is one cookie for every account, with a value this app never reads, so the choice is all of the list or none of it; removing one address is Google's own "Remove an account" on the picker, which the user confirmed is there and works in this WebView (2026-10-06). (3) **The step ends with no session cookie or with an empty jar**: `clearSessionCookies` lists the jar again after deleting, and a jar that cannot be listed, or still holds one, is wiped whole — a DevTools delete that matches nothing reports success, and a surviving login cookie signs the next person in as this account, which is the reason the full wipe existed. **The cost, accepted:** on a shared computer the next person signing into *that same* account here skips the second step; they still need the password, as in a browser. None of the session cookies was partitioned or on a path other than `/`; five anonymous `.youtube.com` cookies are partitioned, and `Network.getCookies` by URL does not return those — only `Network.getAllCookies` does. | Measured 2026-10-06, release build, one run, with `RILL_COOKIE_DUMP=1` (names, domains and flags; the value never leaves the native side — `getAllCookieNames`, a `rill patch` in the vendored `flutter_inappwebview_windows`). Sign-in without the tick: 45 cookies. Sign-in with it: 41. **The only cookie the second had and the first did not: `SMSV @ accounts.google.com`.** The first-only ones were five rotation cookies (`__Secure-1PSIDRTS`, `__Secure-3PSIDRTS`, `__Secure-1PSIDTS` and `__Secure-3PSIDTS` on `.google.com`, `__Host-GAPSTS`). Both full wipes left 0. The anonymous set comes from `RILL_AUTH_PROBE=1` on a signed-out jar, which also proves a by-name-and-domain delete removes exactly its cookie on a dotted and a host-only domain (9 before, 7 after). Tests: `youtube_cookies_test.dart` (every name the reader knows is in the set; mutation: `HSID` dropped → fails), `auth_controller_test.dart` (the measured jar through `signOut`: 35 deleted, 6 kept, and both fallbacks to the wipe). **Confirmed by the user the same day, release build, two accounts:** after a sign-out, the sign-in showed the account picker, asked for the password and skipped the second step. Five sign-outs in that run's log: 45–50 cookies deleted each, 6–7 kept, the fallback wipe never fired, and no session-set cookie in any `after sign-out` dump — what stayed was `SMSV`, `ACCOUNT_CHOOSER`, `__Host-GAPS`, `OTZ`, `__Secure-ENID` and `NID`. The second account put its session on `.google.com.mx` as well, which the by-shape domain rule deleted. |
| F54 | **Playlist metadata and paging** Playlists live at /browse VL<id> and support pagination. The next page's token is a `continuationItemViewModel` at the end of the item list, at `continuationCommand.innertubeCommand.continuationCommand.token` — a path the feed walker did not read until 2026-10-06, so every playlist looked finished after its first 100 entries (the queue said "1 / 100" and "End of playlist" at once, and never paged). A second `continuationItemViewModel` follows the list at section level and is not the list's; the first one in document order is. The continuation response arrives as onResponseReceivedActions[].appendContinuationItemsAction. The header carries the title (`metadata.playlistMetadataRenderer.title`) and the entry count (`sidebar.playlistSidebarRenderer…stats[0]`), which counts unavailable entries too: a playlist reporting 135 paged out as 100 + 33. A playlist *tile's* count is its thumbnail badge, never its metadata rows (`protocol.md` §3.3). Unavailable entries never arrive for a public playlist read anonymously: YouTube leaves them out (135 claimed, 133 lockups over both pages, no placeholder among them) and sends an INFO `alertWithButtonRenderer`, "Unavailable videos are hidden". The parser's own filter (isPlayable === false, or the English title [Deleted video]) is a backstop for a view that lists them, which has not been captured. Public playlists answer anonymously. Signed-in playlists (including Watch Later and Liked Videos) return the same layout but nested differently. The tree-walker correctly finds them. The header title, owner, count, visibility, description, and thumbnail exist in the payload and can be extracted for item 59. | Measured 2026-10-06 (Task 34 §1). Per-page counts for the 258-video playlist (Minecraft Music VLPLbpi6ZahtOH6Ar_3GPy3workfmzvjLun4) yielded 100 tiles per page. The Billboard playlist (VLPLMC9KNkIncKtPzgfHq832qlFf2A7urOzq) returned an ERROR alert: "The playlist does not exist." The user's own playlists and Liked Videos (VLLL) return the same `twoColumnBrowseResultsRenderer` layout but nested under slightly different paths when signed in. **A playlist watch is reported with `list=`, as a mix's is (F25)** — measured 2026-10-13, anonymously, with `sidecar/scratch/probe-playlist-watchtime.ts`: `WEB /player` asked for a video of `PLOzDu-MXXLlgKMA3S2FXY_XVyDrukc0si` with that `playlistId` answered a `videostatsWatchtimeUrl` whose `list` parameter is the playlist's id; the same call without it has no `list` at all and is otherwise the same set of parameters (`cl,docid,ei,el,fexp,len,ns,of,plid,vm`). Task 34 §3.4 asked for this and it had not been recorded. The Minecraft playlist named above answered "The playlist does not exist." on the same day, which is `NOT_FOUND` now (`protocol.md` §4). |
| F55 | **Playlist details and visibility.** The playlist page's header is read for `thumbnailUrl`, `ownerName`, `ownerChannelId`, `ownerAvatarUrl`, `viewCountText`, `description`, `visibility`, `backgroundColor` (F56) and `isOwnedByViewer`. Visibility is public, unlisted or private: the viewer's own playlist carries a privacy dropdown, anyone else's a string or a flag. **The dropdown's entries are at `…privacyForm.dropdownFormFieldRenderer.dropdown.dropdownRenderer.entries`, and until 2026-10-13 the parser read one level short of them** (`…dropdownFormFieldRenderer.entries`, which is in no fixture): every playlist the viewer owned came out as `isOwnedByViewer: false`, and a private one as `public`, with an all-green suite, because no test held a fixture to its known state. Found while exporting a corpus entry that was supposed to show an owned playlist. Watch Later has no dropdown; its classic header's `isEditable: true` is the ownership signal there. Watch Later and Liked Videos say `PRIVATE`. Unavailable entries are only returned when asked for explicitly, which this app does not do, so there is no language-independent signal for them: they simply do not arrive. | Measured 2026-10-06 (Task 35). The dropdown's `isSelected: true` entry has `int32Value` 0 private, 1 public, 2 unlisted. For a playlist that is not the viewer's, `microformat.unlisted === true` is unlisted, otherwise public. *Rewritten 2026-10-12: this row had been written through a shell heredoc, which turned its backticked field names into control characters (the CLAUDE.md heredoc note), and it described the tint as read when it was not (F56).* |
| F56 | **A playlist header's tint is on its cinematic container, and for a day it was read from a path no response has.** The colour YouTube derives from the artwork is `header.pageHeaderRenderer.content.pageHeaderViewModel.background.cinematicContainerViewModel.config`, as `lightThemeBackgroundColor` / `darkThemeBackgroundColor` (opaque ARGB integers); Watch Later still ships the classic header, where the same two fields are on `header.playlistHeaderRenderer.cinematicContainer.cinematicContainerRenderer.config`. `parsePlaylistHeader` read `…pageHeaderStyle.imageColorInfo.palette` instead, which occurs in none of the fixtures, so `PlaylistHeader.backgroundColor` was `null` for every playlist and the page drew its grey fallback with an all-green suite: nothing asserted that a captured header *has* a tint. The same `config` says how YouTube paints it, and `ui/pages/playlist.dart` follows it layer for layer: the tint, the artwork blurred and enlarged (`colorSourceSizeMultiplier: 2`, `applyClientImageBlur: true`), then `gradientColorConfig` — the tint at 80 % at the top, 30 % a third of the way down, and at the foot the page's own background on a dark theme or the tint at 80 % again on a light one. | Measured 2026-10-07 across all six playlist fixtures (`playlist`, `playlist-public-anon`, `playlist-public-owned`, `playlist-unlisted-owned`, `playlist-private-owned`, `playlist-wl`). `playlist.test.ts` now asserts a captured header has an opaque tint, and that a header with no cinematic container is still a header. |
| F57 | **A playlist row carries its view count without a unit, in two shapes, and one of them was not read at all.** A `lockupViewModel` row (a public playlist) has the metadata part `"622K"` beside a `PLAY_ARROW_OUTLINED` icon and keeps the unit only in that part's `accessibilityLabel` (`"622 thousand views"`); the date is `"5y ago"`. A classic `playlistVideoRenderer` row (the viewer's own playlists and Watch Later) has neither `viewCountText` nor `publishedTimeText`: both facts are in `videoInfo.runs`, as `"84K"`, `" • "`, `"3d ago"`, with no label anywhere. So a public playlist's tiles read "56M • 4y ago" where every other surface says "56M views", and an owned playlist's tiles had no second line. `lockupViewCountText` and `videoInfoTexts` (`parser/text.ts`) put the unit back, so `VideoItem.viewCountText` means the same thing wherever it came from: the lockup takes the word from the label, which gives "1 view" its singular and also classifies a count too small to carry a magnitude (`"532"`), since `isViewCountText` no longer accepts a bare number; the classic row has no label, so the count is recognised by shape and "views" is supplied. Both are English-only in the same way the rest of the text classifiers are: with another locale's label the bare string ships as it arrived. | Measured 2026-10-07. Lockup rows: all 129 counted rows of `playlist` and `playlist-public-anon`. Classic rows: 327 of 327 across `playlist-wl`, `playlist-public-owned`, `playlist-private-owned` and `watch-later` have exactly count, separator, date; `playlist-unlisted-owned` has no `videoInfo` at all. `playlist.test.ts` asserts every captured count ends in "view" or "views". |
| F58 | **YouTube's "Shuffle play" for a playlist does not shuffle anything on the server: it picks a random start, and the order is the client's.** The playlist page's shuffle button is a `watchEndpoint` with a `videoId`, the `playlistId` and an opaque `params`, and all three change on every read of the page: the start is a different row each time. The `params` decode as two protobuf varints: field 4 is the start's 0-based row (4 of 4 checked), field 1 a number that also changes each read (8791, 2910, 6625, 9386), plausibly a seed; what reads it is unknown. A `/next` sent with those `params` returns the watch page's panel **in the playlist's own order**, identical to one sent without them and to a second one sent with them. The panel's own shuffle toggle is a `CLIENT_SIGNAL` whose only action is a "Shuffle is on" toast. So a shuffle here is ours to do in the client, and that is what youtube.com does too. | Measured 2026-10-14, anonymous, `sidecar/scratch/probe-playlist-shuffle.ts` on `PLgX4C330lEOe6u83vf-qZcv2UvuFdSpGv` (header 250 videos, 127 readable, two pages): three page reads started at rows 78, 29 and 16, with `params` `CNdEIE0=`, `CN4WIBw=`, `COEzIA8=`; three `/next` panels of 127 rows each, 115 of 126 neighbours consecutive in the playlist (the rest are repeated videos) in every one. The fourth `params` (`CKpJIE8=`, row 80) is in the `playlist-public-anon` fixture; the toggle is in `mix.json`. All three sampled starts fell on page one, which holds 100 of the 127 rows, so whether the server picks from the whole playlist is not shown. |

| F59 | **With the audio at load, mpv holds the whole open until the audio has opened, and `audio-add` after the duration did not.** The video-only URL used to play at once and the audio was added once the duration was known (F15), so a slow audio fetch meant a silent video. Measured 2026-10-24 on the bundled libmpv (`sidecar/scratch/measure-audio-hold.ts`, a local server holding the audio's first byte 3 s, `vo=null ao=null`): **at load**, `time-pos` stayed unset for 3.04 s, then ran with the audio decoder already up; **after**, the video was at 3.0 s when the audio joined. A dead audio URL (404) is not fatal at load, the video plays without it; one that *stalls* holds the open past the engine's 20 s duration wait, so `MediaKitEngine.open` retries once without the audio (video-only, logged) instead of failing. Video mode now attaches the audio at load like audio-only does (F42), which replaced the paused hold (`listenForAudio`, 5 s bound, `d3ce7f6`) and its reopen exemption (`be1df89`): the hold waited for `audio-params`, which mpv does not report again for a reopen of the same audio, so every quality switch sat out the whole bound. **It did not make opens faster, and the reason is that mpv opens the two streams one after the other, not side by side.** This entry used to say the open "ends when the slower of the two streams is there"; that would have been faster than the old sum, and opens got slower (3.6 to 8.3 s on real videos, against the video's 0.4 to 3.5 s plus 2.4 to 3.3 s for `audio-add`), so the inference was wrong. Measured 2026-10-25 in the same harness with the video's first byte held as well (`VIDEO_DELAY_MS`), audio at load, three runs each within 30 ms: video 2 s and audio 3 s, `time-pos` first set at **5.04 s** (parallel would be 3.0); video 2 s and audio 2 s, **4.2 s** (parallel 2.0); video 3 s and audio 0, **3.06 s**. The server saw the audio request only after the video's first byte left (the audio's held response left at 5.04 s, 3 s after the video's at 2.03 s). So the open costs the sum of the two first bytes, as it did before, and attaching the audio at load only moves where the wait is: nothing plays until both are there. Anything that wants the audio's wait gone has to start it before mpv does (`todo.md` 108). **A dead audio URL is not an error to mpv, so the engine looks for it:** with the audio at load, a 404 leaves the video playing from the first tick with `track-list` holding no audio entry (`audioTracks=0`), where a working one has `audioTracks=1` at the first tick with a running clock (the same harness, `AUDIO_STATUS=404`). `MediaKitEngine.open` reads that list from media_kit's `tracks` stream (an event, with a 2 s grace for the list to trail the duration) and reports `audioMissing`: a video keeps playing and the player says "No sound" with a retry that re-resolves the stream (issue #22's symptom, for the whole video); an audio-only open has nothing else to play and fails. The 20 s fallback above ends the same way. Untried: a live stream, and the stalled-audio retry in the app. |
| F60 | **A quality switch is `video-add`, a seek to where the clock is, and `video-remove`; the audio is the file mpv opens and every video is added to it.** Measured 2026-10-25 in the app on a real 4K60 ladder (`RILL_VIDEO_ADD_PROBE`, `ui/video_add_probe.dart`; `sidecar/scratch/measure-deselected.ts`, `measure-video-add.ts`). **(1) A bare `video-add … select` freezes playback at any non-zero position**: the added track is read from its own start (the mpv log shows its cached range at 0 to 8 s while the clock waits at 141 s), the clock and the audio stood still for 12 s and more, and only a seek revived them (a pause toggle, and adding without `select` then setting `vid`, did not). The first spike switched about 3 s in and could not see it. **(2) A refused URL is not an error in Dart**: media_kit's async command only logs it, the command returned normally after 5.0 s, so success is a new numeric `vid` observed (an event) and nothing else. **(3) A deselected track keeps downloading**: with the video as the file's own track, a switch left the original going at the full rate, past the size of its file; `video-remove` on it answers 0 and does nothing, so a switch from 2160p to 360p would have gone on fetching 2160p. An *added* track is removable and its download stops at once (flat from the removal in the harness). So a separate audio opens as the main file and `video-add` brings the picture (also what gives audio-only a stream to select at load without F42's `vid=no`), and every switch removes every added track but the new one, not just the one it replaced (a cut-short switch leaves its own). **(4) Done**: `MediaKitEngine.switchVideo` ends when the seek has, seen as `seeking` going true and then false, or the clock passing the target by 0.4 s, or `seeking` never going true and staying false 0.4 s after the command (an in-cache seek is over before an event can say so; the first version waited for the event and timed out at the open). This is the signal while paused, where the clock never moves: a paused switch took 3.2 s with the clock unmoved and the pause kept. **(5) Numbers** on the live ladder, first run then second: open 2.0 and 1.5 s (audio 0.3 to 0.7 s, then the video added); switches 1.3 to 4.4 s (height 360 to 720p60, vp9 to av01 at 720p60, **into avc1 (360p) 2.1 and 1.9 s, out of it 1.6 and 1.5 s**), each with the clock moving at 1.0 s per second afterwards, `avsync` within 1 ms and the new picture's size and codec in `video-params`; audio-only off and back with a quality picked while off: no tracks while off, the video back in 3.2 to 3.3 s at the picked rung; a URL that will not open: `refused` after 7.0 s (the command's own 5 plus a 2 s wait for the event), the old quality still playing. Against 4 to 18 s and a black cover for the reopen. **(6) Where it is not used, so the reopen stays the smaller fallback and the cover appears only there**: a muxed variant in or out (not measured: this ladder has none), a live stream, a variant whose audio URL is not the open one, an audio URL that would not open at the start (the video alone plays and the player says there is no sound, `audioMissing`), and any switch the engine answers `refused` or `unsupported` to. **(7) One at a time, the latest pick wins** (`PlaybackController._switchInPlace`): a pick made while one is in flight is kept, a later one replaces it, those between are dropped, and `engine.switchVideo` never has two in flight (a second reopen starting from the first one's zeroed clock was PR 27's bug). **(8) The URLs are as old as they were**: both carry `expire=` six hours out and the ladder is the original `playback.open`'s, as before; see `todo.md` 107. **(9) The seek goes to where the clock is when the add ends, not where it was when the switch began.** The old quality plays on while the new one's first bytes are fetched (up to several seconds), then stands still; the first version seeked to the position taken at the start and the clock jumped back by the whole wait (reported by hand 2026-10-25, with subtitles going back with it; the YouTube probe printed it for one switch of five and it was misread, because there the add is fast). The probe now serves local files with the new quality's first byte held 3 s (`RILL_VIDEO_ADD_PROBE_LOCAL`) and flags a clock that ends behind its furthest point: the old target gave **JUMPED BACK by 3.0 s**, the fix lands at 21.2 s after running 18.2 to 21.2 during the add. **(10) The switch still stops the picture and the sound for 0.8 to 2.6 s, and nothing tried inside mpv removes it** (reported by hand 2026-10-27: the old quality plays for about the second the add takes, then everything stops until the new one is in). From mpv's own log, "queuing seek" to "playback restart complete" for five switches on the live ladder: **2.4, 1.0, 2.6, 2.1 and 0.8 s**, audio included, because a restart waits for the first frame of the new video and every seek, even to the current position, is a network fetch (the read-ahead is about a second). The probe's own "clock stall" figure (0.5 to 0.85 s) was wrong against the log and was removed. Tried and rejected: **(a)** add the track unselected (`video-add … auto`), seek to the clock, select later, so the old quality plays through: the seek only repositions the demuxers of *selected* tracks (the log shows two seeks, the audio and the old video), the old video's own refetch took 2.9 s with everything stopped, the select then stood a further 1.5 s, and a rescue seek 2.0 s, so it was worse; **(b)** an `edl://` source as the added track, to start the new video at a future offset: `video-add` answers -12 for it in all three spellings of the gap (`sidecar/scratch/measure-deselected.ts edl`); **(c)** a keyframe-only seek, which lands up to a GOP behind the clock. What would remove it is the new quality already decoding at the right place before the picture is handed over, which inside one mpv does not exist: `todo.md` 109. The clock held through a reload (`open(keepClock: true)`) is separate and done. Not measured: a muxed rung, Narrator, a live stream with a separate audio. |
| F61 | **A members-only tile marks itself with a `badgeViewModel` the parser did not read, and the home feed carries a members shelf the parser flattens.** Measured 2026-11-10 on v0.26.0, signed in with an account holding several memberships, from the names-only dump (`SIDECAR_FEED_SHAPE=1`, `parser/feed-shape.ts`, Task 37 §1): 4 launches, 14 pages (4 first pages, 10 continuations), 401 tiles, no raw response left the machine. **(1) The marker.** Every one of the 39 members-only tiles carries `badgeViewModel {badgeStyle: BADGE_MEMBERS_ONLY, iconName: SPONSORSHIP_STAR}` with no text of its own, beside a `thumbnailBadgeViewModel` with `icon=PLAY_DISABLED`; the parser flagged **0 of 39**. `mapLockup` scanned `contentImage` only and `scanBadges` read `thumbnailBadgeViewModel`, `metadataBadgeRenderer` and the time overlay, never `badgeViewModel`. Where the badge sits inside the tile is inferred, not seen: the dump does not record paths, and in the burner fixtures (mix, playlist, watch) every lockup `badgeViewModel` is at `metadata.lockupMetadataViewModel.metadata.contentMetadataViewModel.metadataRows[].badges[]`, so `mapLockup` now searches the whole tile. Other `badgeViewModel`s on the page: `BADGE_DEFAULT`/`STAR_SHOOTING` (48, the "Top hyped" shelf), `BADGE_DEFAULT`/`PERSON_RADAR_FILLED` (20), `BADGE_PROMOTED` (3), none of them members and none now a pill. **(2) The shelf.** The first page of 3 of 4 launches (not the fourth) carried a `richSectionRenderer` > `brandVideoShelfRenderer` titled "Get more from memberships" between the 2nd and 15th tile: 12 `lockupViewModel`s as direct children, **no `richItemRenderer` wrapper**, every one with no view count, aged 6 days to 1 year, every one carrying the members badge (36 of 36 across the three launches). `brandvideoshelf` is a container, so the 12 became ordinary grid items. No continuation page carried it. **(3) One channel.** In the three launches with the shelf, one channel held 8 of the 12 shelf tiles and 2 to 3 more in the main grid (10, 11 and 10 of 91 first-three-page tiles); in the launch without it no channel had more than 5 of 128. The ordinal is per launch and not an id: that it is Linus Tech Tips is the user's reading, not the dump's. **(4) The app's own members shelf was empty for the same reason.** `FeedView(groupMembersOnly: true)` hoists items with `isMembersOnly` out of the grid into a shelf of their own (`feed_view.dart`); with the flag never set, nothing was hoisted, so the 12 sat in the grid and the shelf "showed no members-only stuff". All three reports have this one cause, and the flag fix alone restores the shelf, the pill and the grid. **(5) The other shelves** on the first page: `richShelfRenderer` "Shorts" twice (9 `shortsLockupViewModel`, stripped), "Latest YouTube posts" (12 `postRenderer`, ignored), and `brandVideoShelfRenderer` "Top hyped videos this week" (12 ordinary tiles, one per channel, flattened into the grid; the only other shelf whose tiles reach it). **(6) Not in the task, seen on the way:** a members-only video marked `BADGE_PROMOTED` sat in the grid of 3 of 4 launches (the same video, 2 months old, `mapped:video`, not stripped). Not measured: search, the subscriptions feed and the watch page for a members video (the dump is home only), and a members tile in a continuation of the shelf. The watch page's `VideoDetail.isMembersOnly` still reads `metadataBadgeRenderer` only, over the whole `/next` body (`todo.md` 112). |
| F62 | **Home shelves are two containers, and a shelf's category has to come from its tiles.** Measured 2026-11-11, names-only: the four `SIDECAR_FEED_SHAPE` launches of F61 re-read for every shelf-like renderer, plus the home, home-continuation and subscriptions fixtures. **Every shelf on a home first page was a `richSectionRenderer` holding either a `richShelfRenderer` (a `title`, tiles wrapped in `richItemRenderer`, a `showMoreButton`) or a `brandVideoShelfRenderer` (a `title`, a `sectionHeaderViewModel`, tiles as direct children).** No other shelf renderer appeared in 14 first-or-continuation pages: the four kinds F61 listed are all there is on this account, which says nothing about an account with news, Playables or "Because you watched" shelves. Around them, not shelves: `brandVideoSingletonRenderer` (a masthead, stripped), `adSlotRenderer`, and in the home continuation fixture a `chipsShelfWithVideoShelfRenderer` (chips plus a header, still a container). Classic `shelfRenderer` appears in the subscriptions fixture. **A Short tile is `shortsLockupViewModel`**: its id is `onTap.innertubeCommand.reelWatchEndpoint.videoId`, its title and view count `overlayMetadata.primaryText/secondaryText.content`, its thumbnail `thumbnailViewModel.thumbnailViewModel.image.sources`; it carries no channel or duration. **A post is `postRenderer`**: `postId`, `authorText`/`authorEndpoint`, `authorThumbnail`, `contentText`, `backstageAttachment.backstageImageRenderer.image`, `publishedTimeText` (whose first run links the post), `voteCount`. **Decided (`todo.md` 111): `parseFeed` takes `{shelves: true}` (`feed.home` only)**; a `richshelf`/`brandvideoshelf`/`shelf` container then collects its own tiles into a `Shelf {category, title, index, items}` and its tiles leave `items`. Shorts inside one become `VideoItem`s with `isShort`, posts become `PostItem` (a kind that exists only inside a shelf, so no other surface's `FeedItem` switch grows). Category is structural: all Shorts, all posts, all members-only, else `other`. The sidecar ships every shelf and the app filters by category. **The app (`feed_view.dart`, `shelf_row.dart`).** `FeedState.shelves` holds absolute positions: a continuation's page-relative `index` is moved past the tiles already loaded, and a fresh load clears them with the items. `FeedView` places each shelf between grid rows at the row boundary at or after the tile it follows, counting only the tiles that are displayed (`placeShelves`), because hiding a members-only video must not carry every shelf down the page. A `ShelfRow` is its own `FocusSurface` and builds every tile (a lazily built tile past the cache extent cannot be Tabbed to); a post opens in the system browser. **Per-category switches** (`shelf_visibility.dart`, shown in the account menu as "Home page rows" until Task 40 moved them to Settings › Feeds) default to members shown, Shorts hidden, posts hidden and `other` shown, which is what the app did before shelves were rows; a shelf is shown only when its switch is on, and the members shelf also obeys the global members-only preference. The home page no longer hoists members tiles out of the grid (`groupMembersOnly` is off there): YouTube's own members shelf is the shelf now, and hoisting too would show two members rows. Subscriptions keeps it. **Probes, 2026-11-12, a real signed-in run with Shorts shown:** `RILL_FOCUS_PROBE=feed` (140 stops) and `RILL_SEMANTICS_PROBE=1`, as two runs, 0 `Failed to update ui::AXTree` each. The first feed run was not clean in another way: nine stops in the Shorts row sat past the bottom of the window, because `FocusRing._scrollIntoView` handed each outer scrollable the control itself, and a vertical page measured a control inside a horizontal row against the row's axis, so the page never moved. It now passes each outer scrollable the scrollable just handled, with the control as `targetRenderObject`, as `Scrollable.ensureVisible` does; the probe then read 0 `OFFSCREEN`. The first nested scrollable in the app, so a new one is checked the same way. Not measured: a continuation page carrying a shelf (none did), a shelf of an unknown renderer, any account but one, a posts shelf (none was in the feed), Narrator itself started after the app (`todo.md` 87, closed). |
| F63 | **A promoted tile is a `lockupViewModel` like any other, marked by `badgeViewModel.badgeStyle: BADGE_PROMOTED`, and opening it fails.** Measured 2026-11-13 from the names-only dump (`SIDECAR_FEED_SHAPE=1`, now also written for the watch page's related list and its continuations, labels `watch-related` / `related-continuation`): the "Try YouTube Premium" card in the related list mapped as an ordinary video — no queue, no Watch Later, an id that is not 11 characters — and carried that badge style in all three related responses; the home pages captured in the same run had none. `playback.open` for it answers `STREAM_UNAVAILABLE` (every tier says "This video is unavailable"). A separate `backgroundPromoRenderer` node sits in the same list and is skipped as unknown. **Decided:** `VideoItem.isPromoted`, read by the style and kept out of `badges[]`; the app hides such tiles on every surface unless the "Promoted videos" switch (Settings › Feeds, default off; the account menu's Home page rows until Task 40) is on. Not measured: whether every promoted placement carries this style, a classic `videoRenderer` ad, any account but one. |
| F64 | **A session left in the WebView's jar is cleared when the login page opens, because the page only opens while the app is not signed in, so any session in there is one that does not work.** Reported 2026-11-17: after the stored session expired, the sign-in showed Google's account picker for a few frames, then "Checking with YouTube…", then the empty-feed message, and *Try again* did the same. Expiry is not a sign-out, so the expired session's cookies were still in the jar (F53's clear runs only on sign-out). The login page's first jar check (a page load, or the 2 s poll) found them complete before the picker could be used, covered the page and sent them; YouTube refused them, and *Try again* reloaded the same jar. It was not Google choosing the account. **The refusal is YouTube's, not an empty feed:** the degraded check now logs the home response's `mainAppWebResponseContext.loggedOut` (under the response context) and the renderer names it held (`describeEmptyHome`, `session.ts`), and the stuck session read `loggedOut=true` with a `feedNudgeRenderer` and no tiles, the same day. A valid account with an empty home page would read `loggedOut=false` and no re-login can fix that one, so the line is what tells the two apart. **The fix:** `LoginPage._start` reads the jar once the WebView exists (the jar needs a live webview to answer), clears it through `WebSessionCookies.clear` if it holds a session cookie and the app is not `authenticated`, and only then loads the sign-in page and starts checking (`_ready` gates every check until then, including the blank page's own load). The clear is sign-out's rule, so Google's trusted-device mark and the picker's list stay (F53): the picker lists the account, asks for the password and skips the second step. The button after a refused session is now *Sign in again* and runs the same clear, so it is a real second sign-in rather than the same cookies sent again. **The cost, accepted:** a jar whose session would have worked, under an app that is not signed in (the credential store unreadable at startup, say), now asks for the password instead of signing in without it. So does a session that YouTube would have honoured a moment later: `todo.md` 56 records a first sign-in answering `degraded` on 2026-10-01 where *Try again* then succeeded with no second login, and *Sign in again* now clears that session and asks for the password; the bounded retry still covers the first few seconds. And the clear is one DevTools call per cookie, about 8 s for 50 (measured 2026-11-17), with the page blank and the bar saying so. Cancelling still leaves the app as it was (no stored cookie written, the sidecar's session not replaced); only the WebView's dead session is gone. | Measured 2026-11-17, release build of this branch with the user's stored session: `loggedOut=true`, renderers `feedNudgeRenderer`, `richGridRenderer`, `consentBumpV2Renderer` and page chrome, zero tiles. Tests: `login_page_test.dart` (a stale jar is cleared and never reaches `signIn`; a sign-in after the clear goes through; *Sign in again* clears), each failing with the clear removed; `auth.test.ts` (`describeEmptyHome`). |
| F65 | **A video with several audio tracks played whichever dub had the highest bitrate; the original is marked structurally, by `xtags`, on every tier that carries tracks.** Measured 2026-11-22, anonymous, on `MLgrNktS67c` (todo 84's report, 21 tracks: the English original and 20 AI dubs), `q6fgVVmdpgY` (22: the original and 21 dubs uploaded by the creator), `XgIxwHvcszA` (21, AI dubs only) and `dQw4w9WgXcQ` (one track). **What a format carries.** `VISIONOS` (tier 1): every adaptive audio format has `audioTrack {displayName, id, audioIsDefault}`, plus `isAutoDubbed: true` on an AI dub and nowhere else, and `xtags` twice, agreeing on every format: as plain text in the URL (`acont=original:lang=en-US`) and as a base64url protobuf field on the format (repeated `{1: key, 2: value}`). `acont` took three values: `original`, `dubbed` (the creator's), `dubbed-auto` (AI). Each track has the same five itags (139, 140, 249, 250, 251). A single-track video's formats carry no `audioTrack` and no `xtags` at all. **The bug, reproduced:** the old ranking (DRC, channels, bitrate) picked Hindi, Malayalam and Tamil on the three multi-track videos, because a dub's itag 251 runs a few kbps above the original's (148535 against 142468 on `MLgrNktS67c`). **The default.** YouTube flags the original `audioIsDefault` on all three, under eight `hl`/`gl` pairs including an `hl` that has a dub (`de-DE`, `ar`, `bn`, `hi`, `es`); `hl` does take effect (the names come back localised: "Englisch (US) (Original)", "英語 (US)（オリジナル）"); `gl` was not checked. Default and original never differed, so nothing measured shows what happens when they do; the ranking reads `acont=original` first and the flag second. **Per tier.** yt-dlp (tier 4) already plays the original (`language_preference` 10 against −1 for every dub; its own pick was `251-20 en-US "English (US) original (default)"`); its URLs are `c=VISIONOS` and carry `xtags`, but it keeps **no track id**, so the tier lists the `ANDROID` response's tracks and matches its formats by `lang` and `acont`, which was one track each, and the same set as `VISIONOS`'s, on all three videos. `ANDROID`'s adaptive formats carry every track field and **no URL or cipher** (0 of 126 to 138), so only the field form of `xtags` is there. The itag 18 floor carries no track field, and its sound **is the original's**: the loudness envelope of 60 s from 0:20 correlated r=1.000 with the original's itag 140 on all three videos, and at most 0.24 with any dub. **Signing.** `VISIONOS` audio URLs carry no `n` and no cipher, so `sign()` passes them through: all 105 audio formats of `MLgrNktS67c` in 2.5 ms. What signing every track up front would really cost is the payload, about 1.2 KB per URL (25 KB at one per track); and two dubs' itag 140 URLs fetched as they were, with nothing added. So a track is signed on demand: `playback.open {preload: true, audioTrackId}` answers a source carrying it from the cached `/player` response (1 ms, live, after the first open's 190 ms). **The names.** YouTube's name for the original says so in every language measured, and the app draws its own *Original* badge, so `trackDisplayName` (`playback/audio-tracks.ts`) strips the eight measured wordings; one it does not know leaves the name whole. It is the only place a track's name is matched, and it changes only what a row reads. The `.4`/`.3`/`.10` suffix on the ids follows the kind but is only an observation and is not read. | `sidecar/scratch/task39-tracks.ts` (not committed: it writes raw responses to `scratch/out/`), run once per video; `sidecar/scratch/task39-live.ts` for the ladder afterwards. Tests: `audio-tracks.test.ts` (both `xtags` forms, the list, the names, the yt-dlp match), `playback.test.ts` "audio tracks, through the ladder" (fails with `trackRank` removed: `hi.10` plays), against the hand-built `test/data/player-audio-tracks.json`. Not covered: a multi-track video whose original is not English, an `acont` other than the three, a signed-in viewer's default. |
| F66 | **A frame cannot be read back through mpv while it plays 4K HDR; it can through the video plugin's own texture.** Measured 2026-12-10 on an i5-14600K and an RTX 5070, release build, anonymous (Task 41). `screenshot-raw video` converts the whole frame on the CPU while holding mpv's core: 7–9 ms at 1080p SDR, 10–17 ms at 2160p SDR, **170–178 ms on HDR** (1080p and 2160p). On 2160p60 HDR in 30 s: 0–1 dropped frames with no scanning, 94 at one grab every 5 s, 548 every 1 s, 1105 every 0.5 s, with the UI isolate's longest timer gap 228 ms against 46–49. 1080p60 SDR dropped none at any interval. Making mpv convert with `sws` (`sws-allow-zimg=no`, `sws-fast`, `sws-scaler=point`) gave 16 ms and 5, 32 and 65 drops, without tone mapping. **Reading the texture the plugin already renders** (GPU mipmaps down to at most 600 lines, then a staging copy) takes about 3 ms and, on 2160p60 HDR, dropped 0 at 5 s, 1 at 1 s and 0 at 0.5 s; with volume, pause and seek calls running, 9 drops and a 69 ms longest gap against 5 and 772 ms for the same calls without scanning (one stall, unexplained). It found the same bars as the full-size scan. **How black a bar is:** on the GPU read, inside true bars the brightest pixel was 11, the two lines at the edge 45, and the content next to a bar at least 52; the default threshold is 24. **Dark frames give false bars:** one- and four-sided "bars" were measured on frames with at most 0.24 of the picture lit, and the darkest true letterbox frame had 0.34. **Storyboards** found the same bars (within 1.5%, as is / with 2 px trimmed, 16 frames) 1/16 and 0/16 for the letterboxed film, 16/16 pillarboxed, 0/16 and 1/16 windowboxed, 11/16 and 0/16 with subtitles, 6/16 and 5/16 dark, 10/16 and 3/16 IMAX, 15/16 normal, 16/16 HDR: not a method. |
| F67 | **A channel page is one `/browse` whose tabs are named by their params, whose header counts have no units, and whose own tiles name no channel.** Measured 2026-12-20, anonymous `WEB`, raw (Task 42 §1), on a large creator with memberships, a second large creator, an artist, a podcast channel, a "Topic" channel, a 105-subscriber channel, an unknown `UC…` id and an unknown handle. **Header:** `pageHeaderRenderer > pageHeaderViewModel` on all six. Verified and artist are an image in the title's `attachmentRuns` (`CHECK_CIRCLE_FILLED`, `AUDIO_BADGE`), not a badge. The counts part reads `17M8K`: a person icon (`leadingIcon`), `17M`, a video icon (an attachment at index 3), `8K`; the words are only in its `accessibilityLabel` ("17 million subscribers, 8K videos"). The small channel has a pronouns part between the handle and the counts; the Topic channel has no handle, no subscribe button and only a video count; one large creator has `background` instead of `banner`. Anonymously the subscribe button is a `buttonViewModel` opening a sign-in modal. **Tabs** (`twoColumnBrowseResultsRenderer.tabs`): each `tabRenderer`'s `params` is a protobuf whose first field is the tab's path (`featured`, `videos`, `shorts`, `streams`, `shows`, `podcasts`, `playlists`, `releases`, `posts`, `store`); search is an `expandableTabRenderer`. The large creator had ten, the Topic channel only Home, the small channel `Videos | Shorts | Search` with Videos the default. **Home** is `itemSectionRenderer > shelfRenderer` rows (`horizontalListRenderer` of lockups), plus a `channelVideoPlayerRenderer`, a `recognitionShelfRenderer`, a `reelShelfRenderer` of Shorts and a Featured Channels row of `gridChannelRenderer`; a row's "view all" is a `VL…` playlist, a channel tab by `params`, or an engagement panel. **Videos and Live** are a `richGridRenderer`, 30 tiles a page with a continuation; sort is `Latest/Popular/Oldest` chips, each its own continuation, except on the channel with members-only uploads, where the first chip opens a sort sheet and `Members only` / `Public` are filter chips. **Playlists** sort through `sortFilterSubMenuRenderer` (a params reload); `SHOW` lockups there are `PL…` playlists, which the parser then shipped as videos. **Releases** are classic `playlistRenderer`s, **Podcasts** `PODCAST` lockups, **Shows** `gridShowRenderer`s, the Topic channel's albums `ALBUM` lockups. **Posts** are `backstagePostThreadRenderer > backstagePostRenderer`, the same fields as the home shelf's `postRenderer`; of 50: 23 one image, 18 `postMultiImageRenderer`, 7 `videoRenderer`, 1 `pollRenderer`, 1 none. **About** is one continuation (behind the description's "…more") holding `aboutChannelViewModel`: description, `artistBio` on the artist, country, `"17M subscribers"`, `"10,139,991,058 views"`, `"Joined Nov 25, 2008"`, `"8,053 videos"`, and links whose URLs are `youtube.com/redirect?…`. **Search** is `/browse {browseId, params, query}`, classic `videoRenderer`s inside the expanded tab, paged; it includes Shorts. **On the Videos, Live and search tabs every tile had `channelId: null`** (30 of 30 a page), against 0% in search, the watch rail, mixes and playlists and 100% only in Shorts shelves, measured over the fixtures the same day. **Handles:** `navigation/resolve_url` answered `@handle` (case-insensitively), `/channel/UC…`, `/c/…`, `/user/…`, a bare `/Name`, `m.youtube.com` and a percent-encoded handle with a `browseEndpoint`; `/@x/videos` adds that tab's params. **Not there:** an unknown handle is HTTP 404 `NOT_FOUND` from `resolve_url`; an unknown `UC…` id resolves, then `/browse` answers 200 with `alerts[].alertRenderer` of `type: ERROR` ("This channel does not exist.") and no `contents`. |
| F68 | **A sign-in expired within minutes because the jar was copied about a second too early; and only the WebView that signed in can renew a session.** Measured 2026-12-22/23 on one account, Windows 10, WebView2. **The binding.** Google ties the session to a key the browser holds ("Device Bound Session Credentials": the profile has a `Device Bound Sessions` database with an entry for youtube.com and one for google.com). The cookies it covers are `__Secure-1PSIDTS`/`__Secure-3PSIDTS` (one year) and `__Secure-1PSIDRTS`/`__Secure-3PSIDRTS` (ten minutes). **The cause.** The login page copied the jar as soon as `SAPISID` and `SID` were in it, at 23:55:24; Google re-issued `SID`, `*PSID`, `*PSIDTS`, `*SIDCC` and set `*PSIDRTS` at 23:55:25. The stored copy was refused by 00:17, while the jar still worked about 75 minutes after the sign-in with nothing renewed. Putting only the jar's `*PSIDTS` into the refused copy made it work; its `SID`/`*PSID` alone, or `*SIDCC` alone, did not. `*PSIDRTS` is not needed in a request. **After the wait.** A copy taken once the binding was done was accepted at 5, 12, 20, 30 and 40 minutes without being renewed, although the jar it came from had been. How long it lasts beyond that is not known, so the app renews every hour. **Renewing.** One request to `youtube.com/robots.txt` from a hidden WebView on the same profile; the whole step takes 0.1–0.6 s. The sidecar cannot do it: it has no key. **Three traps.** While YouTube's jar is short, `WebSessionCookies.read()` answers with `accounts.google.com`'s cookies, which look complete and have a binding of their own; one logged sign-in sent them, was refused, and retried with YouTube's unfinished ones. So the wait ignores a jar holding `LSID`, and runs again before a retry. The renewal's answer was lost for good when the sidecar was restarted at that moment (a video that would not open does that): `RpcClient.restart()` dropped the calls in flight without failing them, so their callers waited for ever; it now fails them like a sidecar that died. And the plugin's `Cookie.expiresDate` is in seconds on Windows, not milliseconds. |
| F69 | **A live stream took 4 to 20 s to open, or never did, because FFmpeg opens every quality in the HLS master before it plays one.** Measured 2026-12-23 through the bundled libmpv with media_kit's options, on 21 streams resolved anonymously; every one came back as `transport: "hls"`, one variant, with a `startTimestamp`. **The cause.** YouTube's master lists nine renditions (seven pictures, two sounds) and each one's playlist holds up to an hour of segments, 1 to 4.3 MB of text. FFmpeg's demuxer fetches and probes them all, one after the other, before mpv has a duration. Two news channels had none after 26 s, one stream needed 16 to 20 s, against the 20 s `MediaKitEngine.open` waits: "TimeoutException after 0:00:20". **A master listing one picture and its sound opened in 0.6 to 1.8 s at every height from 1080p to 144p** (3.4 s on the slowest stream), so the sidecar fetches the master and hands out one such playlist per height (`playback/live-manifest.ts`). **Not as `videoUrl` and `audioUrl`:** opened as two files, each starts at the segment it finds, and the sound was 0.24 s off on one stream of three; in one playlist it was within 0.06 s. **How it is loaded matters.** The playlist is a base64 `data:` address. mpv has no `data:` of its own, so it needs `lavf://` in front, and it refuses one that comes from a playlist ("Refusing to load potentially unsafe URL"), which is how `Player.open` loads everything; `Player.add` uses `loadfile`, which takes it. A file on disk works too but cannot be deleted while it plays: FFmpeg keeps it open. **Position and duration do not say how far behind live you are.** mpv calls the stream not seekable: a seek works only inside its cache, `duration` is how far it has read, and that stops when the cache is full, so a paused stream stops falling behind on paper. `LiveEdge` measures against the wall clock instead, and going back to live opens the stream again (0.9 to 1.7 s in the app). |
| F70 | **The waiting screen of a scheduled stream never opened it, because `video.info` never called any stream live.** Measured 2026-12-23 on a livestream and a premiere, recorded from 80 and 26 minutes before their start until a minute after it. `parser/video.ts` took `videoViewCountRenderer.isLive` for an object; it is a plain `true`, so `VideoDetail.isLive` was `false` for every live stream since the first commit. The app's tests were green because their stand-in sidecar answered `true`. **The watch page cannot tell either way:** the same `true` is on a stream still waiting to start ("38 waiting"), with no start time, only "Scheduled for Dec 23, 2026". `/player` can: `LIVE_STREAM_OFFLINE` with `videoDetails.isUpcoming` and the time as a number, and a `pollDelayMs` of 15000, which reads like how often YouTube's own player asks. `video.info` takes both facts from there. **The announced time is not when it starts.** Both were still waiting 10 s after it and on by 16 and 26 s after it, `/player` and `/next` changing together; neither had captions before or just after. The livestream's host had moved it three times in those 80 minutes, each time 10 to 35 minutes before the time it replaced, and the last time to five minutes *earlier*. The waiting screen notices that, a list does not until the time it was given: the search tile turned live 5 minutes after the stream did. YouTube's own search still sent it as "Upcoming" more than a minute after the start. **A tile of the newer kind gives its start only in words** ("Scheduled for 12/23/26, 5:05 PM", under a badge that says "Upcoming" in the ordinary style); the Subscriptions feed sends that kind, a channel's Home and Live tabs too (2026-12-24, three channels), and search the older one, with `upcomingEventData.startTime`. The nearest thing to a mark is that it has no length and is not live: 4 of 1 037 recorded video tiles, 1 of them scheduled. **A channel's Live tab lists the furthest start first** (all 9 channels with something scheduled there, 2026-12-24), so the next one is the last of them, and most of the tab can be scheduled: 20 of 30 tiles on one. **While it waits, `/player` can hold the host's trailer:** `playabilityStatus.errorScreen.ypcTrailerRenderer.playerResponse`, the trailer's own player answer as one binary string, under the label "Trailer". The livestream's was there until 16:53 and gone by 16:58, for its 17:00 start. It was 38 s long and upright (1080×1920), and opened anonymously like any video. The sidecar reads the trailer's id out of that string and nothing else; what the app does with it is §2.7. **To see all of it at will:** `tools/fake-live` puts a made-up YouTube under the real sidecar, with streams that start on time, late, early, or after being moved, with trailers, and with the page of the channel they are on. |
| F71 | **YouTube's stream server refuses every address some anonymous visitors are given, now on `VISIONOS`. It has F20's signature, under another flag.** Measured 2026-12-24 on `aqz-KE-bpKQ`, one open-ended request for each answer. 7 of 24 new identities got 403, for picture and sound alike. All 7 had `fexp=52227522` on their addresses, and none of the 17 that played did (`52227521`, its neighbour, was on three of those). The user's failure of the day before had it too, the only refusal in the 11 sessions of the logs kept. These are counts and not a rate: some of the runs ended at a refusal. All of it is about files. A live stream's playlist was served to an identity with the flag (a recording of 2026-12-23); whether its segments are is not known. **`/player` does not show it.** It says `OK` with the full ladder, so tier 1 does not decline, nothing falls to a lower tier, and mpv is the first to know. **Being somebody else clears it.** Asked again as the same identity, with a fresh answer, it was refused again (once here, 8 times of 8 in F20). The next new identity in the same process played 3 times of 4, and a new identity is all that restarting the sidecar ever gave. The whole of it was replaced each time; the visitor id alone was not tried. *Try again* did not even get a fresh answer: the sidecar keeps one for five minutes. Two earlier sightings fit. On 2026-12-21 one run was refused two different videos, a hover preview's among them, and on 2026-12-22 a restart did not help, which is what a second refused identity looks like. **Asking for the bytes another way does not.** A refused address serves the start of the file and refuses any request that reaches further: the first 11 MB of a 1.4 GB picture came, but not 1 MB from its middle, nor the whole file with its end named. Bounding FFmpeg's requests would only move the failure, as F10 found. That reads like the PO token requirement F20 turned out to be, now starting on this client, though a token does not clear it (F72). **There was nothing underneath.** `ANDROID` answered two public videos with no progressive format and no address at all, so there was no itag 18 floor (F9), and yt-dlp resolved as `VISIONOS` itself. F20's went from a quarter of the sessions to all of them in five days. If this one does the same, `IOS_PRODUCER` is what plays (F72). Unlike F20's, it shows from source as well as compiled. **In a log** it is `mpv could not open the stream (HTTP 403)`, then `new addresses (1 of 3); retry ok` or `failed`; the sidecar's `open` line ends in the addresses' `fexp`. What the app does about a refusal is in §2.3. To see one at will: `tools/fake-live`, `fakeRefuse1` and the three after it. |
| F72 | **The people the stream server refuses as `VISIONOS` (F71) are let in as `IOS_PRODUCER`, which is ladder tier 2 now.** Measured 2026-12-24 as two refused identities, kept so that every question was asked as the same people. The share had not moved since F71: 3 of 10 new ones were refused, again exactly those with `52227522`, which makes 10 of 34. **What plays.** `IOS_PRODUCER` is the client of YouTube Create, YouTube's app for making videos. Asked as the same person, it answers in about 65 ms with plain files, no cipher and no `n`: H.264 up to 1080p60, and AAC. An open-ended request, 1 MB from three quarters in, and the sound were each answered 206, for both people. **Its addresses carry `52227522` too**, so it is the client that is let in, and not the flag that is missing. **The release build plays them.** With one of the two put in the place of every newcomer, against the real YouTube, mpv was refused, then three newcomers were, and `IOS_PRODUCER`'s picture was up at 1080p 0.9 s after `VISIONOS`'s first answer; it played on through a jump to 70 %. YouTube sends it at twice the playback rate, as it does `VISIONOS`, and far seeks took the same on both, 0.4 to 3.8 s. Three more public videos answered one of them the same. One is made for kids, which `VISIONOS` calls `UNPLAYABLE`, so tier 2 plays those as well. An age-restricted one it answers `LOGIN_REQUIRED` like every other client, so no age check is passed by. Of a video in 22 languages it had the original alone. It has no storyboards and no captions, but `video.storyboard` and the captions are read from `VISIONOS`'s answer, which a refused person gets whole; what is missing is the source's own `storyboardTemplate`, which nothing reads. youtubei.js does not know this client, so its one request is written by hand (`executeAsProducer`). **What does not play.** *A PO token*, bound to the video id, to the visitor data as sent and decoded, and to the id inside it; on the address, in `/player` and in both: 403 every time. On an address that plays, the first of them did no harm (F49). *`TVHTML5`*, as yt-dlp asks it: files up to 2160p60 once their `n` is deciphered, but one of the two people was refused those as well, with a token or without. *yt-dlp itself*, 2026.08.19: it asked as `VISIONOS`, was refused like anybody, and handed the addresses on with exit code 0. By its source, newer ones ask as `TVHTML5` first, but only with a JavaScript runtime, which Rill does not bring. **What also plays, and is not used:** the HLS playlists in the refused `VISIONOS` answer itself, up to 2160p60, segments from the middle and the end included, and in the shipped libmpv at 1080p. They would be the way to more than 1080p once everybody is refused (`todo.md` 128). Two things speak against them: yt-dlp reports that `ANDROID_VR`'s were spared at first and refused within days (August 2026), and an ordinary video opened from such a playlist is what F23 undid. **In a log** it is `tier 2 (IOS_PRODUCER plain adaptive) → 1080p`. `test/network.test.ts` asks whether this client still answers. |
| F73 | **A control that has only a tooltip is not there at all for a screen reader on Windows.** Found 2026-12-25 on the title bar. With the keyboard on the menu, back or account button, the accessibility tree of the release build held no such item and none with the focus, while Enter there worked. **The rule is the engine's** (3.44.9, `accessibility_bridge.cc`). Whatever is no button, text field, heading, picture, link, checkbox, switch or slider and has nothing under it counts as text, and text with no label, value or hint is marked *ignored*. The tooltip is not looked at. An `InkWell` does not mark itself as anything, so `Tooltip` > `InkWell` > `Icon` is left out, its focus with it. An `IconButton(tooltip:)` is marked as a button, stays, and has the tooltip for its name. The engine puts a tooltip behind a label ("Back. Back" for a control that has both), so a control with a label keeps its tooltip out of the tree (`excludeFromSemantics: true`, `announce: false`). It does not pass on that a control is disabled either: the app says that itself (F74). **No test had seen it.** Flutter's own `labeledTapTargetGuideline` takes a tooltip for a label, and passed on the feed, a playlist and the watch page, with these buttons on each. `foundOnWindowsGuideline` (`app/test/windows_reader.dart`) goes by the engine's rule and has taken its place. **What else there was**: *Dislike* on the watch page, *Show/Hide queue* in audio mode, the creator's heart on a comment, the check mark of a verified channel (on the watch page, a comment and the artist card; on the channel's own page the heading carried it), and the caption colours in the player's menu, which had no name of any kind. All have one now. Most came out of looking after every frame of every widget test (one run, the hook is not kept), so a state that no test shows can still hide one. **In the release build**, on the made-up YouTube, Tab says "Toggle menu", "Back" and "Log in", each a button that has the focus; *Hide queue* is said too; Home has no "Back" to find; and a click on the back arrow while its tooltip is open, which once froze the tree (F51), left it whole. Read through MSAA, the one interface the shipped engine has; Narrator itself was not run. **Seen and left:** a `ShortcutTooltip` without `announce: false` around a control that names itself is an item of its own with the same name (the player's buttons), or gets behind the name of what stands before it (a comment ends in "Like"). Under a thousand views the short and the exact count are the same, and both are said. |
| F74 | **What can be pressed is read as plain text on Windows, unless it is marked as a button.** Found 2026-12-25 in the release build: the sidebar's entries, the search button and the row under a video had their names and were said as text, so nothing told a listener that they can be pressed. **The engine goes by the flags alone** (3.44.9, `SetRoleFromFlutterUpdate` in `accessibility_bridge.cc`): button, text field, heading, picture, link, radio button, checkbox, switch, slider, the first that is set. Anything else is text, or a group if something is under it. That it can be pressed does not count, and a `SemanticsRole` is not looked at. An `InkWell` sets no flag, and Flutter leaves the button flag off its own `MenuItemButton` everywhere but on the web. `Semantics(container: true, button: true)` around the `InkWell` does it, and `selected` and `expanded` come through beside it ("Home", button, selected). **A menu entry** is an item of its own, so there the flag goes inside, around its text. **A row with a switch or a tick box in it is that switch**: `toggled:` or `checked:`, and no `button:`, because that flag comes first and the item would be a button that is ticked. What is drawn in the row goes under `ExcludeSemantics` and `ExcludeFocus`. Without that, the player's *Audio Only* was a text with a nameless switch in it, and two Tab stops. **A name around a Material button is not its name**, because the button is an item of its own. The share dialog had *Copy*'s, and a group had those of the queue's X and *Show replies*. It goes into the button: on the icon, or on the spinner that takes its place while something is sent. **A `Slider`** says how far along its track it is unless it gets a `semanticFormatterCallback`: a caption size of 100 % was "20%". **Done 2026-12-25 and 2026-12-26**, after looking at every frame of every widget test (the hook is not kept). Marked: the sidebar, the search button and *Filters*, the row under a video, the account menu, the player's menu, the menus on tiles, the queue and *Subscribe*, the queue's header, the miniplayer, a channel's tabs, the share targets, the artist card's arrows, *Show/Hide queue*, *Full release notes* (a link) and yt-dlp's *Download*. Named as well: *Copy* and *Start at*, the queue's X, *Show replies*, the save dialog's ticks, the switches and sliders of the player's menu, the X of the search filters, the seek bar, and *Comment*, *Reply* and *Subscribe* while they are being sent. What needs an account has its reason behind its name ("Like. Sign in to rate videos"). *Like* says how many likes there are, in words. The queue's header says what a press does too, because Narrator may leave "expanded" out. *Not recording*, *Reduced quality* and *Checking for updates…* look the same and stay text: they are notices, with nothing to press. A channel's name beside its picture can be pressed with the mouse only and stays text too: the picture is the button. Said as the buttons that they look like, though nothing is behind them yet: *More*, the sidebar's *Playlists* and *History*, and the placeholders in the account menu and the player's. **Two faults came out of it.** Tab stopped at the nine switches on the overrides page while *Force Style* was off and the mouse could not press them. It passes them now, and their names say that it is off. And the player's menu itself, which swallows clicks so that they do not reach the video, was a nameless thing to press. **What holds it:** `foundOnWindowsGuideline` fails on anything that Tab reaches and that has no name or is read as text, and on a control that a press does nothing to and that is not switched off. A test for each place says what a listener gets there (`controlsOnWindows`, in the same file). **In the release build**, on the made-up YouTube and read through MSAA, these are there as said here: the sidebar, a tile's menu, the filters, a channel's tabs, the row under a video, the queue, *Hide queue*, the share dialog, the player's menu down to its overrides, and the miniplayer. A press through the accessibility interface does what a click does (the queue's header closes and opens, *Start at* and *Audio Only* tick and untick), with no `AXTree` error. Only seen in tests: the account menu, the save dialog, *Subscribe*'s menu and the comment box, which need an account, and the artist card and the two entries in the settings. Narrator itself was not run. **What is read can be pressed, or says that it is switched off (2026-12-26).** While the player's control bar had hidden itself its buttons were still read, and a press from a screen reader did nothing: `IgnorePointer` takes that press away together with the mouse's. So it was with a comment's *Copy link* until the pointer was over it. Both are under `IgnorePointerOnly` now (`widgets/ignore_pointer_only.dart`), which stops the pointer alone, and a press brings the bar back. And *Comment* with nothing typed, or the caption settings while *Remember caption style* is off, sounded like any other control, because the engine never looks at whether one is switched off. `RillBinding` (`ui/rill_binding.dart`) stands where every update passes on its way there and puts ", unavailable" behind the name. It does so for controls only, and only for one that cannot be pressed: what stands together can be one item, which is off as soon as anything in it is (a whole comment, while its reply is being sent). It never goes by the missing press alone, because Flutter takes them all away while a page comes or goes. **To check when Flutter is updated:** an engine that passes it on would say it twice. What looks like a control and has nothing behind it is text: a post without an address, the picture of a channel that YouTube does not name. In the release build, pressed through MSAA with the mouse at rest, *Pause*, *Mute*, *Theatre mode* and *Settings* did nothing before and work now. The 64 controls below *Remember caption style* say ", unavailable" while it is off, and stop as it is switched on. No `AXTree` error. **A link in a text is one item (2026-12-26).** Flutter makes an item of every link in a paragraph, in its place in the text. But a link cannot take the focus, so a Tab stop lies over it, and with a name of its own the stop was the same link again, as a button outside the text. The stop is silent now (`ExcludeSemantics`), and the paragraph says on the link's own item whether it has the keyboard. `LinkedText` (`widgets/linked_text.dart`) does this for every text with links: descriptions, posts, the About dialog, comments, and *Learn more* under "Comments are turned off". **To check when Flutter is updated:** it fills these items in anew, so whatever a newer Flutter puts into them is lost unless it is copied there. **Tab passed links by.** Those in a comment and *Learn more* had no stop at all. Those that come into view as a description opens had none, because the stops were measured after a build and nothing builds the text again while the box around it grows: they are measured after every layout now. And a link that wraps came before the one in front of it, because it goes on at the far left of its next line and the order went by place: Tab follows the text now. **A comment's text could not be selected**, with a `SelectionArea` around it: a bare `RichText` takes no part in that unless it is given the `SelectionRegistrar`. A time in a comment is said in words ("1 minute and 5 seconds") and copied as it is written. In the release build, a description with two links reads as text, link, text, link, text, Tab goes from the first link to the second and then to *Show less*, and a click, or a press through MSAA, opens them. Under a video, Tab goes from a comment's author to each time and link in it, also to one that *Read more* brings up, and to *Learn more* where comments are turned off. Enter, a click and a press through MSAA go to the time, Enter opens the other video, and after a double click on a word the menu offers *Copy*. No `AXTree` error. |
| F75 | **A VPN exit address can be throttled (`RATE_LIMITED`, "Sign in to confirm you're not a bot" through every tier) while `youtube.com` in a browser plays on it.** Measured 2026-12-31 on a flagged VPN exit: turning the VPN off played, turning it back on returned `RATE_LIMITED` across every tier (`VISIONOS`, `IOS_PRODUCER`, `yt-dlp`, `itag 18`), and switching to another VPN location played; `youtube.com` in a browser played on the flagged address throughout. The difference is that the browser runs YouTube's own bot check, while Rill resolves anonymously without one (§2.3). The throttle was caused by other traffic sharing the exit address, not by Rill: across the week's logs (2026-12-23 to 2026-12-30), Rill made 10 resolutions (`open=5, preload=5`) in the hour before the throttle started and at most 55 in any single hour that week (well below F20's ~180/hour). |

---

## 2. Component architecture

```
┌──────────────────────────────────────────────┐
│  Flutter (Windows, AOT native)               │
│  Presentation  HomeFeed · Watch · Queue      │
│  State         Riverpod controllers          │
│  Domain        pure Dart models (freezed)    │
│  Playback      media_kit / libmpv            │
└───────────────┬──────────────────────────────┘
                │ JSON-RPC over stdio (NDJSON)
┌───────────────┴──────────────────────────────┐
│  Sidecar (Node/Bun, single compiled binary)  │
│  youtubei.js   session · cookie auth ·       │
│                SAPISIDHASH · player fetch ·  │
│                signature + n decipher        │
│  Own parser    raw renderer tree walker      │
│  yt-dlp.exe    extraction fallback           │
└──────────────────────────────────────────────┘
```

### 2.1 youtubei.js is a session layer, not a parser

Because of **F2**, every InnerTube call uses `parse: false` and returns raw JSON.
youtubei.js is retained for exactly these jobs:

- session creation and cookie authentication
- `SAPISIDHASH` request signing
- JS player retrieval, signature and `n` deciphering
- request execution against `/youtubei/v1/*`

Renderer interpretation is **ours**. Do not call `getHomeFeed()`,
`.videos`, `.getContinuation()`, or any other typed accessor in production code.

### 2.2 Tolerant renderer parsing

The parser walks the raw tree, recognises known renderers, and **silently skips
unknown ones**. It never throws on an unrecognised type. This is not defensive
polish — F2 shows strict parsing loses real content on the live feed today.

Both generations are present simultaneously — measured 2026-08-01, and still
true: they interleave within a single response, split by item type. The
vocabulary itself lives in one place, `sidecar/src/parser/vocabulary.ts`, and
the table of which renderer carries what is in CLAUDE.md's "Renderer
vocabulary" section rather than repeated here, where a second copy drifted: the
2026-08-01 version of this table printed youtubei.js's typed spellings
(`ChipView`, `ContinuationItem`) where a `parse: false` response carries the raw
keys, listed `richItemRenderer` — a wrapper — as a tile, and keyed mixes on
their thumbnail view model, which every playlist tile shares. A view-based tile
carries its id on `content_id`.

Extract IDs by trying `content_id`, `video_id`, `videoId` in order. Never key
on a single field name.

### 2.3 Client model

| Purpose | Client | Auth |
| --- | --- | --- |
| Browse — feed, chips, search, playlists, history | `WEB` | cookies |
| Stream resolution — ladder tier 1 | `VISIONOS` | anonymous, server-issued visitor id |
| Stream resolution — ladder tier 2, for the people refused tier 1's addresses (F72) | `IOS_PRODUCER` | anonymous, the same visitor id |
| Stream resolution — tiers 4 and 5 (yt-dlp's metadata, the itag 18 floor) | `ANDROID` | anonymous |
| Caption-track fallback, a live stream's start time — not playback | `MWEB` | anonymous |
| Watch reporting | `WEB` | cookies |
| Age-restricted retry — not a ladder tier, only after the ladder declines with `AGE_VERIFICATION_REQUIRED` | `WEB_CREATOR` | cookie + PO token, both in memory, never a file (A12, F48) |

Per **F6**, playback reporting works from the authenticated `WEB` session using
its own CPN. There is no need to bridge a resolution client's CPN across
clients — issue two independent calls. This removes the cross-client CPN problem
entirely.

The resolution client is chosen per `/player` call, not per session: one
anonymous session serves every resolution client, and youtubei.js rewrites `context.client`
to the named client before sending (`session.ts` does it for `IOS_PRODUCER`, F72).
What that session must carry is a server-issued visitor id — **F5** puts tier 1 at 13/13 with one and 2/28
with a fabricated one, so `createSession` fetches one by default
(`generate_session_locally: false`).

The id is minted once per session and reused, not per open: **F14** measured one
surviving 28 resolutions across 38 minutes with no degradation. That is a lower
bound rather than a TTL, and it is why the retry below is written the way it is.

**The retry trigger is deliberately wider than `LOGIN_REQUIRED`.** Tier 1 mints a
fresh identity and re-asks once whenever the response is anything other than `OK` with
a non-empty adaptive ladder. F14 never saw an id expire, so nobody knows what an
expired one produces — and if it is not `LOGIN_REQUIRED`, a narrow gate would
never fire and stream resolution would stop working silently on a session that
still looks healthy. That is F7's shape again. The empty-ladder case is not
hypothetical either: F5's first reading was "0 formats on 3 of 4 runs", a refusal
that arrived as a shape rather than a status. A SABR-only response is explicitly
*not* an identity refusal — it is `OK` with a full ladder, and it belongs to
Phase 2. Cost of the broad trigger: one mint (~170 ms) and one `/player` call on
a genuinely unplayable video, before tier 1 declines as it would have anyway.

**Addresses that are refused are another matter, because only mpv meets that (F71).**
The app then says `refused: true` on its next `playback.open` for the video
(`protocol.md` §3.5), and the sidecar looks for addresses that do:

- **As somebody new.** The whole identity is replaced (`refreshIdentity`, which the
  retry above uses too): `/sw.js_data` hands out a rollout token, a device id and
  install data beside the visitor id, and youtubei.js sends all of them with every
  `/player`. Whether the visitor id alone would do was not tried. The cached answers
  go with the old identity, for every video, because it is the asker that was refused
  and not the video; only the `WEB` ones stay, which a watch is reported through.
  Each new identity is a new draw, and answered in 0.2 s, so up to three are tried.
- **Then as another client.** When all three are refused, `IOS_PRODUCER` answers as the
  last of them, up to 1080p (F72). Who was refused is remembered, by their context, so
  the videos after it go to tier 2 at once and nobody waits for mpv again. That lasts
  until an open is refused again or the sidecar restarts, and a newcomer that tier 1's own
  retry brings in between inherits it; at the share of 2026-12-24 it
  is fewer than one session in a hundred. A live stream stays with tier 1: it is a
  playlist, which they are served.

**The stream server is asked before the app is answered**, by every tier once an open
says `refused`: one open-ended request, dropped at its status. Two bytes would be
served to anybody, `/player` says `OK`, and yt-dlp hands refused addresses on. Only a
403 is a refusal. On anything else, no answer in 5 s included, mpv has the last word,
so the app still asks up to three times, restarts the sidecar once for each video, and
only then shows the slate. *Try again* and the "No sound" retry say `refused` too: what
they had did not play.

**F20's re-mint stays retired** (`bucket.ts`). It replaced the session for a flag on
the address, before anything had tried to play it. This goes by the refusal itself, so
it keeps no list of flags, and an open that nobody refused asks for nothing extra.

### 2.4 Playback

media_kit (libmpv) receives two URLs — video and audio — and merges them via
`audio-files` (`audio-add … select`, F15). The shipped options are in
`app/lib/ui/debug_constants.dart:22` (`request_size` and `short_seek_size`,
both 1 MB), not in `sidecar/src/playback/mpv-options.ts` (which is imported
only by `probe-playback.ts`). No local media proxy in Phase 1.

**Resolved 2026-08-02.** F10 left this open; F11, F12 and F13 close it, and the
answer needs none of the three options that were on the table.

- **`VISIONOS` is ladder tier 1.** F10 is a property of `c=MWEB` URLs, not of
  YouTube: tier-1 URLs answer ffmpeg's open-ended `Range: bytes=0-` with
  206 at every offset, answer a bare GET with 200, sustain well above the bar,
  and carry no `n` to decipher (**F11**; not for every identity any more,
  **F71**). `MWEB` stayed tier 2 at the time, on the reading that F10 constrains
  how its URLs can be *consumed*, not whether they resolve — until that reading
  ran out (below).
- **No proxy.** The chunking proxy F10 floated is adjacent to rejected
  alternative **A6** and is not needed: nothing has to reshape these requests.
- **media_kit's default DLL is retained.** The shipped build — mpv v0.36.0-403 /
  FFmpeg n6.0 — seeks `ANDROID_VR` streams 4/4 with no options at all, across
  five runs (**F13**). Vendoring a newer libmpv would mean owning a binary and
  an unexercised API-version surface to buy an option the app does not need.
- **`request_size` is set unconditionally anyway.** `stream-lavf-o=request_size=1048576`,
  wherever playback options are constructed. The shipped build accepts it and
  ignores it; on FFmpeg from Lavf 62.10.101 onward it is the difference between
  0/4 and 4/4 seeks (**F11**, **F13**). One option string covers both and makes a
  future pin bump a non-event.
- **Pin `media_kit_libs_windows_video` exactly.** The risk inverted: it is no
  longer that the pin is too old to work, but that a bump lands a modern FFmpeg
  and reintroduces the seek freeze. The constraint belongs in the Flutter app's
  `pubspec.yaml` as `media_kit_libs_windows_video: 1.0.11` — an exact version,
  not a caret range — with a comment naming F13 as the reason, or the next person
  removes it as stale. **Applied 2026-08-02 in `app/pubspec.yaml`**, with
  `pubspec.lock` committed and the resolved artefact verified against F12 from
  the built app (**F15**). See **F12** for what 1.0.11 actually ships; the
  package has not published since March 2025, so nothing is being forgone.

**`MWEB` left the ladder on 2026-08-19 (`c53fb54`), and nothing in the ladder
deciphers since.** Resolving is not the goal; playing is. F10 means an `MWEB`
URL refuses `Range: bytes=0-`, which ffmpeg sends by construction, so an `MWEB`
rung could resolve a video and still never play it — it was never a playback
path. The same commit replaced `ANDROID_VR` with `VISIONOS` at tier 1 (F11) and
moved the floor to `ANDROID`'s itag 18 (F9). The ladder is now `VISIONOS` →
`IOS_PRODUCER` → yt-dlp → itag 18, keeping the original tier numbers because code and
tests name them; `IOS_PRODUCER` has had `MWEB`'s old number since 2026-12-24 (F72).
It comes before yt-dlp whatever tier 1 declined for, a video made for kids as much as a
refusal: it answers in 0.1 s, yt-dlp in seconds. The price is that a yt-dlp which can ask
as another client (a newer one, with a JavaScript runtime; F72) no longer gets to serve
such a video above 1080p or with its other audio tracks. How many that is was not measured.

- **What it means for hard invariant 2.** `VISIONOS`, `IOS_PRODUCER` and `ANDROID` URLs
  carry no `n`, and yt-dlp runs its own transform. Every URL still crosses `sign()` or
  `adoptExternallyDeciphered()`, so the `SignedUrl` boundary holds — but the
  signature and `n` transform behind `sign()` runs nowhere in production. Only
  the network suite exercises it, by calling `tierPlainAdaptive` with `MWEB`.
- **What stays, on purpose.** The decipher path: it is the only proven one,
  `WEB` is already SABR-only, and Phase 2 may need it. F3's tripwire, which now
  watches the SABR rollout rather than a live tier. And `MWEB` itself, for two
  jobs that are not playback: the caption-track fallback (`protocol.md` §3.8)
  and a live stream's start time when tier 1's response lacks one.
- **What not to do.** Do not delete the decipher path, and do not put `MWEB`
  back as a playback tier; F10 settles the second.
- **A side effect worth knowing, since closed.** Task 04 §1 — the `/player`
  response and the deciphering script coming from different player revisions —
  had no production exposure while nothing deciphers, which is not the same as
  fixed. Fixed 2026-09-17: each response records the revision it was minted
  under, and the tiers compare it with the deciphering player before signing,
  refetching once or declining on a mismatch. `protocol.md` §3.5 has the
  mechanism.

Report watch events on a real cadence, not once at completion. A single
end-of-video ping is a weak training signal, and homepage fidelity is the
product requirement.

**Quality is switched inside mpv, never by reopening the RPC session** (F19,
`protocol.md` §3.5). All variants are signed from one `/player` response, so the
client reopens the media on the existing player and seeks back — no
`playback.open`, no second `sessionId`, and no second history entry for one
watch. It costs a visible stall (median 4.1 s to the picture moving, worst 12 s),
which is the measurement that keeps automatic frame-drop stepping out of scope.

**Audio-only mode toggles `vid`, it does not reopen the media — decided
2026-09-22.** The first implementation opened the audio URL as the primary
media in audio-only mode (`isAudioOnly ? variant.audioUrl : variant.videoUrl`),
which meant switching back to video was a cold reopen: duration wait, audio
attach, seek, picture wait — the full `switchQuality` path, measured at 6+ s.
The reverse direction (video → audio) appeared fast (~100 ms) only because
opening a single audio URL skips most of those steps.

The fix is to **always open the video URL** and toggle mpv's `vid` property:
`vid=no` stops video, `vid=auto` re-enables it. The playback position and the
audio stream are undisturbed either way, which is what makes this better than
reopening. `vid` is present in the shipped `libmpv-2.dll`'s string table (the
same scan hard invariant 8 requires), and the `setProperty` call is the same
write binding `stream-lavf-o` already uses — not a `getProperty` read, so hard
invariant 9 does not apply.

**Two sentences here used to be wrong, and were corrected 2026-09-22 by
measuring rather than reasoning.** They said `vid=no` left the demuxer reading,
and that both directions were therefore instant. Neither is true. `vid=no` is a
teardown: sampled through `demuxer-cache-state` across two 120 s phases either
side of the toggle, the video cache goes from 33.97 MB and ~1782 s of
read-ahead to `total-bytes: 0`, `fw-bytes: 0`, `cache-duration: 0`, and
`stream-pos` freezes to the byte (427,790) for the whole phase while `time-pos`
keeps advancing in real time. The harness is
`app/lib/ui/player/audio_mode_probe.dart`.

Two things follow from that, and they point opposite ways:

- **It does save bandwidth**, not just CPU — the premise of the feature holds.
  Measured on the real app over 242 s each, CPU fell from 11.8% to 5.3% of one
  core. The saving scales with the video's bitrate.
- **The directions are not symmetric.** Dropping the track is immediate;
  restoring it is a *cold refetch and re-decode* — **measured at ~5.0 s** on a
  96-minute 1080p video (`Gx8CPWxlsOc`), and observed as low as half a second
  elsewhere. So leaving audio-only raises `PlaybackState.isRestoringVideo`,
  which feeds the control bar's existing busy spinner; its grace delay means
  the fast case still shows nothing. Entering audio-only raises nothing.

**`vo-configured` is the only signal that says the picture is back — measured
2026-09-23, after shipping the wrong one.** The first version waited on
`widthStream` and the spinner never appeared once, because media_kit's cached
`width` survives `vid=no` untouched; so does the `VideoController`'s `rect`.
mpv's own `width` *does* clear, but comes back the instant the track is
re-enabled, a full 5 seconds before anything is on screen. Only `vo-configured`
tracks the picture: `no` for the whole audio-only phase, `yes` at the moment it
returns. `dwidth` lands ~2 s early and `video-bitrate` ~3 s late. It is
**observed, not polled** (`MediaKitEngine._observeVideoOutput`), so mpv
delivers it on its own event thread and hard invariant 9 holds.

**Do not re-derive any of this from network totals.** Windows' per-process I/O
counters do not see mpv's socket reads at all (10 KB of process I/O against
1.2 MB at the NIC over the same 20 s), and the system-wide NIC total carried
several times more background traffic than the signal — read alone it gives
the opposite answer, which is exactly what it did here before the probe
settled it.

Consequences:
- `engine.open` takes no `audioOnly` parameter. The engine remembers what
  `setVideoTrack` was last asked for, and `open` honours it: in audio-only mode
  the audio is attached at load and the video is never read (**F42**). The
  controller sets it *before* the open, so the first track after launch loads
  the right way too, and reconciles in either direction if the mode flipped
  while the open was in flight.
- The `audioModeProvider` listener in `PlaybackController` calls
  `_applyAudioMode`, which toggles the track and, in the restore direction
  only, waits for a picture.
- A quality switch reopens through the same `open`, so it keeps whichever
  mode is active with no second step.
- Because the cache is dropped rather than paused, bytes already buffered when
  the mode is enabled are **wasted** — up to the 32 MiB cap. Opening in
  audio-only mode reads no video at all (F42); toggling mid-playback cannot
  avoid it.
- **A restore is watched, because one can wedge — added 2026-09-25.** Rarely,
  leaving audio-only never finishes: "playing", position frozen, no picture or
  sound, and going back to audio-only resumes it at once. Cause unknown
  (`todo.md` 44). `_armRestoreWatchdog` samples the engine's cached state
  once a second, and after 15 s of playing without moving it toggles the video
  track off and on — the fix found by hand — then, if that wedges too, reopens
  the variant through the quality-switch path, once. The grace sits well above
  the restores measured here, because the recovery drops the video cache
  again and would make a merely slow restore slower.

**The 0:00 stall was this, and it is closed — 2026-09-24.** `todo.md` 43
described opens that succeeded everywhere and then never played, and guessed
they were not audio-only. They were only audio-only: a `vid=no` persisting into
the next load (F42). The one-shot watchdog `29230e9` added while the cause was
unknown stays, as containment for whatever else might stall an open; its
stderr line `rill: stream never started` is still the tripwire.

### 2.5 Authentication and the silent-degradation problem

Cookie auth is the only option: OAuth device-code no longer works against
YouTube, and `TV`-context feeds do not carry the web chip bar regardless.

**F7 is a first-class design constraint.** A degraded session returns HTTP 200
with an empty feed and no error. The sidecar must therefore:

- expose `auth.verify` — fetch home, count tiles, zero means degraded
- run it on startup and after any empty feed response
- surface a re-authentication prompt, never an empty homepage
- treat `logged_in` from youtubei.js as unreliable; it reflects cookie presence
  only

Login is a one-time WebView2 flow owned by the app, so no browser tab rotates its
cookies. **The WebView itself does, and the app follows it (F68, 2026-12-23).**
Google binds the session to a key that WebView holds, so the login page waits for
the binding before it copies the jar (`LoginPage._settled`), and a session found
`degraded` is renewed by one hidden request from the same WebView
(`WebSessionCookies.renew`) before anyone is asked to sign in again
(`AuthController._renew`). The renewed jar is used only if its `SAPISID` is the
stored one's: the jar sits beside each build's executable and the stored cookie is
per user, so the two can be different accounts. *Rejected: turning the binding off
in the WebView with a browser flag. It is a protection against stolen cookies,
Microsoft says not to ship such flags, and it is not needed.*

**A refused write is a dead session too, and says so in two ways** (2026-12-23):
HTTP 401 (`/like/like`, `/subscription/unsubscribe`), or HTTP 200 with
`loggedOut: true` in the response context and no `status` (`/subscription/subscribe`,
which used to be reported as done). `executeSignedIn` (`actions/shared.ts`) turns
both into `AUTH_REQUIRED`, the sidecar drops its last verdict and its cached home
page (`BrowseAuth.doubt`), and the app asks `auth.status` again
(`recheckAuthWhenRefused`).

**The sign-in page says so, because people expect the browser — added 2026-11-17.**
A website's "Sign in with Google" is one click because it is OAuth on top of the
browser's own Google session; here OAuth is closed (A4) and borrowing the
browser's session is the rotation this paragraph exists to avoid, so a sign-in in
the user's browser was asked for and declined. *Why sign in here?*
(`SignInHereToggle`, `ui/pages/login_page.dart`) sits in the status bar's one row
and opens three points under it (`SignInHerePanel`): why not the browser, that a
passkey or Windows Hello needs no password, and that Windows' passkey prompt names
`Msedgewebview2` (WebView2's
browser process makes the WebAuthn call, Microsoft-signed, and nothing in
WebView2 renames it — repackaging it would break the signature and read worse).
In the tree rather than an overlay, and the toggle shares the status row, so the
WebView is never resized by the hand-off, only by the user opening the panel. (A
first version put an always-visible sentence on a second row; two rows of grey
text under the page read as clutter, 2026-11-17.)

#### The WebView2 binding, decided by what it can read — built 2026-09-08

Task 22's stop condition was whether a Flutter Windows WebView2 package can hand
back cookies at all. It is a real fork in the road and the answer decides the
package:

- **`webview_windows` cannot.** Its method channel has some twenty methods and
  none of them reads a cookie; `clearCookies()` is the only cookie operation it
  exposes. `executeScript('document.cookie')` is not a way around that — every
  Google session cookie is `HttpOnly` and invisible to page script, which is the
  point of `HttpOnly`.
- **`flutter_inappwebview_windows` can.** It goes through the DevTools protocol:
  `Network.getCookies` for the read, `Network.clearBrowserCookies` for the
  clear, both against WebView2's default environment. CDP returns `HttpOnly`
  cookies, which is what makes the whole task possible.

So the dependency is `flutter_inappwebview` (6.1.5, endorsing
`flutter_inappwebview_windows` 0.6.0). It is used on one screen and renders no
app UI.

#### Completion is a cookie set, never a URL — 2026-09-08

The flow polls the jar every two seconds and on every `onLoadStop`, and treats
the presence of **`SAPISID` and `SID` together** as "worth trying". Not a URL
match: Google's redirect chain differs by sign-in method (password, 2FA,
passkey, account picker) and interstitials land on pages that look final and are
not.

`SAPISID` specifically, and not one marker among several — youtubei.js builds
the `Authorization: SAPISIDHASH …` header by hashing that literally-named
cookie. A jar carrying only the `__Secure-` variants produces a request with no
`Authorization` at all: HTTP 200, an anonymous feed, no error. F7's shape,
reached by a different road.

And the cookie set is only a **precondition**. Hard invariant 5 applies here as
everywhere: the flow hands the header to `auth.setCookie`, which fetches home
and counts tiles, and only a tile count above zero closes the window. A cookie
set by a half-finished flow leaves the user exactly where they were.

#### The login WebView must not load YouTube — crash, 2026-09-09

The first real sign-in crashed the app the instant it succeeded, and the crash
is worth recording because nothing about it points at its own cause.

`continue` used to be `https://www.youtube.com/`, so a successful login handed
the WebView the entire YouTube SPA to render — at precisely the moment
`login_page.dart` tears the WebView down. Windows Error Reporting caught it:
`0xc0000005` in `flutter_inappwebview_windows_plugin.dll` at RVA `0x7aff5`.
Disassembling the shipped DLL at that offset gives
`mov rsi,[r8]` / `cmp byte ptr [rsi+40h],0Bh` — a `std::get<flutter::EncodableMap>`
on an `EncodableValue` (index 11 is `EncodableMap`; the index byte sits at
`+0x40` because MSVC's `std::any`, inside `CustomEncodableValue`, makes the
variant that wide). The only unguarded call of that shape in the plugin is
`WebViewChannelDelegate::PermissionRequestCallback::decodeResult`.

So: the page asked for a permission, the plugin sent `onPermissionRequest` to
Dart and kept a callback, and Dart's reply came back after the native webview
had been freed. A use-after-free in the plugin's lifetime handling, reachable by
any caller that closes a webview while a page is still asking for things.

Three changes, in order of how much they matter:

1. **`continue` lands on `youtube.com/robots.txt`.** A few bytes of text that
   ask for no permissions, run no script and play nothing. The cookies are set
   by the `SetSID` bounce before that target is reached, so detection is
   unchanged. This removes the trigger rather than racing it.
2. **Every permission request is denied synchronously.** There is then never a
   pending reply to outlive the page — and a login WebView with no permission UI
   has no honest answer but no anyway.
3. **The WebView is stopped and parked on `about:blank` before the route pops.**
   This narrows the window rather than closing it; the defect is the plugin's,
   and a caller can only stop feeding it.

Worth knowing for the next Windows plugin that owns a native view: a crash like
this leaves no application log at all, because stderr goes nowhere when the app
is launched from a shortcut. The evidence was entirely in WER
(`Application Error` event 1000, plus a minidump under `%LOCALAPPDATA%\CrashDumps`).
**That minidump contains the session cookie in process memory** — it is a
credential artefact under §5's rule, and should be deleted rather than kept or
attached to a bug report.

#### Where the cookie lives, and what that actually is — 2026-09-08

`flutter_secure_storage`, as Task 22 §5 requires. What that maps to on Windows
is worth writing down, because it is not what the task assumed: as of
`flutter_secure_storage_windows` 3.1.2 it is **not DPAPI**. The plugin generates
a 16-byte AES key, stores that in Windows Credential Manager (`CredWriteW`,
`CRED_TYPE_GENERIC`), and writes values AES-GCM-encrypted to a file in the app's
data directory. So the credential store holds the key and the app directory
holds the ciphertext.

That also happens to be why it works at all here: Credential Manager's blob
limit is 2560 bytes and a real YouTube cookie header is routinely larger. A
version of this plugin that wrote the value straight to `CredWrite` would fail
on a real session.

### 2.6 Hover previews

**Revised 2026-08-11.** Hovering a tile plays the real video, muted, in the
tile. The goal is watching from the feed without opening anything.

Per **F8** a feed *response* carries no preview media — 0 mp4/webm URLs across
nine captures — so the stream is resolved the same way any other playback is,
through `playback.open`. F8 constrains where preview media comes from, not
whether video previews are possible.

- **One shared preview player, never one per tile.** The player moves between
  tiles; only one video ever decodes.
- **It is a second player, separate from the shell's.** The shell's holds a
  paused video's position and its texture, and opening media on it would destroy
  exactly what the suppression rule below protects. Created lazily, on the first
  preview that actually starts.
- **~800 ms hover delay**, longer than a sprite preview would need, because this
  one opens a video stream and only a hover somebody meant should do that.
- **Suppressed while a video is playing**; a paused one does not suppress. Two
  decoders and two soundtracks is not a preview, it is a competition. Playback
  starting takes a running preview down.
- **Muted, at 720p or below** (F16: 2160p60 dropped 16–29% of frames on an Intel
  iGPU at full size, and a thumbnail has none of that budget).
- **Static thumbnail until the first frame.** Mounting the surface while mpv
  loads paints a black rectangle, which reads as a broken tile.
- **Past 30 s it stops being a preview** and is reported as a watch. See
  `protocol.md` §3.7.
- **When the video ends, the preview deactivates** — thumbnail back, mute
  toggle gone, Watch Later and Add to queue back — exactly as if the pointer had
  left, and without looping or restarting under a pointer that never moved. It
  is the same teardown call, so the two paths cannot drift apart.

**Sprite sheets were the previous decision and are not a fallback.** Three
reasons, all measured:

1. Level 0 is 100 frames spread across the whole runtime, so consecutive frames
   are ~6 s apart. Animating them to cover the gap before video starts scrubs
   ~25 s forward and then cuts back to 0:00 — it cannot bridge anything, and
   holding frame 0 still is just the thumbnail.
2. Videos carry zero storyboard levels unpredictably (`jNQXAC9IVRw`,
   `uQ0LGwPBC2c`, and others in the live feed), so a sprite fallback is absent
   exactly when it would be needed.
3. YouTube shows nothing when a stream will not resolve. Matching that is
   simpler and more familiar than a degraded animation.

So the answer to "suppressed, unresolvable, or not yet decoding" is the static
thumbnail, in all three cases.

The sprite machinery is kept, wired to nothing, as the **scrubber's** input —
one frame at a pointer position is what its ~6 s spacing is actually good for.
`video.storyboard` and its substitution were measured against real responses and
verified by fetching, and re-deriving that would be expensive.

Previews have a CC toggle (`hover_preview.dart:toggleCaptions()`,
`media_tile.dart:508–520`). They fetch with `allowFallback: false`, so a hover
never pays for the MWEB fallback's second `/player` — the button appears only
when the cached tier-1 response carried a track list. The original note (before
Task 18 landed captions) read: "There is no CC button on a preview. Captions do
not exist anywhere in this app yet; they are their own task."

### 2.7 Player controls

The shell player's overlay. Four decisions here are not obvious from the code and
were each corrected once, so they are written down rather than left to be
rediscovered.

**Theatre grows sideways only.** The player keeps the height it has in the
ordinary layout and spans the full content width, so a 16:9 video gains larger
side bars and everything below it stays where it was. The other reading of
"expands to fill the content area" — filling the viewport's *height* — was built
first and is wrong: on a 2560×1080 window it is a player nearly three times as
tall as before, and the description and related rail leave the screen. Theatre is
also what drops the page to one column, so the rail moves below the player rather
than being squeezed.

**Previous and next are absent, not disabled, when there is nowhere to go.** The
queue stops rather than wrapping, and an ordinary video has no queue at all — so
a disabled pair would be two permanently dead controls on almost every video.
They appear exactly when a playlist, mix or queue has given them a destination.
`Shift + P` / `Shift + N` fire either way, so the keyboard is not the thing that
disappeared with the buttons.

**A quality switch covers the video in black until the picture is back.** The
switch reopens the media inside mpv, which starts the new stream at zero and only
then takes the seek back — so an uncovered switch shows black, then one real
frame of the new stream from position zero (on most uploads, the thumbnail), then
the resumed picture. The middle third reads as a bug. `isSwitchingQuality` is
therefore held until the position returns to where the user was, not until the
calls have been issued; F19 measures those as 4.1 s and 0.3–0.7 s respectively,
which is the whole gap the cover exists to fill. A frozen last frame
(`Player.screenshot()`, which media_kit runs in a background isolate) would read
as a pause rather than a reload and is the obvious upgrade; black is what is
built, because it cannot fail and adds no mpv call to a transition that is
already stalling.

**The displayed position is held across a quality switch, and so is the reported
one — and the duration is held with it.** A reopened media reports position
*and duration* zero until the seek back lands, so for the seconds F19 measures,
mpv is telling the truth about a stream nobody asked for. `PlaybackState.hold`
carries both; the scrubber, the clock and the mini-player's bar all prefer it, in
the order *drag > hold > stream*. **They are one object rather than two nullable
fields because holding half of it is worse than holding none**: with the position
held and the duration not, the scrubber's range collapses to `max(0, 1) = 1 ms`,
a held 3:00 clamps into it, and the thumb pins to the **far right** for half a
second — which is what shipped in the first attempt at this. The seek clamps read
it too, or `J` near the end and the `0`–`9` deciles go dead for the length of a
switch. **`playback.report` prefers it
too**, and that half is not cosmetic: without it a switch posts a position of
zero to the account's history, telling YouTube the viewer went back to the start
— the load-bearing call whose failures only ever surface as a homepage that stops
resembling the account. **The hold is not a freeze**: every seek in the app goes
through `PlaybackController.seek`, which moves the hold with the user, and the
wait that lifts the cover re-reads the target on every position event rather than
capturing it — otherwise scrubbing *backwards* mid-switch leaves the cover up
until the 25 s deadline, still waiting to pass a point the user has just chosen
to be behind. Note where this does *not* live: the sidecar has no idea where
playback is. It resolves URLs and receives reports; position is mpv's, through
`player.stream.position`, and there is nothing upstream to pause.

**One spinner for every kind of waiting, after a 250 ms grace period.** mpv
buffering, a quality switch, and the initial load are the same thing to a viewer.
The signal is media_kit's `buffering`, which it raises from **`core-idle`** as
well as `paused-for-cache` — that matters, because F18 measured seeks as ~95%
`core-idle` with `paused-for-cache` at **zero in all 75 samples**, so a spinner
keyed on cache starvation alone would never appear on the thing that actually
makes anyone wait. media_kit suppresses the `core-idle` a `pause` raises, so a
deliberate pause shows nothing. The grace period is what keeps a fast seek from
flashing a spinner for two frames, which reads as a glitch rather than feedback.
**Known gap:** F18's long-pause resume penalty (0.5–2.3 s) touches neither
property, so nothing fires for it and there is no signal to hang it on.

**The spinner carries a `Key`, and it does not work without one.** It is the only
child of the controls `Stack` that owns `State`, and the quality-switch cover
above it comes and goes. Flutter's list diff scans forward while widgets match,
scans backward from the end, then rematches everything in between **by key
alone** — unkeyed children in that middle range are discarded and inflated fresh.
The cover appearing breaks the forward scan at index 0 and the quality menu
breaks the backward scan, which puts the spinner squarely in the middle: unkeyed,
its `State` was destroyed and its grace timer cancelled at the exact moment a
switch began, so the spinner could never appear for the case it was written for.
Diagnosed by tracing `initState`/`dispose` — a second `initState` ran before the
first `dispose`, which is the signature of this rematch and not of an ordinary
rebuild.

**The volume slider opens on hover and takes room in the row.** It sits between
the mute button and the clock, so opening it pushes the clock and everything
after it to the right rather than floating over them — a clock you cannot read
while changing the volume is a worse trade than a clock that moves. It closes on
a 200 ms delay, because the pointer travelling from the speaker to the slider is
briefly over neither and an immediate close would collapse it out from under a
pointer heading for it. The slider stays mounted at width zero rather than being
swapped out, so open and close are one continuous motion.

**The bar's background is a gradient, not a wash.** A flat scrim darkens a band
of the picture and ends on a hard horizontal edge; a ramp from 50% at the bottom
to nothing at the top has no edge to notice and puts the density where the
controls actually are. Fullscreen adds the same gradient mirrored at the top,
carrying the title and channel — fullscreen hides the watch page, which was the
only thing on screen that said what was playing.

**The caption button is live or absent, never disabled.** When `captions.list`
has answered and the track list is non-empty, the button toggles captions
(`controls.dart:628–646`); when the list is empty, the button is omitted
entirely — not disabled. The original policy (before Task 18) was a disabled
button as placeholder; Task 16's gap was reversed by the user's request.

**The theatre icon reports state; every other icon reports action.** Theatre has
no glyph anyone recognises, so the icon is more useful as a status than as an
instruction. Fullscreen keeps action semantics beside it, because
`fullscreen_exit` reads as a verb in a way the crop icons do not. The
inconsistency is deliberate and confined to this one control.

**`i` and the mini-player button pop the route rather than entering a mode.** The
mini-player is already what the shell draws whenever something is playing and the
watch route is not on top, so going back to wherever the user came from *is* the
feature — and it lands on the previous page rather than a fixed one. Fullscreen
is dropped first, or popping would leave the window borderless over the monitor
with a feed in it.

**One flex child between the control bar's clusters.** `Flexible(clock)` followed
by a `Spacer()` leaves the right-hand cluster hundreds of pixels short of the
right edge: both are flex 1, `Row` gives each half the free space, and the loose
`Flexible` returns what the clock does not use — to the *end* of the row under
the default `MainAxisAlignment.start`, not to the `Spacer`, which has already
been sized. One `Expanded` holding a left-aligned clock has no share to return.

**A player with nothing to play disables its scrubber and its play button —
decided 2026-09-26.** A premiere, a members-only video, a rate limit and a plain
failure all end in `PlaybackState.error` (`isUnplayable`), with the engine stopped
by `_failOpen`. (A premiere's trailer is something to play: the controls work while it is
on screen.) The controls used to stay live regardless: a click or Space
reached an engine with no media, and the bar could be dragged along a track with
no duration. The `Slider` is now disabled — no thumb, no hover growth, no bubble —
and so is play/pause. **Previous and next are not**: skipping past a video that
will not open is exactly when they are wanted. What covers the keyboard, the media
keys and a click on the picture is `PlaybackController` itself: `togglePlayPause`,
`setPlaying`, `seek` (and so `seekBy` and `seekToFraction`) and `stepFrame` return
without acting while `isUnplayable`, because none of those has a disabled look to
show. The mini-player's and the taskbar's play buttons are disabled to match.
**The slates keep clear of the bar.** The control bar is drawn over them, so they
start `playerControlsClearance` (76 px) up from the bottom rather than the 20 px
they were laid out with before the bar was drawn over them — the members-only
"Join this channel" button sat behind the progress bar. A test measures the
button against the bar's top instead of trusting the number.

Tile action buttons (Watch Later, Add to queue) come from
`ThumbnailHoverOverlayToggleActionsView` and the associated
`AddToPlaylistCommand` / `PlaylistEditEndpoint` in the feed payload.

#### Controls outside the window — built 2026-09-24

Two surfaces control playback without the window in front, and each answers a
different hand. **The system media flyout** (`smtc_controller.dart`) answers
the keyboard's media keys. **The taskbar thumbnail toolbar**
(`taskbar_controller.dart`, `ITaskbarList3::ThumbBarAddButtons`) answers a
pointer on the taskbar: like, previous, play/pause, next and dislike under
the hover preview. **Play/pause is in the middle, with the two ratings at the
ends — decided 2026-09-24.** The first version had no dislike, as used far
less than like; it came back as the counterweight that centres play/pause.
Like and dislike are disabled when signed out, with the reason as their
tooltip, the rule of the account-gated controls below.

- **Every button goes through the on-screen control's own entry point** —
  `PlaybackController.previous`/`togglePlayPause`/`next`, and `rateVideo` in
  `account_actions.dart`, which the watch page's rating buttons call too. A
  second copy of the rating logic is how the two would come to disagree.
- **One artwork resolver, `nowPlayingArtProvider`**, read by the flyout and
  by the audio-only layout: the song's cover, else the video's poster, else the
  tile's thumbnail. Never YouTube's stock no-art square (F43).
- **`windows_taskbar` is vendored** (`third_party/windows_taskbar`, 1.1.2) for
  two fixes marked `rill patch`. It never freed the icon handle `LoadImage`
  returns, one leak per button per update, and this app updates on every
  play/pause against a 10,000-object cap per process; measured after the fix,
  40 updates left GDI objects at 19 and USER objects at 44. And a failed
  first add still marked the buttons added, so every later call updated
  buttons that never existed and the toolbar never appeared.
- **The buttons exist from startup, and nothing playing is all of them
  disabled, never none — measured 2026-09-24.** A flyout opened before the
  buttons were first added keeps showing none: hover the taskbar, then play,
  and `ThumbBarAddButtons` returned success while the flyout stayed empty,
  across reopenings, until something re-laid out the taskbar (another app
  starting). Opened *after* the add, the same flyout shows them and follows
  every later update live. Adding them only once something played therefore
  made an empty toolbar the ordinary first experience. The first add at
  startup usually lands before the window is shown and fails, so it is retried
  every 2 s.
- **The toolbar lives in Explorer's process, so nothing in ours can see it.**
  The first success logs `rill: taskbar toolbar ready`, a failure that
  outlasts the startup race logs, and that is the whole of the evidence a
  release log holds. A button press arrives as `WM_COMMAND` with `THBN_CLICKED`, so
  the click path can be driven without Explorer by posting that message to the
  window (command id `40001` plus the button's index). **The buttons
  themselves are visible to UI Automation**: the flyout
  (`TaskListThumbnailWnd`) holds a `ToolbarWindow32` whose buttons carry the
  tooltips as names and the disabled state as `IsEnabled`, which is how the
  states above were read while it was open — a control app's flyout (MPC-HC)
  confirmed that an empty tree means no buttons, not an unreadable one.
- **While a video loads, play and both ratings are disabled and previous and
  next are not — decided 2026-09-24.** Skipping through tracks without waiting for
  each to load is what those two are for, and a load that never finishes must
  not trap the listener on it; they are disabled only at the ends of the
  queue. The ratings stay disabled until the watch page's data says how the
  video is already rated, because until then a press could only guess which
  way to toggle. A disabled button keeps its ordinary icon and Windows dims
  it; dedicated faded icons, dimmed again by Windows, were too faint to read.
- **The icons' sources are the SVGs in `app/assets/icons/taskbar/`**, started
  from Material glyphs and redrawn by hand; `app/tool/gen_taskbar_icons.py`
  renders each to a multi-size `.ico` in `app/assets/taskbar/`. The PNGs beside
  them are not read: they are cropped to the icon, so they have lost where it
  sits in its square.

#### Chapters on the progress bar — built 2026-09-26

The scrubber is one segment per chapter, the segment under the pointer grows,
and a bubble above the pointer names the time and the chapter. The code is
`ui/player/scrubber_chapters.dart` (geometry, mapping, growth, bubble) plus
`_Scrubber` and `_RillSliderTrackShape` in `controls.dart`; every size in it is
`ScrubberMetrics`, in one place, because they are tuned by eye.

- **The `Slider` stays.** It is what carries focus, keyboard and semantics, and
  what the tests find. Only what it paints changes — the track shape draws the
  segments — and what surrounds it. Seeking is untouched: still on release, never
  during the drag (F15).
- **Segments are painted from the real track rect.** A chapter is a fraction of
  the duration, so the time-to-x mapping stays linear and the thumb and the buffer
  cross a boundary without noticing it; the gap is carved out of the two segments
  either side of it, so nothing shifts. A segment too narrow to afford one is drawn
  gapless, so an hour of short chapters on a small window degrades to a plain bar
  rather than to slivers. The bar with no chapters is the same code with one
  segment, and grows on hover the same way.
- **Only the ends of the bar are rounded** — the first segment's left corners,
  the last one's right, all four for a bar of one. The segment is clipped to its
  shape, so the three layers inside stay plain rects and the position crosses the
  curve without knowing it is there. `ScrubberMetrics.endRadius` is 1.5 at rest
  and 2.75 on hover, animated with the growth. Skia scales a radius down to half
  the height (2 and 3.5 px), so a larger one reads as a semicircular end. The
  plain track — a live stream, or a bar whose duration is not known yet — is a
  separate path and is not shaped this way.
- **The duration is `hold?.duration ?? engine.duration`, the one `max` is built
  from** (above), so the segments and the thumb cannot disagree in a quality
  switch. A zero duration draws the plain track.
- **A chapter list that is not a segmentation draws none, and names none:**
  fewer than two, starts that do not strictly ascend, a first chapter more than
  ten seconds in, or a start at or past the end. Time before the first chapter
  belongs to the first segment. All chapters `VideoDetail` carries are used,
  including the ones the sidecar parsed from the description (§2.12).
- **A live stream — `durationMs` null — has no segments and no bubble.** Its bar
  is a moving window, not a timeline. The clock already calls any source without a
  duration live, and this follows it, not just the ones with a `startTimestamp`.
- **The live clock counts from the wall, not from the engine** (issue #58, F69). Live:
  how long the stream has been on and a red dot; behind: `-0:13` and a grey one; a 24/7
  station has no clock while live, and neither has a stream on for more than a day, because
  YouTube labels most round-the-clock streams LIVE. It is behind from 1.5 s, and "live" is where the open
  started, some 15 s after the broadcast. LIVE is always a button, so the keyboard does
  not lose it as it is pressed; the ticking number is kept from the screen reader, and the
  button's name says which of the two it is. Every open of a live stream is a new timeline,
  so a quality switch, an undo and a restored session land on live, never on an old position.
- **A scheduled video is asked about around its start** (`data/scheduled_starts.dart`, F70):
  one timer for the soonest start in a list, `video.info` for that video, then six more
  looks over about 40 minutes if the host is late. It lives on the controller of a feed or of
  a channel's page, not on the tile, because a covered page is frozen; a channel's Home and
  Live tabs hold the same streams, so it lasts from tab to tab. The timer never runs longer
  than five minutes, because it does not count sleep.
  - **A tile that gives its start only in words is looked up for it once**, at most ten to a
    page: from the top, but on a channel's Live tab from the bottom, where the next to start is.
    A long list that is mostly tiles without a length is taken for a layout that is not read
    right, and left alone, except on that tab, which can be mostly scheduled.
  - **The premiere slate has one too**, and opens the video; it looks before the start as well,
    because a host goes on early or moves it, from every five minutes far from it to every
    15 s around it. Its captions are asked for again when it starts. A scheduled or live
    video's details are fetched again each time it is opened: "40 waiting" is a moment's, and
    stayed under a stream that was on.
- **The host's trailer plays while a scheduled video is waited for** (2026-12-23, F70). It starts
  by itself, once, **without sound**, and the stream still opens with sound: the user's choice.
  When it ends the thumbnail is back, with *Play trailer*; when it is withdrawn, without. It does
  not start by itself in a restored session, which opens paused, nor in audio-only, which has no
  picture.
  - **It never becomes the video.** `PlaybackState.item`, `source` and `sessionId` stay the
    scheduled video's, and it is opened as a preload, which has no session. That is what keeps it
    out of the history, the queue, the saved session and the page's title, so there is no list of
    places that must skip it. The price is that the engine's clock and shape are not the video's
    for that time: whatever reads them as such asks `isUpcoming` first (`currentPosition`, the
    chapters, the sleep timer), and the page stays 16:9, or it would change shape twice.
  - **Its silence is `PlaybackEngine.setMuted`, not a volume of 0**, which would be the viewer's
    volume from then on. The volume controls show 0, and anything that asks for more sound ends it.
    The flag is cleared right before the stream's own open and not as the trailer stops, or the
    trailer's last moment would be heard.
  - **An ending that arrives after the stream took over is still the trailer's**
    (`_trailerOnEngine`). Taken for the stream's, it would play the next video in the queue.
  - **The keyboard's place stays in the player as a trailer comes and goes**, by the same
    `_keepKeyboard` (`player/controls.dart`) as on any change of video (F52): the control that had it
    is disabled or gone by the next frame, and focus would fall back to a button in the title bar.
    *Play trailer* takes it where there is one, and otherwise the speaker, which always works and is
    what turns a trailer's sound on. The button takes it only inside its own focus scope, because the
    page under the fullscreen player has one too. The stream that takes over from a trailer leaves it
    on play or the seek bar, if it was there.
- **Chapters are one video's.** They are read from `videoInfoProvider` for the
  playing item's id, and the hover state is dropped when the item changes.
- **Hover is mapped through the slider's own track**, which the theme's padding
  insets, not through the widget's width: the ends read exactly `0:00` and the
  duration. `scrubberTrackSpan` is that arithmetic, and a test taps and hovers at
  the same x and requires the click and the bubble to agree, which is what keeps
  it the slider's own. Do not use `1.0`: the slider's box ends where its track
  does, so a tap on that last pixel reaches nothing.
- **The bubble is in the tree, not a `Tooltip`.** Nothing above the `Navigator`
  has an `Overlay` (§2.8), and a tooltip that appears after a delay is the wrong
  behaviour for a scrubber anyway. It overflows the scrubber's box, so the `Stack`
  must not clip and no ancestor may — `expectUnclipped` walks the render tree in
  each layout, fullscreen included. It is `IgnorePointer`, and being outside the
  box already keeps it out of hit-testing; the wrapper is for the day it is not.
- **A `Listener` beside the `MouseRegion`.** `onHover` does not fire while a
  button is down, so a drag would leave the bubble where the pointer was before the
  press. While the thumb is held the bubble reads the drag position (from the
  controls, as the clock does), not the pointer's.
- **Not built: a "most replayed" graph, and thumbnails in the bubble.** The
  mini-player's `LinearProgressIndicator` shows no chapters, deliberately.

**Volume from the mouse is the right button held + scroll over the picture (decided 2026-11-21,
Task 38; it replaced Shift + scroll).** Only over the bare video surface: the wheel is heard by the
click surface's own `Listener`, and a `Stack` stops at the first child hit, so over the control bar,
the settings panel, the queue or a slate the wheel is theirs (the user's call, 2026-11-22: a wheel
over the settings ladder scrolled it *and* changed the volume).
- **Why Shift went:** Shift is also the horizontal-wheel modifier, so the gesture fought every
  horizontal scrollable near it, and it needed the keyboard for a mouse gesture.
- **The button is tracked from the player's own `Listener`:**
  - a pointer down with `kSecondaryMouseButton` sets it;
  - a move with different `buttons` updates it (a second button pressed while one is down arrives as
    a move);
  - an up, a cancel or any hover clears it (a release that went to another window is over by the
    next hover).
  - A press that started elsewhere is delivered elsewhere, so only one that started over the player
    counts.
- **`PointerScrollEvent.buttons` cannot be used, on any platform.** Checked in the pinned SDK's
  source (Flutter 3.44.9, `gestures/events.dart`): `PointerScrollEvent`'s constructor takes no
  `buttons`, so the field is always 0, whatever the Windows embedder sends.
- **The scroll is claimed twice.** It is registered with the `pointerSignalResolver` as before, and
  marked consumed for `silky_scroll` (`SilkyScrollGlobalManager.consumeEvent`). The page's
  `SilkyScroll` scrolls from its own `Listener` and never consults the resolver (F44), so the resolver
  alone left the page scrolling under the volume change. The player's `Listener` is below the page's,
  so it runs first.
- **No right-click menu exists on the player.** `_onPointerUp` marks where one would open, and a
  right press that scrolled must not open it on release.

#### The volume curve (2026-11-22)

**The volume setting squared is the amplitude, and only `SwappingEngine` knows mpv's scale.** The slider,
the arrow keys, right button + scroll, a mute and the session snapshot all work in a 0–100 *setting*.
`SwappingEngine` hands each player `mpvVolumeFor(setting) × gain` (`data/playback/volume_curve.dart`),
and `gain` is the sleep timer's fade (§2.18). While a trailer is muted it hands them 0 instead (F70).

- **Why.** mpv cubes `volume` (`player/audio.c` at v0.36.0, the version the app's libmpv reports:
  `pow(gain, 3)`). Writing the slider's position straight to it put 18 dB in the top half of the slider
  and everything else in the bottom half: 100 → 95 was 1.3 dB, 10 → 5 was 18 dB. The user reported it
  as "only the last few steps really influence the volume".
- **youtube.com's curve, measured 2026-11-23: the setting is the amplitude.** Its slider's value goes
  straight to the `<video>` element's `volume` (50 → 0.50, 5 → 0.05), and a 1 kHz tone through Chromium
  at those volumes came out at exactly 20·log10(volume) (0.5 → −6.0 dB, 0.1 → −20 dB). The old
  straight write was the same shape cubed: amplitude = (setting / 100)³.
- **The curve: (setting / 100)², halfway between the two** — 50 is 12 dB down (youtube.com 6, the old
  write 18), 10 is 40 dB down, and it reaches silence smoothly.
- **Chosen by ear, 2026-11-23.** The first answer was even in decibels (2026-11-22: 50 dB across the
  slider, 50 at −25 dB); the user was unsure of it, tried youtube.com's, asked for something between,
  and listened through a temporary switch offering powers 1, 2 and 3 and even-dB ranges of 50 and 30.
  Power 2 was the one that sounded right; the switch is gone, and `volumePower` is the one number to change.
- **youtube.com also turns loud videos down to a target and rill does not.** Its stats read
  `100%/89% (cont.-13.0dB tgt.-14.0dB)` for a music video and 5 dB down for an ad, so at the same
  setting a loud master plays louder here.
- **The fade multiplies after the curve,** so its decibels do not depend on the setting.
- **The cube is read from mpv's source, not measured on the DLL.** The bundled libmpv's FFmpeg has no
  muxers, so its encode mode cannot write the output to a file for measuring (`o=` fails with
  "format not found" for wav, s16le, matroska, nut, mp4, mov, ogg and flac).
- `MediaKitEngine` used alone (the probes, the hover preview's 0 and 100) is still in mpv's scale. The
  two agree at 0 and 100.

### 2.8 Watch page, queue panel, and the UI's sharp edges

The rules below were each paid for once. The code points here rather than
carrying the argument inline.

**One texture, three mount points.** The player lives in a provider on the
`ProviderScope`, above the `Navigator`, so popping the watch route cannot destroy
it — that is what makes the mini-player and background audio properties of the
structure rather than features. The watch page, the mini-player and the
fullscreen layer each mount the *same* `Video` widget; moving between them
creates and frees nothing. Only one may be mounted at a time.

**One watch route.** Opening a video from a page that sits over the watch page (a
playlist's page, the search results) pushes a new watch route and removes the
buried one, so Back goes to the page the video was opened from and then to what
was under the old watch page, and no more than one watch route exists
(`showWatchPageIn`, the only place one is pushed; Task 36, 2026-10-18). Popping
back to the existing watch page was rejected: it throws away the page the user
came from, which is the one Back is most likely meant to reach. The removal has to
be invisible to everything that follows the route. `RouteTracker` hands
`didRemove` the route *below* the removed one, which for a route in the middle of
the stack is not the page on screen, so it reports the top of its own stack of
page routes instead and reports nothing for a removal that is not of the top;
otherwise the miniplayer floats over the new watch page, the rail lights the
wrong entry and the view mode resets. The push comes before the removal, so the
buried route is never the one on top. A tap on the row that is already playing
takes the same path, so it too ends with the watch page on top and Back on the
page that was tapped from.

**One caption layer, three mount points, positioned by
`CompositedTransformFollower`.** `LibassLayer` is mounted once in
`player_shell.dart:382–401`, outside all three video mount-point branches, and
follows the video texture through `engine.videoLayerLink` via a
`LayerLinkFollower` wrapper. This is the counterpart of the one-texture rule:
the caption layer does not know which mount point the video is in, and a
per-mount-point renderer selection is expensive — it would mean unmounting or
hiding `LibassLayer` and flipping `engine.setSubtitleVisible` in exact
antiphase at every route transition, which is §2.9's draw-twice / draw-nothing
bug on a hot path.

**Action feedback is a centre icon and a top strip, drawn by `PlayerControls`
(`ui/player/action_feedback.dart`) — decided 2026-12-10.** One provider holds the last
action; the overlay animates on change only (100 ms fade + scale in from 0, 500 ms hold,
300 ms out), and a new action replaces the showing one and restarts. It is mounted in
`PlayerControls` because that is exactly the watch page and fullscreen; the miniplayer and
the hover previews mount none. It fires from the keyboard dispatch (`PlayerShortcuts`), the
click on the picture and a timestamp tapped in a comment — never from a control-bar button,
which already shows its own state, and never for fullscreen, theatre or the miniplayer. It is
`IgnorePointer` + `ExcludeSemantics` and Narrator is not told: the control already announces
its change, and nothing in it hosts an overlay, which is what makes excluding it safe. Volume steps do not enter twice: while one is showing, the
next only swaps what it says and restarts the hold (2026-12-11). Two
marks are painted by hand rather than taken from the icon font (chosen 2026-12-11): a jump to a
time draws a short seek bar with the dot where it landed (the clock icon while the duration is
unknown), and a frame step draws two overlapping frames, the one stepped to solid. A
press that does nothing (no queue to move in, no captions, an unplayable video) shows
nothing; so does a zoom step at either end of its range. Not done: description timestamps (the
description has no tappable ones yet).

**The arrows stay with the player** (2026-12-11): the focus tree gets every key a `HardwareKeyboard`
handler saw, so an arrow that changed the volume also moved focus down the page and scrolled it;
`PlayerShortcuts` therefore also claims them in an early key handler. Text fields, sliders, menus and
dialogs keep their arrows, and in the miniplayer Up and Down are the page's and change no volume.

**Nothing above the `Navigator` has an `Overlay`.** The mini-player and the
fullscreen layer are drawn there, so a `tooltip:` on any of their buttons throws
"No Overlay widget found" the first time it is drawn. The fullscreen layer
carries an `Overlay` of its own precisely because Material's `Slider` renders its
value indicator through an `OverlayPortal` — without it, the scrubber and the
volume slider take the whole layer down.

**A tooltip inside a list that reflows needs a non-zero `waitDuration`.** When a
row is removed the rows below rise past a stationary cursor, so `MouseTracker`
reports a hover *enter* from inside `handleDrawFrame`, after layout has begun. At
the default zero wait `RawTooltip` opens synchronously from that enter, and
opening one mounts an `OverlayPortal` into an `Overlay` that sits under a
different `LayoutBuilder` than the one mid-layout:

    A _RenderLayoutBuilder was mutated in _RenderLayoutBuilder.performLayout.

Any non-zero delay routes the show through a timer, which fires between frames.
Dismissal already worked this way (`exitDuration`, 100 ms), which is why only the
enter ever threw. The same shape exists wherever tooltipped controls sit in a
list that can reflow under the pointer — the feed's hover actions included.

**A queue entry is an identity, not a position.** `QueueEntry` has no `==`, so
two entries holding the same video are two different entries. The panel applies a
removal ~340 ms after the click that asked for it, and in that window the list
moves: three quick clicks on rows 3, 5 and 4 all resolve against a list that is
shifting under them. Removing by entry cannot hit the wrong video; removing by
index does it silently. The same identity keys the panel's per-row animation
controllers and keys, which removes the old index-diffing entirely — that diff
compared video ids, and `[a, a, b]` minus index 0 diffs as "removed at 1".
Mutations carry entries forward rather than re-minting them, or every survivor of
a clear would read to the panel as a new arrival and play its entrance.

**An undecoded frame size is not 16:9.** `PlaybackEngine.open` clears `width` and
`height`, and mpv reports them again only once the first frame of the next video
has decoded — so between two videos there is a window, as long as the load takes,
in which the engine knows nothing. Answering with the reference aspect there made
the player snap back to 16:9 mid-transition and morph twice for one change,
showing a shape neither video has. The last real ratio is held until the next
real one arrives; 16:9 is only the answer before anything has decoded.

**`silky_scroll` already owns "which scrollable does the wheel belong to".** Every
`SilkyScroll` pushes itself onto `SilkyScrollGlobalManager.keyStack` from its own
`MouseRegion` and ignores wheel events it is not the top of. A hover flag of our
own would be a second, blunter answer to a question the library is already
answering, and the two would have to be kept agreeing forever.
`SilkyScrollAbsorber` extends the same mechanism to the parts of a floating panel
that are not themselves scrollables — headers, padding, edges — by taking a seat
on that stack, and steps aside when the panel's own list has nowhere to go, so a
wheel over a panel that visibly cannot move still scrolls the page.

**Lazily-created `AnimationController`s in the queue panel are deliberate.** The
nullable backing field plus `??=` getter (`__squeezeCtrl` and friends) exists so
a `State` object that predates the field survives a hot reload — `initState` does
not re-run for it, and an eagerly-initialised `late final` would throw on the
first frame after the reload instead. They are disposed normally. This is dev
ergonomics for a file that is iterated on almost entirely by hot reload; it has
been flagged as non-idiomatic twice, so it is written down rather than argued
again.

**The queue scrolls its own list to the playing row, and goes to a row that is
not built.** `_scrollToCurrent` (`queue_panel.dart`) moves the list's own
position to the row's offset in the list's viewport. It used
`Scrollable.ensureVisible`, which scrolls every scrollable above the row, so the
watch page jumped down each time the queue advanced (`todo.md` 64, closed
2026-10-13). And it gave up when the row was not built, which held while every
move was to a neighbour and stopped holding with playlists: one started at its
80th video, or the panel appearing with the playhead already deep in the queue,
has no row to measure in a lazy list. It now jumps to about where the row is and
measures on the next frame; only a row already in reach is animated to. **One
move is not followed:** playback stepping to a neighbour (autoplay, next,
previous) while the playing row is scrolled out of view. Someone browsing a long
queue would otherwise be taken back to the top of it every time a track ended,
which the old no-op for an unbuilt row had been preventing by accident. A jump
to any other row, and a new queue, are followed wherever the list is.

**The queue does not open as a modal sheet.** `showQueuePanel` — a bottom sheet
wrapping the panel in a fixed-height box — was deleted: a cleared queue draws
nothing while the sheet stays up as an empty rectangle. The queue belongs under
the mini-player, opened by a button on it and expanding in place, which puts it
in `player_shell.dart` rather than behind a route.

**The drawer's stored state is read before `runApp`.** `SharedPreferences` has no
synchronous read, so a provider that defaults and then restores is several frames
late — long enough for the drawer's `AnimatedContainer` to slide 240 → 72 in
front of the user on every launch. `main` reads it and seeds
`drawerStateProvider` with an override; the default is only reached where nothing
overrode it, which is tests.

**A `MenuAnchor` is closed by a scroll listener of ours, because its own does not
fire under `silky_scroll`.** The queue header's right-click menu (Task 34) is a
`MenuAnchor`, whose menu is an overlay grafted at the root of the semantics tree.
Left open while the watch page scrolled the header out, it was the F51 orphan:
`Failed to update ui::AXTree` naming the menu's node, then the frozen tree naming
the header and its buttons for the rest of the session (2026-10-07, read from
`rill-semantics-changes.txt`). `MenuAnchor` is meant to close on a scroll by
itself; under `silky_scroll` it did not — with our listener disabled, a test left
the menu open across a `jumpTo`. *Why* is a guess, not a measurement: silky moves
the position by jumps, so the position may never report itself as scrolling. The
panel therefore listens to the enclosing page's scroll position and to its own
list's `ScrollUpdateNotification`s and closes the menu from either; the tile
menu (`_TileMoreButtonState`, `media_tile.dart`) has always done the same. A new
`MenuAnchor` anywhere that can scroll needs it too.

**The queue's number column is sized by where the list is scrolled, not by its
longest number.** A playlist numbers its rows, and a column wide enough for
"1532" leaves "7" adrift. `numberColumnDigits` (`queue_panel.dart`) gives the
width in digits as a function of the row at the list's *bottom* edge: it widens
over the ten rows before a longer number comes into view and is full width as it
does. Position alone decides it, so it is the same scrolling down as up, and it
never exceeds what the playlist's last row needs. One `ValueNotifier` feeds
every row, so a scroll rebuilds a `SizedBox` per row rather than the rows.

**A playlist's page is a named route, and nothing writes `currentRouteProvider`
by hand.** `RouteTracker` reports a page route by `settings.name`. An unnamed one
reads as no route at all, which hid the back arrow on the playlist page and lit
Home in the rail. Worse was the first "Go to Playlist", which did not navigate:
it wrote a name into the provider, so the shell believed the watch page had been
left while it was still on screen and floated the miniplayer over it, and Back
then logged `RenderStack was mutated in performLayout` and `Duplicate GlobalKey`
(2026-10-07). `openPlaylistPage` (`pages/playlist.dart`) pushes a real route
named `playlistRouteName`, the way `openSearch` does.

**A channel's page is a named route too, with one copy per channel in a row** (Task 42,
`openChannelPage`, `pages/channel.dart`). Opening the channel already on top does nothing;
opening the one directly under the watch page goes back to it, tab, sort and scroll kept. A
page can be opened by a `UC…` id or by a link, so each open page also remembers the id its
link resolved to and is matched by either. Different channels stack. **A bare `@handle` typed
in the search box** tries the channel first; when it is not one, the search results take that
page's place in the stack, so Back does not pass through a dead page.

**A search inside a channel keeps focus, and its result line is not spoken** (2026-12-23). A `TextField` whose
action is `search` gives focus up on Enter unless it has an `onEditingComplete`, and with focus
nowhere the next Tab started again at the title bar. The result line ("Results for …", "No results
for …") is one live region that stays mounted from the moment the search starts and only changes its words.
The changed name reaches the accessibility tree, but Narrator did not speak it, with results or
without (tried by hand 2026-12-23). Left as it is, by decision: Tab or the arrows reach the line.

**A Tab stop laid over text has no name.** `LinkedText` puts an invisible one over each link. With a
name it was read as well: first merged into whatever held the text, so that a post with a link in it
was a second, card-sized button named after the address (2026-12-23), then as the same link once more.
The link in the text speaks for it (F74).

**A tile has one Tab stop for its channel, and the avatar is not it.** Avatar and name both
open the channel for the pointer, but two stops for one action double the walk through a grid,
so one is a `KeyboardTap` ("Go to channel …") and the other an `ExcludeFocus` pointer target:
the name on a tile, where a layout may draw no avatar; the avatar on the watch page, comments
and the artist panel. The link sits *inside* the tile's own gesture and focus targets, so the
tile's focus ring and keyboard preview follow its **primary** focus only; following any focus
inside it started the preview when Tab reached the channel name.

**The title bar and the rail take their colour from one place (`PageChrome`),
because every page builds its own.** A playlist tints them with its own colour
(F56), and three things made that cut instead of fade. Routes swap with no
transition (`_NoTransitionsBuilder`), but the transition still *lasts* a few
hundred milliseconds, and the outgoing page is drawn for all of it. A page under an opaque route has
its tickers muted. And Riverpod pauses a consumer whose tickers are off, so a
covered page does not hear a provider change either. So a colour each page
animated towards on its own came back stale on a Back: the outgoing page began
the fade, was removed when the transition ended, and the page underneath was already on the
final colour. `PageChrome` (`ui/page_wrapper.dart`) is the colour on screen
*this frame*, shared by every page; only the page on top moves it, and it takes
over one frame after it appears, so its first frame is still the colour it
covers and the fade carries on mid-way through a handover. **The page's own
ground is drawn from the same value** (`pageGroundFor`: that colour at the top,
the theme's by three quarters of the way down), by the wrapper and not by the
page. A page that painted its own tinted ground popped in and out under a chrome
that was fading, since a page arrives and leaves in one frame; and a body left
on the bare chrome colour faded as a flat sheet. *Rejected: one title bar and rail above the
`Navigator`, with only the content routed.* Tab cannot leave a route's focus
scope (F52), so the title bar, the rail and the search box would be out of the
keyboard's reach, which is the reason each page carries its own. Measured
2026-10-09; `playlist_page_test.dart` samples the colour every 50 ms across a
push and both kinds of Back, and only fails when its fake playlist answers
*after* the route transition, as the real one does.

**The watch page's player is clipped with a save layer.** `_PlayerSurface`
(`watch.dart`) rounds its corners with `Clip.antiAliasWithSaveLayer`: the scrim,
the video and the controls are drawn first and clipped once. With plain
`antiAlias` each of them is anti-aliased against the corner separately, and the
control bar's gradient showed past it (`todo.md` 65). It costs an offscreen
buffer the size of the player on every repaint, which has not been measured.

**The watch page's layout branches at 16:9, not at portrait.** A 16:9 video is
the widest one whose full-column height still fits the viewport, so it is the
exact point where "as wide as the column" and "as tall as the space" agree — the
two branches meet to the pixel there, which is what makes the boundary invisible.
Which *controls* to draw is a separate question answered by portrait; one flag
answering both is what broke square video.

**A `TabBarView` cannot live inside a `CustomScrollView`, measured 2026-09-18.**
The single-column watch page's Up Next / Comments switch (Task 27's narrow-
layout follow-up) was first built as a `TabBarView` inside a
`SliverFillRemaining`, one independently-scrolling `SilkyCustomScrollView` per
tab — the standard shape for "header above, tabs below." It fails two ways.
With a real scrollable as a tab's child (needed for Comments' virtualization):
`RenderViewport does not support returning intrinsic dimensions`, thrown from
inside `SliverFillRemaining` — something above the page's own outer viewport
(`page_wrapper.dart`'s body `Row`) ends up asking it for intrinsic height, and
a nested `Viewport` can never answer that. With plain non-scrolling
placeholder children instead — ruling out the nested-viewport explanation —
`TabBarView` still fails on its own, with a `!semantics.parentDataDirty`
assertion repeating every settle frame. Both reproduce from a bare
`TabBarView` with no other code from this feature involved, so this is a
framework limitation, not a mistake in how it was wired up.

The fix in `watch.dart` swaps which sliver group is present instead of
switching pages in a nested `Scrollable`: Up Next's and Comments' slivers are
both ordinary members of the single outer `SilkyCustomScrollView`, and a
`_narrowTab` field decides which one is currently included. This costs each
tab its independent scroll position and `CommentsSection`'s fetched state —
switching away and back re-fetches — which is an accepted tradeoff against a
combination that does not work at all. If Flutter fixes this, `TabBarView` is
worth revisiting for the state-preservation win alone.


**A pasted link to one video plays that video; it is not searched — decided
2026-09-26.** Submitting the search box calls `openSearchOrVideo`
(`pages/search_results.dart`), and `videoIdFromLink` (`domain/youtube_link.dart`)
is the rule. YouTube's own search answers a `watch?v=` link with the video but a
`/shorts/` link with **nothing** — measured 2026-09-26, the raw `/search` response
held no result at all, only the query echoed in its filter links and an ad the
parser strips — so a Short could not be reached by pasting its link. Accepted:
`watch?v=`, `/shorts/`, `/live/`, `/embed/`, `/v/` on youtube.com and its `www.`,
`m.` and `music.` subdomains, and `youtu.be/`, with or without a scheme and with
`?feature=share`, `&t=` and `&si=` ignored. **A link and nothing else**: a sentence
that contains one is a search, and so is a bare 11-character id, which is
indistinguishable from a word. A `list=` is ignored — the video opens, not the
playlist — and a channel link is still searched. The video opens
through the same `openWatch` a tile tap uses, on a placeholder tile that
`video.info` replaces a moment later (`placeholderVideoItem`, shared with
`RILL_OPEN_VIDEO`).

**A pasted `youtube.com/playlist?list=…` link opens that playlist's page — added
2026-10-14.** `playlistIdFromLink`, the same file and the same "a link and
nothing else" rule. It is the only way in to a playlist no search returns: one
the viewer keeps private or unlisted, while the Playlists page is not built.
Only the playlist's own address counts; `watch?v=…&list=…` stays the video, as
above. A mix (`RD…`) has no page, so its link is not one.

#### A control that needs an account is disabled and says why — decided 2026-09-21

Every action-gated control in the app reads one function,
`signedInActionBlocker(status, verb)` in `ui/auth_controller.dart`, which
answers the *reason* it is unavailable or null. The watch page's like and
dislike, Save to playlist, Watch Later, the subscribe pill and a comment's two
vote buttons all use it, and each shows that reason as its `ShortcutTooltip`
label in place of the ordinary one.

**What it replaced:** those controls were pressable signed out. The optimistic
state applied, the call came back `AUTH_REQUIRED`, and it reverted under a
toast — a control that looks available, acts, and then undoes itself. The
comment vote buttons would have been the worst case, because a vote that
silently does not stick looks exactly like one that did.

**Degraded is not folded into "signed out", and that is the point of having a
function rather than a boolean.** `AuthState.isSignedIn` is strictly
`status == authenticated`, and `degraded` is its own status fed by
`auth.verify` — hard invariant 5, since `logged_in` is cookie presence rather
than server acceptance. The two need different actions from the viewer: one has
to sign in, the other has to sign in *again*, and a degraded session looks
signed in on every other surface. So the sentences differ ("Sign in to vote" /
"Your session expired. Sign in again to vote") and the wording matches the
account button's own badge.

**Not gated on the tokens the action needs.** A comment's four vote blobs are
present on anonymous pages too, so a button enabled by their presence would be
enabled always and fail always — F33's mistake (a tooltip read as state) in a
new place. The session decides.

#### The audio-only layout — built 2026-09-22 to 09-24

`AudioModeView` is the song's cover and credits, with the queue beside it in
the shell's fullscreen player. It is not a separate screen: it is one of the
**player slates**, mounted by `PlayerSlates` beside the premiere, members-only
and unavailable slates, in all three places a slate can appear.

- **A slate sits inside `PlayerControls`' child slot, not beneath it.** The
  controls' `MouseRegion` is opaque by default, so anything under it receives
  no clicks at all — the first cut of this view could not be interacted with.
  Where the slates need a `Material` ancestor (`injectMaterial`), it is
  `MaterialType.transparency`: a default `Material` is a canvas, which paints
  and swallows the pointer just the same.
- **The queue can be hidden**, and that choice persists (`HideQueueController`,
  `SharedPreferences`), because it is a listening preference rather than a
  per-track one.
- **Theatre belongs in audio-only mode too — decided 2026-09-24.** The bar's
  miniplayer, theatre and fullscreen buttons are one widget (`_ViewControls`),
  mounted by the video bar and the audio bar alike, so the modes cannot drift
  apart.
- **The cover is the best image there is, and there is only ever one.** It
  reads `nowPlayingArtProvider` (§2.7). The first version let a click switch
  between cover and thumbnail, because some covers were YouTube's stock no-art
  square; the sidecar now ships those as no cover (F43), and the switch is gone.
- **The frame takes the image's shape: square for a cover, 16:9 for a video
  still — 2026-09-24.** A still in the square frame sat letterboxed under a
  square shadow, with an empty band between it and the title. It keeps the
  cover's width and gives up height rather than growing wider, since it is
  often a 480x360 thumbnail (F40); the column stays centred, so the title comes
  up to meet it. The change animates, which is visible on every track that has
  a cover: the still shows first and the cover arrives with the credits. **The
  image only fills the frame because the `AnimatedSwitcher` is given an
  expanded layout** — its default is a loose `Stack`, in which the image keeps
  its own shape whatever `fit` says, and that is what the square was showing
  around.

#### Home shelves are as tall as their tiles — built 2026-12-01

A shelf row (`ui/widgets/shelf_row.dart`) used to be a fixed-height lazy list, the height
worked out for a video tile's two-line title, channel and views. A row of mixes (two short
lines) kept that much empty space under every tile, and the hover card, which fills its
tile, filled the space too: reported as rows "unnecessarily tall" with big padding. The row
is now a horizontal scroll view over one `Row`, top-aligned, so it is as tall as its tallest
tile, as a grid row is (`feed_view.dart`). Every tile was already built (`cacheExtent`, for
Tab), so laziness bought nothing. A post card keeps a fixed height of its own.

#### A post expands over the page — built 2026-12-01

Resting the pointer on a community post for 500 ms, or Tabbing onto it, shows a larger copy
of the card centred on it (`ui/widgets/post_card.dart`): the whole text, and the picture
whole, at the card's width and its own aspect ratio, all shrunk to fit the page's scrolling
area less a 16 px margin. **Not at the picture's own size** (revised 2026-12-10): the first
version sized the copy to the picture's pixels, so it opened at the card's width and grew to
nearly the window's a moment later, when the whole picture arrived and its size was known —
too big, and a jump besides. A copy with no picture is 1.4× the card's width. A card with nothing cut off (no picture, text inside
its lines) does not expand. The copy closes when the pointer leaves it and the card,
when keyboard focus leaves, on Escape, when any scrollable above the card moves, and on a
wheel over the copy (which would otherwise scroll nothing). A click on it opens the post,
as the card does.

- **An `OverlayEntry`, not an `OverlayPortal`, and no semantics.** The copy has to float
  over its neighbours and the rows around it, outside the row's clip, so it is an overlay.
  F51's orphans came from `OverlayPortal` grafting the overlay's node under its anchor; a
  plain entry belongs to the `Overlay`, and is removed when the card deactivates. The copy
  is also `ExcludeSemantics` and `ExcludeFocus`: the card already names the whole post,
  full text included, so the copy adds no node (`shelves_test.dart` compares the whole tree
  before and after, past the fade-in — at opacity 0 nothing has semantics, which is how its
  first version passed with the exclusion removed).
- **The picture is a different URL.** The posts shelf's widest thumbnail is a 288 px square
  crop (`=s288-c-fcrop64=…`); `PostItem.imageFullUrl` is the same path asked for at
  `=s2048-rw-nd-v1`, the whole picture (measured: 896x1200, 50 KB WebP, for a post whose
  crop was 288x288). The sidecar sizes it (`parser/shelves.ts`), as it does covers, because
  the client builds no URLs. The copy shows the row's crop until it arrives.
- **The copy brings its own `Material`** (2026-12-23). An `OverlayEntry` sits outside the page's,
  and text with no `Material` above it takes Flutter's fallback style: the attached video's
  duration was underlined in yellow, in the copy only.
- **Not measured:** Narrator itself over an expanded post, and the semantics probe; a post
  image not on Google's host.

**A channel's Posts tab is a list or a grid** (2026-12-23, `_Posts` in `pages/channel.dart`), the
viewer's choice, kept across runs (`posts_view_preference.dart`). The grid is the same fixed-height
card as the home row, with the hover copy. The list (`PostListCard`) shows each post whole and as
tall as it needs, so it has no copy: several pictures are stepped through in place, inside a box
whose height does not change with the picture. The step buttons go round, because one that went
dead at the last picture would drop keyboard focus. Neither view links the author's name on the
author's own page.

#### A row bumps at its end — built 2026-12-10

A horizontal row that reaches its end gave no sign of it. Rows that opt in (`edgeBump:
true` on the `silky_scroll` widget) now spring a few pixels past the end and back:
the home shelves, the Shorts and members rows, the chip bar and the artist panel's row.
The spring is `third_party/silky_scroll/lib/src/silky_edge_bump.dart`; it is fed by a
wheel tick at the edge, by a smooth scroll arriving at the edge (the animator reports how
fast), and by a trackpad or touch push past it.

- **Opt-in, and only for a row whose axis differs from the page's.** At its end an opted-in
  row *consumes* a scroll along its own axis instead of handing it to the page. That is right
  for a horizontal row — Shift+wheel at a row's end used to scroll the page instead (silky's
  own test of the opposite, `Shift mouse wheel at horizontal edge does not scroll vertical
  ancestor`, was already failing), and it read as a jump — and wrong for a vertical list
  inside a vertical page: the queue, comments and dialogs would trap the wheel at their ends. So none of those opt in. A plain
  vertical wheel over a horizontal row is not a scroll along the row, and still scrolls the
  page exactly as before.
- **Paint only.** The `ScrollPosition` never leaves its extent; the row is drawn translated
  (`Transform.translate` under a `ClipRect`, same tree whether or not a bump is playing, so
  nothing below remounts). Overscrolling the position would have been the native-looking way,
  but every scroll listener in the app — paging, the post card's collapse, the focus ring —
  would then read pixels outside the extent. The transform adds no semantics node.
- **Reduced motion** (`MediaQuery.disableAnimations`): the scroll is still consumed, and
  nothing moves.
- **A tilt wheel arrives backwards, and only bump rows are corrected — measured 2026-12-10.**
  A horizontal wheel without Shift is classified by silky as a trackpad and handed to
  `triggerTouchAction`, which negates its delta as if it were finger movement; a scroll
  event's delta already points the way the content goes. So the edge check looked at the
  wrong end: in the running app the bump fired on the first tick *away* from the end, and
  never at it, while every test passed (they sent Shift+wheel, the mouse path).
  `_scrollEventAsTouchDelta` (`silky_scroll_widget.dart`) passes the delta the right way
  round for an `edgeBump` row only; the other scrollables' edge forwarding was tuned on the
  backwards sign, and changing it there is a separate decision. Measured after the fix, one
  tick at the end: 13 px out, a 0.7 px overshoot back, still within about half a second.
- **The bump's paths run only within one scroll step of an end** (`isInEdgeBumpZone`: one
  wheel notch, 100 px, at the row's scroll speed, or the delta if larger) — revised
  2026-12-10. The first build jumped back mid-row in the hand, scrolling towards the end,
  and the same build without the bump (PR 47 alone) did not. Nothing found explains it: every
  bump trigger needs the offset exactly at an extent, no injected input reproduced it, and a
  scripted differential test (Shift+wheel as vertical or horizontal delta, high-resolution
  deltas, tilt ticks) moved a bump row and a plain row identically frame for frame. So the
  paths are fenced off rather than fixed: away from the ends an opted-in row runs the code a
  plain one runs, the direction correction above included, and `edge_bump_test.dart` holds
  that. **The cause is still unknown** — if the jump comes back near an end, it is this.
- **Not measured:** Shift+wheel in the running app (injected Shift never reached Flutter, so
  only the widget tests cover that path), a real precision touchpad, and Narrator during a bump.

#### The wheel step is a setting — built 2026-12-10

Settings › General › Scrolling sets how far one mouse-wheel notch moves every smooth scrollable,
pages and rows alike: 50 to 300 px in steps of 25, **150 by default** (silky's own step was
100). `ui/scroll_step.dart` writes it to `SilkyScrollGlobalManager.wheelStepScale`, which silky
multiplies into each scrollable's own `scrollSpeed` (1 everywhere here); `main` reads and applies
it before the first frame. The bump's zone (above) is one step at this scale, so it grows with it.

- **One notch is 100 px — measured.** A wheel tick on Windows arrives as a `PointerScrollEvent`
  of exactly ±100 logical px; ticks that land in one frame arrive as 200 or 300. So the setting
  is in pixels per notch, and the scale is the setting over 100.
- **Why it exists.** The rare mid-scroll jump back, still unexplained, showed up as a fast
  series of small steps; a doubled step was tried in the hand and felt better, and rarer.
  Suspected, not shown: a tick under 4 px is classed as a trackpad by silky, which cancels the
  running smooth scroll and sends the delta through the touch path, sign reversed.
- **Only the wheel.** A trackpad or touch moves with the finger and ignores it.
- **A slider and a text box, and the slider is not a Material `Slider`** (F51: its value
  bubble is an overlay, and Settings scrolls). It is `BarSlider` (`ui/widgets/bar_slider.dart`),
  the volume bar's own drawing and input made general; `VolumeBar` is now a 0–100 one. The
  slider lands on multiples of 5 px under the pointer and moves 25 px an arrow; the box takes
  any whole number and clamps it when submitted or left, and is not overwritten while typed in.

### 2.9 Captions render through LibassLayer (Flutter + libass FFI)

**Decided 2026-08-18, revised by phase 5 (2026-08-21).** The sidecar converts
every caption format to ASS. `LibassLayer` renders it in Flutter through an
own FFI binding against the vendored libass 0.17 — mpv's subtitle path is
disabled.

**The alternative was a Flutter overlay, and it was tried and rolled back.** It
works for plain text and cannot ever work for **YTT** — YouTube's own caption
format, which carries per-word timing, absolute positioning, colours, fonts,
edge effects and karaoke. libass renders exactly that class of styling natively;
a Flutter overlay would mean writing a subtitle layout engine and then throwing
it away when YTT lands. Choosing ASS now makes YTT an additional converter behind
an interface that already exists.

Option D (rendering libass natively inside Flutter via FFI) is viable via an own FFI bridge. It was rejected only in its `dart_libass` pub package form, with the 0.14 segfault and the full-frame allocation attributed exclusively to the package. By building directly against libass 0.17+ and handling the `ASS_Image` crop masks, Option D achieves 60fps frame-perfect Flutter compositing without relying on mpv's `sub-add` latency.

**The order these landed in, since it reads as a contradiction without it.**
A Flutter overlay was rejected first (Task 17) for being unable to express
YTT. `mpv sub-add` plus a Flutter-drawn drag ghost was built on that decision
(Tasks 17–19). `dart_libass` — the pub package, libass 0.14 — was evaluated
next and rejected: wrong `BorderStyle: 4` window geometry, and a reliable
segfault on the two-event layering this task's own background/window split
needs. An own FFI binding against libass 0.17 was spiked, adopted, and the
mpv path removed entirely (phase 5,
`docs/tasks/19-caption-drag-and-style.md` §10.1). The middle step is the
hinge: evaluating `dart_libass` is what surfaced `ASS_Image` carrying the
exact rendered box per glyph — the fact that makes leaving the ghost-and-
estimate approach for a direct FFI binding the same argument as adopting the
ghost in the first place, rather than its reversal.

**The project vendors twenty libass DLLs (~11 MB), and that is a different bet
from the one §2.4 rejected for libmpv.** `app/windows/libass_bundle/` holds
libass 0.17.5 plus its dependency tree (freetype, harfbuzz, fribidi, fontconfig,
glib, iconv, brotli, libstdc++, libwinpthread, zlib and others), globbed into
the build at `app/windows/CMakeLists.txt:93` and loaded at runtime by
`app/lib/ui/player/libass/dll_search.dart`. §2.4 rejected vendoring a newer
libmpv because it meant "owning a binary and an unexercised API-version
surface" — a risk that grows with the binary's scope. libass is a smaller bet:
it has one job (render ASS), and the project exercises exactly that job on
every caption and on every frame of the preview player. fribidi is LGPL-2.1;
`THIRD_PARTY_LICENSES` at the repo root (every package, version, licence and
MSYS2 recipe) is the compliance record.

The pipeline is `fetch → parse → cues → group (ASR only) → ASS`, with one
intermediate model (`sidecar/src/captions/cues.ts`) as its waist. Every styling
field on that model is optional and unset by the `json3` parser; they exist so
YTT extends the pipeline rather than replacing it.

**libass is present in the artefact, not merely in the version number.** Hard
invariant 8 applies, so the check was a string-table scan of
`app/build/windows/x64/runner/Release/libmpv-2.dll` — the DLL the build actually
loads, F12/F15's mpv v0.36.0-403 / FFmpeg n6.0 from Sept 2023. It carries libass
statically alongside HarfBuzz and FriBidi (`ass_render.c`, `ass_shaper.c`,
`Shaper: FriBidi 1.0.13 … HarfBuzz-ng`, `[Events]`, `ScriptType`), plus
`sub-add`, `sub-remove`, `sub-visibility`, `sub-scale`, `sub-pos` and
`secondary-sid`. So positioning and inline overrides are reachable on this pin;
YTT is not blocked by the artefact.

**Two media_kit defaults have to be overridden, and neither is optional.**
Found 2026-08-19, after Task 18: the section's first sentence was true of the
pipeline and false of the running app. `PlayerConfiguration.libass` defaults to
**`false`**, which media_kit turns into `sub-ass=no` *and* `sub-visibility=no` —
mpv strips every ASS tag and then draws nothing — and `Video` mounts a Flutter
`SubtitleView` by default, which paints mpv's now-plain `sub-text` in a Flutter
`TextStyle`. So Flutter *was* drawing the captions, from text with all styling
removed, for the whole of Tasks 17 and 18.

It is invisible until a track carries styling: plain captions look correct.
`app/lib/data/playback/engine.dart` holds both settings, named and adjacent,
because each alone is wrong — `libass: true` on its own draws every caption twice
in two fonts, and `visible: false` on its own draws none. Reproduced against the
bundled libmpv: rendering the same document with `sub-ass=no` yields exactly the
reported frame, two windowed cues stacked bottom-centre in document order.

A consequence worth recording: **Task 17's "stacked duplicates" were not libass
colliding two events.** They were two entries in `player.state.subtitle`, which
is a list. The merge rule §2.9 describes is still correct — a caption composited
from two pens *is* one caption — but the symptom that motivated it had this cause.

**Delivery is `SubtitleTrack.data`, media_kit's own path.** It writes the
document to a temp file and issues `sub-add <uri> select`, which adds a track
without touching the media — no reopen, so a caption change costs nothing where
a quality switch costs 0.55–12 s (F19). Two consequences worth knowing: the temp
file media_kit creates has **no extension**, so format detection is by content
and an ASS document must start `[Script Info]`; and media_kit registers the file
for deletion on `Player.dispose` rather than on track change, so a long session
that switches languages repeatedly leaves one small file per switch until exit.

**A quality switch drops the subtitle track**, because it reopens the media
(F19). The controller reattaches after the switch rather than relying on mpv to
carry it, and that is the only place captions and quality interact.

**ASR tracks are a rolling window, not a cue list.** Measured on real tracks
2026-08-18: an auto-generated track transmits heavily overlapping events — one
starting at 18800 ms declares 7160 ms while the next starts at 21800 ms — plus a
window-definition event whose duration covers the whole video and `aAppend` roll
markers carrying a lone newline. Emitted verbatim that is three or four cues on
screen at once, a caption pinned for the entire runtime, and a blank line between
every real one. The grouping rule that resolves it is in `captions/cues.ts`.

**`fmt=ytt` answers HTTP 404.** YTT is not a fourth format to fetch. Its styling
model *is* the `pens` / `wsWinStyles` / `wpWinPositions` arrays already at the
top of every `json3` document — empty for a plain track, populated for a styled
one. So the styling parser is an extension of `captions/json3.ts`, resolving the
per-event `pPenId` / `wsWinStyleId` / `wpWinPosId` references into a `CueStyle`.

**Built 2026-08-19, and it was not only that file.** This section used to end
"and nothing else in the chain changes"; two things in the chain did.

**A styled caption is composited from more than one event, so `edgeStyle` had to
become a set.** YouTube emits the same text twice at the same time with
different pens: one with `foForeAlpha: 0`, whose glyphs are invisible and which
therefore contributes only its `etEdgeType: 4` drop shadow, over one with
visible glyphs and an `etEdgeType: 3` outline. Measured on `L-BgxLtMxh0`, 240 of
its 257 cue groups are exactly that pair. On screen it is *one* caption with a
shadow **and** an outline, which a single-valued field cannot express — hence
`CueStyle.edgeStyles`. The parser merges the layers; ASS emits `\bord` and
`\shad` on one line. **This is the fix for the stacked-duplicates bug**, which
was two events at one position rendering as two lines.

Where the layers genuinely conflict — two *visible* pens with different fills,
as in that document's chromatic-aberration cue — they cannot merge and are
emitted as they arrived. That is sound because they are positioned: measured
against the bundled libmpv, **`\pos` suppresses libass's collision avoidance**.
Positioned duplicates superimpose; unpositioned ones stack, which is what the
bug looked like.

**Positions are mapped into the caption area, not the raw frame.** YTT's
`ahHorPos` / `avVerPos` are percentages of the video, and `avVerPos: 100` — the
default window of every manual track — taken literally puts a caption's baseline
flush against the bottom edge, under the player's own controls. The generated
`Style` already reserves a 60 px margin for that reason, so `\pos` is computed
inside the same box. The property that makes it the right inset rather than an
arbitrary one: a cue at the default window lands on exactly the pixel an
*unpositioned* cue lands on, so turning styling on moves nothing that did not
ask to move.

**Two ASS details that look like they work and do not.** `\c` and friends take
six hex digits and no alpha; alpha rides on `\1a` / `\3a` / `\4a`. An eight-digit
value renders correctly while it is opaque and silently comes out opaque and the
wrong hue once it is not. And a caption *background* is `BorderStyle: 3`, a
`Style` property with no override tag, so the renderer emits a second `Boxed`
style — under which libass fills the box from the outline colour, `\3c`, not from
`\4c`. Both measured; neither errors or logs.

**Honouring the ASR window moves auto-generated captions, and that is a product
decision.** An ASR track's window is `apPoint: 6`, `ahHorPos: 20`,
`avVerPos: 100` — bottom-left at 20% — and a line does not name it directly:
it carries `wWinId`, and the position lives on the window-definition event. So
auto-captions were previously centred and are now left-anchored at 20% of the
width. Faithful, and what youtube.com does; but on a short line it is visibly
left of centre. `docs/tasks/18-caption-styling.md` §4 is where that trade is
recorded.

**Karaoke is per-segment pens, and needs no `\k`.** A `pPenId` sits on a `seg` as
well as on an event, and YouTube animates a highlight by emitting the whole line
repeatedly with the split moved:

```
16991  seg pen=21 "Ba"       seg pen=22 "sic karaoke timing."
17191  seg pen=21 "Basic "   seg pen=22 "karaoke timing."
```

So the stepping is already in the timings and `\k` would be a second, redundant
mechanism — which is why §5 of the task brief scoped karaoke out "unless it falls
out for free", and it did. `CueSegment.style` carries the run's pen and `ass.ts`
emits an override block per run.

Two consequences that are not obvious. **Edges are collected to the line**, not
left on the run: a segment pen restates its layer's edge, and a per-run `\bord`
could otherwise cancel the shadow the layer union just established. And **layer
visibility becomes a property of the segments** — the karaoke cues carry no
event pen at all and three layers of segment pens, two fully transparent, so a
merge reading only the event level sees three visible layers, calls them a
conflict and emits the line three times.

### Known limits of the libass route

Measured against `L-BgxLtMxh0`, which exercises all of them. None is a bug and
none is worth approximating:

- **Vertical text** (`pdPrintDir: 2`). libass has no writing mode. The only
  approximation is one character per `\N`, which then needs its own font size and
  line spacing to fit the frame — a layout engine, not a conversion, and §2.9
  chose ASS precisely to avoid writing one.
- **Packed text.** Downstream of the above rather than separate: the cue is two
  windows, at 100% and 97% of the height, and the lower one is vertical. Rendered
  horizontally they overlap. **The geometry is already faithful; the content is
  not.**
- **Sub- and superscript** (`ofOffset`). No ASS tag, and the YouTube web player
  does not render them either — so an approximation would be less faithful than
  omitting them, not more.
- **Raised and depressed edge styles collapse into a drop shadow.** ASS has no
  bevel: `\bord` and `\shad` are the only two knobs, and a bevel is neither. YTT
  names four edge styles (`etEdgeType`) and libass can express two of them, so
  raised and depressed both render as a shadow — which is what mpv's own WebVTT
  converter does with the same CSS values. Offering them in a user style menu
  means offering two entries that produce one result.
- **A caption box cannot have rounded corners.** ASS has two boxes and both are
  rectangles: `BorderStyle: 3` fits one to each line — YouTube's *background* —
  and `BorderStyle: 4` adds a rectangle around the whole block, which is
  YouTube's *window*. So the two-box model survives the conversion and the
  rounding does not. Rounding would need vector drawing commands computed per
  cue from text metrics libass has and we do not. **Knowingly dropped** as part
  of the decision below, rather than missed.
- **Colour emoji render in one colour.** libass rasterises the glyph outline and
  fills it with the text colour; a font's own colour layers are not used.
  Measured 2026-08-19 against the bundled libmpv rather than inferred: the same
  emoji rendered under `\c` red, green and gold came out red, green and gold.
  (The binary carries FreeType's `CBDT`/`sbix`/`COLR` machinery but no `CPAL`,
  the palette `COLR` needs.) It matters less than it sounds — YouTube assigns the
  emoji run its own pen, so `✨` arrives gold and renders gold; what is lost is
  the two-tone gradient, not the hue. Fixing it needs a newer libass, and the
  `media_kit_libs_windows_video` pin is load-bearing for F13.

Each is counted per document and logged, so a track leaning on one is visible in
the log rather than silently plain.

**A styled track's authored background colour is not painted — chosen, not
discovered missing.** `json3.ts` still parses it onto `CueStyle.backgroundColor`;
nothing downstream reads it, on either side. Phase 5 moved the caption
background off the ASS document to client-side compositing
(`LibassLayer._BackgroundPainter`, "What phase 5 deleted" above), driven by the
user's own colour choice, and never carried the per-cue authored one over to
that new path. Two things make this a real decision rather than an oversight
nobody has gotten to: the wire protocol carries one ASS document per track and
nothing per-cue (`protocol.md` §3.8), so wiring authored background through
needs a new time-indexed channel the client can resolve against the currently
showing cue; and the ASS-native alternative — put the box back in the document
— is the one this section's "What phase 5 deleted" already walked back, because
`BorderStyle: 3` replaces the outline rather than sitting behind it, so a
background sharing an event with the text would silently kill every edge style
again. Measured 2026-08-20 (the "Who draws a caption" sample): **0 of 23 tracks across 20 ordinary
videos were styled at all**; every styled track in this project's corpus is a
caption-art demo (`L-BgxLtMxh0`, `1S7uIQmkRzk`, `8Oos6D4_Bjo`). **What would
change this:** a styled track with a real, non-demo authored background turning
up in the wild — the case for the channel is the frequency, not the
difficulty, and right now the frequency is zero.

### Who draws a caption — decided 2026-08-20

Draggable captions need three things libass will not hand over: a rounded box, the
caption's on-screen rectangle for a hit target and a hover cursor, and text
metrics. That reopened §2.9, and phase 5 settled it: `LibassLayer` renders every
caption in Flutter through the libass FFI binding (the hit rectangle comes from
the `ASS_Image` bounding box, not from `measureText`). Rounded corners are given
up (above).

**The reason is a measurement, not a preference, and it is the opposite of the
intuition.** Sampled 2026-08-20 across 34 ordinary videos off live search — 20 had
captions, 23 tracks read:

| | tracks | share |
| --- | --- | --- |
| `plain` | 23 | **100%** |
| `styled` | 0 | 0% |

Every styled track in this project's corpus belongs to a caption-art demo
(`L-BgxLtMxh0`, `1S7uIQmkRzk`, `8Oos6D4_Bjo`). Ordinary videos — including all six
tracks of `dQw4w9WgXcQ` — are plain, and **every** auto-generated track is plain by
construction, because ASR carries a rolling window and no pens.

That number is what rules out the split renderer:

- **B — Flutter draws plain tracks, libass keeps styled ones.** *Rejected.* The
  split is not 50/50 and not even minority/majority: it is ~100/0. Flutter would
  draw effectively every caption a user ever sees, and libass would be left
  serving demo videos — so the styling pipeline this section describes would
  become the path that almost never runs, while the risk of *two* things being
  able to draw a caption would apply to the common case rather than an edge one.
  That risk is not hypothetical: `PlayerConfiguration.libass` defaulting to
  `false` let Flutter draw every caption from tag-stripped text for two entire
  tasks without anyone noticing, precisely because a plain caption looks correct
  either way.

- **C — Flutter draws *all* captions, libass removed.** *Rejected for now, not
  rejected.* It is the coherent version of the above and it would give exact
  geometry, a rounded box and a real hit target. Its cost is that it rebuilds what
  `captions/ass.ts` and libass already do between them: custom line metrics,
  multi-pass painting, collision tracking, and scaling — a bespoke subtitle
  rendering engine. Recorded here because someone will propose Flutter rendering
  again, and this is the answer: the objection is the engine, not the idea.

### Dragging a caption, and the style menu — built 2026-08-20

Four things had to be settled before any of it worked, and three of them are
measurements against the bundled libass rather than readings of the ASS spec.
`sidecar/scratch/probe-task19.ts` re-runs the whole thing end to end against real
YouTube tracks and reports every claim below as OK or FAIL.

**A caption is up to three events, one per layer, and that is not tidiness.**
*(Removed in phase 5 — see "What phase 5 deleted" below. Kept because it is the
reasoning a future reader will otherwise reinvent the moment they consider
putting a background back into the document.)*
ASS makes the background a `BorderStyle` on the `Style`, and `BorderStyle: 3` —
the box — *replaces* the outline rather than sitting behind it: `\bord` becomes
the box's padding and no outline is drawn at all. So a document that puts the box
on the text event cannot draw an edge style, and since the background is now on
by default (YouTube draws one, and it is the drag handle), every *Character edge
style* the menu offers and every edge a styled track authored would have silently
stopped working. Splitting them fixes it: the box is its own event with invisible
glyphs (`\1a&HFF&`), sized by the same text at the same `\pos`, on the layer
below; the text event keeps `BorderStyle: 1` and its outline; the window is a
third event lower still, `BorderStyle: 4`, drawing a rectangle round the whole
block from `\4c` with its own per-line box made transparent. Verified by
rendering, not by reading: `scratch/probe-layers.ts` confirms the box draws with
no glyphs, that the text above keeps its outline, and that on a two-line cue the
window fills the gap between the lines and extends past the per-line boxes.

This is the same compositing YouTube transmits and that Task 18 spent its length
*undoing*, which is worth being explicit about. The difference is what the two
events are: YouTube's duplicates were two halves of one line's styling, which
belong merged; these are a backdrop and a line, which belong apart. **A document
that draws neither backdrop emits neither, and no layer numbers**, so a track
with the background turned off is byte-identical to what Task 17 rendered —
asserted in `captions.test.ts`.

**What phase 5 deleted, and what byte-identity means now.** For one release
there were two caption renderers behind a debug toggle (`libassEnabledProvider`):
Option A, the `sub-add → mpv → libass` pipeline described above, and Option D,
`LibassLayer`. A `renderer: 'mpv' | 'libass_layer'` parameter on `captions.get`
told `renderAss` which one it was writing for, because `LibassLayer` paints its
own background and window and a document carrying the box and window `Dialogue`
events would have drawn both — the double-draw bug. Phase 5 removed Option A.
`LibassLayer` is the only caption renderer, and with it went `CaptionDragLayer`,
the box and window events, the layer split, the `renderer` parameter, and the
`metrics` parameter and everything behind it.

So there is no divergence to reason about any more, and **Task 18's
byte-identity claim is unconditional again** — not "identical for a given
renderer", just identical, because there is one renderer. Precisely:

- A **zero-offset, unpositioned** track is byte-identical to what Task 17
  rendered, with no options and no opt-out. It was Task 19 that needed the
  caveat (the background was on by default, so the comparison had to turn it
  off); backgrounds are not something this document expresses at all now, so
  asking for none and asking for nothing produce the same bytes. Both halves are
  asserted in `captions.test.ts`.
- A **dragged or positioned** track is *not* byte-identical to Task 19's output,
  and that is a deliberate change rather than a drift. Its `\pos` values used to
  be pulled back inside the frame by the clamp below; they are now the anchor
  plus the delta and nothing else, so any cue whose old position had been nudged
  moves. Nothing asserts equality with old output here, and nothing should.

**The retired width estimate, and why "retired" does not mean "wrong".** The
clamp described below — the advance table Flutter measured and shipped, the
`Fontsize`-vs-em correction, `estimateWidth` and `clampSpan` in `ass.ts`,
`CaptionMetrics` on the wire — is gone. It is worth being exact about why,
because a future reader finding only its absence cannot tell whether it was
removed as a bug or as surplus, and the two lead to opposite conclusions about
whether to rebuild it.

It was surplus, and it was correct. Every measurement recorded below still
holds: the advance table really does beat any single pixels-per-character
number, it really does land within +1–2% of what libass draws, and the
0.895 correction really is Arial's units-per-em over its ascent-plus-descent.
The estimate existed because **mpv cannot see its own output.** libass
composited into the video texture, media_kit exposed no subtitle surface, and
nothing published a caption's rectangle — so a client that wanted to draw a hit
target or stop a drag at the frame edge had no choice but to approximate a box,
and the sidecar had to approximate the same box independently for the cues that
had not appeared yet. Two estimates of one invisible thing, kept in step by
shipping the instrument across the wire.

`ass_render_frame` returns the rendered boxes. That is the whole argument for
Option D over Option A, and it is not an implementation detail: it converts a
quantity that had to be predicted into one that can be read. `LibassLayer`'s
`_computeNudges`/`clampOffset` clamp against real geometry every rendered frame,
at rest and mid-drag alike, which is strictly better than what the estimate
could do at its best — and it removes the class of bug where the two
approximations disagree. The sidecar therefore emits the honest, unclamped
position, and the client is the only thing that decides where a caption may sit.
`assLayout()` and the `layout` field survive and are still populated on every
`captions.get`; they are the document's own constants, never an estimate, and
sending them is cheaper than keeping a second copy in Flutter.

**Position is a delta, not a coordinate.** The drag is stored as a fraction of
the frame and added to whatever position the source gives — none, an ASR rolling
window, or a per-cue styled position — so one rule covers every kind of track and
nothing has to ask which kind it is holding. A zero delta emits nothing new. This
keeps the `styled` classification **cosmetic** (it drives a picker badge) rather
than load-bearing, which matters: two of the three predicates tried for it during
Task 18 were wrong, and a misclassification that costs a wrong badge is a very
different thing from one that picks a renderer.

**The no-overflow rule needs a width neither side has.** *(Removed in phase 5 —
see "The retired width estimate" above for why the measurements below all still
hold and the mechanism went anyway. The rule itself did not go: `LibassLayer`
enforces it against real geometry.)* libass does not help — a
positioned line wider than the frame runs straight off the edge, no clamp and no
wrap — so the clamp is ours, and it needs the rendered width of text. The sidecar
holds every cue's text and has no font engine; Flutter has the font engine and,
under the decision above, never sees a cue it is not currently displaying. Three
measurements resolve it:

- **mpv publishes the current cue's text for free.** `sub-text` stays populated
  while libass is drawing (measured 2026-08-20 with `sub-ass=yes` and
  `sub-visibility=yes`, the shipping configuration), and media_kit already
  observes it. So the hit rectangle, the hover cursor and the drag ghost need no
  protocol at all.
- **A width table beats any single pixels-per-character number, decisively.**
  Advances at Arial 48 through the bundled libass run from 8.3 px (`'`) to
  40.5 px (`W`) — a 4.9× range. A scalar calibrated on a representative sentence
  under-estimates an all-capitals caption by **26%** and a run of `M` by 46%;
  the alphabet mean over-estimates lowercase by ~20% and still under-estimates
  capitals by 12%. Under-estimating is the one direction that lets text clip off
  the edge of the player. Summing per-character advances lands within **+1–2%**
  on every real caption line tried, always on the safe side.
  `scratch/measure-advances.ts` is the harness; 74 numbers cross the wire.
- **ASS `Fontsize` is not an em size.** libass scales the face so that its
  *ascent + descent* equals `Fontsize`, so Arial's advances at `Fontsize: 48`
  come out at 0.895× what an em-sized 48 px `TextPainter` gives — and 2048/2288,
  Arial's units-per-em over its ascent-plus-descent, is exactly that. Measuring
  at the nominal size would over-estimate every caption by ~11.7%: safe, but
  enough to visibly stop a drag short of a corner. `caption_geometry.dart`
  derives the equivalent Flutter size from the face's own metrics rather than
  hard-coding a ratio for one font.

So Flutter measures, once per font and size, and the table is sent with the drag
commit. The sidecar applies it to the cue texts it already holds. **One
instrument, one outward bias, applied in the two places a position is decided** —
and no cue list on the wire, which would have re-created the "two representations
of one caption" shape this project has already been bitten by.

`captions.get` therefore gained a `layout` field in its result (eleven fields per
*track* (one string, ten numbers), sent rather than duplicated as constants in Flutter) and three optional
parameters — `style`, `offset`, `metrics`. Phase 5 took `metrics` back off;
`layout` and the other two remain. `protocol.md` §3.8 has the shapes.

**A width table can be missing, and it cannot be missing when it matters.**
*(Also removed in phase 5, with the table it hedged.)* The client learns the font
from `layout` on the *first* `captions.get` for a track, which by definition
carries no offset because the offset resets when the track changes; every later
request has both. What is left is an older client or a restored offset that
outlived its measurement, and `captions/style.ts` carried a measured Arial-48
fallback for those rather than failing the request.

**The style menu applies during generation, and it has to.** mpv's live
properties act on the ASS `Style`, and `sub-ass-override=force` — the switch that
is supposed to make them win — overrides the `Style` too, **not** the inline
override tags Task 18 emits a styled track as. A user setting a font colour would
see it apply to plain tracks and silently do nothing on styled ones. So the
sidecar folds the overrides in as it writes the document, suppressing the
authored tag rather than racing it. One mechanism, every track type, no control
that is a no-op on some tracks. It costs a re-render plus a `sub-add` per change;
slider input is debounced trailing 120 ms and discrete controls commit at once.

**A font colour on a karaoke track replaces the line's base colour only.** The
sung and unsung runs are two inline colours; replacing both flattens the
highlight, so the caption would look broken while the setting looked like it
worked. A run whose colour differs from the line's base is left exactly as
authored. It generalises past karaoke without detecting it: on a plain track every
run is the base and everything changes, and on a track that colours one word for
emphasis the emphasis survives. Measured on `L-BgxLtMxh0`: all 291 authored inline
colours survive a drag and a colour override.

### What a re-render costs, and whether the outlier is a category

Measured 2026-08-20, `convert()` split into its parts:

| Document | Cues | Segments | Size | `JSON.parse` | → cues | `renderAss` | full | cached |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `1S7uIQmkRzk` | 99 | 417 | 70 KB | 0.2 ms | 1.9 ms | 1.3 ms | 3.4 ms | **1.3 ms** |
| `L-BgxLtMxh0` | 265 | 317 | 127 KB | 0.4 ms | 2.3 ms | 1.0 ms | 3.7 ms | **1.0 ms** |
| `8Oos6D4_Bjo` | 230 | 46 320 | 3.1 MB | 8.7 ms | 17.2 ms | 32.8 ms | 58.8 ms | **32.8 ms** |

So the service caches **parsed cues** rather than rendered documents — Task 18's
cache was right when a track rendered exactly one way and would make every drag
refetch and re-parse. That takes an ordinary style change to ~1.2 ms of render,
and the 3 MB outlier from 59 ms to 33 ms. With `sub-add` at 12–36 ms and one RPC
round trip, a style change is **~15–40 ms** on ordinary content.

**The outlier is an outlier, not a category.** Sampled 2026-08-20 across six
search queries, 219 caption tracks:

| | |
| --- | --- |
| p50 | 29 KB |
| p90 | 60 KB |
| p99 | 405 KB |
| max | 1240 KB |
| over 1 MB | **1 of 219** |
| any per-segment styling | **1 of 219** |

And the driver is not size but *segments per cue*: `renderAss` emits a run per
segment, and the 3 MB document has 201 of them per cue against 4.2 and 1.2 for the
two ordinary ones. Segment-level pens are what produce that, and exactly one track
in 219 has any. The largest track in the real sample is a 1.2 MB ASR document at
4.7 segments per cue — big, but plain, and it renders in the ordinary band. **No
fast path beyond the cue cache is warranted**; if that changes, the number to
watch is segments per cue, not bytes.

### 2.10 Drag Lock: One Anchor vs Many (Decided 2026-08-21)

Dragging a heavily stylized subtitle (e.g., custom words pinned to the corners of the screen) would destroy its layout if a global offset were applied. The original heuristic proposed locking the drag via an `isStyled` boolean (checking for pens or windows). However, this was flawed: ASR tracks theoretically carry custom window positions, which would incorrectly classify them as styled and lock the drag for standard auto-generated captions.

The true distinction that matters is **One Anchor vs Many**. A script run across the Task 19 sample parsed the `json3` response into `cues.ts` and counted the distinct base positions (`positionX`, `positionY`) across every cue in a track.

**The Findings:**

| Track Type | Total | Draggable (≤1 anchor) | Authored (>1 anchors) |
| --- | --- | --- | --- |
| Manual | 109 | 67 | 42 |
| ASR | 34 | 34 | 0 |
| **Total** | **143** | **101** | **42** |

This proves the heuristic is flawless. 100% of ASR tracks and plain manual tracks share exactly one window position (or zero), meaning moving them cannot destroy a layout. Authored art tracks contain dozens of distinct anchors. A track is safely draggable if and only if its distinct base positions count is ≤1.

**Implementation — the `positional` flag.** `classifyDocument` in
`sidecar/src/captions/service.ts` returns `{ styled, positional }`. `positional`
is `true` when either of two conditions holds, checked only on non-ASR tracks (ASR
always uses the rolling window, so its positions carry no authored intent):

1. Any `wpWinPositions` entry has a non-default anchor point / horizontal position /
   vertical position (`apPoint ≠ 7`, `ahHorPos ≠ 50`, or `avVerPos ≠ 100`,
   defaulted via `??` because absent fields mean the default).
2. Any two events overlap by more than 150 ms (a composed subtitle that uses
   multiple simultaneous events to achieve layering or simultaneous-line effects).

The flag rides on `CaptionTrackContent` alongside `styled`, so `captions.get`
always populates it (the document is in hand). `captions.list` with
`includeStyled: true` also fetches documents and back-fills both fields on the
track entries. A track whose document has never been fetched carries `positional:
null` — **not yet known**.

**In Flutter, `positional` is write-once per track per session.** When
`CaptionsController` receives a `CaptionTrackContent` whose `positional` differs
from what the track list entry already holds, it back-fills the list entry with
`copyWith`. The `copyWith` uses a direct assignment rather than a sentinel (hard
invariant 10) because these fields are *only* set to a non-null value and never
cleared — a fetched classification is final for the session. Any future code that
needs to *unset* `positional` must add the sentinel pattern.

**The drag-lock predicate in `LibassLayer`** is `track.positional != true`. A
`null` (not-yet-classified) track is treated as draggable — worst case, a
multi-anchor track is briefly draggable for one `captions.get` round trip before
the flag arrives. This is the safe-side default: an incorrect allow-drag is
recoverable (the document re-applies at the new position); an incorrect lock-drag
is invisible and confusing.

### Whether the isolate design holds — measured 2026-08-25

Phase 5 removes the `sub-add → mpv → libass` fallback and the debug toggle,
making `LibassLayer` — a fresh `Isolate.run` per rendered frame, driven by
`positionStream` — the only caption renderer. Three things about that design
had never been measured against anything real. `app/test/README.md` has the
harnesses; the numbers below are what they found, against the real bundled
`libass-9.dll`/`libmpv-2.dll` in an actual Flutter Windows release build (a
`flutter test` process has no video-output timing loop at all — `media_kit`'s
`Player()` without a `VideoController` emits exactly one `positionStream` event
over 20 s of real playback — so the cadence half of this could not have been
measured any other way).

**`positionStream` ticks once per decoded video frame** — 41.7 ms at 23.976
fps, 33.3 ms at 30 fps, essentially jitter-free (p99 within 2 ms of the mean).
One `LibassLayer._runRenderIsolate` round trip costs **~1 ms at p50** (max
21.6 ms, release/AOT) against a real karaoke document, and **0 of 2,756**
position events were coalesced away by a render already in flight, across
three runs. Every one of 136 cues live during a 25 s karaoke-heavy window got
at least one render (karaoke's ~200 ms steps got ~4.8 each); every one of 34
cues live during a 60 s ASR run got at least 33. Frame scheduler: zero frames
over the 16.67 ms budget in either release run. Drag: the on-screen caption
lags the cursor during a continuous drag by a **bounded ~65 ms**, invariant
across a 2.3× speed range and a 3.75× pointer-cadence range (a fixed-fraction
chaser off `TweenAnimationBuilder`'s 180 ms `easeOutCubic` being re-targeted on
every pointer-move `setState`, not an accumulator), fully settled within
180 ms of release. None of the three needs a fix before phase 5.

**The stated bound, not a footnote: a cue shorter than one video-frame period
can be rendered zero times, silently.** The render loop only sees the world at
`positionStream`'s cadence — it has no notion of "a cue existed and was
skipped," so a cue that starts and ends between two consecutive position
events simply never appears, with nothing logged anywhere. At 24 fps that
period is 41.7 ms. This did not happen in either measurement run — the
shortest live cue was 60 ms, a **1.4× margin**, not the ~40× margin the
200 ms karaoke cadence and the 1200 ms ASR floor (`cues.ts`'s clamp) enjoy —
but 1.4× is a margin a single dropped frame, a 30 fps stream showing 60 ms
cues, or a future content shape can close. If sub-frame-period cues turn out
to matter, the fix is at the source (`cues.ts`'s merge-forward threshold, or
a render call keyed to cue boundaries rather than position ticks alone), not
in `LibassLayer`, which cannot render faster than it is told the clock moved.

**Known follow-ups from phase 5, not yet done — noted here so they outlive this
thread:**

- **`PlaybackEngine.subtitleTextStream` is dead code.** Its only caller was
  `CaptionDragLayer`, deleted in phase 5 (`5b50555`). Left in place rather than
  removed alongside it because deleting it means editing the `PlaybackEngine`
  interface (`app/lib/data/playback/engine.dart`), which is its own small,
  separately-reviewable change rather than a rider on a pipeline removal.
- **No karaoke-classified track has been rendered end to end.** `L-BgxLtMxh0`
  classifies `styled`, not `karaoke`, for its full document (it has font/bold/
  italic styling beyond the colour sweep) — `classifyDocument`'s narrower
  `karaoke` case is exhaustively unit-tested in `captions.test.ts` against real
  document *structure*, but no real frame has been drawn for a track that
  actually lands in that classification, the way `probe-task19.ts` does for
  `plain` and `styled`. Not a known gap in the classifier — a gap in having
  seen it happen. If a real `karaoke`-classified track turns up in ordinary
  use, run it through `probe-task19.ts` (add its video id alongside `PLAIN`/
  `STYLED`) and confirm.

### 2.11 The release log: a launcher process, because the engine's stdio is its own (decided 2026-09-17)

A release build launched from Explorer had nowhere to write: stdout and stderr
were not connected to anything, and when the engine aborted (F28) Windows kept
the only record — a dump — until its report was filed. `rill.exe` in a
**Release** build therefore starts as a launcher (`windows/runner/log_capture.cpp`):
it opens `%LOCALAPPDATA%\rill\logs\rill-<local time>-<launcher pid>.log`,
starts a second `rill.exe` with stdout and stderr on a pipe, and writes every
line it reads, timestamped. When the app exits it writes the exit code, and an
NTSTATUS error code as `CRASHED` — so a crash leaves `0xC0000409` or
`0xC0000602` in the log with no dump at all.

**Why a second process, and not a redirect inside the first.**
`flutter_windows.dll` links its own C runtime (the abort in F28 is
`flutter_windows!abort`), and a CRT binds file descriptors 1 and 2 to the
process's standard handles when its DLL loads — before `wWinMain` runs. A
`SetStdHandle` or `freopen` in the runner changes the runner's CRT and not the
engine's, so the engine's own messages — the ones that matter before an abort
— would never arrive. `FlutterDesktopResyncOutputStreams` does not help: it
reopens `CONOUT$`, a console, not an arbitrary handle. Only handles set at
process creation reach every CRT in the process: the runner's, the engine's,
libmpv's and the Dart VM's. The second process also fixes crash timing for
free: bytes already written to a pipe survive the writer's death, so the last
line before a fast fail is read after it.

**Redaction** is the sidecar's two rules (`redact.ts`), applied by the
launcher to every line whatever wrote it: registered exact values, and
auth-cookie-shaped `NAME=VALUE` pairs. The app registers values over the same
pipe — `\x01rill-secret <value>` lines, consumed by the launcher and written
nowhere — from `log_capture.dart`'s `registerLogSecret`, which does nothing
unless `RILL_LOG_FILE` says the process is the launcher's child (anywhere else
that line would print a cookie to a terminal). The app calls it for the stored
cookie, a newly signed-in one and `YT_COOKIE`. The name list is duplicated in
C++ and must be kept in step with `COOKIE_NAME`.

**Retention:** one file per launch, the newest 10 kept; a file past 10 MB is
renamed to `<name>.old` and a new one started, so the tail — where a crash's
last lines are — is always in the current file.

**What else changes, and why each is acceptable.**

- Two `rill.exe` processes. The launcher does no Flutter work and holds a job
  object with `KILL_ON_JOB_CLOSE`, so ending it ends the app (and whatever the
  app started).
- A debugger started on `rill.exe` attaches to the launcher. `RILL_LOG_CAPTURE=0`
  runs the app in one process, with no log, as before.
- The launcher copies each line to its own stderr or its parent's console, so
  `rill run` / `rill open` still show the output live.
- Not in Debug or Profile (`RILL_LOG_CAPTURE` is defined for the Release
  configuration only): `flutter run` finds the Dart VM service by reading the
  app's stdout, which a launcher would own.
- The launcher waits 3 s for the pipe after the app exits, then cancels the
  read: a grandchild that inherited the pipe must not hold it open.

`RILL_LOG_TEST=lines|flood|abort` checks all of this end to end (redaction,
rotation, a crash's last line); measured 2026-09-17 on a scratch Release build,
with pruning checked against seeded old files. `installErrorLogging` adds
Flutter's and the zone's uncaught errors, with stacks, when there is a log.

### 2.12 What is playing now — chapters, credits, and when to believe them (decided 2026-09-25)

The audio-only layout and the media flyout show a song. The source for it is two
independent things that each answer half the question, and neither is safe to
read alone. `app/lib/domain/now_playing_track.dart` is the one resolver;
`ui/now_playing_art.dart` feeds it, and nothing else reads `VideoDetail.music`.

- **Credits** ("Music in this video") say *which recordings*, and carry the cover.
  They have **no timestamps** and stop at **10 cards** however many songs the
  video holds (measured 2026-09-25, ~45 pages; an 80s mix with 23 songs listed
  10 under a header reading "10 songs"). They are also not only songs:
  `videoAttributeViewModel` is a generic card, and a game is one (`dHPQNc9oa_E`,
  "Portal 2") — told apart in the sidecar by structure (`protocol.md` §3.3).
- **Chapters** say *when*. `Chapter[]` is the uploader's segmentation, which on
  a music mix is one chapter per song. YouTube has already parsed the
  description's timestamps into them, so the sidecar reads the
  `…-description-chapters` panel first and parses the description itself only
  when that is absent. The current chapter comes from `positionStream`,
  distinct-mapped so widgets rebuild at a boundary and not per tick (hard
  invariant 9).

**Chapters are songs only for a video that is music *and* whose chapters are a
tracklist.** A lecture's chapters are sections. So is a lyric video's
"Intro / Verse / Chorus". Music is the tile's ♪, an artist-channel badge, a
Topic channel, or any credit at all; a tracklist is nine or more chapters, or
most of them written "Artist – Song", or most of them naming a credited song.

**The chapter's text wins over the credit's.** A chapter is joined to a credit
by words, only to borrow its cover and album — the credit can be another
version of the song ("(Instrumental)") while the uploader wrote what they meant.
Chapters past the tenth have no credit and no cover: the still stands in.

**A lone credit is believed leniently.** Titles and credits legitimately
disagree (the artist repeated, symbols, another language), so an overlap test
would reject good credits. Any one signal passes — the video is music, or shares
a *single* word with the credit's song or artist. What fails is a credit on a
video that is not about it, which shows the video's own title. Several credits
and no chapters is a guess, so it is left unguessed unless the video's title is
about exactly one of them.

**The chapter's frame is the backdrop, never the cover.** `Chapter.thumbnailUrl`
is a 336×188 video frame. Under the blur that is fine and it changes with the
song; as a sharp cover it would be a smear. The foreground cover stays a
credit's or, failing that, the video's still (F40).

Not built: a cover for the chapters that have no credit. The candidate is
YouTube Music's own search (`todo.md` 45); third-party cover APIs were rejected
— they send what is being listened to to a party that is not YouTube.

### 2.13 Release pipeline — a daily installer, and how an update is trusted (decided 2026-09-26)

`.github/workflows/release.yml`; the pieces it drives are in `release/`.

- **One channel.** There is no nightly/stable split, so a release is just "an
  update". Every push to `main` that changes something the app ships is built and
  released, about 12 minutes later, and a daily cron retries any release that failed.
  "Something the app ships" is decided in one place, `release/release-needed.ts`
  (not docs, `*.md`, `scratch/`, `spiking/`, `tools/`, the dev shell wrappers and
  `.mcp.json`), asked by `plan` for a push and a schedule alike (2026-10-24: a
  `paths-ignore` on the push trigger was not honoured by the nightly run, so a docs
  commit became v0.12.1); `workflow_dispatch` still builds. A
  release exists only if that commit has no release yet *and* the gate and the
  build both pass. Runs are serialised and GitHub keeps a single waiting run, so two
  merges inside one build's length collapse into one release: that run builds the
  newer commit, and its notes cover everything since the previous release, so
  nothing is lost, but the version number skips.
- **A merged pull request is released only when it carries the `release` label**
  (2026-11-04, `release/release-labelled.ts`, asked by `plan` after the shipped-files
  check, for a push and a schedule alike; `workflow_dispatch` still builds). It reads the
  first-parent commits since the latest release: a commit that is not a pull request merge
  (pushed straight to `main`, a revert) still releases as it did, a pull request merge
  releases when `gh` says that pull request has the label, and the release a labelled one
  makes carries every unlabelled one before it, notes and all. The label can go on after the
  merge, because the daily run asks again. **The version does not look at labels:** an
  unlabelled merge still adds 1 to the minor, so a commit has one version whatever its
  labels say, and a label added later cannot change a number already published; the minor can
  therefore skip. If `gh` cannot answer, `plan` releases rather than guess.
- **The gate also runs on every pull request** (`.github/workflows/pull-request.yml`,
  2026-10-27), so a red test shows up on the PR and not on `main` with a release held
  behind it. It is the release gate's jobs copied, and `tools/workflow-gate-sync.test.ts`
  (a step of both, and of `rill check`) fails when the two differ in anything but `needs:`
  and `if:`. Actions minutes are free on a public repository. It also takes load off the
  local runs, whose timing-sensitive tests fail on a busy machine (`todo.md` 94).
- **The gate is four jobs side by side** (2026-12-18): `repo-checks` (todo file, text
  files, workflow tests, the model code check; Bun only), `sidecar` (`bun run check`; no
  Flutter SDK, which is most of the toolchain's five minutes), `app-lint`, and `app-tests` on
  four runners. It was one ~16-minute job; now it takes about as long as its longest job. The
  app's tests are split by **file**, by `test_suite_guard.dart --shard=K/N`, not by `flutter test --total-shards`,
  which splits by test: that compiles every file on every shard and leaves files with no
  tests on most of them, which the guard's zero-test check would rightly fail. Every guard run
  ends with its ten slowest files.
- **A pull request may skip the Windows jobs, never `repo-checks`.** `tools/ci-changes.ts`
  says whether any changed file is one they read; a docs-only change skips them. It is *not*
  `release-needed.ts`'s list: `contract-docs.test.ts` reads `CLAUDE.md`,
  `docs/architecture.md` and `docs/protocol.md`, so editing those runs the sidecar tests.
  If the check fails, the jobs run. The release gate never skips. There is deliberately no
  per-feature test selection: the app's tests run the compiled sidecar and cross features
  freely, and a skipped test that would have failed is the failure the guard exists for.
- **The version is a function of the commit, and `release/version` is where you
  set it.** That file is one strict line, `MAJOR.MINOR.PATCH`, and the commit that
  last changed it *is* that version. From there, along `main`'s first-parent
  history (`release/next-version.ts`), each merged pull request adds 1 to the minor
  and resets the patch, and every other commit adds 1 to the patch. A merged pull
  request is recognised by its subject — `Merge pull request #N`, or a squash commit
  ending `(#N)` — so a rebase merge, which leaves nothing to recognise, counts as
  ordinary commits. **To set the next version, edit the line in a pull request:**
  the merge that lands it is exactly that version and counting restarts from it,
  which is how a major bump is made. Because the number is derived from history, a
  commit always has one version, a re-run cannot mint a second, and nothing commits
  back to `main`. `plan` refuses a version lower than the latest release, because
  the app installs only a strictly higher one. `app/pubspec.yaml`'s `version` no
  longer drives anything, and the minor is a count of merged pull requests rather
  than a mark of what they contained.
- **The artifact is a per-user Inno Setup installer**, `Rill-Setup-x64.exe`,
  installing to `%LOCALAPPDATA%\Programs\Rill` with no admin rights, so an update
  never raises a UAC prompt. It clears `data\`, `sidecar\` and `*.dll` before
  copying (the app owns those; user data does not live in `{app}`), so a file
  dropped from one build cannot linger in every install after it. The VC++
  runtime DLLs go in app-local — a machine without them fails before any of our
  code runs. **`rill.ps1` stages the same three DLLs a local `build`/`run`/`zip`
  needs, added 2026-09-28** — it did not before, so a locally built installer
  started with `rill exe: MSVCP140.dll was not found` on any machine that
  doesn't already have the redistributable for some other reason, which is
  every dev machine and no genuinely clean one. Found by installing a locally
  built `Rill-Setup-x64.exe` in a fresh Windows Sandbox — the one environment
  a normal dev loop never exercises, and exactly the one this gap needed.
- **x64 only.** x86 is not buildable (Flutter has no Windows x86 target), and
  arm64 is blocked by the native stack, not by CI (`todo.md` 46). The x64 build
  runs on Windows-on-ARM under emulation.
- **Updates are trusted through a signed manifest, not through the release
  page.** `update.json` carries the version, the installer's URL and its SHA-256,
  and `update.json.sig` is a detached Ed25519 signature over its exact bytes. The
  public key is committed at `release/update-signing.pub` and is what the app
  embeds; the private key exists only as the `UPDATE_SIGNING_KEY` Actions secret,
  read by the `publish` job alone, and in one offline copy — **losing that copy
  strands every installed app**, because none can verify an update signed by a new
  key until it is reinstalled by hand. `make-manifest.ts` verifies its own output
  against the committed public key before writing, so a wrong secret fails the
  release rather than shipping updates that every client silently rejects. The
  client installs only a strictly higher version, so replaying an old signed
  manifest cannot downgrade anyone.
- **The feed is this repo's GitHub Releases**, read through
  `releases/latest/download/update.json` — a redirect, not the API, so no rate
  limit and no token.
- **Release notes are one tool-less Gemini call inside a template that lives in
  code.** `release/make-notes.ts` sends the commits since the previous release (with
  the files each touched, and a short diff excerpt for a terse one) to
  `gemini-flash-latest` and asks for JSON: bullets sorted into the six sections of
  the MyBicocca `release-notes` skill. The alias is deliberate — a deprecation
  should not be a chore — and the stable format comes from the template, not from
  the model: the intro, the headings, their order and the closing SmartScreen and
  download callouts are code. The reply is untrusted, because it is written from
  commit text on a public repository and lands in a release body and an app's UI.
  A bullet has to cite a commit that was in the input (the mechanical form of
  "never invent a change"); only a small markdown subset survives (no HTML, no
  link outside this repository, no @mention but the owner's); and every failure —
  no key, an HTTP error, a reply that does not parse — falls back to the commit
  titles with the reason on stderr, so **notes can never block a release**.
  The key travels in the `x-goog-api-key` header only and is redacted from
  anything printed. The same bullets feed the manifest's `notes`, minus "Under the
  hood". `notes-preview.yml` (Actions → *release notes preview*) shows what the next
  release would say without releasing anything, and is also the only check that the
  live API still accepts the request: the tests run against a local stand-in.
- **A busy Gemini is waited for, and what it falls back to has to read well by
  itself (2026-12-24).** Of the first 42 releases made with this step, 17 went out with
  the raw commit list, and the job logs give one cause: a busy Gemini. 15 ended in
  `503 … currently experiencing high demand` and 2 (v0.9.0, v0.19.0) in our own 90 s
  timeout. The script made six tries with 32 s of waits, so the faster Gemini refused,
  the sooner it gave up (v0.21.0: 36 s in all), and from the fourth try on it asked
  without the schema. Now up to nine tries, all the same request, are spread over ten
  minutes, which holds a release up by eleven and a half minutes at most, and each
  failed try is a line in the log. There are few of them because a refused request
  counts against the quota too (Google's billing page). Waiting does not cure a long
  spell: v0.13.0, v0.14.0 and v0.15.0 were all refused, over 49 minutes on 2026-10-24.
  So the fallback drops a title's type and sorts by it: `feat` goes under New Features,
  `perf` under Improvements and `fix` under Fixes; `build`, `chore`, `ci`, `docs`,
  `refactor`, `style` and `test` are left out; any other title stays whole, under
  Changes.
- **What CI checks about the package.** The sidecar is byte-compared with the
  one built and started (it must print `event.ready`) before packaging; then the
  installer is installed silently, its files are checked, the *installed* sidecar
  is started, and the uninstaller must remove it. That is the check for the
  silent failure `CLAUDE.md` spends a paragraph on (a bundle running the wrong
  sidecar) and for "Failed to start sidecar process" reaching a user.
- **The sidecar is installed by one Bun and compiled by another.** `bun.lock` is in
  a format Bun 1.1.42 cannot read (`todo.md` 50), so CI installs with a current Bun
  under `--frozen-lockfile` and then switches to 1.1.42 for `check` and `build`. The
  compiled sidecar embeds its compiler's runtime, and 1.1.42 is what both shipped
  copies were built with and what it has been measured on. A step asserts the
  switch took, because two `setup-bun` steps in a row is exactly the kind of thing
  that quietly keeps the first.
- **The Flutter pin is committed.** `app/.fvmrc` was gitignored until 2026-09-26
  (FVM's generated `.gitignore` lists it), so no clone had a pin: `fvm install` had
  nothing to read, and `tool/test_suite_guard.dart`, which falls back to a bare
  `flutter` when it cannot see `.fvmrc`, would have tested against whatever was on
  `PATH`. Found by the first CI run failing at exactly that step.
- **CI's gate is weaker than the local one, and says so.** `sidecar/fixtures`
  are personal captures, gitignored, so tests guarded by `hasFixture(…)` skip on
  a runner; `corpus/` is what runs there. A green gate is not a substitute for
  `rill check` plus `bun run check` on a machine holding the fixtures.
- **Not Authenticode-signed**, so SmartScreen shows "unknown publisher" once per
  download (`todo.md` 48). The manifest signature is what makes *updates* safe;
  it does nothing for the first install.
- **The history was rewritten on 2026-10-28** to drop `sidecar/player_dqw.json` and
  `sidecar/test-player.json` (raw `/player` responses holding a public `ip=`). The first changed
  commit is `d874974` (2026-08-18); every commit built on it has a new hash, as do the tags, and hashes before
  2026-08-18 are unchanged. A clone from before the rewrite must be reset, never merged: one merge
  brings the old history back. The old-to-new map is not in the repo.

### 2.14 In-app updates — check, download, and install only on a click (decided 2026-09-27)

`app/lib/domain/update/`, `app/lib/data/update/`, `app/lib/ui/update_controller.dart`;
the feed it reads is §2.13's.

- **The app knows its version from the build, not from `pubspec.yaml`.** The
  release workflow passes `--dart-define=RILL_VERSION=$VERSION` to the release
  build. Empty means a dev build: it has nothing to compare, so it never checks.
  A local `rill build` passes nothing and is therefore a dev build too.
- **Trust runs in one order and nothing is read out of order.** The Ed25519
  signature is checked over the manifest's exact response bytes before a single
  field is parsed; then the strict parser (every field a value or null, a wrong
  type is a rejected manifest, never a guess); then the installer URL against
  one allowed prefix; then the version, which must be strictly higher. A schema
  other than `1` is logged and ignored. `minimumVersion` above the running
  version makes the update *required*: it cannot be dismissed and gets a strip
  above the page. The size and SHA-256 are checked after download, before the
  rename out of `.partial`, and again immediately before the installer starts —
  with the file held open without `FILE_SHARE_WRITE` from that check to the
  start, so it cannot change in between.
- **The feed, the key and the asset prefix are compile-time constants, resolved
  in one place** (`UpdateConfig.resolve`, which takes `releaseMode` as a
  parameter so both branches are tested). `RILL_UPDATE_FEED`,
  `RILL_UPDATE_PUBKEY` and `RILL_UPDATE_ASSET_PREFIX` point a debug or profile
  build at a local test feed and are **ignored in any release build**, a local
  one included. A malformed override throws rather than falling back, so a test
  build aimed at the wrong place fails loudly. **The https rule is not a separate
  check**: it is the allowed prefix, `https://github.com/LordLux/rill/releases/download/`
  by default and `http://127.0.0.1:PORT/…` only under the override. Every build
  logs which configuration it uses, an overridden one also logs a loud line and
  shows `TEST FEED` on the Updates panel, and no key material is printed.
  `release/dev-feed.ts` is the other end of those overrides: a local feed
  signed with a fixed dev key (its public half is in the script), serving a
  padded stand-in installer slowly enough to watch, and able to offer a
  required update or fail by signature, hash or 404 — so every state of the
  page can be reached from a debug build with hot reload.
  Measured against the artefact (invariant 8), 2026-09-27: a release build given
  all three overrides logged `config embedded`, and its `app.so` contains the
  embedded key and neither the throwaway key nor the local feed address; the
  profile build given the same defines contains both — the control that shows
  the grep can see them.
- **Cadence:** 30 s after launch, then every 12 h ± up to 10 min, and on demand;
  one check at a time (a second request joins the first). A newer verified
  release downloads in the background to
  `%LOCALAPPDATA%\rill\updates\<version>\`, and older version folders are
  deleted. Automatic checking and downloading is one switch, on by default.
  Last-checked time, the dismissed version and the switch persist in
  `shared_preferences`.
- **Failure is quiet when automatic and visible when asked for.** An automatic
  failure is logged and the page goes back to what it showed; a manual one is
  shown with its reason. A bad signature, size or hash deletes the file. Every
  failure backs off — 30 min, doubling, capped at 12 h — and **the failure count
  resets only when a whole cycle succeeds** (up to date, or downloaded and
  verified). Resetting it on a successful *check* would fetch a release whose
  installer never verifies again every half hour, 50 MB each time.
- **Where it shows: the account menu's Updates page, and Settings › About** — one widget
  (`ui/settings/update_panel.dart`, `UpdatePanel`) on one provider, drawn in both (§2.19;
  until Task 40 the menu was its only home, because there was no settings page). The menu's
  page is the card, the version and the last check; the automatic-update switch and yt-dlp
  are on About only. The menu's
  `Check for updates` row spins while it checks, then **routes by the answer**: nothing to act
  on (up to date, or a failure) opens the Updates page in the same overlay; an update found
  opens the settings dialog at About, where it is downloaded and installed. With an update
  already on offer, downloading or ready, the row opens About directly. The panel leads with one card for what the updater has to say — the update on
  offer, in the accent container, with up to five notes, a link to the full release notes,
  and `Restart to update` / `Later`; a download in progress; a failure, in the error
  container, with `Try again`; or that all is well — then the running version, the last
  check, and (on About) the switch; the header's button checks again (it stays enabled while a check
  runs and ignores the press, so keyboard focus is never dropped). The menu's page is
  300 px where the menu is 260, so the card's two buttons fit on one line. A ready update
  puts a dot on the avatar; `Later` removes it for that version (in the menu's page it goes
  back to the root page; on About the dialog stays). Nothing is modal and nothing covers the player, so an update never
  interrupts playback. **Signed out, the avatar opens the menu too** (decided 2026-09-27):
  a short root page that says why nobody is signed in, with **Sign in** as its first
  action, then Settings and the update row. Before that it opened the login flow
  directly, which left a signed-out user with automatic updates and nothing else.
- **Install only on the user's click.** The app starts the installer as
  `Rill-Setup-x64.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
  /CLOSEAPPLICATIONS /RELAUNCH=1 /LOG="…\install-<version>.log"` and closes its
  window, the same close as the title-bar button. `rill.iss` has a `[Run]` entry
  that launches Rill after a silent install only when `/RELAUNCH=1` is passed,
  so CI's silent install and anyone else's still launch nothing. Checked
  2026-09-27 with two scratch installers built around a stub `rill.exe` and
  installed with `/DIR=` into a scratch folder: the upgrade closed the running
  old copy through Restart Manager, replaced it, recorded the new version and
  relaunched it once; a silent install without the flag launched nothing.
- **The installer has to leave the launcher's job.** A release `rill.exe` runs
  inside the launcher's `KILL_ON_JOB_CLOSE` job (§2.11), and anything the app
  starts is in it too — so an installer started the ordinary way dies the moment
  the app it is replacing exits. The job therefore sets `BREAKAWAY_OK`, and the
  installer alone is started with `CREATE_BREAKAWAY_FROM_JOB` through
  `CreateProcessW` (Dart's `Process.start` has no such flag); the sidecar still
  dies with the job. An outer job that refuses breakaway (a terminal's, an IDE's)
  makes `CreateProcessW` fail outright, so the start is retried without the flag
  on **any** failure: `GetLastError` read 0 through Dart FFI for exactly that
  refusal on 2026-09-27, and a fallback gated on `ERROR_ACCESS_DENIED` never
  ran. Measured the same day, a release build started from a shell whose own
  job forbids breakaway: the installer still broke away, and it finished two
  seconds after the launcher had exited.
- **The app has to end when its window closes, and for 0.10.x it did not
  (measured 2026-10-21, `todo.md` 97).** Two updates (0.10.28, 0.10.35) failed with
  the installer's own log saying *"Some applications could not be shut down"* and
  rolling back, while the 2026-09-27 check above had passed against a stub that
  exits when told to. The real app's window closed and its process did not: one
  thread, about half a core, every DLL still mapped, no window, the launcher
  waiting on it. A trace of the runner's shutdown showed `WM_DESTROY`, the message
  loop and the window's destructor all finishing within ~100 ms, so the spin is
  after `wWinMain` returns. **A read-only `cdb` attach to the hung 0.10.2 process
  named it:** `rill → ExitProcess → ntdll!LdrShutdownProcess →`
  `flutter_inappwebview_windows_plugin`'s `DLL_PROCESS_DETACH`, whose static
  destructors (`execute_onexit_table`) release a Direct3D 11 device, and in that
  release the **Intel graphics driver, `igd10um64xe`**, spins on a memory value that
  never changes (`mov rax,[rbx+0x900610]` under `d3d11!CRasterizerState` teardown),
  because its worker threads were already gone. The plugin makes that device when it
  registers, so it exists whether or not a WebView was ever opened; whether a machine
  without an Intel GPU is affected was not measured. It is why every log since Oct 18
  lacks the launcher's `app exited with code` line. **Two changes, because the
  installer's arguments come from the version being replaced:** `main.cpp` ends
  the process itself after the window is gone (`TerminateProcess`, so no DLL's
  detach runs), measured 242 and 364 ms from close to both processes gone, log
  ending `app exited with code 0x00000000`; and `rill.iss` sets
  `CloseApplications=force`, which only the *new* installer can carry to an install
  that already has the bug (Inno's documentation says `force` applies in a silent
  setup; no installer was built here to see it end a hung process).
- **The first updater-enabled release has to be installed by hand.** Every
  release before it has no updater, and no way to know its own version.

### 2.15 yt-dlp: consent, download, and staying current (decided 2026-09-28)

`app/lib/data/ytdlp/`, `app/lib/domain/ytdlp/ytdlp_state.dart`,
`app/lib/ui/ytdlp_controller.dart`; the installer side is `release/rill.iss`'s
`ytdlp` task and `[Registry]` entry (docs/todo.md 49).

- **The registry is read exactly once; after that the in-app choice is the only
  truth.** The installer's `[Tasks]` checkbox (checked by default) writes
  `HKCU\Software\Rill\YtDlpConsent` = `"yes"`/`"no"`, removed on uninstall
  (`Flags: uninsdeletevalue`). `YtDlpController` reads it only when
  `shared_preferences`' own `ytdlp_choice` is unset, seeds that preference, and
  never reads the registry again. A silent update re-running the installer can
  rewrite the registry value back to the checkbox's current default regardless
  of what the user chose originally — Inno applies a task's default state on
  every silent run unless `/TASKS=` is passed, which the updater does not do —
  but this is harmless by construction: nothing reads the key a second time.
- **PATH always wins, and is checked the same way the sidecar checks it.**
  `ytDlpOnPath` walks `PATH` for `yt-dlp.exe`/`.bat`/`.cmd`/bare `yt-dlp`, the
  same names `Bun.which` resolves in `sidecar/src/capabilities.ts`. Only when
  nothing is found there does the app look at its own copy
  (`%LOCALAPPDATA%\rill\bin\yt-dlp.exe`) and only then does it set
  `YT_DLP_PATH` for the sidecar — so a user's own yt-dlp is never shadowed,
  touched, or upgraded by this app, and the resolution both main.dart (before
  the first spawn) and `YtDlpController` (for its own state) use is one
  function (`resolveYtDlp`), not two copies that could drift.
- **Verification is SHA-256 against yt-dlp's own `SHA2-256SUMS`, plus a PGP
  signature check on that file — both checked against real captured yt-dlp
  release data in `app/test/ytdlp_fixtures/`, not synthetic stand-ins.**
  `SHA2-256SUMS.sig` is a **raw binary** OpenPGP detached signature (the
  `gpg --verify` kind), not the ASCII-armored `--clearsign` kind — confirmed by
  inspecting the actual bytes (`0x89 0x02…`, an old-format signature packet)
  before writing the verifier, not assumed. `dart_pg` (pure Dart, same
  reasoning as the updater's `DartEd25519`: no platform plugin between the app
  and the bytes) verifies it, but `SignaturePacketInterface` — the type its own
  `Signature.verify` takes — is never exported from `package:dart_pg/dart_pg.dart`,
  only the concrete `SignaturePacket` is (via `packet/base_packet.dart`'s
  `export 'signature.dart'`). `ytdlp_verifier.dart` therefore decodes the
  packet list and calls the packet's own `verify` directly rather than going
  through the unreachable message-level wrapper. yt-dlp's public key
  (`github.com/yt-dlp/yt-dlp/raw/master/public.key`) is vendored as a constant
  rather than fetched at runtime — fetching a key over the same channel it is
  meant to authenticate would defeat the point, the same reasoning as embedding
  the updater's own Ed25519 key rather than serving it from the feed.
- **The weekly refresh compares hashes, not versions.** The task that named
  this feature suggested comparing `yt-dlp --version` against "the latest
  release tag"; `SHA2-256SUMS` carries no version field at all, so getting a
  tag would mean a second network round trip (resolving the `releases/latest`
  redirect) purely to decide whether the first one already answered the
  question. Comparing the installed file's own SHA-256 against the freshly
  verified expected hash answers exactly the same question — is the installed
  copy current — using data already fetched for verification anyway, with
  nothing to parse out of a URL. `YtDlpDownloader.fetchVerifiedHash` costs
  under a kilobyte both ways and downloads no binary; the 18 MB fetch only
  happens on an actual mismatch. `yt-dlp --version` is still run, once, right
  after a fresh download installs — its output is what the Updates page and
  Settings › About display, and this app has no other way to learn it (the
  release lists no version anywhere accessible without downloading the file).
- **A stale or wrong app-managed file self-heals the same way a missing one
  does.** `needsMaintenance` (whether to schedule the weekly check at all) is
  `location == appManaged` OR `(location == missing && choice == download)` —
  unconditional on the *choice* once a copy already exists. Measured directly
  2026-09-28: a debug run found a yt-dlp.exe already present with a hash the
  live `SHA2-256SUMS` no longer matched, and the scheduled check replaced it
  with the current verified release and restarted the sidecar, with no
  registry value and no `ytdlp_choice` ever set — exactly the behaviour this
  rule describes, discovered by the machine's own state rather than staged.
- **The sidecar is restarted wholesale, not re-probed.** `capabilities.ts`'s
  own doc says it plainly: "probed once, said out loud" — there is no RPC to
  ask it to re-read `YT_DLP_PATH` mid-session, and adding one would be new
  sidecar surface for a rare, user-initiated event. `RpcClient.restart()`
  reuses `killForTestAndWait`'s teardown (despite the name: it is exactly the
  signal-then-wait-for-exit primitive this needs, for the same Windows
  pipe-teardown race documented on `_spawn`) and calls `start()` again with
  `extraEnvironment` already updated. This interrupts whatever the sidecar was
  doing — an open playback session included — the same way an unrelated crash
  restart already does; a download is a deliberate, infrequent user or
  once-a-week action, not a hidden cost of ordinary use.
- **The yt-dlp row is always there while it is missing, not hidden behind a
  "Problems" framing — revised 2026-09-28 after live testing.** The first
  version hid a "Problems" row entirely unless `location == missing &&
  (choice == null || choice == download)`, and showed a red warning for that
  whole range once it did. Installed in a fresh Windows Sandbox and watched
  live, that read as "OMG THERE'S A PROBLEM" for the ordinary, harmless case —
  most videos play identically with or without yt-dlp, so its ordinary absence
  is not urgent. `YtDlpRowSeverity` (`ytdlp_state.dart`) now has three levels:
  `none` (PATH or an app-managed copy resolves it — say nothing), `info`
  (missing, but nothing has actively gone wrong — declined, undecided, or
  downloading — a calm `tertiary`-coloured row), and `problem` (an attempted
  download that failed — `error`-coloured, and the only case that lights the
  avatar's dot). `_YtDlpMenuItem` is always present at `info` or `problem`,
  positioned below the update row in both root pages (it was above it, and
  first in the signed-in menu, before this revision) — the same
  "always-there, label and colour follow the state" shape `_UpdateMenuItem`
  already uses, rather than a row that is either invisible or alarming. A
  second future check would still add its own severity-shaped condition and
  its own card, not a new abstraction — there is still only one kind to plug
  in by hand. The avatar's dot and the button's tooltip
  (`"<name> — needs attention"` / `"Needs attention. Log in"`) now key off
  `severity == problem` specifically, not "yt-dlp is merely absent"; the
  degraded-session tooltip is unchanged, since it already names a concrete
  reason. Declining no longer hides the row (it only stops the automatic
  background download) — the card just drops its now-redundant "I don't want
  it" button once `choice == declined`, since offering to decline again would
  be a no-op dressed up as a button.

### 2.16 A second player for the quality switch (decided 2026-10-28, `todo.md` 109)

`app/lib/data/playback/swapping_engine.dart`. The in-place switch (F60) still stops the picture and the sound for
0.8 to 2.6 s, because a seek restarts audio and video together and waits for the new video's first frame, and
nothing inside one mpv avoids that. So a switch is made in a second player and swapped in.

- **Composition, not a rewrite.** `SwappingEngine` implements `PlaybackEngine` over two `SwapSlot`s (`MediaKitEngine`
  is one; it gained four members and no behaviour). The shell's engine is a `SwappingEngine`; the hover preview's is
  still a plain `MediaKitEngine`. Every getter and command is the active player's. The streams are re-pointed at the
  swap (`_Forward`), and the state a stream does not repeat is pushed once: position, duration, size, volume,
  `vo-configured`, audio-missing, seeking. `playing` is not pushed: the engine answers `true` until the new player says
  so, so nothing above sees a pause that was only the old player stopping. **A stream written as `_active.xStream` is the
  trap:** it reads fine and works until the first swap, when every listener that attached before it is left on the
  retired player and nothing throws. `test/swapping_engine_test.dart` guards it two ways (2026-11-04): a row per stream
  of `PlaybackEngine`, each listened to before a swap and emitted on from the new player, and a scan of the interface
  against `swapping_engine.dart` that fails when a stream has no row, no `_Forward`, a getter that is not that
  `_Forward`'s `stream`, or a `_Forward` that `_bind` never binds. Routing one stream as `_active.positionStream`, or
  dropping one `bind`, fails both.
- **The standby is paused, never playing.** Two players playing 2160p60 at once dropped 17 to 59% of the frames on the
  one on screen; a paused one with a read-ahead cost nothing (todo 109). It opens the variant paused with a 6 s
  read-ahead (`prepareStandby`), is seeked to the clock plus 5 s, and is swapped in a few tens of ms before the clock
  gets there: `standby.play()` and `old.pause()` together, the picture flipped in the same frame. A seek that ends
  less than 0.6 s ahead is a miss and is aimed again with a lead of 2.5 s (a second re-aim: twice its own seek plus a second; the first seek is cold and says little about the next). Paused, the clock
  stands still, so the standby goes to the exact position and the swap is a flip.
- **Why 5 s, 30 ms.** From the spike (`RILL_VIDEO_ADD_PROBE_SWAP`, release build): the standby was ready 1.2 to 1.5 s
  after it started, and the commands land in 7 to 9 ms, so 30 ms early costs 1 to 8 ms of silence and no skipped sound,
  and 120 ms skipped sound and stepped the clock 133 ms. The lead and the trigger are `SwapTuning`, with
  `RILL_SWAP_FIRST_LEAD_MS`, `RILL_SWAP_REAIM_LEAD_MS` and `RILL_SWAP_TRIGGER_MS` for a measurement run.
- **The picture.** Both players' `Video` widgets are in the tree inside `Offstage`; the active one is on stage, and a swap
  flips the flag, so no texture is created or freed. 0 black frames in 99 to 108 captured around each swap. A standby
  needs a mounted surface before media_kit will do anything to it (a `setVolume` awaited before one never returned), so
  a switch with no `videoSurface` in the tree uses the in-place switch.
- **The fallback chain**, in the order it is tried: the second player; the active player's own in-place `switchVideo`
  (any failure to make the standby ready, a seek that never finishes, a media change, the picture turned off, 30 s);
  the caller's reopen (`VideoSwitch.refused`). Three standbys failing in a row stop the engine trying a second player
  for the session. `RILL_SECOND_PLAYER=0` turns it off.
- **Another audio track rides the same swap (Task 39, F65).** The audio is the file and every video is added to it (F60),
  so a new audio cannot be switched in place. `SwappingEngine.switchAudio` goes straight to the second player: the standby
  opens the same video with the new audio (an ordinary open, nothing in F60 changes) and is swapped in, with the captions,
  the volume and the play state carried over as for a quality switch. **Unlike a quality switch the video is stopped
  first** (`PlaybackState.isSwitchingAudio`, which raises the player's spinner) and plays again once the new track is in:
  the old language playing on after another was picked reads as the pick not taking (the user's call, 2026-11-24). The
  clock then stands still, so the swap is the paused one, a flip at the exact position, and a play or pause pressed
  meanwhile is the state it ends in. There is no in-place step,
  so anything that stops the swap (audio-only, no surface, a standby that would not open) answers `refused` or
  `unsupported` and `PlaybackController.chooseAudioTrack` reopens at the position. The new source comes from
  `playback.open {preload: true, audioTrackId}`, so no second session is opened; it replaces the old one only once the
  new audio plays, which is what keeps every later quality switch, recovery reopen and audio-only toggle on the track.
- **The old player leaves after the swap.** It drops out of the tree, one frame later it is stopped (which ends its
  downloads) and disposed. The next switch makes a new standby: memory is the cost only while one exists (+48 MB at
  720p60, +132 MB at 1440p60, +228 to +268 MB at 2160p60), and returns to the new quality's own level afterwards.
- **A switch made with the media ended parks the standby at its end, and play there did nothing (2026-11-04).** The paused
  swap seeks the standby to the clock, here the end: mpv reports `eof-reached` but media_kit never reports `completed`
  (it does for a media that played there), so `play()` set the button to playing, mpv paused again at once and the clock
  stood still. Pausing and playing again recovered it. `SwappingEngine.play` and `playOrPause` seek to 0 first when the
  clock is within 250 ms of the end. Found with `RILL_MPV_LOG`, which shows `call play`, `kit playing=true` and no
  `mpv pause=no` where a media that played to its end shows `kit completed=false` and `mpv pause=no`.
- **A standby's seek can hang on a range request, and is given up at 10 s (2026-11-04).** Twice in a session of
  the user's a switch to 480p30 (itag 244) took 25 to 31 s: the standby opened in 2 to 3 s, its seek was issued, the
  video restarted and showed a first frame, and the **audio** never became ready, because the stream-level seek to
  the new offset (`stream level seek from 114688 to 5378220`) got no answer from googlevideo for about 18 s, until
  `stop` interrupted it (`Will reconnect … I/O error`). It reproduced on a 2:27 4K 60 fps video, on the rung that failed
  for the user. On a 2:27 4K HDR 60 fps video three of four switches went wrong: one hung as above (31.1 s end to end),
  one had its first seek take 12.9 s and its second 5.2 s and was then not ready in 30 s (32.9 s), one took 13.8 s with
  363 frames dropped on the viewed player, and one was clean (6.9 s). On a 30 fps and a 25 fps video, 13 switches in a
  row were clean. So it is a heavy stream, two of them at once, that makes a standby's seek slow or never answered. The
  cost was the engine's own 20 s seek wait, or the 30 s prepare deadline, and then the in-place switch. `SwapTuning.seekTimeout` (10 s, `RILL_SWAP_SEEK_TIMEOUT_MS`)
  now bounds the standby's seek, and an overrun is a `_SwapAbandoned`, not a failure: a request the network never answered
  is not the engine's fault and does not count towards `maxFailures`. 10 s is above the longest seek that finished
  (6.7 s, on a busy machine). Why it hangs is **not** known, and it is not that the standby reuses the playing media's URLs: two runs of about 40 switches each on
a 2160p60 HDR video, half with the standby opened from freshly resolved URLs, fell back 3 and 0 times in 20 with the same URLs and 4
and 1 in 20 with new ones; the same code went from 7 slow standby seeks in 20 to 1 in 20 between the two runs, so it follows the
machine's and the network's moment (`todo.md` 109, 2026-11-09).
- **Audio-only on and off during a switch killed the player (2026-11-04, a hand check).** `setVideoTrack(false)` drops the
  standby (stops and disposes it) and the swap in flight kept its reference. With the picture back on by the next check
  nothing said the standby was gone, and `_swap` made the disposed player the active one: `[Player] has been disposed`,
  then `unsupported` for every switch and a failing `stop` for every open. `_stillWanted` and `_swap` now check that the
  standby is still the engine's, whatever a dropped standby's own calls throw is an abandoned switch and not a failure, and
  a swap whose commands fail puts the old player back (it keeps the picture and plays) and retires the standby.
- **A switch in place draws no spinner over the picture, and the quality button pulses (2026-11-04).** The busy spinner is
  for a reopen (`isSwitchingQuality`, with its cover), loading, restoring the video and a real stall (`buffering`); a switch
  in place or by the second player (`isSwitchingTrack`) leaves the old picture playing and says so on the button and in the
  note. The button keeps its icon and pulses its lightness (35% to 100% over 0.9 s, one dimmed level under reduced motion)
  instead of swapping in a spinner, so the viewer can still see *what* is loading; the captions button does the same.
- **Open.** One standby open in six failed in the spike (`video-add` produced no track); not understood. The frame-drop
  trigger that sends weak hardware to the in-place switch is not built (`todo.md` 109).

### 2.17 Picking up where the viewer left off (decided 2026-11-09, was `todo.md` 101)

The app keeps a copy of the session and puts it back on the next start. **Two triggers with different rules:** after an
update, always (the updater restarts the app itself, the one restart the viewer did not choose); after a manual close,
only with the setting on, off by default ("Reopen where I left off", Settings › General; it was in the account menu's
Updates panel until Task 40). A launch with the setting off is a fresh start, and the stored copy is removed.

- **What is kept** (`data/session/session_snapshot.dart`): the queue (each row's id, title, channel, thumbnail, length and
  live flags, the playing index, the mix or playlist with its id, title, exhausted flag and page token), the position, the
  page on top (watch, a playlist's page with its id, a search with its text, a channel's page with its target, tab, search
  inside the channel and whether About was open; anything else is home), the volume and the quality last chosen. **No cookie, no stream URL, no response** (`playback.open` resolves again). It is more than the ids
  the todo asked for: a queue row with no title reads as a broken one until something fetches it, and the strings are public
  display text. Audio-only is not in it: it already survives a restart on its own (`audio_only_mode`).
- **Two parts, stored apart** (`SharedPreferences`: `session_queue`, `session_state`). The queue is large and changes rarely;
  the position changes every few seconds, and one blob would rewrite a playlist of hundreds of rows for each tick. A list over
  500 rows is cut to a window around the playing one, and a playlist that lost its tail stops there (its token no longer
  follows the rows that are kept).
- **There is no exit to write from** (the app ends with `TerminateProcess`, CLAUDE.md). `SessionWriter`
  (`ui/session_restore.dart`) writes as things change, debounced by 1 s, plus a 5 s tick for the position, and only what
  differs; what a crash leaves is the last one. It runs only while the setting is on; turning the setting off removes
  what it had written.
- **Once, and never in a loop.** The start reads both parts and the marker, **removes the stored copy before applying
  anything**, then applies. The writer starts after the apply, so it cannot put the rows back before they are known to be
  good. A snapshot that is unreadable, of another format, or older than 7 days is ignored. A restore never overrides what
  the viewer has already started.
- **Applied in order:** volume and quality, then the queue (`QueueController.restoreFrom`, one write that moves the
  playhead so the ordinary open path runs, and a mix or playlist tops itself up from there), then the page after the first
  frame. `PlaybackController.restoreNext` makes that one open **paused**, at the saved position: sound starting by itself
  on launch is a surprise. A video that has gone lands on the ordinary error slate through the same open; there is no retry.
  The account is restored first and not waited for (`restoreAuthWhenSidecarRestarts`).
- **The update marker.** The installer's arguments come from the old version (`rill.iss`), so the new start cannot be told
  it follows an update. `UpdateController.install` saves the session and sets `session_restore_after_update` just before it
  starts the installer, whatever the setting; the next start reads and clears the marker. An install that does not start
  clears it again (and the copy, for a viewer with the setting off).
- **Not kept, on purpose:** scroll positions and open menus; the page stack below the top (Back from a restored playlist
  page goes to the feed); the subscriptions pages; search filters.

### 2.18 The sleep timer (decided 2026-11-21, Task 38)

A timer in the player's settings (*Sleep timer*, under the gear) pauses playback after a time or at an
ending, then runs an end action. `ui/sleep_timer.dart` holds the rules, `data/system_power.dart` the
end actions, and the menu pages are in `settings_menu.dart`.

- **What each kind waits for.**
  - **A duration** counts real time from the moment it is set, on a monotonic clock (`Stopwatch`,
    never the wall clock), whether playback is running or paused. Paused when it runs out, it still
    fires, end action included.
  - **End of chapter** ends at the end of the chapter the playhead is in: the next chapter's start,
    or the video's end. A chapter ends when playback crosses into the next one by a step of 3 s or
    less with no seek in between. A seek (every one goes through `PlaybackController.seek`, which
    reports it on `PlaybackSignals.seeks`) or a larger jump retargets to the chapter it lands in, so a
    seek within one chapter changes nothing.
  - **End of video** is the controller's **real** ending, the point where autoplay would advance.
    `_onCompleted` asks `PlaybackSignals.holdAtRealEnding` *after* `_endedShort`, so a dropped read can
    never fire it. A recovery reopen does not move the queue, so it never counts as anything. When it
    fires the video pauses at its end and the queue does not advance (neither `advance` nor `playedOut`
    is called). Not offered for a live stream. **Play from there opens the video again**
    (`PlaybackController._replayHeld`), from a seek made while held or from the start, so the replay
    has a session and is reported; unpausing the parked player would replay it with none.
  - **After N videos.** The current video is the first. Each start counts as one, whether autoplay,
    Next, a click or the queue started it: the timer counts queue `version` moves, which the retry and
    recovery paths do not make. It fires at the first **real** ending once N have started. **A skip
    is counted and fires nothing:** a video left before its end still counts, but the viewer pressing
    Next is awake, so the timer waits for the next real ending rather than pausing the video they
    just chose. N = 1 is *End of video*.
  - **After N chapters.** The current chapter is the first, and the count carries on across
    autoplayed videos. Each video start counts its first chapter, and a video without chapters
    counts as one. It fires at the first chapter end once N have started. The last chapter's end is
    the video's real ending, through the same hook. A seek into another chapter counts nothing.
    **A chapter list that arrives after playback started** (`video.info` answering late) is not
    a chapter ending: when the list changes, the chapter is worked out again silently.
  - **Nothing left to wait for turns it off.** Stopping playback (the miniplayer's close, a cleared
    queue; not the empty moment of a mix starting) turns off any timer, since no player is left to
    show or change it. A queue that plays out short of N turns off an *After N* timer, which would
    otherwise count a video started hours later and fire there.
- **The fade.** For the kinds whose end is known in advance (a duration, end of chapter, end of
  video), the output goes down over the last **5 s** (10 s until 2026-11-22, shortened at the user's
  request after the hand-off).
  - **Even in decibels, not in volume** (2026-11-22). The first version was linear in gain. mpv cubes
    `volume` (`player/audio.c`), so the amplitude was `gain³`: about 18 dB down at the halfway point,
    and most of the audible change at the very end. The user heard it as "only the last few steps
    change anything". The gain is now `10^(−p)` at progress `p`: amplitude `10^(−3p)`, so 60 dB over the
    fade, 6 dB every tenth, then the pause. `SleepTimerController.fadeGainAt` holds the curve, and
    `sleep_timer_fade_test.dart` checks the equal steps. The volume control has the same
    problem and the same answer: §2.7, "The volume curve".
  - **It fades the output, not the setting.** `PlaybackEngine.setOutputGain` multiplies what reaches
    mpv. `volume`, `volumeStream`, the slider, a mute, a volume step and the session snapshot all see
    the setting.
  - `SwappingEngine` owns both the setting and the gain, and hands each player `setting x gain`,
    including a standby as it is made. So a second player that swaps in mid-fade is already at the
    faded level and the fade goes on there. Its `volumeStream` is therefore the one stream not
    forwarded from a player (`swapping_engine_test.dart` names the exception).
  - **The gain is 1 whenever playback is not playing**, so the volume comes back the moment playback
    pauses, from anything, and is never silent at the next play. The fade picks up again on play.
  - **Nothing the viewer does in the window stops the fade (the user's call, 2026-11-22).** A key, a
    click, a scroll or a volume change all used to turn the timer off during the fade. Task 38 asked
    for that, on the reasoning that input means the viewer is awake. At the hand-off it read as the
    timer breaking whenever the app was touched near its end. Now **only turning the timer off stops
    it**: *Off*, or another choice. A volume change during the fade sets the level the fade goes on
    from. The input observers and `PlaybackSignals.volumeChanges` were removed with it.
- **When it fires:** pause, restore the volume, turn the timer off, show "Sleep timer: paused" (on the
  control bar, or in the miniplayer's channel line), then run the end action.
- **To stop a timer, pick Off or another value.** There is no warning before it fires and no
  *+10 min*. It survives quality switches, second-player swaps, recovery reopens, audio-only, the
  miniplayer and fullscreen, because it lives in a provider above all of them and reads only the
  controller's state and the engine's streams. It is never put back by the session restore (§2.17).
- **End actions.** *Do nothing* is the default.
  - *Close Rill* is `appWindow.close()`, the window close button's own path, so the session snapshot
    and the exit (`main.cpp`) run as for any close.
  - *Sleep* (offered only when `IsPwrSuspendAllowed`) and *Hibernate* (only when
    `IsPwrHibernateAllowed`) go through `SetSuspendState`.
  - *Shut down* (`EWX_POWEROFF`) and *Restart* (`EWX_REBOOT`) go through `ExitWindowsEx`, with the
    reason `SHTDN_REASON_FLAG_PLANNED`.
  - All four first enable `SE_SHUTDOWN_NAME` for the process. A non-elevated user's token lists it as
    Disabled (`whoami /priv`, measured 2026-11-21), so no elevation is needed.
    `system_power_test.dart` resolves every binding and enables the privilege; it calls neither
    action.
  - **Never `EWX_FORCE` or `EWX_FORCEIFHUNG`, and no `bForce`:** an app holding unsaved work must be
    able to stop a shutdown, and Windows shows its own "apps are preventing shutdown" screen.
  - The calls are FFI, as `hard_exit.dart` is: `package:win32` binds none of them.
  - While the countdown is up, Escape is its *Cancel* and nothing else (`PlayerShortcuts` stands
    aside), so cancelling does not also leave fullscreen.
  - **A system action waits 30 s first**, with *Cancel* and Escape, in a banner over the whole window
    (`SleepCountdownBanner`), because a mistaken shutdown loses work in other apps. This is separate
    from the timer, which has no warning.
  - **The choice is not remembered across a restart of Rill.** It goes back to *Do nothing*, so a
    shutdown chosen weeks ago surprises no one. While Rill runs it stays until changed.
- **The menu.** The root row reads the state (`Off`, `12:34`, `End of video`, `After 3 videos`, plus
  `· then Sleep`).
  - The timer page lists Off, 1 to 60 minutes, *End of chapter* (only with chapters), *End of video*
    (not live), *Custom…* and *When it ends*, with the current choice ticked.
  - *Custom…* takes a duration (minutes and seconds, 0:01 to 23:59:59), *After N chapters* (with
    chapters) and *After N videos* (1 to 99, a stepper). It remembers its last values in
    `SharedPreferences`.
  - Enter starts, and Escape goes back a page there, from a field or a button. A field holds the
    player shortcuts off (`textEntryHasFocus`).
- **The moon** (`SleepTimerIndicator`) is in the control bar and the miniplayer. It shows the time
  left for a duration and is alone otherwise. In the vertical bar it is always alone, because the
  time overflowed a narrow portrait bar.
  - **It is a button** (`KeyboardTap`), so the keyboard and a screen reader reach it. On the bar it
    opens the timer page and is a menu anchor like the gear, so a second press closes it. In the
    miniplayer it opens the watch page with the timer page up.
  - It names itself once, with the spoken time, and carries a silent in-tree tooltip.
- **Screen readers** (2026-11-22):
  - The menu's ticked rows (the timer's pages, and the captions and quality pages that share the
    rows) say `selected` through a merged `Semantics`, since the tick is colour only.
  - "Sleep timer: paused" is a live region on the bar and in the miniplayer's channel line.
  - The countdown is announced once, not every second.
  - Not yet checked: Narrator itself on these pages (`todo.md` 114).

### 2.19 Settings (decided 2026-11-24, Task 40, was `todo.md` 69 and 16)

**One rule decides where a setting lives:** what belongs to the video playing now stays with the video, in the
player's menu (quality, this video's captions and audio track, audio only, the sleep timer); what is app-wide lives on
the settings page, and **only** there. A setting has one provider and one stored value; the one place it may show twice
is the same provider drawn in two places, never a second copy of the value.

- **A dialog over whatever page is open** (`ui/settings/settings_page.dart`), chosen over a page (a page left a
  wide window half empty, and a centred panel on the page was tried first). It is opened from the rail's
  *Settings* tile, pinned to the rail's bottom, with **Ctrl+,** from anywhere (`SettingsShortcut`, beside the
  player's shortcuts in the shell; those never match with Ctrl held), from the account menu's *Settings* row,
  signed in or out, and from the menu's update and yt-dlp rows, which open it at About when there is something to
  act on. **Not a route, and its scrim starts below the top bar**: a
  `showDialog` barrier covers the whole navigator, and every page draws its own top bar — the window buttons
  included — inside it, so a modal route would leave minimize, maximize and close dead (the login page did that
  once). It is an `OverlayEntry`, as the account menu is: the scrim covers the page and the rail, focus is held in
  the dialog's own scope, and the X, Escape or a click on the scrim close it, giving focus back to what had it.
  Escape from the top bar's search box, which stays live, belongs to the field. Over the watch page the player's
  keyboard shortcuts stand down while it is open (`settingsDialogOpen`), so arrows and Space work its controls.
  **A sidebar of sections, one shown at a time** (chosen over one long page, tabs, and a hub of tiles: about
  twenty controls today, two more sections coming), at most 1000×760 and a fixed size, so switching section does
  not resize it; the section scrolls inside. Switching section is not navigation, and the section shown is kept
  for the run. A group's title and description sit **above** its card: inside it, they read as a setting with no
  switch.
- **A section is one file and one line.** `sections/<name>_section.dart` exports a `SettingsSection` (id, title,
  icon, order, builder), and `settings_sections.dart` is the only list of them; the sidebar and the content are
  built from it. Order is spaced by ten: General 10, Feeds 20, Captions 30, Zoom 40 (Task 41), Audio languages 50
  (`todo.md` 84), About 90.
- **What moved, with its stored key unchanged** so nobody lost a value: the accent (`accent_seed_argb`, from a
  temporary debug button, now deleted), "Reopen where I left off" (`restore_session`), the home rows
  (`shelf_visible_*`) and promoted videos (`promoted_visible`) from the account menu, yt-dlp's card from
  the account menu's yt-dlp page (its row there now opens About), "Keep caption style"
  (`keep_caption_style`, now "Remember caption style") and *About & Licenses* from the player's *More options*.
  **New:** members-only videos (`members_only_visible`, on by default), which now filters every list — the feeds,
  the home rows and the related videos — as promoted videos already did.
- **Two things are shown twice, each on one provider.** The updater's card (`UpdatePanel`) is on Settings › About
  and on the account menu's own Updates page, where it always was; its switch (`update_auto`) is on About only. And caption style: the
  player's Style page and Settings › Captions both write `captionsProvider`'s style; the player's is there to
  judge a style over a picture. The style
  is remembered across videos only while "Remember caption style" is on (off, a style lasts until the next video),
  so the settings page's editor works only while it is on: a default the next video throws away is not a default.
  Turning it on saves the style showing then.
- **No overlays inside it.** It scrolls and its sections swap, so a Material `Slider`, `Tooltip`, `MenuAnchor` or
  dropdown would graft a semantics node under an anchor that goes away (F51). Choices are chips, colours are
  swatches, a number is a stepper, and nothing has a tooltip; every control names itself and its state once.
- **Placeholders stay placeholders.** The account menu's Appearance (theme), Display language, Restricted Mode and
  Location rows, and the player's *More options* rows, are not built by this.

### 2.20 `RpcClient._spawn` starts the sidecar in a guarded zone (decided 2026-12-01, was `todo.md` 113)

CI failed `quality_in_place_test.dart` three times (runs 43976683267, 44007227084, 44988309374; 2026-11-16 to 11-22)
with `SocketException: Write failed (OS Error: The pipe is being closed, errno = 232)`, unhandled, on whichever test was
running. **The cause was found and fixed first by `817f258` (2026-11-22):** a line written to a sidecar that is dying
fails on the pipe, and the SDK reports it only on `process.stdin.done`, which nothing listened to.
`rpc_client_test.dart` ("a write the sidecar cannot take") reproduces it with `fake_sidecar_deaf.ts`. No CI run since has
shown the error (23 green runs to 2026-12-01). This section is the second layer, written on 2026-11-17 before the cause
was known, when the guess was that the error came out of `Process.start`'s own async machinery.

- **The start runs in `runZonedGuarded`** (`_startGuarded`). What `Process.start` schedules, the pipes' sinks included,
  is bound to the zone it was called in, so their async errors arrive at the zone's handler. **Before the start has
  completed** an error fails that attempt and `_spawn` retries (≤5 attempts); a process that arrives after its attempt
  was abandoned is killed, not leaked. **After it has completed** the process stands and the error is dropped: a dead
  sidecar is already handled by the exit handlers on stdout (`_handleExit(process)`), and re-spawning on a pipe error
  would double-start a healthy one. It is logged (`rill: sidecar pipe error after start`) only while that process is
  still `_process`, as `817f258`'s listener did: a killed or replaced sidecar's pipe failing is expected, and every
  restart would otherwise leave a line.
- **It receives the `stdin.done` error, so `817f258`'s listener does not (measured 2026-12-01).** Errors do not cross
  error-zone boundaries: `stdin.done` is a future of the guarded zone, the listener is attached outside it, and the
  error goes to the zone's handler instead. With the guard, `rpc_client_test`'s deaf-sidecar test logs the zone's line,
  and still passes with the listener deleted. The listener stays as the fallback if the guard is ever removed; the test
  covers both, so neither one alone is mutation-checked by it.
- **Forced failures** (`test/rpc_client_spawn_test.dart`, through `RpcClient.processStarter`, a `@visibleForTesting`
  seam over `Process.start`): an error raised from a timer before the start completes (retried, the late process
  killed); the same error after it completes (logged, and logged only for the live process when a replaced one fails
  too); and a `stdin` write that fails asynchronously, from an `IOSink`
  built inside the starter as the real pipe's sink is. With the zone removed the others fail with the error
  unhandled; the `stdin` one then passes, because `817f258`'s listener catches it (measured 2026-12-01). The pre-start case,
  the one only the guard covers, has never been seen for real.
- **Production cost:** one zone per spawn. A future created inside the guarded zone (`exitCode`, `stdin.done`) does not
  deliver its errors to a listener outside it, as above; `killForTestAndWait` only awaits `exitCode`'s value.

### 2.21 Ultrawide zoom and black-bar removal (decided 2026-12-10, Task 41)

**The zoom is a Flutter transform inside the engine's own surface widget** (`data/zoom/zoomed_video.dart`, used by
`videoWidget`): a scale about the middle and a clip. One `ZoomedVideo` sits over both of `SwappingEngine`'s players, so a
quality swap keeps it and the watch page, fullscreen, theatre and the miniplayer follow without knowing. Captions are
drawn by Flutter from the unzoomed box and follow `videoLayerLink`, whose target is outside the transform, so they do not
move. Nothing is set in mpv. **Crops (Auto, Cover, the ratios) are drawn in fullscreen
and theatre only; zoom steps everywhere** (owner's call, 2026-12-10): elsewhere the player is the shape of the video, so
a crop has nothing to grow into. **While zoom is on, the theatre player is therefore as wide as the page** (not in
audio-only), where it used to take the video's shape. The mode and crop are kept and scanning goes on outside it; the crop keys pass through and the
menu's *Crop and Zoom* page lists the crops greyed there, under a line saying where they work (`todo.md` 120). The engine carries the view as a `ValueNotifier<ZoomView>`, so `data/` needs no Riverpod.

**Frames come from the video plugin, not from mpv** (F66). `rill_video_sample` (our patch in
`third_party/media_kit_video/windows`, marked `rill patch (Task 41)`) halves the rendered texture on the GPU until it is
at most 600 lines and reads that back; one Dart isolate calls it through FFI and measures. The mpv handle only names the
output, so a disposed player answers nothing. **Take this patch along when the vendored package is updated.** The sample
is the picture before Flutter's transform, so a zoom cannot feed back into what is detected.

**What counts as a bar** (`bar_detect.dart`): every row or column from the edge with no pixel brighter than the
threshold, up to 40% a side. **When it is cropped** (`auto_crop.dart`):
- a frame less than 30% lit decides nothing;
- the crop is centred: opposite sides lose the same, the smaller of the two;
- at most 25% top and bottom and 35% left and right; a side where the scan reached 40% is no decision;
- zooming in needs 3 scans that agree within 0.8% of the picture, spanning at least 6 s of scanning, so a box on black
  for two seconds changes nothing (a centred one that stays longer, a title card, still can);
- zooming out happens on the first scan that finds anything in a cropped area;
- text or a logo in a bar keeps that side uncropped for 2 minutes after it was last seen, so burned-in subtitles do not
  make the picture jump with every line.

**Picking *Auto* by hand skips the waiting:** one frame is read at once, playing or paused, and its crop is applied (a
frame too dark to count leaves the question open for the next). The ordinary rules take over from there.

While a crop waits to be confirmed scans are at most 2 s apart, whatever the frequency set, or a 60 s setting would take
three minutes. Scanning runs only in *Auto*, while playing, not in audio-only, not while the window is hidden.

**Which video the zoom belongs to** (`ui/zoom/zoom_controller.dart`): it resets when `playback.item.id` changes and on
nothing else, so a quality switch, a recovery reopen, a retry, a player swap and audio-only keep it. A new video starts in
*Auto* with *Remove black bars on new videos* on, else *Original*. Zoom steps are 100% to 300%; picking a mode returns to
100%.

**Keys** go through `PlayerShortcuts` after the player's own, under the same rules. A binding is checked against
`playerShortcutFor`, the player's own table, so a key the player gains is refused without being listed again.

## 3. Phasing

**Phase 1 — plain URLs.** Browse as `WEB`, resolve as `VISIONOS` with `IOS_PRODUCER`,
yt-dlp and `ANDROID`'s 360p floor behind it, hand mpv two URLs. No SABR, no manifest generation, no media proxy.
This is the current build target.

**Phase 2 — SABR → local DASH bridge.** Required when tiers 1 and 2 both stop serving
plain URLs — as `WEB` already has, and as `ANDROID_VR` effectively did (F5). This
read "when `MWEB` goes SABR-only" while `MWEB` was tier 2 (§2.4). The sidecar manages the SABR session via `googlevideo`'s
`SabrStreamingAdapter` and exposes a generated `.mpd` plus segment endpoints on
loopback, so mpv sees standard DASH. Segment-granular, never byte-range.

Do not build Phase 2 speculatively. Do keep the `playback.open` contract
identical across both so the swap touches only the transport.

---

## 4. Failure modes to design for

| Trigger | Symptom | Response |
| --- | --- | --- |
| Cookie rotation | Empty feed, `logged_in: true` | `auth.verify` fails → re-auth prompt |
| `VISIONOS` goes SABR-only | Tier 1 declines on every video; opens fall to `IOS_PRODUCER`, 1080p at most (F72) | Phase 2, once that client goes too |
| The stream server refuses an identity's `VISIONOS` addresses, as it came to refuse all of `ANDROID_VR`'s (F20, F71) | Tier 1 does **not** decline: `/player` is `OK`, and mpv gets 403 for picture and sound | Asked again as somebody new, up to three times, then as `IOS_PRODUCER`, which lets the same people in, up to 1080p (§2.3, F72) |
| New renderer type | Items silently missing | Tolerant parser skips; log unknown types |
| Undeciphered `n` | ~50 KB/s, constant buffering | Never let a raw URL cross the RPC boundary |
| Age-restricted | `playback.open` fails | An age gate that survives the anonymous ladder answers `AGE_VERIFICATION_REQUIRED`, not `STREAM_UNAVAILABLE`; if the account has a cookie, one further in-memory retry (`age-restricted.ts`) tries the same video with the cookie and a PO token before giving up (**A12**, **F46**, **F48**) |
| Vevo | `playback.open` fails | Falls through to yt-dlp — the age-restricted retry is specific to that error code and does not apply |
| `yt-dlp` not installed | The ladder is `VISIONOS`, `IOS_PRODUCER`, then the 360p floor; the videos tier 4 exists for (age-restricted, Vevo) fail as "Unavailable" with nothing naming the cause | Probed and warned at startup, and reported in the `event.ready` handshake as `capabilities.ytDlp` (`protocol.md` §2) |
| ffmpeg opens with `Range: bytes=0-` | HTTP 403 on an `MWEB` URL that fetches fine under a bounded range | Resolve as `VISIONOS` — ladder tier 1, whose URLs answer 206 at every offset (F11). F10 is also why `MWEB` left the ladder (§2.4) |
| YouTube throttles this connection's anonymous resolution (~180 resolutions an hour, F20) | `LOGIN_REQUIRED — "Sign in to confirm you're not a bot"` on every tier, still refused after tier 1's fresh visitor id | `RATE_LIMITED`, `retry: user`: the watch page says the connection is limited and offers a retry. Not terminal — a lower tier may still get through (`protocol.md` §4) |
| The visitor id stops convincing YouTube | `LOGIN_REQUIRED`, or some other status, or `OK` with an empty adaptive ladder — nobody has observed an expired id, so the shape is unknown (F14) | Mint a fresh server-issued id and retry once on **any** non-`OK` or empty-ladder tier-1 response, then decline to the next tier. Gating on `LOGIN_REQUIRED` alone would let an unknown expiry shape stop resolution silently |
| A libmpv pin bump lands modern FFmpeg | Playback looks perfect until the first seek, then freezes at the target with nothing logged | `stream-lavf-o=request_size=1048576` is set unconditionally (F11, F13); the exact pin that would keep the bump from arriving unnoticed is specified in §2.4 and waits on `app/` existing |
| Audio attach race condition | Video buffers forever, progress bar spins | Await `stream.duration.firstWhere((d) => d > 0)` only if `state.duration <= 0` because if the load was fast, the stream already fired the event. On a timeout failure, surface the error and explicitly hide the `Video` widget so the spinner doesn't run forever. (Observed failure rate before fix: 1 in 3 launches; after fix: 0 in 10). **Applied 2026-08-03** |

The `n` case deserves a type-level guard: a branded `SignedUrl` type in the
sidecar that only the decipher path can construct.

---

## Appendix — decisions and rejected alternatives

**A1. Flutter over WinUI3.** The app should look like YouTube, not like a
Windows app, so Flutter drawing everything is an advantage. libmpv handles
YouTube's separate DASH tracks natively; Media Foundation does not.
*Rejected: WinUI3.*

**A2. JS sidecar over pure Dart.** youtubei.js and googlevideo have no
equivalent in Dart. A headless Node process renders nothing and is unrelated to
the Electron objection. *Rejected: reimplementing InnerTube and SABR in Dart.*

**A3. Own parser over youtubei.js's.** Forced by F2, not preference.
*Rejected: typed accessors.*

**A4. Cookie auth over device-code OAuth.** OAuth is closed, and TV context
lacks the chip bar. *Rejected: device-code OAuth.*

**A5. Two independent client calls over cross-client CPN bridging.** F6 shows
reporting works from the WEB session directly. *Rejected: propagating the MWEB
CPN into WEB reporting.*

**A6. Segment-addressed DASH over a byte-range media proxy (Phase 2).** SABR is
time- and segment-addressed; a byte-range interface is an impedance mismatch
that creates seek races and pause timeouts. *Rejected: ring buffers with HTTP
range requests.*

**A7. Inno Setup over MSIX.** MSIX must be signed by a certificate the machine
trusts. Self-signed makes every user install the certificate by hand, which
defeats an update that needs no manual step; the ways out are a purchased
certificate or a Store submission, and neither fits an unattended daily build.
It also makes the install directory
read-only and virtualises writes under `%LOCALAPPDATA%`, which is where the
release log lives (§2.11). *Rejected: MSIX, and `.appinstaller` auto-update with
it.* Also rejected: WinSparkle / `auto_updater`, whose native dialogs would sit
badly in the app's own chrome, and which cannot apply an MSIX.

**A8. One tool-less model call over an agent with a shell, for release notes.** The
notes are written inside the job that holds the signing key, from commit text that
anyone who lands a commit on a public repository can influence. A model that can
only return text can only produce bad text, and that text is validated; an agent
with a shell and the repository is a larger thing to trust in that job, and slower
and dearer for a task that needs no exploration. The one thing an agent does well
here — reading a diff to classify a terse commit — is approximated by putting a
short excerpt in the prompt. *Rejected: `claude-code-action` or any agent with
tools; asking the model for finished markdown instead of JSON that a template
renders.*

**A9. The version derived from history, over a stored counter.** The first scheme was the
commit count as the patch, which could not say "a merged PR adds to the minor" or take
an override. Rejected: a bot that commits a bumped version back to `main` on each merge
(noise, a race between two merges, and a push that needs its own permissions), and an
override held in a repository variable or a dispatch input, which lives outside the
reviewed history: a later computed version could then fall below the override and the
app, which installs only a higher one, would stop offering updates. *Rejected: bump
commits, variables, dispatch-time overrides.*

**A10. The app runs the update, on a click, over a signed manifest.** Rejected:
installing without asking, on exit or on the next launch — the installer closes
the app, and doing that unprompted is exactly the interruption the updater must
never cause. A modal "update available" dialog, for the same reason. A feed URL,
key or asset prefix that can be changed at runtime (a setting, an environment
variable, a file): that would make whoever can write it a trust root, so the
test overrides are compile-time defines that a release build ignores. Verifying
a re-encoded manifest instead of the bytes served, which would make the
signature depend on a JSON encoder agreeing with Node's. Starting the installer
with `Process.start(detached)`: it stays in the launcher's job and is killed
when the app exits (§2.14). `JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK` on the
launcher's job instead of an explicit breakaway: every child would escape, the
sidecar included, and the job exists to take it down. A separate https check
beside the prefix: two rules that must agree are one rule that can drift.
*Rejected: silent auto-install, modal prompts, runtime-configurable trust,
re-encoded verification, detached `Process.start`, silent breakaway.*

**A11. yt-dlp: hash comparison over version/tag chasing, the app as the only
writer of its own copy.** Comparing the installed file's SHA-256 against
`SHA2-256SUMS`'s answers "does this need a refresh" with data already fetched
for verification; resolving `releases/latest`'s redirect to read a tag out of
the URL would be a second round trip for a fact the first one already implies.
*Rejected: parsing the release tag to decide whether to refresh.* PGP
verification runs through `dart_pg`, a pure-Dart OpenPGP implementation,
matching the updater's own pure-Dart Ed25519 choice — no platform plugin
between the app and the bytes it is checking. *Rejected: an FFI-based OpenPGP
library, or shelling out to `gpg` (which the target machine may not have).*
The installer is the only writer of `YtDlpConsent`; the app never writes it
back, even to reconcile a value a silent update's task-default reset —
`ytdlp_choice` in `shared_preferences` is the only state that matters once it
exists, and giving the registry a second writer would make two things capable
of being "the" answer. *Rejected: the app re-syncing the registry key.*

**A12. `AGE_VERIFICATION_REQUIRED` is its own error code; a file-based cookie
for tier 4 (`yt-dlp`) was tried and reverted, then replaced by a narrower,
in-memory exception — decided 2026-09-28, revised 2026-09-29, shipped
2026-09-29, `docs/todo.md` 54, F46, F48.** Three separable decisions, kept
apart on purpose: the first held up, the second did not, and the third is
what actually replaced it.

*The error code stands.* Every resolve-path client (`VISIONOS`, `ANDROID`) is
anonymous by design (A5, Task 22 §8, `resolve-anonymous.test.ts`), so an
account-level age gate reaches every one of them identically whether or not
the app is signed in — the bug as reported. A ladder that sees the gate and
finds nothing below it answers `AGE_VERIFICATION_REQUIRED` (`errors.ts`,
`protocol.md` §4) rather than the generic `STREAM_UNAVAILABLE`, so the watch
page can offer "Sign in" when signed out instead of a *Try again* that cannot
work either way. *Rejected: reusing `AUTH_REQUIRED`* — that code already means
"sign in and this will work" (`VIDEO_MEMBERS_ONLY`'s own doc note draws the
same line for a different reason), and F46 shows sign-in alone is not
reliably sufficient here either; a single code with one `retry` value, read
by the client against its own `AuthState.isSignedIn`, is honest about both
outcomes without the sidecar's `RETRY_BY_CODE` table disagreeing with itself
between two call sites. The signed-in copy no longer claims to know the
cause — `player_slates.dart`'s `AgeVerificationRequiredSlate`, corrected
2026-09-29 — because F46 found the first diagnosis was itself the trap this
finding describes.

*Handing tier 4 the cookie via a file is reverted, not merely paused.* The
original version of this decision had `tierYtDlp` write the browse cookie to
a throwaway Netscape cookie-jar file for yt-dlp's `--cookies` flag, deleted in
a `finally`. That flag has no non-file form — checked directly against
`yt-dlp --help`, not assumed — and Task 22 §5 is explicit: *"Never write a
cookie to disk outside the credential store. No temp file… do not
reintroduce the pattern under a new name."* A `finally` block does not
satisfy that: the rule exists for the crash between the write and the
delete, not for the ordinary case where the delete runs.
`resolve-anonymous.test.ts`'s narrowed exception for this call was reverted
along with the code it was guarding — the file was back to its original,
unqualified check, until the paragraph below.

*A narrower, in-memory exception replaced it.* `playback/age-restricted.ts`
is one function, called from nowhere but `rpc/server.ts`'s `playback.open`
handler, and only after the anonymous ladder has already declined every tier
with `AGE_VERIFICATION_REQUIRED`. It reads the cookie *value* off
`BrowseAuth.cookieForAgeVerification` — never `browseAuth.session()`, which
would hand resolution the browse `Innertube` object itself (its CPN, its
cache, its revision) and actually bridge the two clients the way A5 forbids —
and builds one throwaway `Innertube.create({ cookie, po_token,
client_type: WEB_CREATOR })` session with both as ordinary strings, never a
file. `resolve-anonymous.test.ts` now whitelists this one call site by name
and asserts the distinction directly (`playback.open reads only the cookie
value off browseAuth, never the browse session`), rather than excluding the
method from the sweep the way the reverted version needed to. F48 has the
measurements this rests on: the cookie alone and the token alone were both
independently shown insufficient, `WEB_CREATOR` was the one client this was
actually tested against (a token minted for it is not shown to transfer to
another), and the PO token is minted once per video and reused rather than
threaded out of `openPlayback`'s return value — cheap enough, once the shared
minter is warm, that a second `mint()` call for the same video is not waste.
