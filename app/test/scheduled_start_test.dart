/// A scheduled stream that starts, seen by the app's own controllers through the **real** sidecar.
///
/// Only YouTube is made up (`tools/fake-live/youtube.ts`). With `fake_sidecar.ts` in its place this
/// was green while the waiting screen never once opened a stream (`architecture.md` F70).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/playback/engine.dart' show mpvOpenFailed;
import 'package:rill/data/rpc/client.dart';
import 'package:rill/data/scheduled_starts.dart';
import 'package:rill/data/session/session_snapshot.dart';
import 'package:rill/domain/channel.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/playback_source.dart';
import 'package:rill/domain/shelf.dart';
import 'package:rill/domain/youtube_link.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/captions_controller.dart';
import 'package:rill/ui/channel_controller.dart';
import 'package:rill/ui/feed_controller.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/queue_controller.dart';
import 'package:rill/ui/session_restore.dart';
import 'package:rill/ui/video_info.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_engine.dart';

const id = 'scheduled00';
const trailerId = 'itsTrailer0';
const queued = 'afterwards0';

/// A channel with nothing scheduled on the page it opens with: the stream is on the Live tab, on the
/// next page of Home, and in its search. What `video.info` says about it still comes from the sidecar.
class _Channel implements ChannelService {
  _Channel({this.first});

  /// The tab it opens with instead, as from a link that names one.
  final ChannelTabResult? first;

  static final _ordinary = placeholderVideoItem(queued).copyWith(durationSeconds: 60);

  ChannelTabResult _list(VideoItem video, String next) =>
      ChannelTabResult(kind: null, items: [ShelfTile(video)], shelves: const [], chips: const [], continuation: next);

  @override
  Future<ChannelPage> get(String target) async => ChannelPage(
        header: ChannelHeader(channelId: target, name: 'A channel'),
        tabs: const [
          ChannelTab(kindWire: 'home', title: 'Home', params: 'HOME'),
          ChannelTab(kindWire: 'live', title: 'Live', params: 'LIVE'),
        ],
        droppedTabs: const [],
        searchParams: 'SEARCH',
        aboutToken: null,
        firstTab: first ?? _list(_ordinary, 'NEXT'),
      );

