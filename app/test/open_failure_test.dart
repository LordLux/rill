// What happens when mpv will not open the addresses it was given (`architecture.md` F71).
//
// 1. **The slate's text.** `player_slates.dart` renders `playback.error`, so asserting on the
//    state IS asserting on the screen: an engine error that quotes the signed stream URL must
//    never land there, and the log line that keeps the detail must have the address struck.
// 2. **What is tried before it.** Other addresses, three times, by telling the sidecar that these were
//    refused; then the sidecar restarted, once for each video; then the slate, whose *Try again* asks
//    for other addresses too. The log says which of them worked.
//
// The real `RpcClient` against the fake sidecar; that the real one knows the parameter too is in
// `scheduled_start_test.dart` and `sidecar/test/refused-addresses.test.ts`. Everything `open` tries is
// inside its own future, so nothing here needs a settle loop.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/playback/engine.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/playback_controller.dart';

import 'fake_engine.dart';

/// A signed stream URL with a documentation-range address in `ip=`. RFC 5737 TEST-NET-3 is
/// reserved for documentation and could not be anyone's, which is what `tools/check-text-files.ts`
/// exempts; the shape around it is the real thing, so the redaction is exercised as shipped.
const _streamUrl =
    'https://r5---sn-gu5e7voxn5o-q0ns.googlevideo.com/videoplayback?expire=1798000000&ip=203.0.113.7&itag=247&mime=video/webm&range=0-&sig=AFwxTESTTESTTEST';

/// What `MediaKitEngine.open` throws when the stream server refuses the addresses: the marker the
/// controller goes by, the status, and the engine's own error, which quotes the URL.
StateError refusal() => StateError('$mpvOpenFailed (HTTP 403): Failed to open $_streamUrl');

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

PlaybackController get controller => container.read(playbackProvider.notifier);
PlaybackState get playback => container.read(playbackProvider);

Future<void> boot({bool audioOnly = false}) async {
  await RpcClient.instance.killForTestAndWait();
  RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
  await RpcClient.instance.start();

  engine = FakeEngine();
  container = ProviderContainer(
    overrides: [
      playbackEngineProvider.overrideWithValue(engine),
      audioModeProvider.overrideWith(() => AudioModeController(initial: audioOnly)),
    ],
  );
  container.read(playbackProvider);
}

/// The app's log while [act] runs. Checked every time: no line of it may hold the address.
Future<List<String>> logOf(Future<void> Function() act) async {
  final log = _CapturedStderr();
  await IOOverrides.runZoned(act, stderr: () => log);
  expect(log.lines.where((line) => line.contains('203.0.113.7')), isEmpty, reason: log.lines.join('\n'));
  return log.lines;
}

/// The lines that say what was tried, and whether it worked.
List<String> verdicts(List<String> log) => [
      for (final line in log)
        if (line.startsWith('rill: open failed; ')) line,
    ];

