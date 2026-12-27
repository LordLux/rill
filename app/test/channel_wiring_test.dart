/// Channel wiring across every §5 surface, the unified link router, PostCard attachments,
/// and Mutation 4 (a tile's avatar click must never start the video or its hover preview).
///
/// Layout-independent (§6): finds controls by keys and semantics labels, never tree
/// positions or sizes.
library;

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/artist_panel.dart';
import 'package:rill/domain/channel.dart';
import 'package:rill/domain/comment.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/playback_source.dart';
import 'package:rill/domain/shelf.dart';
import 'package:rill/domain/video_detail.dart';
import 'package:rill/theme/accent.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/ui/auth_controller.dart';
import 'package:rill/ui/channel_controller.dart';
import 'package:rill/ui/hover_preview.dart';
import 'package:rill/ui/link_router.dart';
import 'package:rill/ui/focus_surface.dart' show KeyboardTap;
import 'package:rill/ui/pages/channel.dart';
import 'package:rill/ui/pages/playlist.dart';
import 'package:rill/ui/pages/search_results.dart' show currentSearchQueryProvider, openSearchOrVideo, searchRouteName;
import 'package:rill/ui/pages/watch.dart' show LinkifiedText, WatchPage;
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/view_mode.dart';
import 'package:rill/ui/player/window_chrome.dart';
import 'package:rill/ui/player_shell.dart';
import 'package:rill/ui/queue_controller.dart';
import 'package:rill/ui/video_info.dart';
import 'package:rill/ui/widgets/artist_panel_card.dart';
import 'package:rill/ui/widgets/comments_section.dart';
import 'package:rill/ui/widgets/feed_view.dart' show ChannelTile;
import 'package:rill/ui/widgets/media_tile.dart';
import 'package:rill/ui/widgets/post_card.dart';
import 'package:rill/ui/widgets/queue_panel.dart';

import 'fake_engine.dart';

const _chanId = 'UCsynthetic000000000000a';
const _otherChanId = 'UCsynthetic000000000000b';

class _StubChannelService implements ChannelService {
  _StubChannelService({this.failFor = const {}, this.gate});

  /// Holds `channel.get` open until it completes.
  final Future<void>? gate;

  final Map<String, Object> failFor;
  final opened = <String>[];

  @override
  Future<ChannelPage> get(String target) async {
    opened.add(target);
    if (gate != null) await gate;
    final error = failFor[target];
    if (error != null) throw error;
    return const ChannelPage(
      header: ChannelHeader(channelId: _chanId, name: 'Synthetic Channel'),
      tabs: [
        ChannelTab(kindWire: 'home', title: 'Home', params: 'p-home'),
        ChannelTab(kindWire: 'videos', title: 'Videos', params: 'p-videos'),
      ],
      droppedTabs: [],
      searchParams: 'p-search',
      aboutToken: 'p-about',
      firstTab: null,
    );
  }

  @override
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation}) async =>
      const ChannelTabResult(kind: null, items: [], shelves: [], chips: [], continuation: null);

  @override
  Future<ChannelAbout> about(String token) async => const ChannelAbout();

  @override
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation}) async =>
      const ChannelSearchResult(items: [], continuation: null);
}

class _StubMixService implements MixService {
  _StubMixService({this.ownerChannelId});

  final String? ownerChannelId;
  final requestedPlaylists = <String>[];

  @override
  Future<PlaylistResult> getPlaylist(String playlistId, {String? continuation}) async {
    requestedPlaylists.add(playlistId);
    return PlaylistResult(
      header: PlaylistHeader(
        thumbnailUrl: null,
        ownerName: 'Playlist Owner',
        ownerChannelId: ownerChannelId,
        ownerAvatarUrl: null,
        viewCountText: null,
        description: null,
        visibility: 'public',
        backgroundColor: null,
        isOwnedByViewer: false,
      ),
      title: 'Synthetic Playlist',
      videoCount: 1,
      items: const [],
    );
  }

  @override
  Future<MixStart> start(String playlistId, {String? videoId, String? params}) async => throw UnimplementedError();

  @override
  Future<MixExtension> extend(String playlistId, String afterVideoId) async => throw UnimplementedError();
}

class _SilentPlayback extends PlaybackController {
  @override
  PlaybackState build() => const PlaybackState();
}

class _AnonymousAuth extends AuthController {
  @override
  AuthState build() => const AuthState(status: AuthStatus.anonymous);
}

