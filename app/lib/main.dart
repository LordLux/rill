import 'dart:async';
import 'dart:io';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import 'data/hard_exit.dart';
import 'data/log_capture.dart';
import 'data/preferences_backup.dart';
import 'data/playback/engine.dart';
import 'data/playback/mpv_log.dart';
import 'data/playback/swapping_engine.dart';
import 'data/rpc/client.dart';
import 'data/ytdlp/ytdlp_paths.dart';
import 'domain/ytdlp/ytdlp_state.dart';
import 'domain/youtube_link.dart';
import 'theme/accent.dart';
import 'theme/app_theme.dart';
import 'ui/audio_delay_probe.dart';
import 'ui/audio_mode_controller.dart';
import 'ui/focus_probe.dart';
import 'ui/focus_ring.dart';
import 'ui/hide_queue_controller.dart';
import 'ui/members_only_preference.dart';
import 'ui/posts_view_preference.dart';
import 'ui/promoted_preference.dart';
import 'ui/shelf_visibility.dart';
import 'ui/key_diag.dart';
import 'ui/keyboard_resync.dart';

import 'ui/auth_controller.dart';
import 'data/auth/cookie_jar_dump.dart';
import 'ui/auth_probe.dart';
import 'ui/debug_player.dart';
import 'ui/hover_preview.dart';
import 'ui/page_wrapper.dart';
import 'ui/pages/feed.dart';
import 'ui/playback_controller.dart';
import 'ui/player/captions_probe.dart';
import 'ui/player/controls_probe.dart';
import 'ui/player/launch_probe.dart';
import 'ui/player_shell.dart';
import 'ui/queue_controller.dart';
import 'ui/rill_binding.dart';
import 'ui/semantics_probe.dart';
import 'ui/session_probe.dart';
import 'ui/standby_probe.dart';
import 'ui/scroll_step.dart';
import 'ui/session_restore.dart';
import 'ui/swap_spike.dart';
import 'ui/video_add_probe.dart';
import 'ui/zoom/zoom_settings.dart';
import 'ui/zoom_probe.dart';
import 'ui/update_controller.dart';
import 'ui/ytdlp_controller.dart';