/// The `refused` of every `playback.open` the sidecar has had, in order. **The one that is running
/// now**: a restarted one starts with none, so two entries are also the proof of no restart.
Future<List<dynamic>> asked() async {
  final log = await RpcClient.instance.call('test.playbackLog', {}) as Map<String, dynamic>;
  return [for (final open in log['opens'] as List<dynamic>) (open as Map<String, dynamic>)['refused']];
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

  // MUTATION: put the raw error back on the slate (`_failOpen('$e', …)` in the
  // controller's generic catch) and the first expectation fails — the URL and the address
  // are both on the screen.
  test('an error carrying a stream URL never reaches the slate, and the log strikes the address', () async {
    engine.openErrors.add(StateError('Failed to load $_streamUrl'));
    final log = await logOf(() => controller.open(video('url-1')));

    expect(playback.error, 'Opening the video failed.');
    final failed = log.where((l) => l.startsWith('rill: open failed:')).toList();
    expect(failed, hasLength(1), reason: log.join('\n'));
    expect(failed.single, contains('ip=<redacted>'));
    // The rest of the URL is the diagnostic and stays: only the address goes.
    expect(failed.single, contains('itag=247'));

    // Not a refusal, so nothing was tried by itself, but the button does not ask for the same again.
    expect(await asked(), [false]);
    await controller.retry();
    expect(await asked(), [false, true]);
    expect(playback.error, isNull);
  });

  test('refused addresses are replaced by others, without a restart', () async {
    // MUTATION: leave `refused` out of the call and the sidecar is asked twice for the same.
    engine.openErrors.add(refusal());
    final log = await logOf(() => controller.open(video('url-1')));

    expect(verdicts(log), ['rill: open failed; new addresses (1 of 3); retry ok']);
    expect(log.where((l) => l.startsWith('rill: open failed:')).single, contains('(HTTP 403)'));
    expect(await asked(), [false, true]);
    expect(engine.opened, hasLength(2));
    expect(playback.error, isNull);
    expect(playback.source, isNotNull);
    expect(playback.isLoading, isFalse);
  });

  test('others again when those are refused too, still without a restart', () async {
    // MUTATION: ask once and restart, which one viewer in fourteen would have sat through (F71).
    engine.openErrors.addAll([refusal(), refusal()]);
    final log = await logOf(() => controller.open(video('url-1')));

    expect(verdicts(log), ['rill: open failed; new addresses (1 of 3); retry failed', 'rill: open failed; new addresses (2 of 3); retry ok']);
    expect(await asked(), [false, true, true]);
    expect(playback.source, isNotNull);
  });

  test('the sidecar is restarted when three newcomers are refused as well', () async {
    engine.openErrors.addAll([for (var i = 0; i < 4; i++) refusal()]);
    final log = await logOf(() => controller.open(video('url-1')));

    expect(verdicts(log), [
      for (var i = 1; i <= 3; i++) 'rill: open failed; new addresses ($i of 3); retry failed',
      'rill: open failed; sidecar restarted; retry ok',
    ]);
    // MUTATION: leave `_refused` as it is over the restart and this says true, about addresses the
    // new process never gave.
    expect(await asked(), [false]);
    expect(engine.opened, hasLength(5));
    expect(playback.error, isNull);
    expect(playback.source, isNotNull);
  });

  test('refused every time, it says so, and Try again asks for other addresses but restarts nothing', () async {
    engine.openErrors.addAll([for (var i = 0; i < 5; i++) refusal()]);
    final log = await logOf(() => controller.open(video('url-1')));

    expect(verdicts(log).last, 'rill: open failed; sidecar restarted; retry failed');
    expect(verdicts(log), hasLength(4));
    expect(playback.error, 'The stream would not open.');
    expect(playback.canRetry, isTrue);

    // MUTATION: drop `_restartedFor` and every press of the button costs the viewer a restart, and
    // whatever else the sidecar was doing.
    engine.openErrors.addAll([refusal(), refusal(), refusal()]);
    expect(verdicts(await logOf(controller.retry)), [
      // The button's own try is the first of the three.
      for (var i = 2; i <= 3; i++) 'rill: open failed; new addresses ($i of 3); retry failed',
    ]);
    expect(playback.error, 'The stream would not open.');
    await logOf(controller.retry);
    expect(playback.error, isNull);
    expect(await asked(), [false, true, true, true, true]);
  });

  test('a pause pressed while the first addresses are refused still counts', () async {
    // MUTATION: pass the first try's `wantPlaying` on to the next ones.
    engine.openErrors.addAll([refusal(), refusal()]);
    await logOf(() async {
      final opening = controller.open(video('url-1'));
      await controller.setPlaying(false);
      await opening;
    });
    expect(playback.source, isNotNull);
    expect(engine.playing, isFalse);
  });

  test('a video the viewer has left is not tried again', () async {
    // MUTATION: drop `ours()` in `open`, and the first video restarts the sidecar under the second.
    engine.openErrors.addAll([refusal(), refusal()]);
    final log = await logOf(() async {
      final left = controller.open(video('url-1'));
      while (engine.opened.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      engine.openErrors.clear();
      await controller.open(video('url-2'));
      await left;
    });
    expect(verdicts(log), isEmpty);
    expect(playback.item?.id, 'url-2');
    expect(playback.source, isNotNull);
    // Both, and the retry the first had sent already: one process throughout.
    expect(await asked(), [false, true, false]);
  });

  test('an answer without addresses has none to refuse', () async {
    // MUTATION: drop `code == null` in `_fail`, and a throttled connection (`RATE_LIMITED`) gets two
    // more requests, for a new identity, out of every press of the button.
    await controller.open(video('broken1'));
    expect(playback.isUnplayable, isTrue);
    await controller.retry();
    expect(await asked(), [false, false]);
  });

  test('sound that would not load gets another address too, once the viewer asks', () async {
    container.dispose();
    await boot(audioOnly: true);
    engine.audioLoads = false;
    await logOf(() => controller.open(video('url-1')));
    expect(playback.error, contains('audio'));
    expect(await asked(), [false]);
    engine.audioLoads = true;
    await logOf(controller.retry);
    expect(playback.error, isNull);
    expect(await asked(), [false, true]);
  });

  test('a quality that would not open says so in plain words, and Try again asks for other addresses', () async {
    // MUTATION: put `$e` back into the message of `switchQuality` and the address is on the slate.
    await controller.open(video('url-1'));
    engine.openErrors.add(refusal());
    final log = await logOf(() => controller.switchQuality(playback.source!.variants.last, reopen: true));
    expect(playback.error, matches(RegExp(r'^Could not switch to \d+p\.$')));
    expect(log.where((l) => l.contains('HTTP 403')), hasLength(1));
    await controller.retry();
    expect(playback.error, isNull);
    expect(await asked(), [false, true]);
  });
}
