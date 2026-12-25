/// Premieres — a video that exists, is fine, and has not started.
///
/// Reported from the app: opening one showed "This video would not open" above a
/// *Try again* button that could only fail for another nine days. The video was
/// never broken; `playback.open` had no way to say so.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/player/action_feedback.dart';
import 'package:rill/ui/player/controls.dart';
import 'package:rill/ui/player/player_slates.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/view_mode.dart';
import 'package:rill/ui/player/window_chrome.dart';
import 'package:rill/ui/player_shell.dart';
import 'package:rill/ui/queue_controller.dart';
import 'package:rill/ui/widgets/media_tile.dart';

import 'fake_engine.dart';
import 'sidecar_idle.dart';
import 'windows_reader.dart';

/// Matches `PREMIERE_ID` / `PREMIERE_AT_MS` in `fake_sidecar.ts`.
const String premiereId = 'premiere1';
const int premiereAtMs = 1787670000000;

/// Matches `TRAILED_ID` there: a premiere with a trailer.
const String trailedId = 'premiere2';

VideoItem video(String id, {int? premiereAt}) => VideoItem(
      kind: 'video',
      id: id,
      title: 'Video $id',
      channelName: 'Channel',
      thumbnailUrl: '',
      isLive: false,
      premiereAtMs: premiereAt,
      canWatchLater: true,
      canAddToQueue: true,
    );

late FakeEngine engine;
late ProviderContainer container;
bool _containerDisposed = false;

/// Dispose inside the test body, not in `tearDown`.
///
/// `PlaybackController` runs a periodic `playback.report` timer for as long as
/// something is open, and Flutter checks for pending timers *before* `tearDown`
/// runs — so a container disposed there is disposed too late and the test fails
/// with "A Timer is still pending even after the widget tree was disposed",
/// which says nothing about what the test was checking.
void disposeContainer() {
  if (_containerDisposed) return;
  _containerDisposed = true;
  container.dispose();
}

class TestApp extends ConsumerWidget {
  const TestApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      navigatorObservers: [ref.watch(routeTrackerProvider)],
      builder: (context, child) => PlayerShell(child: child ?? const SizedBox.shrink()),
      home: const Scaffold(body: SizedBox.shrink()),
    );
  }
}

