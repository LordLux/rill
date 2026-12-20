// The two failure paths todo 119 (Task 42 Part A) changed.
//
// 1. **The slate's text.** `player_slates.dart` renders `playback.error`, so asserting on the
//    state IS asserting on the screen: an engine error that quotes the signed stream URL must
//    never land there, and the log line that keeps the detail must have the address struck.
// 2. **The restart experiment.** When the engine refuses the stream the controller restarts the
//    sidecar once, opens the video once more, and says in the log which half was stuck. The
//    restart is the mechanism under test, so B and C run the real `RpcClient.restart()` against
//    the fake sidecar; the whole experiment completes inside the awaited `open`, so nothing
//    here needs a settle loop.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/playback_controller.dart';

import 'fake_engine.dart';

/// A signed stream URL with a documentation-range address in `ip=`. RFC 5737 TEST-NET-3 is
/// reserved for documentation and could not be anyone's, which is what `tools/check-text-files.ts`
/// exempts; the shape around it is the real thing, so the redaction is exercised as shipped.
const _streamUrl =
    'https://r5---sn-gu5e7voxn5o-q0ns.googlevideo.com/videoplayback?expire=1798000000&ip=203.0.113.7&itag=247&mime=video/webm&range=0-&sig=AFwxTESTTESTTEST';

/// What `MediaKitEngine.open` throws when mpv refuses the stream: the marker the controller
/// keys the experiment on, followed by the engine's own error — which quotes the URL.
StateError mpvRefusal([String url = _streamUrl]) =>
    StateError('mpv could not open the stream: Failed to open $url');

VideoItem video(String id) => VideoItem(
      kind: 'video',
      id: id,
      title: 'Video $id',
      channelName: 'Channel',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hq.jpg',
      isLive: false,
      canWatchLater: true,
      canAddToQueue: true,
    );

/// Collects what the app writes to stderr inside a zone; both call sites only ever `writeln`.
class _CapturedStderr implements Stdout {
  final lines = <String>[];

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

late FakeEngine engine;
late ProviderContainer container;

Future<void> boot() async {
  await RpcClient.instance.killForTestAndWait();
  RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
  await RpcClient.instance.start();

  engine = FakeEngine();
  container = ProviderContainer(
    overrides: [playbackEngineProvider.overrideWithValue(engine)],
  );
  container.read(playbackProvider);
}

void main() {
  setUp(() async {
    // Long enough that the stall watchdog cannot fire mid-test: a successful open arms it.
    PlaybackController.stallGrace = const Duration(seconds: 30);
    await boot();
  });

  tearDown(() async {
    container.dispose();
    await RpcClient.instance.killForTestAndWait();
  });

  // MUTATION: put the raw error back on the slate (`_failOpen(e.toString(), …)` in the
  // controller's generic catch) and the first two expectations fail — the URL and the address
  // are both on the screen.
  test('an error carrying a stream URL never reaches the slate, and the log strikes the address', () async {
    engine.openErrors.add(StateError('Failed to load $_streamUrl'));
    final log = _CapturedStderr();
    await IOOverrides.runZoned(() async {
      await container.read(playbackProvider.notifier).open(video('url-1'));
    }, stderr: () => log);

    final state = container.read(playbackProvider);
    expect(state.error, 'Opening the video failed.');
    expect(log.lines.where((l) => l.contains('203.0.113.7')), isEmpty, reason: log.lines.join('\n'));

    final failed = log.lines.where((l) => l.startsWith('rill: open failed:')).toList();
    expect(failed, hasLength(1), reason: log.lines.join('\n'));
    expect(failed.single, contains('ip=<redacted>'));
    // The rest of the URL is the diagnostic and stays: only the address goes.
    expect(failed.single, contains('itag=247'));
  });

  // MUTATION: let the experiment run twice (drop the `_openRetries` guard) and the manual
  // retry's zone gains a second verdict line; drop the guard entirely and B's own assertions
  // stop seeing a restart at all.
  test('a stream refusal restarts the sidecar once, re-opens, and says retry failed when it fails again', () async {
    engine.openErrors
      ..add(mpvRefusal())
      ..add(mpvRefusal());
    final log = _CapturedStderr();
    await IOOverrides.runZoned(() async {
      await container.read(playbackProvider.notifier).open(video('url-1'));
    }, stderr: () => log);

    // The experiment ran, and the log says which half was stuck.
    final verdicts = log.lines.where((l) => l.startsWith('rill: open failed; sidecar restarted;')).toList();
    expect(verdicts, ['rill: open failed; sidecar restarted; retry failed'], reason: log.lines.join('\n'));
    expect(log.lines.where((l) => l.contains('203.0.113.7')), isEmpty, reason: log.lines.join('\n'));
    // Both opens went through the engine — the retry is a full re-open, because the restarted
    // sidecar has no playback sessions (item 96).
    expect(engine.opened, hasLength(2));

    final state = container.read(playbackProvider);
    expect(state.error, 'The stream would not open.');
    expect(state.canRetry, isTrue);

    // A manual Try again re-opens but must not restart a second time: once per video per
    // session, never in a loop.
    final log2 = _CapturedStderr();
    engine.openErrors.add(mpvRefusal());
    await IOOverrides.runZoned(() async {
      await container.read(playbackProvider.notifier).retry();
    }, stderr: () => log2);
    expect(engine.opened, hasLength(3));
    expect(log2.lines.where((l) => l.startsWith('rill: open failed; sidecar restarted;')), isEmpty,
        reason: 'the experiment ran already for this video');
    expect(container.read(playbackProvider).error, 'The stream would not open.');
  });

  // MUTATION: flip the verdict's condition (or read `state` before the re-open settles) and
  // this test fails on the verdict line, on `opened`, or on the cleared error.
  test('when the re-open after the restart succeeds, the video plays and the log says retry ok', () async {
    engine.openErrors.add(mpvRefusal());
    final log = _CapturedStderr();
    await IOOverrides.runZoned(() async {
      await container.read(playbackProvider.notifier).open(video('url-1'));
    }, stderr: () => log);

    expect(log.lines.where((l) => l.startsWith('rill: open failed; sidecar restarted;')),
        ['rill: open failed; sidecar restarted; retry ok'],
        reason: log.lines.join('\n'));
    expect(engine.opened, hasLength(2), reason: 'the failed open and the re-open after the restart');

    final state = container.read(playbackProvider);
    expect(state.error, isNull);
    expect(state.source, isNotNull);
    expect(state.isLoading, isFalse);
  });
}