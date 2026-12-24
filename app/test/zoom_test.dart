/// Task 41: the zoom's geometry, the black-bar detection, what keeps and what resets a zoom, the
/// captions it must not move, and its keys and settings.
///
/// Reading frames off the GPU is the video plugin's, which `flutter test` does not load: here a
/// scan is a function that answers what the test says.
library;


import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/data/zoom/auto_crop.dart';
import 'package:rill/data/zoom/bar_detect.dart';
import 'package:rill/data/zoom/zoom_geometry.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/widgets/shortcut_tooltip.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/libass_layer.dart';
import 'package:rill/ui/player/settings_menu.dart';
import 'package:rill/ui/player/shortcuts.dart';
import 'package:rill/ui/player_shell.dart';
import 'package:rill/ui/queue_controller.dart';
import 'package:rill/ui/settings/sections/zoom_section.dart';
import 'package:rill/ui/zoom/zoom_controller.dart';
import 'package:rill/ui/zoom/zoom_settings.dart';
import 'package:rill/ui/player/view_mode.dart';
import 'package:rill/ui/player/window_chrome.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_engine.dart';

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

/// A playback controller with a video and nothing behind it.
class FakePlayback extends PlaybackController {
  @override
  PlaybackState build() => PlaybackState(item: video('aaa'));
}

// --- Synthetic frames ---

const int w = 160, h = 90;

/// A BGRA frame: lit everywhere inside the bars, [noise] inside them.
Uint8List frame({int top = 0, int bottom = 0, int left = 0, int right = 0, int noise = 0, int level = 180}) {
  final pixels = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inBar = y < top || y >= h - bottom || x < left || x >= w - right;
      final value = inBar ? ((x + y) % 3 == 0 ? noise : 0) : level;
      pixels.fillRange((y * w + x) * 4, (y * w + x) * 4 + 3, value);
    }
  }
  return pixels;
}

/// A short bright run in a row of [pixels]: a line of subtitles.
Uint8List withText(Uint8List pixels, int row) {
  for (var x = 60; x < 100; x++) {
    pixels.fillRange((row * w + x) * 4, (row * w + x) * 4 + 3, 255);
  }
  return pixels;
}

BarMeasurement measure(Uint8List pixels) => measureBars(pixels, width: w, height: h, stride: w * 4, step: 1);

/// A measurement with these bars and nothing sparse in them.
BarMeasurement bars({double left = 0, double top = 0, double right = 0, double bottom = 0, double lit = 0.9, BarInsets? picture}) {
  final insets = BarInsets(left: left, top: top, right: right, bottom: bottom);
  return BarMeasurement(width: w, height: h, bars: insets, picture: picture ?? insets, lit: lit, blank: false);
}

