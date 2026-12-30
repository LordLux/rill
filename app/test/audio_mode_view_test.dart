import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:rill/domain/cover_crop.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/video_detail.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/hide_queue_controller.dart';
import 'package:rill/ui/now_playing_art.dart';
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/audio_mode_view.dart';
import 'package:rill/ui/video_info.dart';

import 'fake_engine.dart';

VideoItem video(String id, {String title = 'Video Title', bool isMusic = false}) => VideoItem(
      kind: 'video',
      id: id,
      title: title,
      channelName: 'Video Channel',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hq.jpg',
      isLive: false,
      isMusic: isMusic,
      canWatchLater: true,
      canAddToQueue: true,
    );

VideoDetail detailWithMusic(String id, {String title = 'Video Title'}) => VideoDetail(
      id: id,
      title: title,
      channelName: 'Video Channel',
      isLive: false,
      myRating: VideoRating.none,
      isSubscribed: false,
      music: [
        const MusicTrack(
          title: 'Music Title',
          artist: 'Music Artist',
          album: 'Music Album',
          coverUrl: 'https://example.com/cover.jpg',
        ),
      ],
    );

VideoDetail detailWithoutMusic(String id) => VideoDetail(
      id: id,
      title: 'Video Title',
      channelName: 'Video Channel',
      isLive: false,
      myRating: VideoRating.none,
      isSubscribed: false,
      music: [],
    );

class FakePlaybackController extends PlaybackController {
  FakePlaybackController(this._item, {this.errorCode});
  final VideoItem _item;
  final String? errorCode;

  @override
  PlaybackState build() => PlaybackState(item: _item, errorCode: errorCode);
}

