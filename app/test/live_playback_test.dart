/// A live stream in the player: the clock, the LIVE button and the way back to live (issue #58).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/redact.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/theme/accent.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/theme/tokens.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/live_clock.dart';

import 'fake_engine.dart';

VideoItem video(String id) => VideoItem(
      kind: 'video',
      id: id,
      title: id,
      channelName: 'Channel',
      thumbnailUrl: '',
      isLive: id == 'live1',
      canWatchLater: true,
      canAddToQueue: true,
    );

void main() {
  late FakeEngine engine;
  late ProviderContainer container;
  late DateTime now;
  PlaybackController player() => container.read(playbackProvider.notifier);
  PlaybackState state() => container.read(playbackProvider);

  setUpAll(() async {
    await RpcClient.instance.killForTestAndWait();
    RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
    await RpcClient.instance.start();
  });
  tearDownAll(() => RpcClient.instance.killForTestAndWait());

  setUp(() {
    PlaybackController.stallGrace = const Duration(seconds: 30);
    now = DateTime(2026, 12, 23, 8);
    PlaybackController.liveNow = () => now;
    engine = FakeEngine();
    container = ProviderContainer(overrides: [playbackEngineProvider.overrideWithValue(engine)]);
    container.read(playbackProvider);
  });
  tearDown(() {
    container.dispose();
    PlaybackController.liveNow = DateTime.now;
  });

  /// [seconds] of playback on from where the engine is.
  Future<void> play(int seconds) async {
    for (var i = 0; i < seconds; i++) {
      now = now.add(const Duration(seconds: 1));
      engine.emitPosition(engine.position + const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> openLive() async {
    await player().open(video('live1'));
    engine.setPlaying(true);
    await play(60);
    expect(player().liveEdge.isBehind, isFalse);
    engine
      ..opened.clear()
      ..seeks.clear();
  }

  test('a pause falls behind live, and the jump opens the stream again without a seek', () async {
    await openLive();
    final session = state().sessionId;
    now = now.add(const Duration(minutes: 5));
    expect(player().liveEdge.lag, const Duration(minutes: 5));

    await player().jumpToLive();
    expect(engine.opened, [state().variant]);
    expect(engine.seeks, isEmpty);
    expect(engine.playing, isTrue);
    expect(state().isSwitchingQuality, isFalse);
    expect(state().sessionId, session, reason: 'one watch, not two');
    await play(10);
    expect(player().liveEdge.isBehind, isFalse);
  });

  test('a quality switch opens at live and keeps nothing of the old timeline', () async {
    await openLive();
    final small = state().source!.variants.last;
    // MUTATION: let it take the ordinary path and it seeks to 1:00 in a stream 15 s long.
    await player().switchQuality(small);
    expect(engine.opened, [small]);
    expect(engine.seeks, isEmpty);
    expect(state().hold, isNull);
    expect(state().variant, small);
    expect(player().preferredHeight, small.height);
  });

  test('a pause pressed while it opens again is the state it ends in', () async {
    await openLive();
    now = now.add(const Duration(seconds: 30));
    final gate = Completer<void>();
    engine.openGate = gate.future;
    final jump = player().jumpToLive();
    await Future<void>.delayed(Duration.zero);
    await player().togglePlayPause();
    gate.complete();
    await jump;
    expect(engine.playing, isFalse);
  });

  test('a second quality picked while the first is opening still ends playing', () async {
    await openLive();
    final gate = Completer<void>();
    engine.openGate = gate.future;
    final first = player().switchQuality(state().source!.variants.last);
    await Future<void>.delayed(Duration.zero);
    engine.setPlaying(false); // what the engine's stop does while it opens
    // MUTATION: read `_engine.playing` here and the stream ends up paused.
    final second = player().switchQuality(state().source!.variants.first);
    gate.complete();
    await Future.wait([first, second]);
    expect(engine.playing, isTrue);
    expect(state().variant, state().source!.variants.first);
  });

  test('forward does nothing at live, and reaches live from behind', () async {
    await openLive();
    await player().seekBy(const Duration(seconds: 5));
    expect(engine.seeks, isEmpty);
    expect(engine.opened, isEmpty);

    engine.emitBuffer(const Duration(minutes: 3));
    await player().seekBy(const Duration(seconds: -20));
    expect(engine.seeks, hasLength(1));
    expect(player().liveEdge.lag, const Duration(seconds: 20));
    await player().seekBy(const Duration(seconds: 5));
    expect(engine.seeks, hasLength(2));
    expect(engine.opened, isEmpty);
    await player().seekBy(const Duration(seconds: 30));
    expect(engine.opened, hasLength(1));
  });

  test('an address that has run out is asked for again', () async {
    await openLive();
    now = now.add(const Duration(seconds: 30));
    final session = state().sessionId;
    engine.openErrors.add(StateError('HTTP 403'));
    await player().jumpToLive();
    expect(state().error, isNull);
    expect(state().sessionId, isNot(session));
    expect(engine.playing, isTrue);
  });

  test('the waiting screen opens the video once it has started', () async {
    await RpcClient.instance.call('test.reset', {});
    final scheduled = video('started1').copyWith(premiereAtMs: DateTime.now().millisecondsSinceEpoch - 60000);
    await player().open(scheduled);
    expect(state().isUpcoming, isTrue);
    // MUTATION: drop `_waitForPremiere` and it waits for a click that never comes.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (state().source == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(state().source, isNotNull);
    expect(state().isUpcoming, isFalse);
    expect(engine.opened, hasLength(1));
  });

  test('an ordinary video never takes the live path', () async {
    await player().open(video('aaa'));
    engine.setPlaying(true);
    await play(10);
    now = now.add(const Duration(minutes: 5));
    expect(player().liveEdge.lag, Duration.zero);
    engine.opened.clear();
    await player().jumpToLive();
    expect(engine.opened, isEmpty);
    await player().seekBy(const Duration(seconds: 5));
    expect(engine.seeks, isNotEmpty);
  });

  test('the address inside a live playlist never reaches a log', () {
    // MUTATION: drop `_inlinePayload` and the address is one base64 decode away.
    final payload = base64.encode(utf8.encode('https://x.test/?ip=203.0.113.7'));
    final line = redactStreamIp("Failed to open lavf://data:application/vnd.apple.mpegurl;base64,$payload'. (404)");
    expect(line, "Failed to open lavf://data:application/vnd.apple.mpegurl;base64,<redacted>'. (404)");
  });

  group('the clock', () {
    late Duration lag;
    late int presses;
    Future<void> pump(WidgetTester tester, {bool station = false, DateTime? startedAt}) async {
      lag = Duration.zero;
      presses = 0;
      await tester.pumpWidget(MaterialApp(
        theme: buildRillTheme(kDefaultAccent),
        home: Scaffold(
          body: LiveClock(
            lag: () => lag,
            isBehind: () => lag > Duration.zero,
            onGoLive: () => presses++,
            isStation: station,
            startedAt: startedAt,
          ),
        ),
      ));
    }

    Color? dot(WidgetTester tester) => tester.widget<Icon>(find.byKey(liveDotKey)).color;

    testWidgets('live shows how long it has been on, behind shows how far', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, startedAt: DateTime.now().subtract(const Duration(hours: 1, minutes: 24, seconds: 7)));
      final red = dot(tester);
      expect(red, buildRillTheme(kDefaultAccent).tokens.liveBadge);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.textContaining('1:24:0'), findsOneWidget);
      expect(find.bySemanticsLabel('Live, watching live'), findsOneWidget);

      lag = const Duration(seconds: 13);
      // MUTATION: drop the timer and a paused stream's clock never moves.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('-0:13'), findsOneWidget);
      expect(find.textContaining('1:24'), findsNothing);
      expect(dot(tester), isNot(red));
      expect(find.bySemanticsLabel('Live, behind. Go to live'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('0:13')), findsNothing, reason: 'Narrator would read it every second');

      await tester.tap(find.byKey(liveButtonKey));
      expect(presses, 1);
      semantics.dispose();
    });

    testWidgets('a station has no clock until it is behind', (tester) async {
      await pump(tester, station: true, startedAt: DateTime.now().subtract(const Duration(days: 400)));
      expect(find.text('STATION'), findsOneWidget);
      expect(find.text('LIVE'), findsNothing);
      expect(find.textContaining(':'), findsNothing);
      lag = const Duration(seconds: 13);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('-0:13'), findsOneWidget);
    });

    testWidgets('a stream on for more than a day has no clock until it is behind', (tester) async {
      // MUTATION: drop the limit and CNN's round-the-clock stream reads 4570:32:54.
      await pump(tester, startedAt: DateTime.now().subtract(const Duration(hours: 24, minutes: 1)));
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.textContaining(':'), findsNothing);
      lag = const Duration(seconds: 13);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('-0:13'), findsOneWidget);

      await pump(tester, startedAt: DateTime.now().subtract(const Duration(hours: 23, minutes: 58)));
      expect(find.textContaining('23:58:'), findsOneWidget);
    });

    testWidgets('the keyboard reaches it and presses it', (tester) async {
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(presses, 1);
    });
  });
}