/// Feeds [scan] to [auto] once every [every] seconds, [times] times, from [from].
void feed(AutoCrop auto, BarMeasurement scan, int times, {int from = 0, int every = 3}) {
  for (var i = 0; i < times; i++) {
    auto.add(scan, Duration(seconds: from + i * every));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('geometry', () {
    const wide = Size(2100, 900); // 21:9
    const tall = Size(1600, 900); // 16:9
    const aspect = 16 / 9;

    test('original changes nothing', () {
      expect(zoomFrame(const ZoomView(aspect: aspect), wide), ZoomFrame.identity);
    });

    test('cover fills a wide player and a narrow one', () {
      final onWide = zoomFrame(const ZoomView(mode: ZoomMode.cover, aspect: aspect), wide);
      expect(onWide.scale, closeTo(2100 / 1600, 1e-9));
      expect(onWide.widthFactor, 1);
      expect(onWide.heightFactor, 1);
      final onTall = zoomFrame(const ZoomView(mode: ZoomMode.cover, aspect: aspect), const Size(900, 900));
      expect(onTall.scale, closeTo(900 / 506.25, 1e-9));
    });

    test('auto crops the bars and fits what is left', () {
      // 2.39:1 letterboxed in 16:9: the picture fills a 21:9 player once the bars go.
      const crop = Crop(vertical: 0.128);
      final frame = zoomFrame(const ZoomView(mode: ZoomMode.auto, crop: crop, aspect: aspect), wide);
      expect(frame.scale, closeTo(2100 / 1600, 1e-9), reason: 'the width fills before the height does');
      expect(frame.widthFactor, closeTo(1, 1e-9));
      expect(frame.heightFactor, closeTo((1 - 0.256) * 2100 / 1600, 1e-9));
      // The same video in a 16:9 player: nothing to gain, and the bars stay cut away.
      final narrow = zoomFrame(const ZoomView(mode: ZoomMode.auto, crop: crop, aspect: aspect), tall);
      expect(narrow.scale, closeTo(1, 1e-9));
      expect(narrow.heightFactor, closeTo(1 - 0.256, 1e-9));
    });

    test('a ratio crops the frame, then fits it', () {
      final onTall = zoomFrame(const ZoomView(mode: ZoomMode.wide32, aspect: aspect), tall);
      expect(onTall.scale, closeTo(1, 1e-9), reason: 'the width already fills');
      expect(onTall.heightFactor, closeTo((1600 / (32 / 9)) / 900, 1e-9));
      final onWide = zoomFrame(const ZoomView(mode: ZoomMode.wide21, aspect: aspect), wide);
      expect(onWide.scale, closeTo(2100 / 1600, 1e-9));
      expect(onWide.heightFactor, closeTo(1, 1e-9));
      // A ratio narrower than the video cuts the sides.
      final square = zoomFrame(const ZoomView(mode: ZoomMode.ratioOf(1), aspect: aspect), tall);
      expect(square.widthFactor, closeTo(900 / 1600, 1e-9));
    });

    test('each zoom step adds ten percent on top of the mode', () {
      expect(zoomFrame(const ZoomView(steps: 3, aspect: aspect), tall).scale, closeTo(1.3, 1e-9));
      expect(zoomFrame(const ZoomView(mode: ZoomMode.cover, steps: 1, aspect: aspect), wide).scale, closeTo(2100 / 1600 * 1.1, 1e-9));
      // Zoomed in on a letterboxed player, the clip grows with the picture and stops at the box.
      final pillar = zoomFrame(const ZoomView(steps: 1, aspect: aspect), wide);
      expect(pillar.widthFactor, closeTo(1600 * 1.1 / 2100, 1e-9));
      expect(pillar.heightFactor, 1);
    });

    test('an unknown shape zooms nothing', () {
      expect(zoomFrame(const ZoomView(mode: ZoomMode.cover, steps: 4), wide), ZoomFrame.identity);
    });
  });

  group('measuring a frame', () {
    test('clean bars are found on all four sides', () {
      final m = measure(frame(top: 9, bottom: 9, left: 16, right: 16));
      expect(m.bars.top, closeTo(0.1, 0.001));
      expect(m.bars.bottom, closeTo(0.1, 0.001));
      expect(m.bars.left, closeTo(0.1, 0.001));
      expect(m.bars.right, closeTo(0.1, 0.001));
    });

    test('noise below the threshold is still a bar', () {
      expect(measure(frame(top: 9, bottom: 9, noise: 20)).bars.top, closeTo(0.1, 0.001));
      expect(measure(frame(top: 9, bottom: 9, noise: 40)).bars.top, 0, reason: 'brighter than black is content');
    });

    test('a bar holding subtitles is not a bar', () {
      final m = measure(withText(frame(top: 9, bottom: 9), 85));
      expect(m.bars.bottom, closeTo((h - 86) / h, 0.001), reason: 'it ends at the text');
      expect(m.picture.bottom, closeTo(0.1, 0.001), reason: 'and the picture itself ends where it did');
    });

    test('an all-black frame says so', () {
      expect(measure(frame(level: 0)).blank || measure(frame(level: 0)).lit < AutoCrop.minLit, isTrue);
    });
  });

  group('deciding the crop', () {
    final letterbox = bars(top: 0.128, bottom: 0.128);

    test('zooming in waits for agreeing scans', () {
      final auto = AutoCrop(hold: Duration.zero);
      auto.add(letterbox, Duration.zero);
      expect(auto.crop, Crop.none, reason: 'one scan is not agreement');
      auto.add(letterbox, const Duration(seconds: 1));
      expect(auto.crop, Crop.none);
      auto.add(letterbox, const Duration(seconds: 2));
      expect(auto.crop.vertical, closeTo(0.128, 1e-9));
    });

    test('and for them to span the hold: a two-second white box changes nothing', () {
      final auto = AutoCrop();
      final box = bars(left: 0.2, top: 0.2, right: 0.2, bottom: 0.2, lit: 0.5);
      for (var t = 0; t <= 20; t++) {
        auto.add(box, Duration(milliseconds: t * 100));
      }
      expect(auto.crop, Crop.none);
    });

    test('zooming out happens on the first scan that finds content', () {
      final auto = AutoCrop();
      feed(auto, letterbox, 4);
      expect(auto.crop.vertical, closeTo(0.128, 1e-9));
      auto.add(bars(), const Duration(seconds: 20));
      expect(auto.crop, Crop.none);
    });

    test('a mostly black frame changes nothing', () {
      final auto = AutoCrop(hold: Duration.zero);
      feed(auto, letterbox, 3);
      final dark = bars(left: 0.3, top: 0.2, right: 0.3, bottom: 0.2, lit: 0.1);
      feed(auto, dark, 10, from: 100);
      expect(auto.crop, Crop(vertical: auto.crop.vertical));
      expect(auto.crop.vertical, closeTo(0.128, 1e-9), reason: 'neither zoomed in nor out');
      final fresh = AutoCrop(hold: Duration.zero);
      feed(fresh, measure(frame(level: 0)), 10);
      feed(fresh, dark, 10, from: 100);
      expect(fresh.crop, Crop.none);
    });

    test('a dark frame still zooms out: a subtitle in a night scene is shown', () {
      final auto = AutoCrop();
      feed(auto, bars(top: 0.122, bottom: 0.122), 4);
      expect(auto.crop.vertical, closeTo(0.122, 1e-9));
      final text = bars(top: 0.122, bottom: 0.03, lit: 0.1, picture: const BarInsets(left: 0, top: 0.4, right: 0, bottom: 0.4));
      auto.add(text, const Duration(seconds: 20));
      expect(auto.crop.vertical, closeTo(0.03, 1e-9));
      feed(auto, bars(top: 0.122, bottom: 0.122), 5, from: 30, every: 5);
      expect(auto.crop.vertical, closeTo(0.03, 1e-9), reason: 'and held like any other');
    });

    test('asked for, one lit frame is enough; a dark one is not', () {
      final auto = AutoCrop();
      auto.add(bars(top: 0.12, bottom: 0.12, lit: 0.1), Duration.zero, now: true);
      expect(auto.crop, Crop.none);
      auto.add(bars(top: 0.12, bottom: 0.12), Duration.zero, now: true);
      expect(auto.crop.vertical, closeTo(0.12, 1e-9));
    });

    test('the crop is centred: one dark side is not a bar', () {
      final auto = AutoCrop(hold: Duration.zero);
      // Values measured on real frames.
      feed(auto, bars(right: 0.118), 5);
      feed(auto, bars(left: 0.06), 5, from: 50);
      feed(auto, bars(left: 0.4), 5, from: 100);
      expect(auto.crop, Crop.none);
      feed(auto, bars(top: 0.122, bottom: 0.03), 5, from: 200);
      expect(auto.crop.vertical, closeTo(0.03, 1e-9));
    });

    test('a side the scan ran out on is no decision, and the limits hold', () {
      final auto = AutoCrop(hold: Duration.zero);
      feed(auto, bars(top: kMaxBarFraction, bottom: 0.3), 5);
      expect(auto.crop, Crop.none);
      feed(auto, bars(left: 0.39, top: 0.3, right: 0.39, bottom: 0.3), 5, from: 50);
      expect(auto.crop.vertical, AutoCrop.maxVertical);
      expect(auto.crop.horizontal, AutoCrop.maxHorizontal);
    });

    test('subtitles in a bar keep it for two minutes after they were last seen', () {
      final auto = AutoCrop();
      final text = bars(top: 0.122, bottom: 0.03, picture: const BarInsets(left: 0, top: 0.122, right: 0, bottom: 0.122));
      final clean = bars(top: 0.122, bottom: 0.122);
      feed(auto, clean, 4);
      expect(auto.crop.vertical, closeTo(0.122, 1e-9));
      auto.add(text, const Duration(seconds: 20));
      expect(auto.crop.vertical, closeTo(0.03, 1e-9), reason: 'shown at once');
      feed(auto, clean, 10, from: 30, every: 5);
      expect(auto.crop.vertical, closeTo(0.03, 1e-9), reason: 'and kept between lines');
      feed(auto, clean, 5, from: 141);
      expect(auto.crop.vertical, closeTo(0.122, 1e-9));
    });

    test('scan-to-scan jitter of a few pixels still agrees', () {
      final auto = AutoCrop(hold: Duration.zero);
      for (final (t, v) in [(0, 0.044), (1, 0.042), (2, 0.048)]) {
        auto.add(bars(top: 0.133, bottom: v), Duration(seconds: t));
      }
      expect(auto.crop.vertical, closeTo(0.042, 1e-9), reason: 'the least of them');
    });
  });

  group('the zoom of a video', () {
    late FakeEngine engine;
    late ProviderContainer container;
    late BarMeasurement? answer;
    late List<int> scanned;

    ZoomState zoom() => container.read(zoomProvider);
    ZoomController zoomer() => container.read(zoomProvider.notifier);
    Future<void> settle([int ms = 200]) => Future<void>.delayed(Duration(milliseconds: ms));

    Future<void> open(String id) async {
      container.read(queueProvider.notifier).play(video(id));
      await settle();
    }

    setUp(() async {
      await RpcClient.instance.killForTestAndWait();
      RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
      await RpcClient.instance.start();
      engine = FakeEngine()..inPlaceSwitch = true;
      answer = bars(top: 0.128, bottom: 0.128);
      scanned = [];
      container = ProviderContainer(overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        windowChromeProvider.overrideWithValue(NoWindowChrome()),
        zoomSettingsProvider.overrideWith(() => ZoomSettingsController(initial: ZoomSettings(autoDetect: true, scanSeconds: 0.01))),
        zoomOnScreenProvider.overrideWithValue(() => true),
        zoomAutoCropProvider.overrideWithValue(() => AutoCrop(hold: Duration.zero)),
        zoomScanProvider.overrideWithValue((handle, threshold) async {
          scanned.add(handle);
          return answer;
        }),
      ]);
      container.listen(zoomProvider, (_, _) {});
      container.read(playerViewProvider.notifier).setFullscreen(true);
    });

    tearDown(() async {
      container.dispose();
      await RpcClient.instance.killForTestAndWait();
    });

    test('auto detects and crops, and reaches the surface', () async {
      await open('aaa');
      await settle(1500);
      expect(zoom().mode, ZoomMode.auto);
      expect(zoom().crop.vertical, closeTo(0.128, 1e-9));
      expect(engine.zoom.value.crop.vertical, closeTo(0.128, 1e-9));
      expect(engine.zoom.value.aspect, closeTo(16 / 9, 0.01));
    });

    test('a crop is drawn and picked in fullscreen only, zoom anywhere', () async {
      final view = container.read(playerViewProvider.notifier)..setFullscreen(false);
      await open('aaa');
      await settle(1500);
      expect(zoom().crop.vertical, closeTo(0.128, 1e-9), reason: 'scanning goes on');
      expect(engine.zoom.value.mode, ZoomMode.original);
      zoomer()
        ..setMode(ZoomMode.cover)
        ..zoomBy(2);
      expect(zoom().mode, ZoomMode.auto);
      expect(engine.zoom.value.steps, 2);
      expect(engine.zoom.value.mode, ZoomMode.original);

      view.setFullscreen(true);
      await settle();
      expect(engine.zoom.value.crop.vertical, closeTo(0.128, 1e-9));
      expect(engine.zoom.value.steps, 2);
      view.setFullscreen(false);
      await settle();
      expect(engine.zoom.value.mode, ZoomMode.original);
      expect(engine.zoom.value.steps, 2);
    });

    test('theatre draws crops too, on the watch page only', () async {
      final view = container.read(playerViewProvider.notifier)..setFullscreen(false);
      final route = container.read(currentRouteProvider.notifier);
      await open('aaa');
      route.set(watchRouteName);
      view.toggleTheatre();
      await settle();
      zoomer().setMode(ZoomMode.cover);
      await settle();
      expect(engine.zoom.value.mode, ZoomMode.cover);
      route.set('/');
      await settle();
      expect(engine.zoom.value.mode, ZoomMode.original, reason: 'the miniplayer, theatre still set');
    });

    test('picking auto by hand crops from the frame on screen, paused too', () async {
      // An interval and a hold no ordinary scan could get through here.
      await container.read(zoomSettingsProvider.notifier).set(ZoomSettings(autoDetect: false, scanSeconds: 60));
      await open('aaa');
      zoomer().setMode(ZoomMode.cover);
      await engine.pause();
      await settle();
      scanned.clear();
      zoomer().setMode(ZoomMode.auto);
      await settle();
      expect(scanned, hasLength(1));
      expect(engine.zoom.value.crop.vertical, closeTo(0.128, 1e-9));
    });

    test('a new video starts at the default, a return to one seen before too', () async {
      await open('aaa');
      zoomer()
        ..setMode(ZoomMode.cover)
        ..zoomBy(2);
      expect(zoom().percent, 120);
      await open('bbb');
      expect(zoom().mode, ZoomMode.auto);
      expect(zoom().steps, 0);
      zoomer().setMode(ZoomMode.wide32);
      await open('aaa');
      expect(zoom().mode, ZoomMode.auto, reason: 'nothing is remembered per video');
      expect(zoom().steps, 0);
    });

    test('a trailer is a video of its own', () async {
      await open('premiere2'); // the fake sidecar's, with a trailer
      await settle(400);
      expect(container.read(playbackProvider).trailer!.stage, TrailerStage.onScreen);
      zoomer()
        ..setMode(ZoomMode.cover)
        ..zoomBy(2);
      expect(zoom().steps, 2);
      // MUTATION: go by the item alone, and the stream starts in the trailer's crop.
      engine.completeAtEnd();
      await settle();
      expect((zoom().mode, zoom().steps), (ZoomMode.auto, 0));
    });

    test('a quality switch, a retry, audio-only and a swapped player keep it', () async {
      await open('aaa');
      zoomer()
        ..setMode(ZoomMode.cover)
        ..zoomBy(1);
      final kept = zoom();
      expect(kept.steps, 1);
      final playback = container.read(playbackProvider.notifier);

      await playback.switchQuality(container.read(playbackProvider).source!.variants[3]);
      expect(zoom(), kept);
      await playback.retry();
      await settle();
      expect(zoom(), kept);
      await container.read(audioModeProvider.notifier).setMode(true);
      await settle();
      await container.read(audioModeProvider.notifier).setMode(false);
      await settle();
      expect(zoom(), kept);
      engine.frameHandle = 2;
      await settle();
      expect(zoom(), kept);
      expect(engine.zoom.value.mode, ZoomMode.cover);
    });

    test('a swapped player keeps the crop, and is the one scanned', () async {
      await open('aaa');
      await settle(1500);
      final crop = zoom().crop;
      engine.frameHandle = 2;
      scanned.clear();
      await settle(300);
      expect(zoom().crop, crop);
      expect(scanned, everyElement(2));
      expect(scanned, isNotEmpty);
    });

    test('scanning stops while paused, and outside auto', () async {
      await open('aaa');
      await engine.pause();
      await settle(100);
      scanned.clear();
      await settle(300);
      expect(scanned, isEmpty);
      await engine.play();
      await settle(800);
      expect(scanned, isNotEmpty);
      zoomer().setMode(ZoomMode.original);
      await settle(100);
      scanned.clear();
      await settle(300);
      expect(scanned, isEmpty);
    });

    test('the new default reaches a video still on the old one, a mode picked by hand stays', () async {
      await open('aaa');
      await settle(100);
      expect(zoom().mode, ZoomMode.auto);
      var settings = container.read(zoomSettingsProvider);
      await container.read(zoomSettingsProvider.notifier).set(settings.copyWith(autoDetect: false));
      await settle(100);
      expect(zoom().mode, ZoomMode.original, reason: 'untouched: follows the default');

      zoomer().setMode(ZoomMode.cover);
      settings = container.read(zoomSettingsProvider);
      await container.read(zoomSettingsProvider.notifier).set(settings.copyWith(autoDetect: true));
      await settle(100);
      expect(zoom().mode, ZoomMode.cover, reason: 'picked by hand: kept');
    });

    test('the master switch off stops the scanning and resets the picture', () async {
      await open('aaa');
      await settle(1500);
      zoomer().zoomBy(2);
      final settings = container.read(zoomSettingsProvider);
      await container.read(zoomSettingsProvider.notifier).set(settings.copyWith(enabled: false));
      await settle(100);
      scanned.clear();
      await settle(300);
      expect(scanned, isEmpty);
      expect(zoom(), const ZoomState());
      expect(engine.zoom.value, ZoomView.none);
      zoomer().setMode(ZoomMode.cover);
      expect(zoom(), const ZoomState(), reason: 'off means off');
    });
  });

  group('captions', () {
    testWidgets('the caption layer is where it was, zoomed or not', (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final engine = FakeEngine();
      final container = ProviderContainer(overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(FakePlayback.new),
        zoomScanProvider.overrideWithValue((handle, threshold) async => null),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          // The shell as the app mounts it. Off the watch page its miniplayer shows the surface,
          // and the caption layer follows that.
          builder: (context, child) => PlayerShell(child: child!),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final picture = find.byKey(FakeEngine.pictureKey);
      final captions = find.byType(LibassLayer);
      expect(captions, findsOneWidget);
      final captionsBefore = tester.getRect(captions);
      final pictureBefore = tester.getRect(picture);

      engine.zoom.value = const ZoomView(mode: ZoomMode.cover, steps: 3, aspect: 4 / 3);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(tester.getRect(picture).width, greaterThan(pictureBefore.width), reason: 'the picture did zoom');
      expect(tester.getRect(captions), captionsBefore);
      container.dispose();
    });
  });

  group('keys', () {
    late ProviderContainer container;

    Future<void> pump(WidgetTester tester, {ZoomSettings? settings, Widget? child}) async {
      container = ProviderContainer(overrides: [
        playbackEngineProvider.overrideWithValue(FakeEngine()),
        playbackProvider.overrideWith(FakePlayback.new),
        windowChromeProvider.overrideWithValue(NoWindowChrome()),
        zoomScanProvider.overrideWithValue((handle, threshold) async => null),
        zoomSettingsProvider.overrideWith(() => ZoomSettingsController(initial: settings)),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: PlayerShortcuts(child: child ?? const SizedBox()))),
      ));
      container.listen(zoomProvider, (_, _) {});
      container.read(playerViewProvider.notifier).setFullscreen(true);
      await tester.pump();
    }

    Future<void> shiftZ(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }

    ZoomState zoom() => container.read(zoomProvider);

    testWidgets('each default key does its mode', (tester) async {
      await pump(tester);
      for (final (key, mode) in [
        (LogicalKeyboardKey.keyA, ZoomMode.auto),
        (LogicalKeyboardKey.keyX, ZoomMode.cover),
        (LogicalKeyboardKey.keyS, ZoomMode.wide32),
        (LogicalKeyboardKey.keyW, ZoomMode.wide21),
        (LogicalKeyboardKey.keyR, ZoomMode.original),
      ]) {
        await tester.sendKeyEvent(key);
        expect(zoom().mode, mode, reason: key.keyLabel);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      expect(zoom().percent, 120);
      await shiftZ(tester);
      expect(zoom().percent, 110);
      container.dispose();
    });

    testWidgets('outside fullscreen the crop keys do nothing, the zoom keys work', (tester) async {
      await pump(tester);
      container.read(playerViewProvider.notifier).setFullscreen(false);
      for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyS, LogicalKeyboardKey.keyW]) {
        await tester.sendKeyEvent(key);
        expect(zoom().mode, ZoomMode.original, reason: '${key.keyLabel} is not kept for later either');
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      expect(zoom().mode, ZoomMode.original);
      expect(zoom().steps, 1);
      container.read(playerViewProvider.notifier).setFullscreen(true);
      await tester.pump();
      expect(zoom().mode, ZoomMode.original, reason: 'nothing was waiting for the mode to change');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      expect(zoom().steps, 0);
    });

    testWidgets('a custom ratio has its own key', (tester) async {
      await pump(
        tester,
        settings: ZoomSettings(ratios: [CustomRatio(id: 'custom1', name: 'Scope', width: 2.39, height: 1, key: ZoomKey.of(LogicalKeyboardKey.keyG))]),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      expect(zoom().mode, const ZoomMode.ratioOf(2.39));
      container.dispose();
    });

    testWidgets('nothing fires with Ctrl or Alt held, in a text field, or with the keys off', (tester) async {
      await pump(tester, child: const TextField());
      for (final modifier in [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.metaLeft]) {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyUpEvent(modifier);
      }
      expect(zoom().mode, ZoomMode.original);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      expect(zoom(), const ZoomState());
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await container.read(zoomSettingsProvider.notifier).set(ZoomSettings(keysEnabled: false));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
      expect(zoom().mode, ZoomMode.original);
      container.dispose();
    });

    test('a key the player or another binding uses is refused, by name', () {
      final settings = ZoomSettings();
      for (final key in [
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyK,
        LogicalKeyboardKey.keyJ,
        LogicalKeyboardKey.keyL,
        LogicalKeyboardKey.keyM,
        LogicalKeyboardKey.keyF,
        LogicalKeyboardKey.keyT,
        LogicalKeyboardKey.keyI,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.comma,
        LogicalKeyboardKey.period,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.tab,
      ]) {
        expect(zoomKeyRefusal(settings, ZoomKey.of(key), action: ZoomAction.auto), isNotNull, reason: key.debugName);
      }
      for (final key in [LogicalKeyboardKey.keyN, LogicalKeyboardKey.keyP]) {
        expect(zoomKeyRefusal(settings, ZoomKey.of(key, shift: true), action: ZoomAction.auto), isNotNull);
      }
      expect(zoomKeyRefusal(settings, ZoomKey.of(LogicalKeyboardKey.keyC), action: ZoomAction.auto), 'C is already used by captions.');
      expect(
        zoomKeyRefusal(settings, ZoomKey.of(LogicalKeyboardKey.keyX), action: ZoomAction.auto),
        'X is already used by the zoom mode Cover.',
      );
      expect(zoomKeyRefusal(settings, ZoomKey.of(LogicalKeyboardKey.keyA), action: ZoomAction.auto), isNull, reason: 'its own');
      expect(zoomKeyRefusal(settings, ZoomKey.of(LogicalKeyboardKey.keyG), action: ZoomAction.auto), isNull);
    });
  });

  group('settings', () {
    test('survive a round trip, and rubbish reads as the defaults', () {
      final settings = ZoomSettings(
        autoDetect: true,
        scanSeconds: 5,
        blackThreshold: 32,
        keys: {...defaultZoomKeys, ZoomAction.cover: null},
        ratios: [const CustomRatio(id: 'custom1', name: 'Scope', width: 2.39, height: 1)],
      );
      final read = ZoomSettings.decode(settings.encode());
      expect(read.encode(), settings.encode());
      expect(read.keys[ZoomAction.cover], isNull, reason: 'a removed binding stays removed');
      expect(ZoomSettings.decode('{nonsense').encode(), ZoomSettings().encode());
    });

    test('ratios are read as typed', () {
      expect(parseRatio('2.39:1'), (width: 2.39, height: 1.0));
      expect(parseRatio('18/9'), (width: 18.0, height: 9.0));
      expect(parseRatio('2,35'), (width: 2.35, height: 1.0));
      expect(parseRatio('wide'), isNull);
      expect(parseRatio('0:1'), isNull);
    });

    testWidgets('the menu lists crops in fullscreen only, and goes with the feature', (tester) async {
      final container = ProviderContainer(overrides: [
        playbackEngineProvider.overrideWithValue(FakeEngine()),
        playbackProvider.overrideWith(FakePlayback.new),
        windowChromeProvider.overrideWithValue(NoWindowChrome()),
        zoomScanProvider.overrideWithValue((handle, threshold) async => null),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: PlayerSettingsMenu(onPicked: (_) {}))),
      ));
      await tester.pump();
      expect(find.text('Crop and Zoom'), findsOneWidget);
      await tester.tap(find.byKey(playerZoomRowKey));
      await tester.pumpAndSettle();
      expect(find.byKey(playerZoomMenuKey), findsOneWidget);
      expect(find.text('Crop works in fullscreen and theatre mode.'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Crop works in fullscreen and theatre mode.')).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('player-zoom-original'))).dy),
        reason: 'the message comes first',
      );
      await tester.tap(find.byKey(const ValueKey('player-zoom-cover')));
      await tester.pump();
      expect(container.read(zoomProvider).mode, ZoomMode.original, reason: 'listed, but not pickable here');

      IconData iconOf(Key key) => (tester.widget<IconButton>(find.byKey(key)).icon as Icon).icon!;
      String labelOf(Key key) => (tester.widget<IconButton>(find.byKey(key)).icon as Icon).semanticLabel!;
      expect(iconOf(playerZoomOutKey), Icons.remove);
      expect(labelOf(playerZoomOutKey), 'Zoom out 10 percent, unavailable');
      expect(labelOf(playerZoomInKey), 'Zoom in 10 percent');
      ShortcutTooltip tipOf(Key key) => tester.widget<ShortcutTooltip>(find.ancestor(of: find.byKey(key), matching: find.byType(ShortcutTooltip)));
      expect((tipOf(playerZoomInKey).label, tipOf(playerZoomInKey).keyText), ('Zoom in', 'Z'));
      expect((tipOf(playerZoomOutKey).label, tipOf(playerZoomOutKey).keyText), ('Zoom out', 'Shift+Z'));
      for (var i = 0; i < kMaxZoomSteps + 2; i++) {
        await tester.tap(find.byKey(playerZoomInKey));
        await tester.pump();
      }
      expect(container.read(zoomProvider).percent, 300);
      expect(labelOf(playerZoomInKey), 'Zoom in 10 percent, unavailable');
      expect(labelOf(playerZoomOutKey), 'Zoom out 10 percent');
      await tester.tap(find.byKey(playerZoomResetKey));
      await tester.pump();
      expect(labelOf(playerZoomOutKey), 'Zoom out 10 percent, unavailable');
      container.read(playerViewProvider.notifier).setFullscreen(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-zoom-cover')));
      await tester.pump();
      expect(container.read(zoomProvider).mode, ZoomMode.cover);

      await container.read(zoomSettingsProvider.notifier).set(ZoomSettings(enabled: false));
      container.read(playerMenuProvider.notifier).open();
      await tester.pumpAndSettle();
      expect(find.byKey(playerZoomRowKey), findsNothing);
      container.dispose();
    });

    testWidgets('rebinding in the section refuses a taken key and says why', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(child: MaterialApp(home: Scaffold(body: zoomSectionBody()))));
      final auto = find.byKey(zoomKeyButtonKey('auto'));
      await tester.tap(auto);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      expect(find.text('C is already used by captions.'), findsOneWidget);
      expect(find.descendant(of: auto, matching: find.text('A')), findsOneWidget);

      await tester.tap(auto);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.pump();
      expect(find.descendant(of: auto, matching: find.text('G')), findsOneWidget);
      expect(find.byKey(zoomKeyMessageKey), findsNothing);

      await tester.enterText(find.byKey(zoomRatioNameKey), 'Scope');
      await tester.enterText(find.byKey(zoomRatioValueKey), '2.39:1');
      await tester.tap(find.byKey(zoomRatioAddKey));
      await tester.pump();
      expect(find.text('Scope (2.39:1)'), findsOneWidget);
    });
  });
}