void main() {
  setUpAll(() async {
    await RpcClient.instance.killForTestAndWait();
    RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
    await RpcClient.instance.start();
  });

  tearDownAll(() async {
    await RpcClient.instance.killForTestAndWait();
  });

  setUp(() async {
    await RpcClient.instance.call('test.reset', {});
    engine = FakeEngine();
    _containerDisposed = false;
    container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        windowChromeProvider.overrideWithValue(NoWindowChrome()),
      ],
    );
    container.read(playbackProvider);
  });

  tearDown(disposeContainer);

  Future<void> open(WidgetTester tester, String id) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const TestApp()),
    );
    await tester.pumpAndSettle();
    openWatchIn(container, video(id));
    await tester.pump();
    await settleReal(tester);
  }

  // -------------------------------------------------------------------------
  // The watch page
  // -------------------------------------------------------------------------

  testWidgets('a premiere shows its date and a reminder, not a failure', (tester) async {
    await open(tester, premiereId);

    final playback = container.read(playbackProvider);
    expect(playback.isUpcoming, isTrue);
    expect(playback.canRetry, isFalse,
        reason: 'retry is `no` — a Try again here can only fail until the date');

    expect(find.byKey(premiereSlateKey), findsOneWidget);
    expect(find.text('This video would not open.'), findsNothing,
        reason: 'the reported bug: nothing is wrong with the video');
    expect(find.text('Try again'), findsNothing);
    expect(find.byKey(premiereNotifyKey), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(premiereNotifyKey)).onPressed, isNull,
        reason: 'the reminder is not wired to YouTube yet, so it does not pretend to be');
    expect(find.byKey(premiereTrailerKey), findsNothing, reason: 'this one has no trailer');
    // MUTATION: shorten the count as for any video, and the people waiting read "38 views".
    expect(find.text('38 waiting'), findsOneWidget);
 
    disposeContainer();
  });

  testWidgets('a stream that has started since its tile was made is a live one', (tester) async {
    await open(tester, 'live1');
    // MUTATION: go by the tile, and its comments are "turned off".
    expect(find.textContaining('This is a live stream', findRichText: true), findsOneWidget);

    disposeContainer();
  });

  testWidgets('an ordinary failure still gets the failure screen', (tester) async {
    // MUTATION: render the slate for every error rather than for `isUpcoming`
    // and this fails — a dead video would offer a reminder for a premiere that
    // is never coming.
    // `broken1` always fails to resolve — a well-known id rather than a sidecar
    // restart, so one process serves the whole file.
    await open(tester, 'broken1');

    expect(container.read(playbackProvider).isUpcoming, isFalse);
    expect(find.byKey(premiereSlateKey), findsNothing);
    expect(find.text('This video would not open.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget, reason: 'this one really can be retried');
 
    disposeContainer();
  });

  testWidgets('a premiere opened after a real video replaces its state', (tester) async {
    await open(tester, 'aaa');
    expect(container.read(playbackProvider).isUpcoming, isFalse);
    expect(engine.playing, isTrue, reason: 'the real video must actually be playing first');

    container.read(queueProvider.notifier).play(video(premiereId));
    await tester.pump();
    await settleReal(tester);

    expect(container.read(playbackProvider).isUpcoming, isTrue,
        reason: 'the error code has to be set on the new open, not left behind');

    // Reported live: clicking a premiere from the sidebar left the *previous*
    // video playing, inaudibly, underneath the "Premieres in…" card — nothing
    // called `open` failing ever told the engine to stop, because `engine.open`
    // is only ever reached on the success path.
    expect(engine.stopCount, greaterThan(0),
        reason: 'a failed open must stop whatever was already playing');
    expect(engine.playing, isFalse,
        reason: 'the previous video must not keep playing under the premiere slate');

    // And back again — the code must be *cleared*, which `??` in a copyWith
    // cannot do (hard invariant 10).
    container.read(queueProvider.notifier).play(video('bbb'));
    await tester.pump();
    await settleReal(tester);
    expect(container.read(playbackProvider).isUpcoming, isFalse);
    expect(container.read(playbackProvider).errorCode, isNull);
 
    disposeContainer();
  });

  // -------------------------------------------------------------------------
  // Its trailer. When it plays, and that it is nobody's watch: scheduled_start_test.dart
  // -------------------------------------------------------------------------

  group('its trailer', () {
    TrailerStage? stage() => container.read(playbackProvider).trailer?.stage;
    Future<void> untilOnScreen(WidgetTester tester) async {
      await settleUntil(tester, () => stage() == TrailerStage.onScreen);
      expect(stage(), TrailerStage.onScreen);
    }

    IconData speaker(WidgetTester tester) =>
        tester.widget<Icon>(find.descendant(of: find.byKey(playerMuteKey), matching: find.byType(Icon))).icon!;

    testWidgets('has the picture to itself, but for a label that clicks go through', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, trailedId);
      await untilOnScreen(tester);
      expect(find.byKey(premiereSlateKey), findsNothing);

      final label = tester.getRect(find.byKey(trailerLabelKey));
      expect(label.bottom, lessThanOrEqualTo(tester.getRect(find.byKey(playerControlsBarKey)).top));
      final spoken = 'Trailer. ${premiereText(premiereAtMs, null)}';
      expect(tester.getSemantics(find.bySemanticsLabel(spoken)), isSemantics(label: spoken, isLiveRegion: true));
      semantics.dispose();

      expect(engine.playing, isTrue);
      await tester.tapAt(label.center);
      await tester.pump(const Duration(milliseconds: 400));
      expect(engine.playing, isFalse, reason: 'a click on the picture pauses it, there too');

      disposeContainer();
    });

    testWidgets('its speaker is off, and says so, until it is pressed', (tester) async {
      await open(tester, trailedId);
      await untilOnScreen(tester);
      expect((speaker(tester), engine.audibleVolume), (Icons.volume_off, 0));

      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
      expect((speaker(tester), engine.audibleVolume), (Icons.volume_up, 100));
      expect(container.read(actionFeedbackProvider)!.detail, '100%');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
      expect((speaker(tester), engine.audibleVolume), (Icons.volume_off, 0));
      expect(container.read(actionFeedbackProvider)!.detail, 'Muted');
      await tester.pumpAndSettle();

      disposeContainer();
    });

    testWidgets('has a button once it is over, which audio-only has not', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, trailedId);
      await untilOnScreen(tester);
      engine.completeAtEnd();
      await tester.pumpAndSettle();
      expect(find.byKey(trailerLabelKey), findsNothing);
      expect(find.byKey(premiereSlateKey), findsOneWidget);
      final button = find.byKey(premiereTrailerKey);
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(tester.getRect(find.byKey(playerControlsBarKey)).top));
      await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
      semantics.dispose();

      await tester.tap(button);
      await tester.pump();
      expect(stage(), TrailerStage.opening);
      // MUTATION: disable it while the trailer loads, and the keyboard loses its place.
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await untilOnScreen(tester);
      expect(find.byKey(trailerLabelKey), findsOneWidget);

      await tester.runAsync(() => container.read(audioModeProvider.notifier).setMode(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500)); // something there always moves
      expect(find.byKey(premiereNotifyKey), findsOneWidget);
      expect(button, findsNothing);

      disposeContainer();
    });

    testWidgets('is named in the miniplayer, which has no label', (tester) async {
      await open(tester, trailedId);
      await untilOnScreen(tester);
      toMiniPlayerIn(container);
      await tester.pumpAndSettle();
      Finder line(String text) => find.descendant(of: find.byType(MiniPlayer), matching: find.text(text));
      expect(line('Trailer · Channel'), findsOneWidget);
      engine.completeAtEnd();
      await tester.pumpAndSettle();
      expect(line('Channel'), findsOneWidget);

      disposeContainer();
    });
  });

  // -------------------------------------------------------------------------
  // The text
  // -------------------------------------------------------------------------

  group('premiereText', () {
    test('prefers the timestamp, because a date is what someone plans around', () {
      final at = DateTime(2026, 8, 22, 15, 5).millisecondsSinceEpoch;
      expect(premiereText(at, 'Premieres in 9 days'), 'Premieres 22/8/2026 at 15:05');
    });

    test('falls back to YouTube\'s prose when no timestamp arrived', () {
      // `video.info` may not have answered yet, or a layout hid the field. The
      // error message always carries something.
      expect(premiereText(null, 'Premieres in 9 days'), 'Premieres in 9 days');
    });

    test('says something even with neither', () {
      expect(premiereText(null, null), 'Premieres soon');
    });
  });

  group('tilePremiereLabel', () {
    test('is short enough to sit under a channel name', () {
      final at = DateTime(2026, 8, 22, 15, 5).millisecondsSinceEpoch;
      expect(tilePremiereLabel(at), 'Notify me • 22/8 15:05');
    });
  });

  // -------------------------------------------------------------------------
  // The feed card
  // -------------------------------------------------------------------------

  testWidgets('a premiere tile offers a reminder; an ordinary tile does not', (tester) async {
    Future<void> pumpTile(VideoItem item) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Center(child: SizedBox(width: 320, child: MediaTile(spec: specFor(item)!))),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpTile(video('aaa'));
    expect(find.byKey(tileNotifyKey), findsNothing);

    await pumpTile(video(premiereId, premiereAt: premiereAtMs));
    expect(find.byKey(tileNotifyKey), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(tileNotifyKey)).onPressed, isNull);
 
    disposeContainer();
  });

  test('the premiere time survives the DTO round trip', () {
    // The field has to reach Flutter through `freezed`'s `fromJson`, which is
    // where a missing key becomes a crash rather than a null.
    final item = FeedItem.fromJson({
      'kind': 'video',
      'id': premiereId,
      'title': 'Ado',
      'channelName': 'Ado',
      'channelId': null,
      'channelAvatarUrl': null,
      'thumbnailUrl': '',
      'durationSeconds': null,
      'isLive': false,
      'viewCountText': null,
      'publishedText': null,
      'badges': <String>[],
      'premiereAtMs': premiereAtMs,
      'canWatchLater': true,
      'canAddToQueue': true,
    }) as VideoItem;
    expect(item.premiereAtMs, premiereAtMs);

    // And absent means null, not a throw — every other tile in every feed.
    final ordinary = FeedItem.fromJson({
      'kind': 'video',
      'id': 'aaa',
      'title': 'x',
      'channelName': 'y',
      'thumbnailUrl': '',
      'isLive': false,
      'canWatchLater': false,
      'canAddToQueue': false,
    }) as VideoItem;
    expect(ordinary.premiereAtMs, isNull);
  });
}
