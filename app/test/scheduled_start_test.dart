/// A scheduled stream that starts, seen by the app's own controllers through the **real** sidecar.
///
/// Only YouTube is made up (`tools/fake-live/youtube.ts`). With `fake_sidecar.ts` in its place this
/// was green while the waiting screen never once opened a stream (`architecture.md` F70).
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/data/scheduled_starts.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/youtube_link.dart';
import 'package:rill/ui/captions_controller.dart';
import 'package:rill/ui/feed_controller.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/video_info.dart';

import 'fake_engine.dart';

const id = 'scheduled00';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeEngine engine;
  late ProviderContainer container;
  PlaybackState state() => container.read(playbackProvider);
  final listPace = ScheduledStarts.listPace;
  final waitingPace = ScheduledStarts.waitingPace;

  /// The sidecar, on a YouTube whose one video is on from the sixth time anybody asks about it.
  Future<void> boot({required Duration announced}) async {
    await RpcClient.instance.killForTestAndWait();
    RpcClient.instance
      ..mockCommand = ['run', '--preload', './tools/fake-live/youtube.ts', 'sidecar/src/main.ts']
      ..extraEnvironment = {
        'FAKE_LIVE_VIDEOS': jsonEncode([
          {'id': id, 'title': 'Scheduled', 'announced': announced.inMilliseconds, 'starts': {'asks': 5}},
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

  Future<void> turnsLive(NotifierProvider<FeedController, FeedState> list, {required bool hasTime}) async {
    VideoItem? tile() => container.read(list).items.whereType<VideoItem>().where((item) => item.id == id).firstOrNull;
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
    await turnsLive(feedProvider, hasTime: false);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('and so does its tile in search, which has it as a number', () async {
    await boot(announced: const Duration(minutes: -1));
    container.listen(searchProvider, (_, _) {});
    await container.read(searchProvider.notifier).search('anything');
    await turnsLive(searchProvider, hasTime: true);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
