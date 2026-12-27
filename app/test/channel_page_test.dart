/// The channel page — Task 42 §3, §6. The controller is tested through a fake
/// `ChannelService`; the page through keys and labels only, never tree positions or
/// sizes, because the page will be redesigned and these must survive that.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/channel.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/shelf.dart';
import 'package:rill/domain/youtube_link.dart';
import 'package:rill/ui/channel_controller.dart';
import 'package:rill/ui/pages/channel.dart';
import 'package:rill/ui/player_shell.dart';

import 'windows_reader.dart';

const _channelId = 'UCsynthetic000000000000a';

VideoItem _video(String id, {bool short = false, String? channelId = _channelId, String channelName = 'Synthetic'}) => VideoItem(
      kind: 'video',
      id: id,
      title: 'Video $id',
      channelName: channelName,
      channelId: channelId,
      thumbnailUrl: 'https://i.example.test/$id.jpg',
      // Without one it could be a scheduled stream, and would be looked up.
      durationSeconds: 60,
      isLive: false,
      isShort: short,
      canWatchLater: true,
      canAddToQueue: true,
    );

ChannelTabResult _tab(ChannelTabKind? kind, List<FeedItem> items, {String? continuation, List<ChannelChip> chips = const []}) =>
    ChannelTabResult(kind: kind, items: [for (final item in items) ShelfTile(item)], shelves: const [], chips: chips, continuation: continuation);

const _header = ChannelHeader(
  channelId: _channelId,
  name: 'Synthetic Channel',
  handle: '@synthetic',
  subscriberCountText: '17M',
  videoCountText: '8K',
  countsLabel: '17 million subscribers, 8K videos',
  descriptionSnippet: 'A synthetic description',
  firstLinkText: 'example.test',
  moreLinksText: 'and 2 more links',
  canSubscribe: true,
);

class FakeChannelService implements ChannelService {
  FakeChannelService({this.failGet, this.nextPage});

  /// What the next page holds, instead of one nameless video.
  final List<FeedItem>? nextPage;

  /// When set, `channel.get` throws this.
  final Object? failGet;

  final calls = <String>[];

  @override
  Future<ChannelPage> get(String target) async {
    calls.add('get $target');
    if (failGet != null) throw failGet!;
    return ChannelPage(
      header: _header,
      tabs: const [
        ChannelTab(kindWire: 'home', title: 'Home', params: 'P_HOME'),
        ChannelTab(kindWire: 'videos', title: 'Videos', params: 'P_VIDEOS'),
        ChannelTab(kindWire: 'courses', title: 'Courses', params: 'P_NEW'),
      ],
      droppedTabs: const ['Store'],
      searchParams: 'P_SEARCH',
      aboutToken: 'ABOUT',
      firstTab: ChannelTabResult(
        kind: ChannelTabKind.home,
        items: const [],
        shelves: [
          Shelf(category: ShelfCategory.other, title: 'Popular', index: 0, items: [ShelfTile(_video('h1'))], link: const ShelfLink(tabParams: 'P_VIDEOS')),
          Shelf(category: ShelfCategory.shorts, title: 'Shorts', index: 0, items: [ShelfTile(_video('s1', short: true))]),
        ],
        chips: const [],
        continuation: null,
      ),
    );
  }

  @override
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation}) async {
    calls.add('tab params=$params continuation=$continuation');
    // A continuation page has no header, so the sidecar sends the channel's own tiles nameless.
    if (continuation == 'NEXT') return _tab(null, nextPage ?? [_video('v3', channelName: '')]);
    if (continuation == 'POPULAR') {
      return _tab(null, [_video('p1', channelName: '')], chips: const [
        ChannelChip(label: 'Latest', token: 'LATEST', role: 'sort'),
        ChannelChip(label: 'Popular', token: 'POPULAR', selected: true, role: 'sort'),
      ]);
    }
    return _tab(ChannelTabKind.videos, [_video('v1'), _video('v2'), _video('short', short: true)], continuation: 'NEXT', chips: const [
      ChannelChip(label: 'Latest', token: 'LATEST', selected: true, role: 'sort'),
      ChannelChip(label: 'Popular', token: 'POPULAR', role: 'sort'),
    ]);
  }

  @override
  Future<ChannelAbout> about(String token) async {
    calls.add('about $token');
    return const ChannelAbout(description: 'Full description', subscriberCountText: '17M subscribers', links: [ChannelLink(title: 'Shop', url: 'https://example.test/')]);
  }

  @override
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation}) async {
    calls.add('search query=$query continuation=$continuation');
    return ChannelSearchResult(items: [_video('found')], continuation: null);
  }
}

ProviderContainer _container(FakeChannelService service) {
  final container = ProviderContainer(overrides: [channelServiceProvider.overrideWithValue(service)]);
  addTearDown(container.dispose);
  return container;
}