Future<void> main() async {
  RillBinding.ensureInitialized();
  KeyboardNavigation.install();
  KeyboardResync.install();
  // First, so nothing below can print a cookie or an error the log misses.
  // `YT_COOKIE` is the development path's cookie (the sidecar reads it too).
  installErrorLogging();
  registerLogSecret(Platform.environment['YT_COOKIE'] ?? '');
  await initializePreferencesBackup();
  await runLogTest(Platform.environment['RILL_LOG_TEST']);
  MediaKit.ensureInitialized();

  // If the harness environment variables are set, boot directly into the debug player harness
  if (Platform.environment.containsKey('NY_MODE') || Platform.environment.containsKey('NY_VIDEO_ID')) {
    final config = HarnessConfig.fromEnvironment();
    try {
      final source = await StreamSource.load(config);
      runApp(HarnessApp(config: config, source: source));
    } on Object catch (error) {
      stderr.writeln('harness: $error');
      runApp(FailedApp(message: '$error'));
    }
    return;
  }

  // `RILL_AUTH_PROBE=1` checks Task 22's two WebView2 stop conditions — can it
  // return cookies, and can sign-out clear the jar — against a signed-out
  // youtube.com, and exits. No account, no credentials.
  if (Platform.environment['RILL_AUTH_PROBE'] == '1') {
    runAuthProbe();
    return;
  }

  // `RILL_SESSION_PROBE=<minutes,…>` renews the session in a WebView2 profile, asks
  // YouTube about it, and exits. Names and verdicts only (`ui/session_probe.dart`).
  final sessionProbe = Platform.environment['RILL_SESSION_PROBE']?.trim();
  if (sessionProbe != null && sessionProbe.isNotEmpty) {
    runSessionProbe(sessionProbe);
    return;
  }

  // `RILL_AUDIO_PROBE=<plan>` measures the resume/seek audio delay and exits.
  final probePlan = Platform.environment['RILL_AUDIO_PROBE']?.trim();
  if (probePlan != null && probePlan.isNotEmpty) {
    _runAudioProbe(probePlan);
    return;
  }

  // `RILL_ZOOM_PROBE=survey|perf|all` measures Task 41's frame grabbing and bar detection and exits.
  final zoomProbe = Platform.environment['RILL_ZOOM_PROBE']?.trim();
  if (zoomProbe != null && zoomProbe.isNotEmpty) {
    runZoomProbe(zoomProbe, runApp, hardExit);
    return;
  }

  // `RILL_VIDEO_ADD_PROBE=1` measures a quality switch done as `video-add` and exits.
  if (Platform.environment['RILL_VIDEO_ADD_PROBE'] == '1' && Platform.environment['RILL_VIDEO_ADD_PROBE_SWAP'] == '1') {
    runSwapSpike(runApp, hardExit);
    return;
  }
  if (Platform.environment['RILL_VIDEO_ADD_PROBE'] == '1' && Platform.environment['RILL_VIDEO_ADD_PROBE_DUAL'] == '1') {
    runDualProbe(runApp, hardExit);
    return;
  }
  if (Platform.environment['RILL_VIDEO_ADD_PROBE'] == '1') {
    runVideoAddProbe(runApp, hardExit);
    return;
  }

  // Boot the app normally.
  //
  // The engine is created here, on the `ProviderScope` — above the `MaterialApp`
  // and therefore above the `Navigator`. That placement is the whole of task
  // §1: a `Player` owned by the watch route is destroyed on pop, which makes a
  // mini-player and background playback impossible. Owned this high, playback
  // surviving a route change is not a feature, it is the absence of a bug.
  // `RILL_LAUNCH_PROBE` needs mpv's own log to tell a dead URL from one mpv
  // never opened. Off otherwise: `v` is thousands of lines a run.
  // `RILL_MPV_LOG=<path>` writes both players' log to a file (`mpv_log.dart`).
  // Two players behind one engine, so a quality switch need not stop the picture
  // (`architecture.md` §2.16). `RILL_SECOND_PLAYER=0` turns the second one off.
  // Each player of the shell is `shell0`, `shell1`, … in that log, so the two sides of a swap can be told apart.
  var shellPlayers = 0;
  final engine = SwappingEngine(
    () => createEngine(
      'shell${shellPlayers++}',
      logLevel: Platform.environment['RILL_LAUNCH_PROBE'] == '1' ? MPVLogLevel.v : null,
    ),
    enabled: Platform.environment['RILL_SECOND_PLAYER'] != '0',
    tuning: SwapTuning.fromEnvironment(),
    trace: (line) => stderr.writeln('rill: $line'),
  );

  final drawerOpen = await readDrawerOpen();
  final audioMode = await readAudioMode();
  final hideQueue = await readHideQueue();
  final restoreSession = await readRestoreSession();
  final scrollStep = await readScrollStep();
  final shelfVisibility = await readShelfVisibility();
  final promotedVisible = await readPromotedVisible();
  final membersOnlyVisible = await readMembersOnlyVisible();
  final postsView = await readPostsView();
  final zoomSettings = await readZoomSettings();

  // Decided before the sidecar can possibly spawn — `RpcClient` reads
  // `extraEnvironment` at its very first `_spawn`, which the first RPC call
  // (well below, off `authProvider.notifier.restore()`) can trigger. PATH
  // always wins and is left untouched; only the app-managed copy is ever
  // pointed at explicitly (docs/todo.md 49).
  final ytDlpResolution = resolveYtDlp();
  if (ytDlpResolution.location == YtDlpLocation.appManaged) {
    RpcClient.instance.extraEnvironment = {'YT_DLP_PATH': ytDlpResolution.path!};
  }

  final container = ProviderContainer(
    overrides: [
      playbackEngineProvider.overrideWithValue(engine),
      audioModeProvider.overrideWith(() => AudioModeController(initial: audioMode)),
      hideQueueProvider.overrideWith(() => HideQueueController(initial: hideQueue)),
      shelfVisibilityProvider.overrideWith(() => ShelfVisibility(initial: shelfVisibility)),
      promotedVisibleProvider.overrideWith(() => PromotedVisible(initial: promotedVisible)),
      membersOnlyVisibleProvider.overrideWith(() => MembersOnlyVisible(initial: membersOnlyVisible)),
      postsViewProvider.overrideWith(() => PostsViewController(initial: postsView)),
      restoreSessionProvider.overrideWith(() => RestoreSessionController(initial: restoreSession)),
      zoomSettingsProvider.overrideWith(() => ZoomSettingsController(initial: zoomSettings)),
      scrollStepProvider.overrideWith(() => ScrollStepController(initial: scrollStep)),
      drawerStateProvider.overrideWith(() => DrawerStateController(initial: drawerOpen)),
    ],
  );

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const RillApp(),
    ),
  );

  // Built now rather than on first use, so its first check is 30 s after
  // launch whether or not anything has looked at it yet (architecture.md §2.14).
  container.read(updateControllerProvider);
  // Same reasoning: the startup log line and the weekly refresh both need to
  // run whether or not anyone opens the account menu (docs/todo.md 49).
  container.read(ytDlpControllerProvider);

  doWhenWindowReady(() {
    const initialSize = Size(1280, 720);
    appWindow.minSize = const Size(640, 480);
    appWindow.size = initialSize;
    appWindow.alignment = Alignment.center;
    appWindow.title = 'Rill';
    appWindow.show();
  });

  // Restore the stored session before anything asks the sidecar a question the
  // answer depends on — Task 22 §6's last paragraph. Not awaited: a cold
  // credential-store read plus an `auth.setCookie` round trip is not something
  // the first frame should wait behind, and every surface that cares reloads on
  // `authRefreshProvider` when the answer lands. Anonymous browsing works
  // meanwhile, which is the whole reason it is a supported state.
  unawaited(container.read(authProvider.notifier).restore());
  // And again whenever the sidecar comes back from an exit or a restart.
  restoreAuthWhenSidecarRestarts(container);
  // And measured again when YouTube refuses a call that needed the account.
  recheckAuthWhenRefused(container);
  keepSessionRenewed(container);
  // `RILL_COOKIE_DUMP=1`: the WebView2 jar, names only (Task 33 §1).
  unawaited(dumpCookieJar('startup'));
  // After the account (above), and not awaited: the last session's queue and page, if this start is to bring them
  // back — always after an update, otherwise with the setting on (`architecture.md` §2.17).
  unawaited(restoreSessionOnStart(container));

  _openOnLaunch(container);
  runControlsProbe(container);
  runLaunchProbe(container);
  runCaptionsProbe(container);
  runSemanticsProbe(container);
  runStandbyProbe(container);
  runSemanticsDump();
  runKeyDiag();
  runFocusProbe(container);
}