  @override
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation}) async =>
      continuation == 'MORE' ? _list(_ordinary, 'MORE') : _list(placeholderVideoItem(id), 'MORE');

  @override
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation}) async =>
      ChannelSearchResult(items: [placeholderVideoItem(id)], continuation: null);

  @override
  Future<ChannelAbout> about(String token) async => const ChannelAbout();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeEngine engine;
  late ProviderContainer container;
  PlaybackState state() => container.read(playbackProvider);
  final listPace = ScheduledStarts.listPace;
  final waitingPace = ScheduledStarts.waitingPace;

  /// The sidecar, on a YouTube whose one scheduled video is on from the sixth time anybody asks about
  /// it: opening it is the first, its details the second, and each look after that is one more.
  Future<void> boot({
    required Duration announced,
    Object starts = const {'asks': 5},
    Object? withdrawn,
    List<int> unanswered = const [],
    bool trailer = false,
    int later = 0,
  }) async {
    await RpcClient.instance.killForTestAndWait();
    RpcClient.instance
      ..mockCommand = ['run', '--preload', './tools/fake-live/youtube.ts', 'sidecar/src/main.ts']
      ..extraEnvironment = {
        'FAKE_LIVE_VIDEOS': jsonEncode([
          for (var i = later; i > 0; i--)
            {'id': 'muchLater${'$i'.padLeft(2, '0')}', 'title': 'In $i days', 'announced': Duration.millisecondsPerDay * i, 'starts': Duration.millisecondsPerDay * i},
          {
            'id': id,
            'title': 'Scheduled',
            'announced': announced.inMilliseconds,
            'starts': starts,
            'unanswered': unanswered,
            if (trailer) 'trailer': {'id': trailerId, 'seconds': 90, 'withdrawn': ?withdrawn},
          },
          if (trailer) {'id': queued, 'title': 'After it', 'announced': null, 'starts': 0},
        ]),
        'YT_DLP_PATH': 'no-yt-dlp-here',
      };
    await RpcClient.instance.start();
  }

  setUp(() {
    ScheduledStarts.listPace = ScheduledStarts.waitingPace = (_, _) => const Duration(milliseconds: 250);
    engine = FakeEngine();
    container = ProviderContainer(overrides: [playbackEngineProvider.overrideWithValue(engine)]);
  });
  tearDown(() {
    container.dispose();
    ScheduledStarts.listPace = listPace;
    ScheduledStarts.waitingPace = waitingPace;
  });
  tearDownAll(() async {
    RpcClient.instance.extraEnvironment = {};
    await RpcClient.instance.killForTestAndWait();
  });

  Future<void> until(bool Function() done) async {
    // Generous: the sidecar's first start from source takes seconds, and longer on CI.
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  for (final (host, announced) in [('late', const Duration(minutes: -1)), ('early', const Duration(hours: 1))]) {
    test('the waiting screen opens the stream once it is on: the host is $host', () async {
      await boot(announced: announced);
      CaptionsState captions() => container.read(captionsProvider);
      captions();
      await container.read(playbackProvider.notifier).open(placeholderVideoItem(id));
      expect(state().isUpcoming, isTrue);
      expect(engine.opened, isEmpty);
      await until(() => !captions().isLoadingTracks);
      expect(captions().tracks, isEmpty);

      // MUTATION: take `isLive` from the watch page alone and this waits for ever.
      await until(() => engine.opened.isNotEmpty);
      expect(engine.opened, hasLength(1));
      expect(state().isUpcoming, isFalse);
      expect(state().error, isNull);
      expect(state().item!.isLive, isTrue);
      expect(state().source!.variants.map((variant) => variant.height), [720, 360]);

      // MUTATION: ask for them only when the video changes.
      await until(() => captions().tracks.isNotEmpty);
      expect(captions().tracks.map((track) => track.languageCode), ['en']);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('opened again once it is on, its page does not keep what it said before', () async {
    // Nobody stays to wait for it.
    ScheduledStarts.waitingPace = (_, _) => const Duration(hours: 1);
    await boot(announced: const Duration(minutes: 5));
    final playback = container.read(playbackProvider.notifier);
    final page = container.listen(videoInfoProvider(id), (_, _) {});
    await playback.open(placeholderVideoItem(id));
    await until(() => page.read().hasValue);
    expect(page.read().value!.viewCountText, '23 waiting');

    Future<bool> isOn() async =>
        (await RpcClient.instance.call('video.info', {'videoId': id}) as Map<String, dynamic>)['isLive'] as bool;
    while (!await isOn()) {}
    await playback.open(placeholderVideoItem(id));
    // MUTATION: open it without forgetting its details.
    await until(() => page.read().value!.isLive);
    expect(page.read().value!.viewCountText, '64 watching now');
    expect(page.read().value!.premiereAtMs, isNull);

    // Those are a moment's, too.
    final again = playback.open(placeholderVideoItem(id));
    expect(page.read().isLoading, isTrue);
    await again;
  }, timeout: const Timeout(Duration(minutes: 2)));

  VideoItem? Function() tileIn(NotifierProvider<FeedController, FeedState> list) =>
      () => container.read(list).items.whereType<VideoItem>().where((item) => item.id == id).firstOrNull;

  Future<void> turnsLive(VideoItem? Function() tile, {required bool hasTime}) async {
    await until(() => tile() != null);
    expect(tile()!.isLive, isFalse);
    expect(tile()!.premiereAtMs, hasTime ? isNotNull : isNull);

    await until(() => tile()!.isLive);
    expect(tile()!.isLive, isTrue);
    expect(tile()!.premiereAtMs, isNull);
    expect(tile()!.publishedText, isNull, reason: '"Scheduled for…"');
    expect(tile()!.badges, isEmpty, reason: '"Upcoming"');
  }

  test('its tile on Home turns live, which has the start only in words', () async {
    await boot(announced: const Duration(minutes: -1));
    container.listen(feedProvider, (_, _) {});
    await turnsLive(tileIn(feedProvider), hasTime: false);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('and so does its tile in search, which has it as a number', () async {
    await boot(announced: const Duration(minutes: -1));
    container.listen(searchProvider, (_, _) {});
    await container.read(searchProvider.notifier).search('anything');
    await turnsLive(tileIn(searchProvider), hasTime: true);
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('and on its channel\'s page', () {
    const channelId = 'UCfakeLiveChannel0000000';
    final page = channelProvider(channelId);
    ChannelController channel() => container.read(page.notifier);
    ChannelContentState content() => container.read(page).value?.content ?? const ChannelContentState();
    VideoItem? tile() => content().videos.where((item) => item.id == id).firstOrNull;

    Future<void> openPage([ChannelService? service]) async {
      if (service != null) {
        container.dispose();
        container = ProviderContainer(overrides: [channelServiceProvider.overrideWithValue(service)]);
      }
      container.listen(page, (_, _) {});
      await container.read(page.future);
    }

    test('in a row of Home, which keeps its "See all"', () async {
      await boot(announced: const Duration(minutes: -1));
      await openPage();
      await turnsLive(tile, hasTime: false);
      // MUTATION: build the row again without its link.
      expect(content().shelves.single.link?.tabParams, isNotNull);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('on the Live tab, which goes on from what Home had found out', () async {
      final asked = <int>[];
      ScheduledStarts.listPace = (_, before) {
        asked.add(before);
        return const Duration(milliseconds: 250);
      };
      await boot(announced: const Duration(minutes: -1));
      await openPage();
      await until(() => asked.isNotEmpty);
      await channel().selectTab(ChannelTabKind.live);
      expect(content().items, isNotEmpty);
      await turnsLive(tile, hasTime: false);
      // MUTATION: follow the empty list too that shows while a tab loads.
      expect(asked, [0, 1, 2, 3, 4], reason: 'its start was looked up once, for both');
    }, timeout: const Timeout(Duration(minutes: 2)));

    for (final (where, go) in [
      ('on a tab that only then opens', () => channel().selectTab(ChannelTabKind.live)),
      ('on the next page', () => channel().loadMore()),
      ('in its search', () => channel().search('anything')),
      ('on a page that has grown since', () => channel().selectTab(ChannelTabKind.live).then((_) => channel().loadMore())),
    ]) {
      // MUTATION: show what came without following it, or follow the new page alone.
      test(where, () async {
        await boot(announced: const Duration(minutes: -1));
        await openPage(_Channel());
        expect(tile(), isNull);
        await go();
        await turnsLive(tile, hasTime: false);
      }, timeout: const Timeout(Duration(minutes: 2)));
    }

    test('on a Live tab full of scheduled streams, where the next one is last', () async {
      await boot(announced: const Duration(minutes: -1), later: 12);
      await openPage();
      await channel().selectTab(ChannelTabKind.live);
      expect(content().videos, hasLength(13));
      // MUTATION: look at that tab like at any other list.
      await turnsLive(tile, hasTime: false);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('and on one that a link led straight to', () async {
      await boot(announced: const Duration(minutes: -1), later: 12);
      const youtube = RpcChannelService();
      final live = (await youtube.get(channelId)).tabs.singleWhere((tab) => tab.kind == ChannelTabKind.live);
      await openPage(_Channel(first: await youtube.tab(channelId, params: live.params)));
      expect(content().videos, hasLength(13));
      // MUTATION: only look at a tab that was chosen on the page in that way.
      await turnsLive(tile, hasTime: false);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('until the page is closed', () async {
      var looks = 0;
      ScheduledStarts.listPace = (_, _) {
        looks++;
        return const Duration(milliseconds: 250);
      };
      await boot(announced: const Duration(minutes: 5), starts: Duration.millisecondsPerDay);
      final open = container.listen(page, (_, _) {});
      await until(() => looks >= 2);
      expect(looks, greaterThanOrEqualTo(2));
      open.close();
      await container.pump();
      // MUTATION: leave the looks running.
      final seen = looks;
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(looks, seen);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('its trailer', () {
    const never = Duration.millisecondsPerDay;
    var looks = 0;
    PlaybackController playback() => container.read(playbackProvider.notifier);
    TrailerStage? stage() => state().trailer?.stage;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      looks = 0;
      ScheduledStarts.waitingPace = (_, _) {
        looks++;
        return const Duration(milliseconds: 250);
      };
    });

    /// The scheduled video, with another one after it in the queue, until its trailer has come [to] there.
    Future<void> watch({TrailerStage to = TrailerStage.onScreen}) async {
      state();
      container.read(queueProvider.notifier)
        ..play(placeholderVideoItem(id))
        ..addToQueue(placeholderVideoItem(queued));
      await until(() => stage() == to);
      expect(stage(), to);
    }

    Future<void> lookAgain() {
      final seen = looks;
      return until(() => looks >= seen + 2);
    }

    /// The page, the queue, the history and the saved session go on being about the video.
    void expectStillWaiting() {
      expect(state().isUpcoming, isTrue);
      expect(state().item!.id, id);
      expect(state().source, isNull);
      expect(state().sessionId, isNull, reason: 'nothing can be reported without one');
      expect(state().reportError, isNull);
      expect(container.read(queueProvider).items.map((item) => item.id), [id, queued]);
      expect(container.read(queueProvider).current!.id, id);
      final saved = captureSession(container.read, now: DateTime.now())!;
      expect(saved.queue, isNot(contains(trailerId)));
      expect(SnapshotState.tryDecode(saved.state)!.positionMs, 0);
      expect(playback().currentPosition, Duration.zero);
    }

    test('plays once by itself, without sound, and is nobody\'s watch', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      await watch();
      expect(Uri.parse(engine.opened.single.videoUrl).path, '/$trailerId-720.mp4');
      expect(engine.playing, isTrue);
      // MUTATION: turn the volume down instead, and that is the volume the stream and the next start get.
      expect((engine.audibleVolume, playback().shownVolume, engine.volume), (0, 0, 100));

      // It is paused and scrubbed like a video.
      engine.emitPosition(const Duration(seconds: 30));
      expectStillWaiting();
      await playback().togglePlayPause();
      expect(engine.playing, isFalse);
      await playback().togglePlayPause();
      expect(engine.playing, isTrue);
      await playback().seekBy(const Duration(seconds: 10));
      expect(engine.seeks, [const Duration(seconds: 40)]);
      expectStillWaiting();

      // MUTATION: take its ending for the video's, and the next in the queue plays.
      engine.completeAtEnd();
      await until(() => stage() == TrailerStage.ready);
      expect(stage(), TrailerStage.ready);
      expect(engine.playing, isFalse);
      expect(state().isUnplayable, isTrue);
      // MUTATION: start it whenever a look finds it, and it plays all over again.
      await lookAgain();
      expect(engine.opened, hasLength(1));
      expectStillWaiting();

      await playback().playTrailer();
      expect(stage(), TrailerStage.onScreen);
      expect(engine.opened, hasLength(2));
      expect(engine.audibleVolume, 0);
      expectStillWaiting();

      // Played again at once, while the last one is still being stopped.
      // MUTATION: do not wait for that, and it is the new one that is stopped.
      final stopping = Completer<void>();
      engine
        ..stopGate = stopping.future
        ..completeAtEnd();
      await until(() => stage() == TrailerStage.ready);
      final again = playback().playTrailer();
      await lookAgain();
      expect(engine.opened, hasLength(2));
      stopping.complete();
      await again;
      expect(stage(), TrailerStage.onScreen);
      expect(engine.playing, isTrue);

      // Another video, and back: it plays by itself again.
      container.read(queueProvider.notifier).jumpTo(1);
      await until(() => state().source != null);
      expect(state().item!.id, queued);
      expect(engine.audibleVolume, 100);
      container.read(queueProvider.notifier).jumpTo(0);
      await until(() => stage() == TrailerStage.onScreen);
      expect(stage(), TrailerStage.onScreen);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('its sound goes on and off without moving the volume', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      await watch();
      (double, double, double) heardShownSet() => (engine.audibleVolume, playback().shownVolume, engine.volume);

      await playback().setVolume(80);
      expect(heardShownSet(), (80, 80, 80), reason: 'dragging the slider up turns the sound on');
      await playback().toggleMute();
      expect(heardShownSet(), (0, 0, 80));
      await playback().nudgeVolume(-5);
      await playback().setVolume(0);
      expect(heardShownSet(), (0, 0, 80), reason: 'there is nothing quieter');
      await playback().nudgeVolume(5);
      expect(heardShownSet(), (85, 85, 85));

      // The viewer's own mute, under the trailer's.
      await playback().toggleMute();
      await engine.setVolume(0);
      await playback().toggleMute();
      expect(heardShownSet(), (100, 100, 100), reason: 'one press is enough to hear it');

      // Played again, it is as it was left.
      engine.completeAtEnd();
      await until(() => stage() == TrailerStage.ready);
      await playback().playTrailer();
      expect(heardShownSet(), (100, 100, 100));
    }, timeout: const Timeout(Duration(minutes: 2)));

    for (final paused in [false, true]) {
      test('the stream takes over in the middle of it${paused ? ', paused too' : ''}', () async {
        await boot(announced: const Duration(minutes: -1), trailer: true);
        final changes = <(PlaybackState, bool)>[];
        container.listen(playbackProvider, (before, now) {
          if (before?.trailer == null || now.trailer != null) return;
          changes.add((now, engine.playing));
          // Its ending, on the way when the stream takes over.
          // MUTATION: forget at the handover that this was a trailer, and the queue moves on.
          engine.complete();
        });
        await watch();
        if (paused) await playback().togglePlayPause();

        await until(() => engine.opened.length == 2);
        await until(() => state().source != null);
        expect(engine.opened, hasLength(2));
        // MUTATION: let it run until the stream has opened.
        expect(changes.single.$2, isFalse, reason: 'the trailer stops first');
        expect(changes.single.$1.isLoading, isTrue);
        // MUTATION: leave its mute on, and the stream plays in silence.
        expect(engine.audibleAtOpen, [0, 100]);
        // MUTATION: take a pause of the trailer for a pause of the stream.
        expect(engine.playing, isTrue);
        expect(state().error, isNull);
        expect(state().isUnplayable, isFalse);
        expect(state().item!.isLive, isTrue);
        expect(state().sessionId, isNotNull);
        expect(container.read(queueProvider).current!.id, id);
      }, timeout: const Timeout(Duration(minutes: 2)));
    }

    test('withdrawn, the thumbnail is back at once; an answer that never came withdraws nothing', () async {
      await boot(
        announced: const Duration(minutes: 5),
        starts: never,
        trailer: true,
        withdrawn: {'asks': 7},
        unanswered: [4, 5],
      );
      var looks = 0;
      ScheduledStarts.waitingPace = (_, asked) {
        looks = asked;
        return const Duration(milliseconds: 250);
      };
      final stages = <TrailerStage?>[];
      container.listen(playbackProvider.select((state) => state.trailer?.stage), (_, now) => stages.add(now));
      await watch();
      // The looks begin at the fourth ask, so this is past the one that withdraws it.
      await until(() => looks >= 6);
      // MUTATION: go by the missing id alone, and it is gone at the fourth ask and back at the sixth.
      expect(stages, [TrailerStage.ready, TrailerStage.opening, TrailerStage.onScreen, null]);
      expect(state().trailer, isNull);
      expect(engine.playing, isFalse);
      expect(engine.opened, hasLength(1));
      expectStillWaiting();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('one that will not open leaves the thumbnail, and the stream still comes', () async {
      await boot(announced: const Duration(minutes: -1), trailer: true);
      engine.openErrors.add(StateError('Failed to open it'));
      await watch(to: TrailerStage.ready);
      expect(engine.opened, hasLength(1));
      expect(state().errorCode, 'VIDEO_UPCOMING');
      expect(state().isUnplayable, isTrue);

      await until(() => state().source != null);
      expect(engine.opened, hasLength(2));
      expect(engine.audibleAtOpen.last, 100);
      expect(state().item!.isLive, isTrue);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('one the stream server refuses is opened from other addresses by its button', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      engine.openErrors.add(StateError('$mpvOpenFailed (HTTP 403): Failed to open it'));
      await watch(to: TrailerStage.ready);
      await playback().playTrailer();
      expect(stage(), TrailerStage.onScreen);
      // MUTATION: drop `_refused.add` in `_openTrailer`, and both are signed for the same asker.
      String? askedBy(PlaybackVariant variant) => Uri.parse(variant.videoUrl).queryParameters['who'];
      expect(engine.opened.map(askedBy).toSet(), hasLength(2));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('the thumbnail stays until it has a picture', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      engine.setVideoOutputReady(false);
      await watch(to: TrailerStage.opening);
      await until(() => engine.playing);
      await lookAgain();
      expect(stage(), TrailerStage.opening);
      expect(state().isUnplayable, isTrue);
      engine.setVideoOutputReady(true);
      await until(() => stage() == TrailerStage.onScreen);
      expect(stage(), TrailerStage.onScreen);

      // One that never says it has one is shown all the same.
      final grace = PlaybackController.trailerPictureGrace;
      addTearDown(() => PlaybackController.trailerPictureGrace = grace);
      PlaybackController.trailerPictureGrace = const Duration(milliseconds: 100);
      engine
        ..completeAtEnd()
        ..setVideoOutputReady(false);
      await until(() => stage() == TrailerStage.ready);
      await playback().playTrailer();
      expect(stage(), TrailerStage.onScreen);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a session that came back paused does not start it, and its button starts both', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      state();
      playback().restoreNext(videoId: id);
      await watch(to: TrailerStage.ready);
      await lookAgain();
      expect(engine.opened, isEmpty);
      expect(state().wantPlaying, isFalse);

      await playback().playTrailer();
      expect(stage(), TrailerStage.onScreen);
      expect(state().wantPlaying, isTrue, reason: 'the stream will play too');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('audio-only has none, and leaving it starts one that has not played', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      final audioOnly = container.read(audioModeProvider.notifier);
      await audioOnly.setMode(true);
      await watch(to: TrailerStage.ready);
      await lookAgain();
      expect(engine.opened, isEmpty);

      await audioOnly.setMode(false);
      await until(() => stage() == TrailerStage.onScreen);
      expect(engine.opened, hasLength(1));
      expect(engine.videoTrackEnabled, isTrue);

      await audioOnly.setMode(true);
      expect(stage(), TrailerStage.ready);
      expect(engine.playing, isFalse);
      await audioOnly.setMode(false);
      await lookAgain();
      expect(engine.opened, hasLength(1), reason: 'it has had its turn; the button is there');
      expectStillWaiting();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('closing the player ends it, and nobody looks at the video any more', () async {
      await boot(announced: const Duration(minutes: 5), starts: never, trailer: true);
      await watch();
      await playback().stop();
      expect(engine.playing, isFalse);
      expect(state().item, isNull);
      expect(state().trailer, isNull);
      await until(() => RpcClient.instance.pendingCallCount == 0);
      // MUTATION: leave the looks running.
      final seen = looks;
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(looks, seen);
      expect(engine.opened, hasLength(1));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
