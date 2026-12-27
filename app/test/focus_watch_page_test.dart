/// Tab order and focus on the watch page — Task 32 §3 (`docs/todo.md` 38).
///
/// The harness is `watch_actions_test.dart`'s: a fake sidecar and a fake engine,
/// the real `WatchPage` inside the real shell.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/data/scheduled_starts.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/auth_controller.dart';
import 'package:rill/ui/focus_ring.dart';
import 'package:rill/ui/hide_queue_controller.dart';
import 'package:rill/ui/link_router.dart' show externalBrowserOpenerForTest;
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/controls.dart';
import 'package:rill/ui/player/player_slates.dart' show unavailableRetryKey;
import 'package:rill/ui/player/volume_bar.dart';
import 'package:rill/ui/player/settings_menu.dart' show playerMenuProvider, settingsMenuPanelKey;
import 'package:rill/ui/player/view_mode.dart';
import 'package:rill/ui/player/window_chrome.dart';
import 'package:rill/ui/page_wrapper.dart';
import 'package:rill/ui/player_shell.dart';
import 'package:rill/ui/queue_controller.dart';
import 'package:rill/ui/verified_channels_controller.dart';

import 'fake_engine.dart';
import 'focus_traversal_test.dart' show focused, tabThrough;
import 'sidecar_idle.dart';
import 'windows_reader.dart';

VideoItem video(String id) => VideoItem(
      kind: 'video',
      id: id,
      title: 'Video $id',
      channelName: 'Fake Channel',
      thumbnailUrl: '',
      isLive: false,
      canWatchLater: true,
      canAddToQueue: true,
    );

class _SignedIn extends AuthController {
  @override
  AuthState build() => const AuthState(status: AuthStatus.authenticated, accountHandle: '@tester');
}

/// The first route's page. A bare Scaffold unless a test needs the real shell around it.
Widget Function() testHome = () => const Scaffold(body: SizedBox.shrink());

class TestApp extends ConsumerWidget {
  const TestApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      navigatorObservers: [ref.watch(routeTrackerProvider)],
      // As `main.dart` nests them: the ring above the shell, which is what moves focus on a click.
      builder: (context, child) => FocusRing(child: PlayerShell(child: child ?? const SizedBox.shrink())),
      home: testHome(),
    );
  }
}