void main() {
  late FakeEngine engine;

  setUp(() {
    engine = FakeEngine();
  });

  Widget wrap(ProviderContainer container, Widget child, {double width = 800, double height = 600}) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: height,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('renders with music metadata', (tester) async {
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        // A music video, so the credit is believed with no word in common —
        // this used to pass only because "Video Title" and "Music Title" share
        // the word "title".
        playbackProvider.overrideWith(() => FakePlaybackController(video('123', isMusic: true))),
        videoInfoProvider.overrideWith((ref, arg) async => detailWithMusic(arg)),
      ],
    );
    addTearDown(container.dispose);

    container.read(audioModeProvider.notifier).setMode(true);
    await tester.pumpAndSettle();

    await tester.pumpWidget(wrap(container, const AudioModeView()));
    await tester.pumpAndSettle();

    expect(find.text('Music Title'), findsOneWidget);
    expect(find.text('Music Artist • Music Album'), findsOneWidget);
  });

  testWidgets('renders with empty music falling back to title/channel', (tester) async {
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(() => FakePlaybackController(video('123'))),
        videoInfoProvider.overrideWith((ref, arg) async => detailWithoutMusic(arg)),
      ],
    );
    addTearDown(container.dispose);

    container.read(audioModeProvider.notifier).setMode(true);
    await tester.pumpAndSettle();

    await tester.pumpWidget(wrap(container, const AudioModeView()));
    await tester.pumpAndSettle();

    expect(find.text('Video Title'), findsOneWidget);
    expect(find.text('Video Channel'), findsOneWidget);
  });

  testWidgets('a credit on a video that is not about it is not shown as the song', (tester) async {
    // Background music under a walkthrough — and, before the structural filter in
    // the sidecar, a game's own card.
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(() => FakePlaybackController(video('123', title: 'Co-op walkthrough'))),
        videoInfoProvider.overrideWith((ref, arg) async => detailWithMusic(arg, title: 'Co-op walkthrough')),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(wrap(container, const AudioModeView()));
    await tester.pumpAndSettle();

    expect(find.text('Co-op walkthrough'), findsOneWidget);
    expect(find.text('Music Title'), findsNothing);
  });

  testWidgets('follows the chapters as the position moves', (tester) async {
    final chapters = [
      const Chapter(title: 'Artist One – Song One', startSeconds: 0),
      const Chapter(title: 'Artist Two – Song Two', startSeconds: 200),
      const Chapter(title: 'Artist Three – Song Three', startSeconds: 400),
    ];
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(() => FakePlaybackController(video('123', title: 'The Mix', isMusic: true))),
        videoInfoProvider.overrideWith(
          (ref, arg) async => detailWithoutMusic(arg).copyWith(chapters: chapters),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(wrap(container, const AudioModeView()));
    await tester.pumpAndSettle();
    expect(find.text('Song One'), findsOneWidget);
    expect(find.text('Artist One'), findsOneWidget);

    engine.emitPosition(const Duration(seconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('Song Two'), findsOneWidget);
    expect(find.text('Song One'), findsNothing);

    // A seek back lands in the earlier chapter, not in a stale one.
    engine.emitPosition(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('Song One'), findsOneWidget);
  });

  test('a video that has not started is in none of them, wherever its trailer is', () async {
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(() => FakePlaybackController(video('123', isMusic: true), errorCode: 'VIDEO_UPCOMING')),
        videoInfoProvider.overrideWith(
          (ref, arg) async => detailWithoutMusic(arg).copyWith(chapters: const [
            Chapter(title: 'Artist One – Song One', startSeconds: 0),
            Chapter(title: 'Artist Two – Song Two', startSeconds: 20),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);

    engine.emitPosition(const Duration(seconds: 25));
    container.listen(nowPlayingTrackProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(nowPlayingTrackProvider)!.title, 'Video Title');
  });

  testWidgets('does not overflow at a narrow width', (tester) async {
    final container = ProviderContainer(
      overrides: [
        playbackEngineProvider.overrideWithValue(engine),
        playbackProvider.overrideWith(() => FakePlaybackController(video('123'))),
        videoInfoProvider.overrideWith((ref, arg) async => detailWithoutMusic(arg)),
      ],
    );
    addTearDown(container.dispose);

    container.read(audioModeProvider.notifier).setMode(true);
    await tester.pumpAndSettle();

    await tester.pumpWidget(wrap(container, const AudioModeView(showQueue: true), width: 200, height: 600));

    expect(tester.takeException(), isNull, reason: 'Layout must not throw RenderFlex overflow');
  });

  group('pillarboxed square cover crop', () {
    const pillarboxed16x9 = ThumbnailBarAnalysis(
      width: 1280,
      height: 720,
      alreadySquare: false,
      activeHeightFraction: 1.0,
      expectedSideFraction: 280 / 1280,
      detectedAspectRatio: 1.0,
      barsUniformAndMatching: true,
      barIsNearBlack: false,
      centerContentFraction: 0.85,
      inwardLeftFraction: 280 / 1280,
      inwardRightFraction: 280 / 1280,
      leftSeamCoverage: 0.95,
      rightSeamCoverage: 0.95,
    );

    const matchingBorderArtTrack = ThumbnailBarAnalysis(
      width: 1280,
      height: 720,
      alreadySquare: false,
      activeHeightFraction: 1.0,
      expectedSideFraction: 280 / 1280,
      detectedAspectRatio: 660 / 720,
      barsUniformAndMatching: true,
      barIsNearBlack: false,
      centerContentFraction: 0.65,
      inwardLeftFraction: 310 / 1280,
      inwardRightFraction: 310 / 1280,
      leftSeamCoverage: 0.0,
      rightSeamCoverage: 0.0,
    );

    const fullBleed16x9 = ThumbnailBarAnalysis(
      width: 1280,
      height: 720,
      alreadySquare: false,
      activeHeightFraction: 1.0,
      expectedSideFraction: 280 / 1280,
      detectedAspectRatio: 0.0,
      barsUniformAndMatching: false,
      barIsNearBlack: false,
      centerContentFraction: 0.0,
      inwardLeftFraction: 0.0,
      inwardRightFraction: 0.0,
      leftSeamCoverage: 0.0,
      rightSeamCoverage: 0.0,
    );

    Size artFrameSize(WidgetTester tester) => tester.getSize(find.byType(AnimatedSwitcher));

    testWidgets('hides art until analysis finishes and paints cropped 1:1 on the very first frame', (tester) async {
      final analysisCompleter = Completer<ThumbnailBarAnalysis>();
      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('ost1'))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithoutMusic(arg)),
          thumbnailBarAnalyzerProvider.overrideWithValue((_, {onCancel}) => analysisCompleter.future),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pump();

      // Never show an uncropped 16:9 frame while analysis is still in flight.
      expect(find.byType(Image), findsNothing);
      expect(find.byType(AnimatedSwitcher), findsNothing);

      // Once analysis completes, the very first painted frame (before any
      // 400 ms aspect animation could run) must already be 1:1.
      analysisCompleter.complete(pillarboxed16x9);
      await tester.pump();
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      final firstFrameSize = artFrameSize(tester);
      expect(
        firstFrameSize.width,
        closeTo(firstFrameSize.height, 0.5),
        reason: 'Cropped cover must appear at 1:1 immediately with no 16:9 -> 1:1 animation',
      );
    });

    testWidgets('keeps a normal 16:9 thumbnail framed at 16:9 without waiting for video detail', (tester) async {
      final pendingDetail = Completer<VideoDetail>();
      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('vid1'))),
          videoInfoProvider.overrideWith((ref, arg) => pendingDetail.future),
          thumbnailBarAnalyzerProvider.overrideWithValue((_, {onCancel}) async => fullBleed16x9),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pumpAndSettle();

      final size = artFrameSize(tester);
      expect(size.width / size.height, closeTo(16 / 9, 0.02));
    });

    testWidgets('holds a candidate matching-border Art Track until detail arrives and never flashes 16:9', (tester) async {
      var calls = 0;
      final detailCompleter = Completer<VideoDetail>();
      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('art1'))),
          videoInfoProvider.overrideWith((ref, arg) => detailCompleter.future),
          thumbnailBarAnalyzerProvider.overrideWithValue((_, {onCancel}) async {
            calls++;
            return matchingBorderArtTrack;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pumpAndSettle();

      // Candidate pillarboxes exist, and detail is still loading: hold off
      // rather than flashing an uncropped 16:9 frame.
      expect(calls, 1);
      expect(find.byType(Image), findsNothing);

      // Once video detail arrives carrying Art Track boilerplate, the cached
      // pixel analysis paints 1:1 on the very first frame without re-analyzing.
      detailCompleter.complete(
        detailWithoutMusic('art1').copyWith(
          description: 'Provided to YouTube by Materia Collective\n\nMy Castle Town · Toby Fox\n\nAuto-generated by YouTube.',
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(calls, 1, reason: 'Cached pixel analysis must not re-decode the image');
      final firstFrame = artFrameSize(tester);
      expect(firstFrame.width, closeTo(firstFrame.height, 0.5));
    });

    testWidgets('skips pixel analysis for square song-credit covers', (tester) async {
      final analyzedUrls = <String>[];
      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('song1', isMusic: true))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithMusic(arg)),
          thumbnailBarAnalyzerProvider.overrideWithValue((url, {onCancel}) async {
            analyzedUrls.add(url);
            return pillarboxed16x9;
          }),
        ],
      );
      addTearDown(container.dispose);

      // Wait for credits to arrive before mounting the view so the initial art
      // is already the square credit cover.
      await container.read(videoInfoProvider('song1').future);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pumpAndSettle();

      expect(analyzedUrls, isEmpty);
      final size = artFrameSize(tester);
      expect(size.width, closeTo(size.height, 0.5));
    });

    testWidgets('zooms past 4:3 black letterboxing on a letterboxed hqdefault Art Track', (tester) async {
      const letterboxed4x3 = ThumbnailBarAnalysis(
        width: 480,
        height: 360,
        alreadySquare: false,
        activeHeightFraction: 0.75,
        expectedSideFraction: 105 / 480,
        detectedAspectRatio: 1.0,
        barsUniformAndMatching: true,
        barIsNearBlack: false,
        centerContentFraction: 0.85,
        inwardLeftFraction: 105 / 480,
        inwardRightFraction: 105 / 480,
        leftSeamCoverage: 0.95,
        rightSeamCoverage: 0.95,
      );

      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('hq1', isMusic: true))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithoutMusic(arg)),
          thumbnailBarAnalyzerProvider.overrideWithValue((_, {onCancel}) async => letterboxed4x3),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pumpAndSettle();

      final size = artFrameSize(tester);
      expect(size.width, closeTo(size.height, 0.5));
      final transform = tester.widget<Transform>(
        find.descendant(of: find.byType(AnimatedSwitcher), matching: find.byType(Transform)),
      );
      expect(
        transform.transform.getMaxScaleOnAxis(),
        closeTo((1.0 / 0.75) * (1.0 + CoverCrop.defaultBleedMargin), 0.01),
      );
    });

    testWidgets('frames a pillarboxed CD jewel-case cover at its detected ~1.13:1 aspect ratio', (tester) async {
      const cdCaseCover = ThumbnailBarAnalysis(
        width: 1280,
        height: 720,
        alreadySquare: false,
        activeHeightFraction: 1.0,
        expectedSideFraction: 280 / 1280,
        detectedAspectRatio: 812 / 720,
        barsUniformAndMatching: true,
        barIsNearBlack: true,
        centerContentFraction: 0.96,
        inwardLeftFraction: 234 / 1280,
        inwardRightFraction: 234 / 1280,
        leftSeamCoverage: 1.0,
        rightSeamCoverage: 0.92,
      );

      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('cd1'))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithoutMusic(arg)),
          thumbnailBarAnalyzerProvider.overrideWithValue((_, {onCancel}) async => cdCaseCover),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(wrap(container, const AudioModeView()));
      await tester.pumpAndSettle();

      final size = artFrameSize(tester);
      expect(size.width / size.height, closeTo(812 / 720, 0.01));
    });
  });

  group('click-through to player surface', () {
    testWidgets('taps on the album cover and track text reach the layer underneath', (tester) async {
      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('123', isMusic: true))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithMusic(arg)),
        ],
      );
      addTearDown(container.dispose);

      var taps = 0;
      await tester.pumpWidget(
        wrap(
          container,
          Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox.expand(),
              ),
              const AudioModeView(),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapAt(tester.getCenter(find.byType(AnimatedSwitcher)));
      expect(taps, 1, reason: 'tap on album cover must pass through to the player click surface');

      await tester.tapAt(tester.getCenter(find.text('Music Title')));
      expect(taps, 2, reason: 'tap on title text must pass through to the player click surface');

      await tester.tapAt(tester.getCenter(find.text('Music Artist • Music Album')));
      expect(taps, 3, reason: 'tap on artist/album text must pass through to the player click surface');
    });

    testWidgets('fullscreen queue toggle stays interactive while cover and text pass clicks through', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          playbackEngineProvider.overrideWithValue(engine),
          playbackProvider.overrideWith(() => FakePlaybackController(video('123', isMusic: true))),
          videoInfoProvider.overrideWith((ref, arg) async => detailWithMusic(arg)),
        ],
      );
      addTearDown(container.dispose);

      var surfaceTaps = 0;
      await tester.pumpWidget(
        wrap(
          container,
          Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => surfaceTaps++,
                child: const SizedBox.expand(),
              ),
              const AudioModeView(showQueue: true),
            ],
          ),
          width: 1280,
          height: 720,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapAt(tester.getCenter(find.byType(AnimatedSwitcher)));
      await tester.tapAt(tester.getCenter(find.text('Music Title')));
      expect(surfaceTaps, 2);

      final before = container.read(hideQueueProvider);
      await tester.tap(find.byIcon(before ? Icons.chevron_left : Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(container.read(hideQueueProvider), !before);
      expect(surfaceTaps, 2, reason: 'queue toggle tap must not fall through to the player surface');
    });
  });
}