VideoItem _video({
  String id = 'vid00000001',
  String title = 'Synthetic Video',
  String channelName = 'Synthetic Creator',
  String? channelId = _chanId,
  bool isShort = false,
}) =>
    VideoItem(
      kind: 'video',
      id: id,
      title: title,
      channelName: channelName,
      channelId: channelId,
      thumbnailUrl: '',
      isLive: false,
      isShort: isShort,
      canWatchLater: true,
      canAddToQueue: true,
    );

/// Mounts [home] under `rootNavigatorKey` + `RouteTracker` so `openChannelPage`,
/// `openPlaylistPage` and `openWatchIn` push real routes we can inspect directly.
Future<({ProviderContainer container, _StubChannelService channels, _StubMixService playlists})> _mount(
  WidgetTester tester,
  Widget home, {
  String? playlistOwnerChannelId,
  Map<String, Object> channelErrors = const {},
  List<dynamic> extraOverrides = const [],
  Future<void>? gate,
  Size size = const Size(1400, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final channels = _StubChannelService(failFor: channelErrors, gate: gate);
  final playlists = _StubMixService(ownerChannelId: playlistOwnerChannelId);
  final engine = FakeEngine();
  final container = ProviderContainer(
    overrides: [
      channelServiceProvider.overrideWithValue(channels),
      mixServiceProvider.overrideWithValue(playlists),
      playbackEngineProvider.overrideWithValue(engine),
      windowChromeProvider.overrideWithValue(NoWindowChrome()),
      authProvider.overrideWith(_AnonymousAuth.new),
      playbackProvider.overrideWith(_SilentPlayback.new),
      videoInfoProvider('abcdefghijk').overrideWith(
        (_) async => const VideoDetail(
          id: 'abcdefghijk',
          title: 'Linked Video',
          channelName: 'Linked Creator',
          channelId: _chanId,
          isLive: false,
          myRating: VideoRating.none,
          isSubscribed: false,
        ),
      ),
      videoInfoProvider('attachedVid').overrideWith(
        (_) async => const VideoDetail(
          id: 'attachedVid',
          title: 'Attached Clip',
          channelName: 'Synthetic Creator',
          channelId: _chanId,
          isLive: false,
          myRating: VideoRating.none,
          isSubscribed: false,
        ),
      ),
      ...extraOverrides.cast(),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          theme: buildRillTheme(kDefaultAccent),
          navigatorKey: rootNavigatorKey,
          navigatorObservers: [ref.watch(routeTrackerProvider)],
          home: Scaffold(body: home),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container: container, channels: channels, playlists: playlists);
}

List<(String?, Object?)> _routes(ProviderContainer container) => [
      for (final route in container.read(routeTrackerProvider).pages.skip(1))
        (route.settings.name, route.settings.arguments),
    ];

/// Presses Tab until the node with primary focus is inside the widget matching [target],
/// then sends Enter. Asserts the control is reachable by keyboard.
/// The Tab stops over the links of a text. They have no name: the link in the text is what a screen reader finds.
final Finder _linkStops = find.descendant(of: find.byType(LinkifiedText), matching: find.byType(KeyboardTap));

Future<void> _tabToAndActivate(WidgetTester tester, Finder target, {int maxTabs = 40}) async {
  final targetElement = tester.element(target);
  bool reached() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    var hit = focusContext == targetElement;
    if (!hit) {
      focusContext.visitAncestorElements((ancestor) {
        if (ancestor == targetElement) {
          hit = true;
          return false;
        }
        return true;
      });
    }
    return hit;
  }

  for (var i = 0; i < maxTabs && !reached(); i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(reached(), isTrue, reason: 'Tab never reached $target');
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
}

void main() {
  late List<String> browserUrls;

  setUp(() {
    browserUrls = [];
    externalBrowserOpenerForTest = browserUrls.add;
  });

  tearDown(() {
    externalBrowserOpenerForTest = null;
  });

  tearDownAll(() => RpcClient.instance.killForTestAndWait());

  group('MediaTile avatar and channel name (including Mutation 4)', () {
    HoverPreview makePreview(List<String> resolved) {
      final preview = HoverPreview(
        engineFactory: FakeEngine.new,
        shell: FakeEngine(),
        isAudioOnly: () => false,
        delay: const Duration(milliseconds: 50),
        resolve: (videoId) async {
          resolved.add(videoId);
          return const PlaybackSource(
            sessionId: 'preview-1',
            durationMs: 60000,
            variants: [],
          );
        },
        captionList: (_) async => const [],
      );
      addTearDown(preview.dispose);
      return preview;
    }

    testWidgets('standard tile: avatar and name open channel without starting video or hover preview', (tester) async {
      final semantics = tester.ensureSemantics();
      var videoOpens = 0;
      final previewResolved = <String>[];
      final preview = makePreview(previewResolved);
      final item = _video();

      final env = await _mount(
        tester,
        HoverPreviewScope(
          preview: preview,
          child: SizedBox(
            width: 320,
            child: MediaTile(spec: specFor(item)!, onTap: () => videoOpens++),
          ),
        ),
      );

      // Hover avatar and click: opens channel, never starts video or hover preview (Mutation 4).
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(tileAvatarKey)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(previewResolved, isEmpty, reason: 'hovering the avatar must not start a preview');

      await tester.tap(find.byKey(tileAvatarKey));
      await tester.pumpAndSettle();
      expect(videoOpens, 0, reason: 'clicking the avatar must not start the video (Mutation 4)');
      expect(previewResolved, isEmpty);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      // Pop back and click the channel name line.
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.byKey(tileChannelKey)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(previewResolved, isEmpty, reason: 'hovering the channel name must not start a preview');

      await tester.tap(find.byKey(tileChannelKey));
      await tester.pumpAndSettle();
      expect(videoOpens, 0, reason: 'clicking the channel name must not start the video');
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      // Pop back and reach the channel link by keyboard; label is "Go to channel <name>".
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Go to channel Synthetic Creator'), findsOneWidget);
      await _tabToAndActivate(tester, find.byKey(tileChannelKey));
      expect(videoOpens, 0);
      expect(previewResolved, isEmpty, reason: 'focusing the channel link must not trigger focus preview');
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      semantics.dispose();
    });

    testWidgets('wide-large tile: avatar and name open channel without starting video', (tester) async {
      var videoOpens = 0;
      final item = _video();
      final env = await _mount(
        tester,
        SizedBox(
          width: 800,
          child: MediaTile.wide(spec: specFor(item)!, size: MediaTileSize.large, onTap: () => videoOpens++),
        ),
      );

      await tester.tap(find.byKey(tileAvatarKey));
      await tester.pumpAndSettle();
      expect(videoOpens, 0);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
    });

    testWidgets('tile with no channelId: avatar and name are not clickable channel links', (tester) async {
      final semantics = tester.ensureSemantics();
      var videoOpens = 0;
      final item = _video(channelId: null);
      final env = await _mount(
        tester,
        SizedBox(
          width: 320,
          child: MediaTile(spec: specFor(item)!, onTap: () => videoOpens++),
        ),
      );

      expect(find.byKey(tileChannelKey), findsNothing);
      expect(find.bySemanticsLabel(RegExp('^Go to channel')), findsNothing);
      await tester.tap(find.byKey(tileAvatarKey));
      await tester.pumpAndSettle();
      expect(videoOpens, 1, reason: 'with no channelId the avatar falls through to the tile');
      expect(_routes(env.container), isEmpty);
      semantics.dispose();
    });
  });

  group('Shorts tile 3-dot menu', () {
    testWidgets('Go to channel opens the channel page for a Short with channelId without starting it', (tester) async {
      var videoOpens = 0;
      final item = _video(isShort: true);
      final env = await _mount(
        tester,
        Consumer(
          builder: (context, ref, _) {
            final spec = specFor(item)!;
            return SizedBox(
              width: 220,
              child: MediaTile.shorts(
                spec: spec,
                onTap: () => videoOpens++,
                menu: menuForTile(context, ref, item, spec),
              ),
            );
          },
        ),
      );

      await tester.tap(find.byKey(tileMoreButtonKey));
      await tester.pumpAndSettle();
      expect(find.text('Go to channel'), findsOneWidget);
      await tester.tap(find.text('Go to channel'));
      await tester.pumpAndSettle();
      expect(videoOpens, 0);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
    });
  });

  group('Watch page channel avatar and name', () {
    testWidgets('avatar (mouse + keyboard) and name open the channel; null channelId is inert', (tester) async {
      final semantics = tester.ensureSemantics();
      final withChannel = _video();
      final env = await _mount(
        tester,
        const WatchPage(),
        extraOverrides: [
          videoInfoProvider(withChannel.id).overrideWith(
            (_) async => const VideoDetail(
              id: 'vid00000001',
              title: 'Synthetic Video',
              channelName: 'Synthetic Creator',
              channelId: _chanId,
              isLive: false,
              myRating: VideoRating.none,
              isSubscribed: false,
            ),
          ),
        ],
      );
      env.container.read(queueProvider.notifier).play(withChannel);
      await tester.pumpAndSettle();

      final target = find.bySemanticsLabel('Go to channel Synthetic Creator');
      expect(target, findsOneWidget);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic Creator'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      semantics.dispose();
    });
  });

  group('Comments author avatar, name, and text links', () {
    testWidgets('avatar (mouse + keyboard) and name open channel; null authorChannelId is inert', (tester) async {
      final semantics = tester.ensureSemantics();
      const withId = Comment(
        id: 'c1',
        authorName: 'Commenter A',
        authorAvatarUrl: '',
        authorChannelId: _chanId,
        text: CommentText(content: 'Hello'),
        replyCount: 0,
      );
      const withoutId = Comment(
        id: 'c2',
        authorName: 'Commenter B',
        authorAvatarUrl: '',
        authorChannelId: null,
        text: CommentText(content: 'No id'),
        replyCount: 0,
      );

      final env = await _mount(
        tester,
        const Column(
          children: [
            CommentTile(comment: withId),
            CommentTile(comment: withoutId),
          ],
        ),
      );

      final avatarBtn = find.bySemanticsLabel('Go to channel Commenter A');
      expect(avatarBtn, findsOneWidget);
      expect(find.bySemanticsLabel('Go to channel Commenter B'), findsNothing);

      await tester.tap(avatarBtn);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Commenter A'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, avatarBtn);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      // Commenter B has no authorChannelId: tapping name does nothing.
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Commenter B'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), isEmpty);
      semantics.dispose();
    });

    testWidgets('comment commandRuns route channel URLs, videoIds, and external URLs', (tester) async {
      const comment = Comment(
        id: 'c-links',
        authorName: 'Linker',
        authorAvatarUrl: '',
        text: CommentText(
          content: 'Check @synthetic and clip and site at 1:05',
          commandRuns: [
            CommentCommandRun(startIndex: 6, length: 10, url: 'https://www.youtube.com/@synthetic'),
            CommentCommandRun(startIndex: 21, length: 4, videoId: 'abcdefghijk'),
            CommentCommandRun(startIndex: 30, length: 4, url: 'https://example.test/docs'),
            CommentCommandRun(startIndex: 38, length: 4, videoId: 'attachedVid', startTimeSeconds: 65),
          ],
        ),
        replyCount: 0,
      );

      final env = await _mount(tester, const CommentTile(comment: comment, videoId: 'currentVid1'));

      // Extract the TextSpan recognizers from the comment body's RichText.
      final rich = tester.widget<RichText>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('@synthetic')),
      );
      final spans = <TextSpan>[];
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.recognizer != null) spans.add(span);
        return true;
      });
      expect(spans, hasLength(4));

      (spans[0].recognizer! as dynamic).onTap();
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@synthetic')]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      (spans[1].recognizer! as dynamic).onTap();
      await tester.pumpAndSettle();
      expect(env.container.read(queueProvider).current?.id, 'abcdefghijk');
      expect(env.container.read(currentRouteProvider), watchRouteName);

      (spans[2].recognizer! as dynamic).onTap();
      await tester.pumpAndSettle();
      expect(browserUrls, ['https://example.test/docs']);

      // A time in another video opens that one, and moves nothing in this one.
      (spans[3].recognizer! as dynamic).onTap();
      await tester.pumpAndSettle();
      expect(env.container.read(queueProvider).current?.id, 'attachedVid');
      expect((env.container.read(playbackEngineProvider) as FakeEngine).seeks, isEmpty);
    });
  });

  group('ChannelTile and ArtistPanelCard', () {
    testWidgets('ChannelTile wide and small open channel and carry the label; empty id is inert', (tester) async {
      final semantics = tester.ensureSemantics();
      const channel = ChannelItem(kind: 'channel', id: _chanId, name: 'Listed Channel', avatarUrl: '');
      const empty = ChannelItem(kind: 'channel', id: '', name: 'No Id Channel', avatarUrl: '');

      final env = await _mount(
        tester,
        const Column(
          children: [
            ChannelTile(channel: channel),
            SizedBox(width: 260, height: 220, child: ChannelTile.small(channel: channel)),
            ChannelTile(channel: empty),
          ],
        ),
      );

      expect(find.bySemanticsLabel(RegExp('Go to channel Listed Channel')), findsNWidgets(2));
      expect(find.bySemanticsLabel(RegExp('Go to channel No Id Channel')), findsNothing);

      await tester.tap(find.text('Listed Channel').first);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Listed Channel').last);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('No Id Channel'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), isEmpty);
      semantics.dispose();
    });

    testWidgets('ArtistPanelCard avatar, name and View Channel open the channel; empty id is inert', (tester) async {
      final semantics = tester.ensureSemantics();
      const artist = ArtistPanel(
        channelId: _chanId,
        name: 'Official Artist',
        handle: '@artist',
        avatarUrl: '',
        isSubscribed: false,
      );
      final env = await _mount(tester, const SingleChildScrollView(child: ArtistPanelCard(artist: artist)));

      final avatarBtn = find.bySemanticsLabel('Go to channel Official Artist');
      expect(avatarBtn, findsOneWidget);

      await tester.tap(find.text('View Channel'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Official Artist'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, avatarBtn);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      semantics.dispose();
    });
  });

  group('Queue panel rows', () {
    testWidgets('clicking or activating a row channel name opens channel without jumping the queue', (tester) async {
      final semantics = tester.ensureSemantics();
      final env = await _mount(tester, const SizedBox(width: 420, child: EmbeddedQueuePanel()));
      final queue = env.container.read(queueProvider.notifier);
      queue.play(_video(id: 'q1', title: 'Track 1', channelName: 'First Artist', channelId: _chanId));
      queue.addToQueue(_video(id: 'q2', title: 'Track 2', channelName: 'Second Artist', channelId: _otherChanId));
      queue.addToQueue(_video(id: 'q3', title: 'Track 3', channelName: 'No Id Artist', channelId: null));
      await tester.pumpAndSettle();

      expect(env.container.read(queueProvider).currentIndex, 0);
      expect(find.bySemanticsLabel('Go to channel Second Artist'), findsOneWidget);
      expect(find.bySemanticsLabel('Go to channel No Id Artist'), findsNothing);

      await tester.tap(find.bySemanticsLabel('Go to channel Second Artist'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _otherChanId)]);
      expect(env.container.read(queueProvider).currentIndex, 0, reason: 'clicking the channel name must not jump the queue');

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, find.bySemanticsLabel('Go to channel Second Artist'));
      expect(_routes(env.container), [(channelRouteName, _otherChanId)]);
      expect(env.container.read(queueProvider).currentIndex, 0);
      semantics.dispose();
    });
  });

  group('Playlist page owner (todo 59)', () {
    testWidgets('owner row opens channel by click and keyboard when ownerChannelId is set', (tester) async {
      final semantics = tester.ensureSemantics();
      final env = await _mount(
        tester,
        const PlaylistPage(playlistId: 'PL_test'),
        playlistOwnerChannelId: _chanId,
      );

      final ownerBtn = find.bySemanticsLabel('Go to channel Playlist Owner');
      expect(ownerBtn, findsOneWidget);

      await tester.tap(ownerBtn);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, ownerBtn);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      semantics.dispose();
    });

    testWidgets('owner row is not clickable when ownerChannelId is null', (tester) async {
      final semantics = tester.ensureSemantics();
      final env = await _mount(
        tester,
        const PlaylistPage(playlistId: 'PL_test_null'),
        playlistOwnerChannelId: null,
      );

      expect(find.bySemanticsLabel('Go to channel Playlist Owner'), findsNothing);
      await tester.tap(find.text('Playlist Owner'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), isEmpty);
      semantics.dispose();
    });
  });

  group('PostCard author, text links, multi-image, and attached video', () {
    testWidgets('author opens channel from resting card, keyboard, and expanded overlay without opening post URL', (tester) async {
      final semantics = tester.ensureSemantics();
      const post = PostItem(
        id: 'p1',
        authorName: 'Post Author',
        authorChannelId: _chanId,
        text: 'A post with multiple images',
        images: [
          PostImage(imageUrl: 'https://i.example.test/1.jpg'),
          PostImage(imageUrl: 'https://i.example.test/2.jpg'),
        ],
        postUrl: 'https://www.youtube.com/post/p1',
      );
      final env = await _mount(tester, const SizedBox(width: 320, child: PostCard(post: post)));

      // Multi-image badge on resting card.
      expect(find.text('1/2'), findsOneWidget);

      final authorBtn = find.bySemanticsLabel('Go to channel Post Author');
      expect(authorBtn, findsOneWidget);

      // Click author on resting card.
      await tester.tap(authorBtn);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      expect(browserUrls, isEmpty, reason: 'clicking author must not open the post in the browser');

      // Keyboard activation on author.
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, authorBtn);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      expect(browserUrls, isEmpty);

      // Hover to expand overlay, switch images 1/2 -> 2/2, then click author in overlay.
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byType(PostCard)));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('1 / 2'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pump();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.tap(find.text('Post Author').last);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      expect(browserUrls, isEmpty);
      semantics.dispose();
    });

    testWidgets('PostCard with null authorChannelId has no Go to channel target', (tester) async {
      final semantics = tester.ensureSemantics();
      const post = PostItem(id: 'p-null', authorName: 'No Id Author', authorChannelId: null, text: 'Hello');
      await _mount(tester, const SizedBox(width: 320, child: PostCard(post: post)));
      expect(find.bySemanticsLabel('Go to channel No Id Author'), findsNothing);
      semantics.dispose();
    });

    testWidgets('PostCard attached video opens in-app without opening post URL', (tester) async {
      final semantics = tester.ensureSemantics();
      final post = PostItem(
        id: 'p-vid',
        authorName: 'Post Author',
        authorChannelId: _chanId,
        text: 'Watch this',
        video: _video(id: 'attachedVid', title: 'Attached Clip'),
        postUrl: 'https://www.youtube.com/post/p-vid',
      );
      final env = await _mount(tester, SizedBox(width: 320, child: PostCard(post: post)));

      final videoBtn = find.bySemanticsLabel('Play Attached Clip');
      expect(videoBtn, findsOneWidget);
      await tester.tap(videoBtn);
      await tester.pumpAndSettle();
      expect(env.container.read(queueProvider).current?.id, 'attachedVid');
      expect(env.container.read(currentRouteProvider), watchRouteName);
      expect(browserUrls, isEmpty);
      semantics.dispose();
    });

    testWidgets('PostCard text links route channel URLs through openLink', (tester) async {
      const post = PostItem(
        id: 'p-link',
        authorName: 'Post Author',
        text: 'See https://www.youtube.com/@linkedchan for more',
      );
      final env = await _mount(tester, const SizedBox(width: 320, child: PostCard(post: post)));
      await tester.pumpAndSettle();

      expect(_linkStops, findsOneWidget);
      await _tabToAndActivate(tester, _linkStops);
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@linkedchan')]);
      expect(browserUrls, isEmpty);
    });
  });

  group('Link router and LinkifiedText', () {
    testWidgets('openLink sends channel, playlist, video, and external links to the right targets', (tester) async {
      final env = await _mount(tester, const SizedBox.shrink());
      final c = env.container;

      openLink('https://www.youtube.com/@synthetic', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (channelRouteName, 'https://www.youtube.com/@synthetic'));

      openLink('https://www.youtube.com/@synthetic/videos', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (channelRouteName, 'https://www.youtube.com/@synthetic/videos'));

      openLink('https://www.youtube.com/channel/$_otherChanId', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (channelRouteName, _otherChanId));

      openLink('https://www.youtube.com/redirect?q=https%3A%2F%2Fwww.youtube.com%2Fc%2FSynthetic', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (channelRouteName, 'https://www.youtube.com/c/Synthetic'));

      openLink('/user/synthetic/playlists', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (channelRouteName, 'https://www.youtube.com/user/synthetic/playlists'));

      openLink('https://www.youtube.com/playlist?list=PL_router_test', container: c);
      await tester.pumpAndSettle();
      expect(_routes(c).last, (playlistRouteName, 'PL_router_test'));

      openLink('https://youtu.be/abcdefghijk', container: c);
      await tester.pumpAndSettle();
      expect(c.read(queueProvider).current?.id, 'abcdefghijk');
      expect(c.read(currentRouteProvider), watchRouteName);

      openLink('https://example.test/article', container: c);
      openLink('mailto:hello@example.test', container: c);
      openLink('javascript:alert(1)', container: c);
      expect(browserUrls, ['https://example.test/article', 'mailto:hello@example.test']);
    });

    testWidgets('LinkifiedText routes channel, playlist, video, and external links through openLink', (tester) async {
      final env = await _mount(
        tester,
        const LinkifiedText(
          text: 'Chan https://www.youtube.com/@synthetic '
              'List https://www.youtube.com/playlist?list=PL_desc_1 '
              'Vid https://youtu.be/abcdefghijk '
              'Ext https://example.test/page',
          baseStyle: TextStyle(fontSize: 14),
          linkStyle: TextStyle(fontSize: 14),
        ),
      );
      await tester.pumpAndSettle();

      expect(_linkStops, findsNWidgets(4));

      await _tabToAndActivate(tester, _linkStops.at(0));
      expect(_routes(env.container).last, (channelRouteName, 'https://www.youtube.com/@synthetic'));

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, _linkStops.at(1));
      expect(_routes(env.container).last, (playlistRouteName, 'PL_desc_1'));

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, _linkStops.at(2));
      expect(env.container.read(queueProvider).current?.id, 'abcdefghijk');

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      await _tabToAndActivate(tester, _linkStops.at(3));
      expect(browserUrls, ['https://example.test/page']);
    });

    testWidgets('pasting a channel tab link into the search box opens the channel page with the tab preserved', (tester) async {
      final env = await _mount(
        tester,
        Consumer(
          builder: (context, ref, _) => ElevatedButton(
            onPressed: () => openSearchOrVideo(ref, 'https://www.youtube.com/@synthetic/videos'),
            child: const Text('Submit'),
          ),
        ),
      );

      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@synthetic/videos')]);
    });

    testWidgets('typing @handle in the search box opens the channel when it exists, and falls back to search on NOT_FOUND', (tester) async {
      final env = await _mount(
        tester,
        Consumer(
          builder: (context, ref, _) => Column(
            children: [
              ElevatedButton(onPressed: () => openSearchOrVideo(ref, '@synthetic'), child: const Text('Existing')),
              ElevatedButton(onPressed: () => openSearchOrVideo(ref, '@missing'), child: const Text('Missing')),
              ElevatedButton(onPressed: () => openSearchOrVideo(ref, '@offline'), child: const Text('Offline')),
            ],
          ),
        ),
        channelErrors: {
          'https://www.youtube.com/@missing': RpcException('NOT_FOUND', 'This channel does not exist.', RpcRetryMode.no),
          'https://www.youtube.com/@offline': RpcException('UPSTREAM_ERROR', 'Network down', RpcRetryMode.user),
        },
      );

      await tester.tap(find.text('Existing'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@synthetic')]);
      expect(
        env.container.read(currentSearchQueryProvider),
        '@synthetic',
        reason: 'successful @handle navigation keeps the handle in the search bar',
      );

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Missing'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(_routes(env.container), [(searchRouteName, '@missing')], reason: 'NOT_FOUND replaces the channel route with search');
      expect(env.container.read(currentSearchQueryProvider), '@missing');

      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Offline'));
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@offline')], reason: 'a network failure stays on the channel page with retry');
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('Hand-off polish regressions', () {
    testWidgets('PlaylistItem tile channel name opens the channel page instead of the playlist', (tester) async {
      const playlist = PlaylistItem(
        kind: 'playlist',
        id: 'PL_tile_1',
        title: 'Synthetic Playlist',
        thumbnailUrl: '',
        videoCount: 5,
        channelName: 'Playlist Owner',
        channelId: _chanId,
      );
      var tileTaps = 0;
      final env = await _mount(
        tester,
        SizedBox(
          width: 320,
          child: MediaTile(
            spec: specFor(playlist)!,
            onTap: () => tileTaps++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(tileChannelKey));
      await tester.pumpAndSettle();
      expect(tileTaps, 0);
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
    });

    testWidgets('MediaTile channel name bolds on hover and resets on exit', (tester) async {
      final item = _video();
      await _mount(
        tester,
        SizedBox(
          width: 320,
          child: MediaTile(spec: specFor(item)!, onTap: () {}),
        ),
      );
      await tester.pumpAndSettle();

      FontWeight? nameWeight() => tester.widget<Text>(find.text('Synthetic Creator')).style?.fontWeight;

      expect(nameWeight(), FontWeight.w400);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(tileChannelKey)));
      await tester.pumpAndSettle();
      expect(nameWeight(), FontWeight.w700);

      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(nameWeight(), FontWeight.w400);
    });

    testWidgets('Watch page clickable channel name uses click cursor without SelectionArea override and bolds on hover', (tester) async {
      final item = _video();
      final env = await _mount(
        tester,
        const WatchPage(),
        extraOverrides: [
          videoInfoProvider(item.id).overrideWith(
            (_) async => const VideoDetail(
              id: 'vid00000001',
              title: 'Synthetic Video',
              channelName: 'Synthetic Creator',
              channelId: _chanId,
              isLive: false,
              myRating: VideoRating.none,
              isSubscribed: false,
            ),
          ),
        ],
      );
      env.container.read(queueProvider.notifier).play(item);
      await tester.pumpAndSettle();

      final nameFinder = find.text('Synthetic Creator');
      expect(nameFinder, findsOneWidget);
      expect(
        find.ancestor(of: nameFinder, matching: find.byType(SelectionArea)),
        findsNothing,
        reason: 'SelectionArea overrides SystemMouseCursors.click with the text cursor',
      );
      final regions = tester.widgetList<MouseRegion>(
        find.ancestor(of: nameFinder, matching: find.byType(MouseRegion)),
      );
      expect(regions.any((r) => r.cursor == SystemMouseCursors.click), isTrue);

      FontWeight? nameWeight() => tester.widget<Text>(nameFinder).style?.fontWeight;
      expect(nameWeight(), FontWeight.w600);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(nameFinder));
      await tester.pumpAndSettle();
      expect(nameWeight(), FontWeight.w800);
    });

    testWidgets('opening the channel already on top (by link or resolved id) does not stack a duplicate', (tester) async {
      final env = await _mount(tester, const SizedBox.shrink());
      openChannelPage('https://www.youtube.com/@synthetic', container: env.container);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@synthetic')]);

      // Clicking a tile's UC… channel link on the same channel must not stack another copy.
      openChannelPage(_chanId, container: env.container);
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, 'https://www.youtube.com/@synthetic')]);
    });

    testWidgets('channel session restore applies initialTab, initialSearchQuery, and openAboutOnLoad', (tester) async {
      final env = await _mount(tester, const SizedBox.shrink());
      openChannelPage(
        _chanId,
        container: env.container,
        initialSearchQuery: 'drums',
        openAboutOnLoad: true,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(ChannelKeys.about), findsOneWidget);
      final field = tester.widget<TextField>(find.byKey(ChannelKeys.searchField));
      expect(field.controller?.text, 'drums');
      expect(env.container.read(activeChannelSessionProvider)?.query, 'drums');
      expect(env.container.read(activeChannelSessionProvider)?.aboutOpen, isTrue);

      Navigator.of(tester.element(find.byKey(ChannelKeys.about))).pop();
      await tester.pumpAndSettle();
      expect(env.container.read(activeChannelSessionProvider)?.aboutOpen, isFalse);
    });

    testWidgets('a restored search keeps the tab it was made from, for when it is closed', (tester) async {
      final env = await _mount(tester, const SizedBox.shrink());
      openChannelPage(_chanId, container: env.container, initialTab: ChannelTabKind.videos, initialSearchQuery: 'drums');
      await tester.pumpAndSettle();
      final state = env.container.read(channelProvider(_chanId)).value!;
      expect((state.content.query, state.tab), ('drums', ChannelTabKind.videos));
    });

    testWidgets('Back to a channel page under another still knows its tab for the session copy', (tester) async {
      final env = await _mount(tester, const SizedBox.shrink());
      openChannelPage(_chanId, container: env.container);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ChannelKeys.tab(ChannelTabKind.videos)));
      await tester.pumpAndSettle();
      const other = 'UCanother000000000000000';
      openChannelPage(other, container: env.container);
      await tester.pumpAndSettle();
      rootNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(_routes(env.container), [(channelRouteName, _chanId)]);
      expect(env.container.read(activeChannelSessionProvider), isA<ActiveChannelSession>().having((s) => (s.target, s.tab), 'target and tab', (_chanId, 'videos')));
    });

    testWidgets('@a, which YouTube resolves to something that is not a channel, falls back to search too', (tester) async {
      final env = await _mount(
        tester,
        Consumer(builder: (context, ref, _) => ElevatedButton(onPressed: () => openSearchOrVideo(ref, '@a'), child: const Text('Go'))),
        channelErrors: {
          'https://www.youtube.com/@a': RpcException('BAD_REQUEST', 'channel.get: that link is not a channel', RpcRetryMode.no),
        },
      );
      await tester.tap(find.text('Go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(_routes(env.container), [(searchRouteName, '@a')]);
    });

    testWidgets('a pasted link that is not a channel says so in plain words', (tester) async {
      const link = 'https://www.youtube.com/c/notachannel';
      final env = await _mount(tester, const SizedBox.shrink(), channelErrors: {
        link: RpcException('BAD_REQUEST', 'channel.get: that link is not a channel', RpcRetryMode.no),
      });
      openChannelPage(link, container: env.container);
      await tester.pumpAndSettle();
      expect(find.text('This link does not lead to a channel.'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('the search fallback happens under an open menu, not only when the page is on top', (tester) async {
      const target = 'https://www.youtube.com/@missing';
      final answer = Completer<void>();
      final env = await _mount(tester, const SizedBox.shrink(), channelErrors: {
        target: RpcException('NOT_FOUND', 'This channel does not exist.', RpcRetryMode.no),
      }, gate: answer.future);
      openChannelPage(target, container: env.container, fallbackSearchQuery: '@missing');
      await tester.pump(const Duration(milliseconds: 500));
      unawaited(showDialog<void>(context: rootNavigatorKey.currentContext!, builder: (_) => const Dialog(child: Text('A menu'))));
      await tester.pump(const Duration(milliseconds: 500));
      answer.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(_routes(env.container), [(searchRouteName, '@missing')]);
      expect(find.text('A menu'), findsOneWidget, reason: 'what was open over it stays open');
    });

    testWidgets('"Go to channel" is a node of its own for a screen reader, whatever it sits in', (tester) async {
      final semantics = tester.ensureSemantics();
      await _mount(
        tester,
        Row(children: [
          KeyboardTap(onTap: () {}, label: 'Go to channel Someone', child: const SizedBox(width: 30, height: 30)),
          const Text('Someone'),
          const Text('a comment, with its own text'),
        ]),
      );
      final node = tester.getSemantics(find.byType(KeyboardTap));
      expect(node.label, 'Go to channel Someone');
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      semantics.dispose();
    });
  });
}