void main() {
  late FakeEngine engine;
  late ProviderContainer container;
  var disposed = false;

  void finish() {
    if (disposed) return;
    disposed = true;
    container.dispose();
  }

  setUpAll(() async {
    await RpcClient.instance.killForTestAndWait();
    RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
    await RpcClient.instance.start();
  });

  tearDownAll(() => RpcClient.instance.killForTestAndWait());

  setUp(() async {
    await RpcClient.instance.call('test.reset', {});
    engine = FakeEngine();
    disposed = false;
    container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        windowChromeProvider.overrideWithValue(NoWindowChrome()),
        authProvider.overrideWith(_SignedIn.new),
      ],
    );
    container.read(playbackProvider);
  });

  tearDown(finish);

  Future<void> openWatch(WidgetTester tester, {String id = 'vid-1', List<String> alsoQueue = const []}) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const TestApp()));
    await tester.pumpAndSettle();
    openWatchIn(container, video(id));
    for (final id in alsoQueue) {
      container.read(queueProvider.notifier).addToQueue(video(id));
    }
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await settleWithSidecar(tester);
  }

  /// Whether the controls bar is showing: its fade is at 1, not 0.
  bool barShowing(WidgetTester tester) => tester.widget<AnimatedOpacity>(find.byKey(playerControlsBarKey)).opacity == 1;

  group('the watch page', () {
    testWidgets('Tab walks the shell, then the player controls, then the metadata and its actions', (tester) async {
      await openWatch(tester);

      final walk = await tabThrough(tester, 31);
      // The relative order of the anchors, not the whole list: the metadata block
      // has several stops (channel, subscribe, description) and naming each one
      // here would pin the page's layout rather than the order of its surfaces.
      final anchors = [
        'Toggle menu', 'Back', 'home', 'history', 'field', 'Search', '@tester', // title bar, rail, search, account
        'player-scrubber', 'player-play-pause', 'player-mute', 'player-fullscreen', // the player controls, left to right
        'Like', 'Dislike', 'Share', 'Save to playlist', 'Watch Later', 'More', // the actions row
        'Toggle menu', // and round again
      ];
      var from = 0;
      for (final anchor in anchors) {
        final at = walk.indexOf(anchor, from);
        expect(at, greaterThanOrEqualTo(from), reason: '"$anchor" should come after the previous anchor in $walk');
        from = at + 1;
      }
      finish();
    });

    for (final fullscreen in [false, true]) {
      testWidgets('an error slate\'s Try again comes before the player controls${fullscreen ? ' in fullscreen' : ''}', (tester) async {
        tester.view.physicalSize = const Size(1400, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const TestApp()));
        await tester.pumpAndSettle();
        openWatchIn(container, video('ratelimited1'));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
        await settleWithSidecar(tester);
        expect(find.text('Try again'), findsOneWidget, reason: 'the slate is showing');
        if (fullscreen) {
          container.read(playerViewProvider.notifier).toggleFullscreen();
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 400));
          }
        }

        // Named by what has focus: the button is found by its widget, since a name is the
        // nearest keyed ancestor's and the slate sits under the page's own key.
        final walk = <String>[];
        for (var i = 0; i < 40 && !walk.contains('player-mute'); i++) {
          await tabThrough(tester, 1);
          await tester.pump();
          final onTryAgain = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<ElevatedButton>() != null ||
              FocusManager.instance.primaryFocus?.context?.widget is ElevatedButton;
          walk.add(onTryAgain ? 'TRY-AGAIN' : focused());
        }
        final mute = walk.indexOf('player-mute');
        expect(walk.indexOf('TRY-AGAIN'), allOf(greaterThanOrEqualTo(0), lessThan(mute)), reason: 'Try again before the controls: $walk');
        finish();
      });
    }

    // A trailer disables play and the seek bar as it goes, and its button goes as one starts.
    for (final (where, fullscreen) in [('', false), (' in fullscreen', true)]) {
      for (final (control, what, then) in [
        ('player-scrubber', 'ends', 'premiere-trailer'),
        ('player-play-pause', 'ends', 'premiere-trailer'),
        ('player-mute', 'ends', 'player-mute'),
        ('premiere-trailer', 'plays', 'player-mute'),
        for (final what in ['is withdrawn', 'makes way for the stream'])
          for (final control in ['player-scrubber', 'player-play-pause', 'premiere-trailer'])
            (control, what, what != 'is withdrawn' && control != 'premiere-trailer' ? control : 'player-mute'),
      ]) {
        testWidgets('a trailer $what$where, the keyboard on $control: it is on $then', (tester) async {
          TrailerStage? stage() => container.read(playbackProvider).trailer?.stage;
          Future<void> until(bool Function() done) async {
            final deadline = DateTime.now().add(sidecarWaitLimit);
            while (!done() && DateTime.now().isBefore(deadline)) {
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(done(), isTrue);
            await tester.pump(const Duration(milliseconds: 100));
          }

          final pace = ScheduledStarts.waitingPace;
          addTearDown(() => ScheduledStarts.waitingPace = pace);
          ScheduledStarts.waitingPace = (_, _) => const Duration(milliseconds: 100);
          // With a video before it, so that there is a *Previous* next to the control the keyboard loses.
          await openWatch(tester, alsoQueue: ['premiere2']);
          container.read(playbackProvider.notifier).next();
          await until(() => stage() == TrailerStage.onScreen);
          if (fullscreen) {
            container.read(playerViewProvider.notifier).toggleFullscreen();
            await tester.pumpAndSettle();
          }
          Future<void> end() async {
            engine.completeAtEnd();
            await until(() => stage() == TrailerStage.ready);
          }

          if (control == 'premiere-trailer') await end();
          for (var i = 0; i < 60 && focused() != control; i++) {
            await tabThrough(tester, 1);
          }
          expect(focused(), control);
          switch (what) {
            case 'ends':
              await end();
            case 'plays':
              await tester.sendKeyEvent(LogicalKeyboardKey.enter);
              await until(() => stage() == TrailerStage.onScreen);
            default:
              final state = what == 'is withdrawn' ? 'withdrawn' : 'started';
              await tester.runAsync(() => RpcClient.instance.call('test.trailed', {'state': state}));
              await until(() => stage() == null && !container.read(playbackProvider).isLoading);
              expect(container.read(playbackProvider).isUpcoming, state == 'withdrawn');
          }
          // MUTATION: leave it to Flutter, and it is on the account button, which Space then presses.
          expect(focused(), then);
          // MUTATION: let the button take it wherever it is, and it is on the page's, under the player.
          expect(FocusManager.instance.primaryFocus!.enclosingScope!.debugLabel == 'fullscreen player', fullscreen);
          finish();
        });
      }
    }

    testWidgets('a queue row is named on the node that takes focus, and its handle on its own', (tester) async {
      final semantics = tester.ensureSemantics();
      await openWatch(tester, alsoQueue: ['vid-2']);
      expect(find.bySemanticsLabel('Video vid-1, Fake Channel, now playing'), findsOneWidget);
      expect(find.bySemanticsLabel('Video vid-2, Fake Channel'), findsOneWidget);

      // The handle's focus is on the handle's node, not on the row's: a screen reader reads the
      // focused node's name, and it used to read the whole row when the handle had focus.
      for (var i = 0; i < 80; i++) {
        await tabThrough(tester, 1);
        await tester.pump();
        final reorder = tester.getSemantics(find.bySemanticsLabel('Use the up and down arrows to reorder').first);
        if (reorder.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue) break;
        expect(i, lessThan(79), reason: 'the handle took focus at some point');
      }
      final rows = tester.getSemantics(find.bySemanticsLabel('Video vid-1, Fake Channel, now playing'));
      expect(rows.getSemanticsData().flagsCollection.isFocused, isNot(Tristate.isTrue), reason: 'and the row does not claim it too');
      semantics.dispose();
      finish();
    });

    for (final how in ['Shift+N', 'a new video']) {
      testWidgets('after $how the keyboard still works: no stale focus, no exception', (tester) async {
        await openWatch(tester, alsoQueue: ['vid-2']);
        // Keyboard on a control of the player, as a user who has been Tabbing.
        for (var i = 0; i < 60 && focused() != 'player-mute'; i++) {
          await tabThrough(tester, 1);
        }
        expect(focused(), 'player-mute');

        if (how == 'Shift+N') {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        } else {
          openWatchIn(container, video('vid-3'));
        }
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
        await waitForSidecar(tester);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(tester.takeException(), isNull, reason: 'nothing threw while the video changed');

        final primary = FocusManager.instance.primaryFocus;
        // The focused node, if there is one, belongs to a widget that is still on screen.
        expect(primary == null || primary.context == null || primary.context!.mounted, isTrue, reason: 'focus is not on an unmounted widget: $primary');

        // And the keys still do things: Tab moves focus, and a shortcut reaches its handler.
        await tabThrough(tester, 1);
        expect(tester.takeException(), isNull, reason: 'Tab after the change did not throw');
        await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'a shortcut after the change did not throw');
        expect(container.read(playerViewProvider).theatre, isTrue, reason: '"t" toggled theatre mode');
        finish();
      });
    }

    testWidgets('"Learn more" about comments that are turned off is a stop, and opens the page', (tester) async {
      final opened = <String>[];
      externalBrowserOpenerForTest = opened.add;
      addTearDown(() => externalBrowserOpenerForTest = null);
      final semantics = tester.ensureSemantics();
      await openWatch(tester);
      List<String> focusedOnWindows() => [
        for (final node in foundOnWindows(tester))
          if (isFocusedOnWindows(node)) '${nameOnWindows(node)} (${roleOnWindows(node)})',
      ];
      for (var i = 0; i < 40 && !focusedOnWindows().contains('Learn more (link)'); i++) {
        await tabThrough(tester, 1);
      }
      expect(focusedOnWindows(), ['Learn more (link)']);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, ['https://support.google.com/youtube/answer/9706180']);

      // In the middle of its column, as wide as that is: a `Stack` would give it the width of its words, on the left.
      final line = tester.renderObject<RenderParagraph>(find.textContaining('Comments are turned off.', findRichText: true));
      final words = line.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 35));
      expect(words.first.left, greaterThan(50));
      expect(words.first.left, moreOrLessEquals(line.size.width - words.last.right, epsilon: 1));
      semantics.dispose();
      finish();
    });

    testWidgets('every tap target on the watch page has a label', (tester) async {
      final semantics = tester.ensureSemantics();
      await openWatch(tester, alsoQueue: ['vid-2']);
      await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
      expect(controlsOnWindows(tester), contains(matches(r'^Seek \(slider, .* of .*\)$')));
      semantics.dispose();
      finish();
    });

    testWidgets("so has the mark beside a verified channel's name", (tester) async {
      final semantics = tester.ensureSemantics();
      container.read(verifiedChannelsProvider.notifier).markVerified('chan_001');
      await openWatch(tester);
      expect(foundOnWindows(tester).where((node) => nameOnWindows(node).contains('Verified channel')), hasLength(1));
      semantics.dispose();
      finish();
    });

    testWidgets('player, then the queue, then the metadata, then the related videos', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);

      final all = await tabThrough(tester, 90);
      // One lap: from the first stop to the one before it comes round again.
      final walk = all.sublist(0, all.indexOf('Toggle menu', 1));

      final player = walk.indexOf('player-fullscreen');
      final queue = walk.indexOf('Collapse queue');
      final meta = walk.indexOf('Like');
      final related = walk.indexWhere((stop) => stop.endsWith('tile-more'));
      expect([player, queue, meta].every((i) => i >= 0), isTrue, reason: 'every surface has a stop: $walk');
      expect(player, lessThan(queue), reason: 'the queue comes after the player controls: $walk');
      expect(queue, lessThan(meta), reason: 'and before the metadata: $walk');
      // (The fake sidecar sends no related videos; where there are some they come last.)
      if (related >= 0) expect(meta, lessThan(related), reason: 'the related videos come last: $walk');

      // The queue's row buttons are stops too: Remove (shown on focus) after each row but the playing one.
      expect(walk.where((stop) => stop == 'Remove').length, 2, reason: 'a Remove stop per queue row except the playing one: $walk');

      // The queue is walked header (Clear, collapse), then each row — one group,
      // nothing from another surface in between.
      final queueStops = [for (var i = 0; i < walk.length; i++) if (walk[i] == 'Clear' || walk[i] == 'Collapse queue' || walk[i].startsWith('Video vid-')) i];
      expect(queueStops.last - queueStops.first + 1, queueStops.length, reason: 'queue stops interleaved with another surface: $walk');
      finish();
    });

    testWidgets('a hidden control bar is still the first stop, and reaching it shows it', (tester) async {
      await openWatch(tester);
      expect(barShowing(tester), isTrue);

      // Playing starts the countdown; one second later the bar is gone.
      engine.setPlaying(true);
      await tester.pump();
      await tester.pump(autoHideDelay + const Duration(seconds: 1));
      expect(barShowing(tester), isFalse, reason: 'the bar has auto-hidden');

      // Tab through the shell to the player. The bar used to be excluded from
      // focus while hidden, and Tab ran in the same key event that woke it, so the
      // walk skipped the controls and started at the queue.
      // Stepped without a key event on purpose: a real Tab also wakes the bar by
      // itself (`_onKey`), which would hide whether *focus* reveals it.
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
      var seen = <String>[];
      while (seen.length < 15 && !seen.contains('player-play-pause')) {
        (FocusManager.instance.primaryFocus ?? FocusManager.instance.rootScope).nextFocus();
        await tester.pump();
        seen.add(focused());
      }
      expect(seen, contains('player-play-pause'), reason: 'the hidden controls are reachable: $seen');
      await tester.pump(const Duration(milliseconds: 500));
      expect(barShowing(tester), isTrue, reason: 'and focusing one shows the bar');
      finish();
    });
  });

  group('the focus, as the next video opens', () {
    /// Puts the focus on [control], straight from the account button, or in fullscreen from the
    /// fullscreen button. Flutter falls back to what had it before, and no test expects it there.
    Future<void> focusOn(WidgetTester tester, String control) async {
      final nodes = <String, FocusNode>{};
      FocusNode? before() => nodes['@tester'] ?? nodes['player-fullscreen'];
      for (var i = 0; i < 60 && (nodes[control] == null || before() == null); i++) {
        await tabThrough(tester, 1);
        nodes[focused()] = FocusManager.instance.primaryFocus!;
      }
      for (final node in [before()!, nodes[control]!]) {
        node.requestFocus();
        await tester.pump();
      }
      expect(focused(), control);
    }

    Future<void> enterFullscreen(WidgetTester tester) async {
      container.read(playerViewProvider.notifier).toggleFullscreen();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
    }

    /// The frames in which the video has changed and not loaded.
    Future<void> whileLoading(WidgetTester tester) async {
      await tester.pump();
      await tester.pump();
      expect(container.read(playbackProvider).isLoading, isTrue);
    }

    Future<void> loaded(WidgetTester tester) => settleUntil(tester, () => !container.read(playbackProvider).isLoading);

    void expectFocus(String control, {bool fullscreen = false}) {
      expect(focused(), control);
      // The page under the fullscreen player has the same slates, unseen.
      expect(FocusManager.instance.primaryFocus!.enclosingScope!.debugLabel == 'fullscreen player', fullscreen);
    }

    for (final (where, fullscreen) in [('', false), (' in fullscreen', true)]) {
      for (final (control, what, then) in [
        ('player-scrubber', 'opens', 'player-scrubber'),
        ('Captions', 'opens', 'player-play-pause'),
        ('player-play-pause', 'is the last', 'player-play-pause'),
        ('player-next', 'is the last', 'player-play-pause'),
        for (final control in ['player-scrubber', 'player-play-pause']) ...[
          (control, 'will not open', 'unavailable-retry'),
          (control, 'is for members only', 'player-mute'),
        ],
        ('Quality', 'will not open', 'unavailable-retry'),
      ]) {
        testWidgets('the next video $what$where, the focus on $control: it is on $then', (tester) async {
          if (what == 'is the last') {
            // *Previous* comes as *Next* goes.
            await openWatch(tester, alsoQueue: ['vid-2']);
          } else {
            // In the middle of a queue, where both stay.
            final id = switch (what) { 'will not open' => 'broken1', 'is for members only' => 'members1', _ => 'vid-2' };
            await openWatch(tester, alsoQueue: ['vid-1b', id, 'vid-3']);
            container.read(playbackProvider.notifier).next();
            await loaded(tester);
          }
          if (fullscreen) await enterFullscreen(tester);
          await focusOn(tester, control);

          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await whileLoading(tester);
          // MUTATION: `canRequestFocus: enabled` in `ScrubberBar`, or no node for play in
          // `_TransportControls`, and this fails.
          final goes = control == 'player-next' || control == 'Captions';
          expectFocus(goes ? then : control, fullscreen: fullscreen);
          await loaded(tester);
          // MUTATION: hand over only from a control that is gone, not from a disabled one, and this fails
          // for the videos for members only; no `_SlateButton` for *Try again*, for those that will not open.
          expectFocus(then, fullscreen: fullscreen);
          finish();
        });
      }

      testWidgets('Try again$where: the focus is on play while it loads, and back when that fails too', (tester) async {
        await openWatch(tester, id: 'broken1');
        if (fullscreen) await enterFullscreen(tester);
        await focusOn(tester, 'unavailable-retry');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await whileLoading(tester);
        // MUTATION: leave `isUnplayable` out of what `_keepKeyboard` listens to, and this fails.
        expectFocus('player-play-pause', fullscreen: fullscreen);
        await loaded(tester);
        expectFocus('unavailable-retry', fullscreen: fullscreen);
        finish();
      });

      for (final pressed in [true, false]) {
        testWidgets('the sound is ${pressed ? 'tried again' : 'there after all'}$where: the focus is on play', (tester) async {
          engine.audioLoads = false;
          await openWatch(tester);
          if (fullscreen) await enterFullscreen(tester);
          await focusOn(tester, 'no-sound-retry');
          pressed ? await tester.sendKeyEvent(LogicalKeyboardKey.enter) : engine.emitAudioMissing(false);
          await tester.pump();
          await tester.pump();
          // MUTATION: leave `audioMissing` out of what `_keepKeyboard` listens to, and this fails.
          expectFocus('player-play-pause', fullscreen: fullscreen);
          await loaded(tester);
          finish();
        });
      }
    }

    testWidgets('Next again before the video has loaded, into the last: the focus is on play', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);
      await focusOn(tester, 'player-next');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await whileLoading(tester);
      expectFocus('player-next');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await whileLoading(tester);
      // MUTATION: listen to `isLoading` instead of the queue, and this fails.
      expectFocus('player-play-pause');
      await loaded(tester);
      finish();
    });

    testWidgets('a click on Next into the last video: Enter presses play then', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2']);
      await focusOn(tester, 'player-next');
      // What a click does in the app. `KeyboardNavigation.install` itself would outlast the test.
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(playerNextKey)), kind: PointerDeviceKind.mouse);
      await gesture.up();
      await loaded(tester);
      expect(KeyboardNavigation.active, isFalse);
      // MUTATION: `_keyboardInside` in `_keepKeyboard`, and this fails.
      expectFocus('player-play-pause');
      expect(engine.playing, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(engine.playing, isFalse);
      finish();
    });

    testWidgets('the stream stalls for good after a click: the focus is on the speaker', (tester) async {
      await openWatch(tester);
      await focusOn(tester, 'player-play-pause');
      // After a click *Try again* does not take the focus: it does for somebody using the keyboard.
      // MUTATION: leave `isUnplayable` out of what `_keepKeyboard` listens to, and this fails.
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
      for (var i = 0; i < 30 && container.read(playbackProvider).error == null; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump();
      expect(find.byKey(unavailableRetryKey), findsOneWidget);
      expectFocus('player-mute');
      finish();
    });

    for (final control in ['player-scrubber', 'player-play-pause']) {
      testWidgets('the next video is a portrait one, the focus on $control: it is on play', (tester) async {
        await openWatch(tester, alsoQueue: ['vid-2']);
        await focusOn(tester, control);
        container.read(playbackProvider.notifier).next();
        await loaded(tester);
        expectFocus(control);
        engine
          ..setWidth(1080)
          ..setHeight(1920);
        await tester.pumpAndSettle();
        expect(find.byKey(playerVerticalVolumeKey), findsOneWidget, reason: 'the other bar is up');
        // MUTATION: no `didUpdateWidget`, and this fails for the seek bar.
        expectFocus('player-play-pause');
        finish();
      });
    }

    testWidgets('a menu that is open gives the focus back to its button', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2']);
      await focusOn(tester, 'Quality');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 400));
      // A row of the ladder, which goes with the video.
      await tabThrough(tester, 1);
      expect(_inScope('player settings menu'), isTrue);
      engine.completeAtEnd();
      await whileLoading(tester);
      await loaded(tester);
      // MUTATION: no comparison of scopes in `_keepKeyboard`, and this fails.
      expectFocus('Quality');
      finish();
    });

    testWidgets('in the queue in fullscreen it stays: a row that starts to play has no Remove', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);
      await container.read(audioModeProvider.notifier).setMode(true);
      await container.read(hideQueueProvider.notifier).setMode(false);
      await enterFullscreen(tester);
      for (var i = 0; i < 60 && focused() != 'Remove'; i++) {
        await tabThrough(tester, 1);
        await tester.pump();
      }
      expect(focused(), 'Remove');
      engine.completeAtEnd();
      await whileLoading(tester);
      expect(container.read(queueProvider).current?.id, 'vid-2');
      // MUTATION: `_keepKeyboard` in the queue as well, and this fails.
      expectFocus('Video vid-2', fullscreen: true);
      await waitForSidecar(tester); // the layout is never still enough to settle
      finish();
    });
  });

  group('the controls and the queue, from the keyboard', () {
    /// Tab until [name] has focus (a key event each time, which also wakes the bar).
    Future<void> tabTo(WidgetTester tester, String name, {int limit = 60}) async {
      for (var i = 0; i < limit; i++) {
        await tabThrough(tester, 1);
        if (focused() == name) return;
      }
      fail('never reached "$name"');
    }

    testWidgets('the controls bar stays up while a control has keyboard focus', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);
      await tabTo(tester, 'player-play-pause');

      // Well past the hide delay, and the bar is still there.
      await tester.pump(autoHideDelay + const Duration(seconds: 3));
      expect(barShowing(tester), isTrue, reason: 'a focused control keeps the bar open');
      expect(focused(), 'player-play-pause');

      // Focus leaves the bar; now it hides as before.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.pump(autoHideDelay + const Duration(seconds: 1));
      expect(barShowing(tester), isFalse, reason: 'and hides once focus is gone');
      finish();
    });

    testWidgets('the bar stays up at every stop of the controls, not just the first', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);
      await tabTo(tester, 'player-play-pause');
      final seen = <String>[];
      for (var i = 0; i < 12; i++) {
        await tester.pump(autoHideDelay + const Duration(seconds: 2));
        seen.add('${focused()}:${barShowing(tester)}');
        expect(barShowing(tester), isTrue, reason: 'the bar closed at stop $i after $seen');
        await tabThrough(tester, 1);
        if (focused() == 'player-fullscreen') break;
      }
      finish();
    });

    testWidgets('a click, then Tab: the bar stays up for the keyboard selection', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);
      await tester.pump();
      // A real mouse click on Pause leaves focus on it, in touch mode.
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(playerPlayPauseKey)), kind: PointerDeviceKind.mouse);
      await gesture.up();
      await tester.pump();
      await tabThrough(tester, 1);
      await tester.pump(autoHideDelay + const Duration(seconds: 3));
      expect(barShowing(tester), isTrue, reason: 'Tab after a click is keyboard navigation again');
      finish();
    });

    testWidgets('Tab onto the speaker opens the volume slider, the next Tab lands on it, arrows change the volume', (tester) async {
      await openWatch(tester);
      await tabTo(tester, 'player-mute');
      await tester.pump(const Duration(milliseconds: 300));

      final slider = find.descendant(of: find.byKey(playerVolumeSliderKey), matching: find.byType(VolumeBar));
      expect(slider, findsOneWidget, reason: 'focusing the speaker opens the slider');

      await tabThrough(tester, 1);
      final onSlider = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<VolumeBar>() != null;
      expect(onSlider, isTrue, reason: 'the next Tab lands on the slider itself');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(engine.volumes, isNotEmpty, reason: 'an arrow key moved the slider, not the seek shortcut');
      finish();
    });

    testWidgets('the settings menu opens from the keyboard, holds Tab inside, and Escape gives focus back', (tester) async {
      await openWatch(tester);
      await tabTo(tester, 'Settings');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 400));
      expect(container.read(playerMenuProvider).open, isTrue);
      expect(_inScope('player settings menu'), isTrue, reason: 'opening moves focus into the menu');

      final walk = await tabThrough(tester, 10);
      expect(_inScope('player settings menu'), isTrue, reason: 'Tab stays inside it: $walk');
      expect(walk, isNot(contains('Settings')));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 400));
      expect(container.read(playerMenuProvider).open, isFalse);
      await tester.pumpAndSettle(); // the fade runs out and the menu unmounts
      expect(find.byKey(settingsMenuPanelKey), findsNothing, reason: 'the menu is gone');
      expect(_inScope('player settings menu'), isFalse);
      finish();
    });

    testWidgets('a queue row shows Remove on focus, and its handle reorders with the arrow keys', (tester) async {
      await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);

      List<String> order() => container.read(queueProvider).entries.map((e) => e.item.id).toList();
      expect(order(), ['vid-1', 'vid-2', 'vid-3']);

      // The second row's handle takes focus; ArrowDown moves the row down one, and
      // the player's volume shortcut stays out of it.
      final handles = find.byIcon(Icons.drag_handle);
      expect(handles, findsNWidgets(3));
      Focus.of(tester.element(handles.at(1))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 300));
      expect(order(), ['vid-1', 'vid-3', 'vid-2'], reason: 'the row moved down one place');
      expect(engine.volumes, isEmpty, reason: 'the arrow key was not the player\'s volume shortcut');

      // And the handle still has focus, so another press keeps moving it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 300));
      expect(order(), ['vid-1', 'vid-2', 'vid-3'], reason: 'focus stayed on the handle through the move');
      finish();
    });
  });

  group('shortcuts and focus agree', () {
    testWidgets('a shortcut never fires while a text field has focus', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      var seen = <String>[];
      while (seen.length < 12 && (seen.isEmpty || seen.last != 'field')) {
        seen += await tabThrough(tester, 1);
      }
      expect(seen.last, 'field');

      for (final key in [LogicalKeyboardKey.keyK, LogicalKeyboardKey.keyM, LogicalKeyboardKey.keyF, LogicalKeyboardKey.space]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pump();
      expect(engine.playing, isTrue, reason: 'k and space did not pause it');
      expect(engine.volumes, isEmpty, reason: 'm did not mute it');
      expect(container.read(playerViewProvider).fullscreen, isFalse, reason: 'f did not go fullscreen');
      finish();
    });

    testWidgets('a focused button does not swallow a shortcut', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      var seen = <String>[];
      while (seen.length < 40 && (seen.isEmpty || seen.last != 'Like')) {
        seen += await tabThrough(tester, 1);
      }
      expect(seen.last, 'Like', reason: 'focus is on a button: $seen');

      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      expect(engine.playing, isFalse, reason: 'k paused it with a button focused');
      finish();
    });

    testWidgets('Space presses a control the keyboard walked onto, instead of pausing', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      var seen = <String>[];
      while (seen.length < 40 && (seen.isEmpty || seen.last != 'player-mute')) {
        seen += await tabThrough(tester, 1);
      }
      expect(seen.last, 'player-mute');

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(engine.playing, isTrue, reason: 'Space did not also pause');
      expect(engine.volumes, isNotEmpty, reason: 'Space pressed the focused Mute button');
      finish();
    });

    // Space presses a focused control only while its ring shows (the keyboard put focus there);
    // after a click, which draws no ring, it is the pause key. Exactly one of the two acts on a
    // press. A handled key still reaches the focus tree, so with both acting, click Like and
    // press Space paused the video and took the like off.
    Future<void> clickAndSettle(WidgetTester tester, Finder target) async {
      await tester.tap(target);
      await tester.pump();
      await settleReal(tester);
    }

    testWidgets('click Next, then Space: paused, and no second skip', (tester) async {
      // Weak as a rule test: the control bar unmounts while the next video loads (`todo.md` 98),
      // so Next has already lost focus by the time Space arrives, and the two rules cannot be
      // told apart here. The Like test below is the one that can; this one will start to
      // mean something once the controls stay up through a load.
      await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);
      engine.setPlaying(true);

      await clickAndSettle(tester, find.byKey(playerNextKey));
      expect(container.read(queueProvider).current?.id, 'vid-2', reason: 'the click skipped once');
      engine.setPlaying(true);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(engine.playing, isFalse, reason: 'Space paused it');
      expect(container.read(queueProvider).current?.id, 'vid-2', reason: 'and did not press Next again');
      finish();
    });

    testWidgets('click Like, then Space: paused, and the like stays', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      await clickAndSettle(tester, find.byIcon(Icons.thumb_up_outlined));
      expect(find.byIcon(Icons.thumb_up), findsOneWidget, reason: 'the click liked it');

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await settleReal(tester);

      expect(engine.playing, isFalse, reason: 'Space paused it');
      expect(find.byIcon(Icons.thumb_up), findsOneWidget, reason: 'and did not take the like off');
      finish();
    });

    testWidgets('Tab to Like, then Space: Like is pressed, and nothing pauses', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      var seen = <String>[];
      while (seen.length < 40 && (seen.isEmpty || seen.last != 'Like')) {
        seen += await tabThrough(tester, 1);
      }
      expect(seen.last, 'Like');

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await settleReal(tester);

      expect(find.byIcon(Icons.thumb_up), findsOneWidget, reason: 'Space pressed Like');
      expect(engine.playing, isTrue, reason: 'and did not pause');
      finish();
    });

    testWidgets('click Like, Tab on, then Space: the control Tab reached is pressed', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      await clickAndSettle(tester, find.byIcon(Icons.thumb_up_outlined));
      expect(await tabThrough(tester, 1), ['Dislike'], reason: 'Tab goes on from the clicked control');

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await settleReal(tester);

      expect(find.byIcon(Icons.thumb_down), findsOneWidget, reason: 'Space pressed Dislike');
      expect(engine.playing, isTrue, reason: 'and did not pause');
      finish();
    });

    testWidgets('Space after a click on the picture pauses, and presses nothing', (tester) async {
      await openWatch(tester);
      engine.setPlaying(true);

      // Mute was clicked, then the picture: the click on the background takes focus off
      // Mute, so Space is the pause key again and Mute is not pressed by it.
      await tester.tap(find.byKey(playerMuteKey));
      await tester.pump();
      await tester.pump();
      final volumesAfterClick = engine.volumes.length;
      await tester.tapAt(tester.getCenter(find.byKey(FakeEngine.surfaceKey)));
      await tester.pump();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(engine.volumes.length, volumesAfterClick, reason: 'Mute was not pressed by that Space');
      finish();
    });

    testWidgets('T and Esc do nothing off the watch page, so a theatre that outlives it is not undone', (tester) async {
      testHome = () => const PageWrapper(title: Text('Home'), body: SizedBox.shrink());
      addTearDown(() => testHome = () => const Scaffold(body: SizedBox.shrink()));
      await openWatch(tester);
      container.read(playerViewProvider.notifier).toggleTheatre();
      toMiniPlayerIn(container);
      await tester.pumpAndSettle();
      expect(container.read(playerViewProvider).theatre, isTrue, reason: 'theatre survived leaving the page');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(container.read(playerViewProvider).theatre, isTrue, reason: 'Esc on the home page is not the player\'s');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.pump();
      expect(container.read(playerViewProvider).theatre, isTrue, reason: 'nor is T');
      finish();
    });
  });

  group('fullscreen and the miniplayer', () {
    testWidgets('the miniplayer is the first Tab stop of a page, and Tab flows in and out of it', (tester) async {
      testHome = () => const PageWrapper(title: Text('Home'), body: SizedBox.shrink());
      addTearDown(() => testHome = () => const Scaffold(body: SizedBox.shrink()));
      await openWatch(tester);
      toMiniPlayerIn(container);
      await tester.pumpAndSettle();
      expect(find.text('Video vid-1'), findsOneWidget, reason: 'the miniplayer is showing');

      // The miniplayer is the first stop *of the page content*: after the title bar, rail,
      // search and account, not before them.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      final before = <String>[];
      for (var i = 0; i < 14 && !_inScope('miniplayer'); i++) {
        await tabThrough(tester, 1);
        await tester.pump();
        if (!_inScope('miniplayer')) before.add(focused());
      }
      expect(before.first, 'Toggle menu', reason: 'the title bar still comes first: $before');
      expect(before, containsAll(['home', 'field', '@tester']), reason: 'and the rail, search and account: $before');
      expect(_inScope('miniplayer'), isTrue, reason: 'then the miniplayer: $before');

      // Its controls, then off the end of them into the page: the title bar.
      final walk = <String>[];
      for (var i = 0; i < 6 && _inScope('miniplayer'); i++) {
        walk.add(focused());
        await tabThrough(tester, 1);
        await tester.pump();
      }
      expect(walk, contains('Close'), reason: 'the button is reachable and named: $walk');
      expect(walk, contains('Video vid-1'), reason: 'and so is the open area: $walk');
      expect(_inScope('miniplayer'), isFalse, reason: 'Tab off the last control returns to the page');
      expect(focused(), 'Toggle menu', reason: 'the page continues at its first stop');

      // Shift+Tab from there goes back into the miniplayer, at its last control.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      await tester.pump();
      expect(_inScope('miniplayer'), isTrue, reason: 'Shift+Tab from the first page stop re-enters it');
      expect(focused(), 'Close');

      // F6 still moves in and back.
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(_inScope('miniplayer'), isFalse, reason: 'F6 gives focus back');
      finish();
    });

    for (final hidden in [true, false]) {
      testWidgets('fullscreen with the queue ${hidden ? 'closed' : 'open'}: progress bar, controls, queue toggle${hidden ? '' : ', then the queue'}', (tester) async {
        await openWatch(tester, alsoQueue: ['vid-2', 'vid-3']);
        await container.read(audioModeProvider.notifier).setMode(true);
        await container.read(hideQueueProvider.notifier).setMode(hidden);
        container.read(playerViewProvider.notifier).toggleFullscreen();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));

        final walk = <String>[];
        for (var i = 0; i < 40; i++) {
          await tabThrough(tester, 1);
          await tester.pump();
          walk.add(focused());
          if (walk.length > 2 && walk.first == walk.last && walk.length > 6) break;
        }
        // One lap, from the first stop to where it comes round again.
        final lap = walk.sublist(0, walk.indexOf(walk.first, 1) < 0 ? walk.length : walk.indexOf(walk.first, 1));
        final toggle = lap.indexWhere((n) => n == 'Show queue' || n == 'Hide queue');
        expect(lap.first, 'player-scrubber', reason: 'the progress bar first: $lap');
        expect(toggle, greaterThan(lap.indexOf('player-fullscreen')), reason: 'the queue toggle after the controls: $lap');
        expect(toggle, isNot(-1), reason: 'and the toggle is reachable: $lap');
        if (hidden) {
          expect(lap.length, toggle + 1, reason: 'a hidden queue holds no stops: $lap');
        } else {
          expect(lap.length, greaterThan(toggle + 1), reason: 'an open queue follows its toggle: $lap');
        }
        expect(controlsOnWindows(tester), contains(hidden ? 'Show queue (button)' : 'Hide queue (button)'), reason: 'and a screen reader finds the toggle');
        finish();
      });
    }

    testWidgets('entering fullscreen puts focus in the player, Tab stays in, leaving puts it back', (tester) async {
      await openWatch(tester);

      // Focus something on the page first: the title bar's menu button.
      await tabThrough(tester, 1);
      expect(focused(), 'Toggle menu');

      container.read(playerViewProvider.notifier).toggleFullscreen();
      await tester.pump();
      await tester.pump();
      expect(_inScope('fullscreen player'), isTrue, reason: 'entering moves focus into the player');

      final walk = await tabThrough(tester, 20);
      expect(walk, isNot(contains('Toggle menu')), reason: 'the page behind it is not reachable');
      expect(walk, isNot(contains('Like')));
      expect(_inScope('fullscreen player'), isTrue);

      container.read(playerViewProvider.notifier).toggleFullscreen();
      await tester.pump();
      await tester.pump();
      expect(focused(), 'Toggle menu', reason: 'leaving puts focus back where it was');
      finish();
    });
  });
}

bool _inScope(String label) {
  final node = FocusManager.instance.primaryFocus;
  return node != null && (node.debugLabel == label || node.ancestors.any((a) => a.debugLabel == label));
}