Future<ChannelViewState> _loaded(ProviderContainer container) async {
  final sub = container.listen(channelProvider(_channelId), (_, _) {});
  addTearDown(sub.close);
  return container.read(channelProvider(_channelId).future);
}

void main() {
  group('the controller', () {
    test('the first answer is the page: header, tabs (an unknown kind left out), Home without its Shorts row', () async {
      final container = _container(FakeChannelService());
      final state = await _loaded(container);
      expect(state.header?.name, 'Synthetic Channel');
      expect(state.tabs.map((t) => t.kind), [ChannelTabKind.home, ChannelTabKind.videos]);
      expect(state.tab, ChannelTabKind.home);
      expect(state.content.shelves.map((s) => s.title), ['Popular']);
    });

    test('a tab is fetched by its params every time it is chosen, and Shorts never show', () async {
      final service = FakeChannelService();
      final container = _container(service);
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.selectTab(ChannelTabKind.videos);
      await channel.selectTab(ChannelTabKind.videos);
      expect(service.calls.where((c) => c == 'tab params=P_VIDEOS continuation=null'), hasLength(2));
      final state = container.read(channelProvider(_channelId)).value!;
      expect(state.tab, ChannelTabKind.videos);
      expect([for (final item in state.content.items) ((item as ShelfTile).item as VideoItem).id], ['v1', 'v2']);
    });

    test('a chip goes back as a continuation and replaces the list; more pages append', () async {
      final service = FakeChannelService();
      final container = _container(service);
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.selectTab(ChannelTabKind.videos);
      await channel.loadMore();
      var content = container.read(channelProvider(_channelId)).value!.content;
      expect(content.items, hasLength(3));
      await channel.selectChip(content.sorts.firstWhere((c) => c.label == 'Popular'));
      content = container.read(channelProvider(_channelId)).value!.content;
      expect(service.calls, contains('tab params=null continuation=POPULAR'));
      expect(content.items, hasLength(1));
      expect(content.sorts.firstWhere((c) => c.selected).label, 'Popular');
    });

    test('a sort or a next page names the channel\'s own tiles from the page\'s header', () async {
      final container = _container(FakeChannelService());
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.selectTab(ChannelTabKind.videos);
      await channel.loadMore();
      VideoItem last() => (container.read(channelProvider(_channelId)).value!.content.items.last as ShelfTile).item as VideoItem;
      expect(last().channelName, 'Synthetic Channel');
      await channel.selectChip(container.read(channelProvider(_channelId)).value!.content.sorts.firstWhere((c) => c.label == 'Popular'));
      expect(last().channelName, 'Synthetic Channel');
    });

    test('a playlist on a next page is by the channel, not by its type label; another channel\'s keeps its name', () async {
      final container = _container(FakeChannelService(nextPage: const [
        PlaylistItem(kind: 'playlist', id: 'PL1', title: 'Own', thumbnailUrl: '', channelName: 'Playlist', channelId: _channelId),
        PlaylistItem(kind: 'playlist', id: 'PL2', title: 'Own show', thumbnailUrl: '', channelId: _channelId),
        PlaylistItem(kind: 'playlist', id: 'PL3', title: 'Album', thumbnailUrl: '', channelName: 'Synthetic Channel · Album', channelId: _channelId),
        PlaylistItem(kind: 'playlist', id: 'PL4', title: 'Theirs', thumbnailUrl: '', channelName: 'Someone', channelId: 'UCsomeoneelse00000000000'),
      ]));
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.selectTab(ChannelTabKind.videos);
      await channel.loadMore();
      final names = [
        for (final item in container.read(channelProvider(_channelId)).value!.content.items)
          if (item case ShelfTile(item: final PlaylistItem playlist)) playlist.channelName,
      ];
      expect(names, ['Synthetic Channel', 'Synthetic Channel', 'Synthetic Channel · Album', 'Someone']);
    });

    test('a Home row\'s "View all" opens the tab it names', () async {
      final service = FakeChannelService();
      final container = _container(service);
      final state = await _loaded(container);
      await container.read(channelProvider(_channelId).notifier).followLink(state.content.shelves.first.link!);
      expect(container.read(channelProvider(_channelId)).value!.tab, ChannelTabKind.videos);
    });

    test('search shows results, and closing it returns to the tab', () async {
      final service = FakeChannelService();
      final container = _container(service);
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.search('  cats ');
      var state = container.read(channelProvider(_channelId)).value!;
      expect(state.content.query, 'cats');
      expect(service.calls, contains('search query=cats continuation=null'));
      await channel.closeSearch();
      state = container.read(channelProvider(_channelId)).value!;
      expect(state.content.isSearch, isFalse);
      expect(state.tab, ChannelTabKind.home);
    });

    test('About is fetched once', () async {
      final service = FakeChannelService();
      final container = _container(service);
      await _loaded(container);
      final channel = container.read(channelProvider(_channelId).notifier);
      await channel.loadAbout();
      await channel.loadAbout();
      expect(service.calls.where((c) => c.startsWith('about')), hasLength(1));
      expect(container.read(channelProvider(_channelId)).value!.about?.value?.description, 'Full description');
    });

    test('a channel that does not exist: YouTube\'s sentence, and no retry', () async {
      final container = _container(FakeChannelService(failGet: RpcException('NOT_FOUND', 'This channel does not exist.', RpcRetryMode.no)));
      final state = await _loaded(container);
      expect(state.page, isNull);
      expect(state.error, 'This channel does not exist.');
      expect(state.canRetry, isFalse);
    });
  });

  group('the page', () {
    Future<FakeChannelService> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = FakeChannelService();
      await tester.pumpWidget(ProviderScope(
        overrides: [channelServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(home: Scaffold(body: ChannelScreen(target: _channelId))),
      ));
      await tester.pumpAndSettle();
      return service;
    }

    testWidgets('the header shows the channel, its counts with units, and a Subscribe button', (tester) async {
      await pump(tester);
      expect(find.byKey(ChannelKeys.header), findsOneWidget);
      expect(find.text('Synthetic Channel'), findsWidgets);
      expect(find.text('@synthetic • 17M subscribers • 8K videos'), findsOneWidget);
      expect(find.byKey(ChannelKeys.subscribe), findsOneWidget);
      expect(find.bySemanticsLabel('@synthetic, 17 million subscribers, 8K videos'), findsOneWidget);
    });

    testWidgets('the tabs YouTube sent are there, and choosing one shows it', (tester) async {
      final service = await pump(tester);
      expect(find.byKey(ChannelKeys.tab(ChannelTabKind.home)), findsOneWidget);
      expect(find.byKey(ChannelKeys.tab(ChannelTabKind.unknown)), findsNothing);
      await tester.tap(find.byKey(ChannelKeys.tab(ChannelTabKind.videos)));
      await tester.pumpAndSettle();
      expect(service.calls, contains('tab params=P_VIDEOS continuation=null'));
      expect(find.text('Video v1'), findsOneWidget);
      expect(find.text('Video short'), findsNothing);
      expect(find.byKey(ChannelKeys.chips), findsOneWidget);
    });

    testWidgets('a screen reader on Windows gets the tabs as buttons, and which one is open', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester);
      // The first Home is the sidebar's.
      List<String> tabs() => controlsOnWindows(tester).where((control) => const ['Home', 'Videos'].any((tab) => control.startsWith('$tab ('))).skip(1).toList();
      expect(tabs(), ['Home (button, selected)', 'Videos (button)']);
      await tester.tap(find.byKey(ChannelKeys.tab(ChannelTabKind.videos)));
      await tester.pumpAndSettle();
      expect(tabs(), ['Home (button)', 'Videos (button, selected)']);
      semantics.dispose();
    });

    testWidgets('the tabs left out are said once', (tester) async {
      await pump(tester);
      expect(find.text('Not shown in Rill: Store'), findsOneWidget);
    });

    testWidgets('"...more" opens About', (tester) async {
      final service = await pump(tester);
      await tester.tap(find.byKey(ChannelKeys.more));
      await tester.pumpAndSettle();
      expect(find.byKey(ChannelKeys.about), findsOneWidget);
      expect(find.text('Full description', findRichText: true), findsOneWidget);
      expect(service.calls.where((c) => c.startsWith('about')), hasLength(1));
    });

    testWidgets('search: the button opens the field, Enter searches inside the channel', (tester) async {
      final service = await pump(tester);
      await tester.tap(find.byKey(ChannelKeys.searchButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(ChannelKeys.searchField), 'cats');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(service.calls, contains('search query=cats continuation=null'));
      expect(find.text('Video found'), findsOneWidget);
    });
  });

  group('one page per channel in a row', () {
    testWidgets('opening the channel under the watch page goes back to it; another channel stacks', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(overrides: [channelServiceProvider.overrideWithValue(FakeChannelService())]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            navigatorKey: rootNavigatorKey,
            navigatorObservers: [ref.watch(routeTrackerProvider)],
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        ),
      ));
      List<String?> stack() => [for (final route in container.read(routeTrackerProvider).pages) route.settings.name];

      openChannelPage(_channelId, container: container);
      await tester.pumpAndSettle();
      // A stand-in for the watch page: only its route name matters to the rule.
      rootNavigatorKey.currentState!.push(MaterialPageRoute<void>(
        settings: const RouteSettings(name: watchRouteName),
        builder: (_) => const Scaffold(body: SizedBox.shrink()),
      ));
      await tester.pumpAndSettle();
      expect(stack().skip(1), [channelRouteName, watchRouteName]);

      openChannelPage(_channelId, container: container);
      await tester.pumpAndSettle();
      expect(stack().skip(1), [channelRouteName], reason: 'the same channel under the watch page is gone back to, not stacked');

      rootNavigatorKey.currentState!.push(MaterialPageRoute<void>(
        settings: const RouteSettings(name: watchRouteName),
        builder: (_) => const Scaffold(body: SizedBox.shrink()),
      ));
      await tester.pumpAndSettle();
      openChannelPage('UCanother000000000000000', container: container);
      await tester.pumpAndSettle();
      expect(stack().skip(1), [channelRouteName, watchRouteName, channelRouteName]);
    });

    testWidgets('a page opened from a link is the same channel as its id', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(overrides: [channelServiceProvider.overrideWithValue(FakeChannelService())]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            navigatorKey: rootNavigatorKey,
            navigatorObservers: [ref.watch(routeTrackerProvider)],
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        ),
      ));
      List<String?> stack() => [for (final route in container.read(routeTrackerProvider).pages) route.settings.name];

      openChannelPage('https://www.youtube.com/@synthetic', container: container);
      await tester.pumpAndSettle();
      rootNavigatorKey.currentState!.push(MaterialPageRoute<void>(
        settings: const RouteSettings(name: watchRouteName),
        builder: (_) => const Scaffold(body: SizedBox.shrink()),
      ));
      await tester.pumpAndSettle();
      // The watch page knows the channel by its id, not by the link it was opened from.
      openChannelPage(_channelId, container: container);
      await tester.pumpAndSettle();
      expect(stack().skip(1), [channelRouteName]);
    });
  });

  group('channel links', () {
    test('a channel link names the channel (preserving supported tabs); anything else is not one', () {
      expect(channelTargetFromLink('https://www.youtube.com/channel/UCsynthetic000000000000a'), 'UCsynthetic000000000000a');
      expect(channelTargetFromLink('https://www.youtube.com/channel/UCsynthetic000000000000a/videos'), 'https://www.youtube.com/channel/UCsynthetic000000000000a/videos');
      expect(channelTargetFromLink('https://www.youtube.com/channel/UCsynthetic000000000000a/shorts'), 'UCsynthetic000000000000a');
      expect(channelTargetFromLink('youtube.com/@synthetic'), 'https://www.youtube.com/@synthetic');
      expect(channelTargetFromLink('https://m.youtube.com/@synthetic/videos'), 'https://www.youtube.com/@synthetic/videos');
      expect(channelTargetFromLink('https://m.youtube.com/@synthetic/featured'), 'https://www.youtube.com/@synthetic');
      expect(channelTargetFromLink('https://m.youtube.com/@synthetic/shorts'), 'https://www.youtube.com/@synthetic');
      expect(channelTargetFromLink('https://www.youtube.com/c/Synthetic'), 'https://www.youtube.com/c/Synthetic');
      expect(channelTargetFromLink('https://www.youtube.com/user/synthetic/playlists'), 'https://www.youtube.com/user/synthetic/playlists');
      expect(channelTargetFromLink('https://www.youtube.com/watch?v=abcdefghijk'), isNull);
      expect(channelTargetFromLink('https://www.youtube.com/@synthetic/videos/extra'), isNull);
      expect(channelTargetFromLink('https://www.youtube.com/feed/subscriptions'), isNull);
      expect(channelTargetFromLink('https://example.test/@synthetic'), isNull);
      expect(channelTargetFromLink('look at youtube.com/@synthetic'), isNull);
    });

    test('a bare @handle in the search bar targets that handle (and optional supported tab)', () {
      expect(channelTargetFromHandle('@synthetic'), 'https://www.youtube.com/@synthetic');
      expect(channelTargetFromHandle('  @synthetic_1.2  '), 'https://www.youtube.com/@synthetic_1.2');
      expect(channelTargetFromHandle('@synthetic/videos'), 'https://www.youtube.com/@synthetic/videos');
      expect(channelTargetFromHandle('@synthetic/shorts'), 'https://www.youtube.com/@synthetic');
      expect(channelTargetFromHandle('@日本語'), 'https://www.youtube.com/@%E6%97%A5%E6%9C%AC%E8%AA%9E');
      expect(channelTargetFromHandle('@'), isNull);
      expect(channelTargetFromHandle('@@double'), isNull);
      expect(channelTargetFromHandle('@synthetic review'), isNull);
      expect(channelTargetFromHandle('user@example.test'), isNull);
      expect(channelTargetFromHandle('@synthetic/notatab'), isNull);
    });
  });
}