/// Run the audio-delay probe and exit.
///
/// `RILL_AUDIO_PROBE="resume:2x10,seek:+60x10"`, `RILL_AUDIO_PROBE_VIDEO=<id>`,
/// `RILL_AUDIO_PROBE_OUT=<path>`, `RILL_AUDIO_PROBE_VERBOSE=1` for mpv at `v`.
void _runAudioProbe(String plan) {
  final steps = plan.split(',').map(ProbeStep.parse).nonNulls.toList();
  if (steps.isEmpty) {
    stderr.writeln('probe: nothing parseable in "$plan"');
    hardExit(2);
  }

  final engine = MediaKitEngine(
    logLevel: Platform.environment['RILL_AUDIO_PROBE_VERBOSE'] == '1' ? MPVLogLevel.v : null,
  );

  final probe = AudioDelayProbe(
    engine: engine,
    videoId: Platform.environment['RILL_AUDIO_PROBE_VIDEO']?.trim() ?? 'aqz-KE-bpKQ',
    plan: steps,
    outPath: Platform.environment['RILL_AUDIO_PROBE_OUT']?.trim() ?? 'audio-delay.json',
  );

  // A real window, because `observeProperty` waits on the `VideoController`
  // attaching a texture and that never completes without one. See `ProbeApp`.
  runApp(ProbeApp(engine: engine));

  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      await probe.run();
    } on Object catch (error, stack) {
      stderr.writeln('probe: FAILED $error\n$stack');
      hardExit(1);
    }
    hardExit(0);
  });
}

/// `RILL_OPEN_VIDEO=<id>[,<id>…]` plays the first and queues the rest, as soon
/// as there is a frame. `RILL_SEEK_TO_END=1` jumps each one to five seconds from
/// its end.
///
/// The same debug affordance as the `NY_*` harness above, for the half of the
/// app that needs a mouse: it drives exactly what a tile tap and the queue
/// button drive — the queue's cursor, and the route — so a run can be exercised
/// end to end without a hand on it. Unset, it costs one environment lookup at
/// startup and nothing else.
///
/// The seek exists because of what it makes checkable. "Queue three videos, let
/// one finish, next starts" is a real-player property: a widget test can prove
/// the controller advances when `completedStream` fires, but only mpv can prove
/// that stream fires at all at end of media. Waiting out three videos to find
/// out is why that check kept not happening.
void _openOnLaunch(ProviderContainer container) {
  final raw = Platform.environment['RILL_OPEN_VIDEO']?.trim();
  if (raw == null || raw.isEmpty) return;

  final ids = raw.split(',').map((id) => id.trim()).where((id) => id.isNotEmpty).toList();
  if (ids.isEmpty) return;

  // Every cursor move, on stderr — the queue's behaviour read off a log instead
  // of off a screenshot.
  container.listen(queueProvider, (previous, next) {
    stderr.writeln(
      'rill: queue cursor=${next.currentIndex} current=${next.current?.id ?? '-'} '
      'of ${next.items.length} [${next.items.map((i) => i.id).join(', ')}]',
    );
  });

  if (Platform.environment['RILL_SEEK_TO_END'] == '1') {
    final engine = container.read(playbackEngineProvider);
    engine.durationStream.listen((duration) {
      if (duration <= const Duration(seconds: 30)) return;
      final target = duration - const Duration(seconds: 5);
      stderr.writeln('rill: RILL_SEEK_TO_END — seeking to $target of $duration');
      unawaited(engine.seek(target));
    });
  }

  WidgetsBinding.instance.addPostFrameCallback((_) {
    stderr.writeln('rill: RILL_OPEN_VIDEO=${ids.join(',')} — opening the watch page');
    openWatchIn(container, placeholderVideoItem(ids.first));
    for (final id in ids.skip(1)) {
      container.read(queueProvider.notifier).addToQueue(placeholderVideoItem(id));
    }
  });
}

final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Keeps the viewer informed during reactive session renewal so a brief pause
/// after Google rotates cookies does not look like an unexplained sign-out.
void handleAuthRenewalSnackBar(
  ScaffoldMessengerState? messenger,
  AuthState? previous,
  AuthState next,
) {
  if (messenger == null) return;
  final wasRenewing = previous?.isRenewing ?? false;
  if (!wasRenewing && next.isRenewing) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          content: Text('Refreshing your YouTube session — give it a few seconds...'),
          duration: Duration(seconds: 30),
        ),
      );
    return;
  }
  if (wasRenewing && !next.isRenewing) {
    messenger.clearSnackBars();
    if (next.isSignedIn) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('YouTube session refreshed'),
          duration: Duration(seconds: 3),
        ),
      );
    } else if (next.status == AuthStatus.degraded) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Your YouTube session expired — sign in again'),
          duration: Duration(seconds: 5),
        ),
      );
    }
  }
}

class RillApp extends ConsumerWidget {
  const RillApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watching the seed here is the whole re-theming mechanism: every role every
    // widget reads is derived from it, so one rebuild repaints the app.
    final accent = ref.watch(accentProvider);
    ref.listen<AuthState>(
      authProvider,
      (previous, next) => handleAuthRenewalSnackBar(rootScaffoldMessengerKey.currentState, previous, next),
    );

    return MaterialApp(
      title: 'Rill',
      theme: buildRillTheme(accent),
      debugShowCheckedModeBanner: false,
      navigatorKey: rootNavigatorKey,
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      navigatorObservers: [ref.watch(routeTrackerProvider)],
      // `builder` wraps the `Navigator`, so `child` here *is* it. That is what
      // puts the shell — and the mini-player it draws — above every route
      // instead of inside one.
      //
      // The hover-preview scope sits above the shell for the same reason: the feed and the
      // related rail draw the same tiles, and one controller above both is what keeps "one
      // shared preview player, never one per tile" true.
      builder: (context, child) => HoverPreviewScopeHost(
        shell: ref.watch(playbackEngineProvider),
        isAudioOnly: () => ref.read(audioModeProvider),
        // Lazy and called at most once, so a user who never hovers pays for no second mpv. A
        // *second* engine rather than the shell's: previewing on that one would open media over
        // whatever is paused there and take its position with it.
        engineFactory: () => createEngine('preview'),
        child: FocusRing(child: PlayerShell(child: child ?? const SizedBox.shrink())),
      ),
      home: const FeedPage(),
    );
  }
}
