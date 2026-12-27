/// What a session with Narrator and the mouse turned up on the channel page (Task 42):
/// a tile's name, focus and words around the in-channel search, the Posts tab's two views,
/// and the About panel's links and selection.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rill/domain/channel.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/shelf.dart';
import 'package:rill/theme/accent.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/ui/channel_controller.dart';
import 'package:rill/ui/focus_ring.dart';
import 'package:rill/ui/link_router.dart';
import 'package:rill/ui/pages/channel.dart';
import 'package:rill/ui/player_shell.dart';
import 'package:rill/ui/posts_view_preference.dart';
import 'package:rill/ui/widgets/post_card.dart';
import 'package:rill/ui/widgets/shelf_row.dart';

import 'windows_reader.dart';

const _channelId = 'UCsynthetic000000000000a';

const _video = VideoItem(
  kind: 'video',
  id: 'synthetic01',
  title: 'Synthetic clip',
  channelName: 'Synthetic Channel',
  channelId: _channelId,
  thumbnailUrl: '',
  durationSeconds: 132,
  isLive: false,
  canWatchLater: true,
  canAddToQueue: true,
);

const _posts = [
  PostItem(id: 'a', authorName: 'Synthetic Channel', authorChannelId: _channelId, text: 'Soon.', postUrl: 'https://www.youtube.com/post/a'),
  PostItem(
    id: 'b',
    authorName: 'Synthetic Channel',
    authorChannelId: _channelId,
    text: 'Three pictures',
    images: [
      PostImage(imageUrl: 'https://i.example.test/1.jpg'),
      PostImage(imageUrl: 'https://i.example.test/2.jpg'),
      PostImage(imageUrl: 'https://i.example.test/3.jpg'),
    ],
  ),
  PostItem(id: 'c', authorName: 'Synthetic Channel', authorChannelId: _channelId, text: 'A clip', video: _video),
];

class _Service implements ChannelService {
  @override
  Future<ChannelPage> get(String target) async => const ChannelPage(
        header: ChannelHeader(
          channelId: _channelId,
          name: 'Synthetic Channel',
          handle: '@synthetic',
          subscriberCountText: '17M',
          descriptionSnippet: 'About it',
          isVerified: true,
        ),
        tabs: [
          ChannelTab(kindWire: 'home', title: 'Home', params: 'P_HOME'),
          ChannelTab(kindWire: 'posts', title: 'Posts', params: 'P_POSTS'),
        ],
        droppedTabs: [],
        searchParams: 'P_SEARCH',
        aboutToken: 'ABOUT',
        firstTab: ChannelTabResult(
          kind: ChannelTabKind.home,
          items: [],
          shelves: [
            Shelf(
              category: ShelfCategory.other,
              title: 'Season 8',
              index: 0,
              items: [ShelfTile(_video)],
              link: ShelfLink(playlistId: 'PLsynthetic'),
            ),
          ],
          chips: [],
          continuation: null,
        ),
      );

  @override
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation}) async => ChannelTabResult(
        kind: ChannelTabKind.posts,
        items: [if (params == 'P_POSTS') for (final post in _posts) ShelfPost(post)],
        shelves: const [],
        chips: const [],
        continuation: null,
      );

  @override
  Future<ChannelAbout> about(String token) async => const ChannelAbout(
        description: 'Write to hola@example.test or see www.example.test/more',
        links: [ChannelLink(title: 'Shop', url: 'https://www.shop.example.test/')],
        joinedText: 'Joined May 20, 2022',
        canonicalUrl: 'www.youtube.com/@synthetic',
      );

  @override
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return ChannelSearchResult(items: [if (query != 'nothing') _video], continuation: null);
  }
}

Future<ProviderContainer> _pumpPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(overrides: [channelServiceProvider.overrideWithValue(_Service())]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      navigatorKey: rootNavigatorKey,
      theme: buildRillTheme(kDefaultAccent),
      home: const Scaffold(body: ChannelScreen(target: _channelId)),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

/// The nearest keyed ancestor of whatever has focus that is one of [keys].
Key? _focusedAmong(List<Key> keys) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  Key? found = keys.contains(context.widget.key) ? context.widget.key : null;
  context.visitAncestorElements((element) {
    if (found != null) return false;
    if (keys.contains(element.widget.key)) found = element.widget.key;
    return found == null;
  });
  return found;
}

void main() {
  final opened = <String>[];
  setUp(() {
    opened.clear();
    externalBrowserOpenerForTest = opened.add;
    KeyboardNavigation.install();
  });
  tearDown(() => externalBrowserOpenerForTest = null);

  testWidgets('a channel in a row is one name: channel, mark and subscribers, once each, and no "image"', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: buildRillTheme(kDefaultAccent),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: ShelfRow(
              shelf: Shelf(category: ShelfCategory.other, title: 'Featured', index: 0, items: [
                ShelfTile(ChannelItem(
                  kind: 'channel',
                  id: _channelId,
                  name: 'Other Channel',
                  avatarUrl: '',
                  subscriberText: '1.2M subscribers',
                  isVerified: true,
                )),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final named = find.semantics.byPredicate((node) => node.label.contains('Other Channel')).evaluate();
    expect(named.map((node) => node.label), ['Go to channel Other Channel, verified, one point two million subscribers']);
    expect(find.semantics.byPredicate((node) => node.label.contains('Verified channel') || node.flagsCollection.isImage).evaluate(), isEmpty);
    // The button inside is still its own stop.
    expect(find.bySemanticsLabel('Subscribe'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('the mark beside the page\'s own name is said once, without "image"', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpPage(tester);
    expect(foundOnWindows(tester).where((node) => nameOnWindows(node).contains('Verified channel')), hasLength(1));
    expect(find.semantics.byPredicate((node) => node.flagsCollection.isImage).evaluate(), isEmpty);
    semantics.dispose();
  });

  group('search inside the channel', () {
    String status(WidgetTester tester) => tester.getSemantics(find.byKey(ChannelKeys.searchStatus)).label;

    Future<void> search(WidgetTester tester, String query) async {
      if (find.byKey(ChannelKeys.searchField).evaluate().isEmpty) {
        await tester.tap(find.byKey(ChannelKeys.searchButton));
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byKey(ChannelKeys.searchField), query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
    }

    testWidgets('Enter keeps focus in the field, and Tab goes on from it to the results', (tester) async {
      await _pumpPage(tester);
      await search(tester, 'cats');
      await tester.pumpAndSettle();
      expect(_focusedAmong([ChannelKeys.searchField]), ChannelKeys.searchField, reason: 'Enter dropped focus');
      final where = <Key?>[];
      for (var press = 0; press < 2; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        where.add(_focusedAmong([ChannelKeys.searchField, ChannelKeys.content]));
      }
      expect(where, [ChannelKeys.searchField, ChannelKeys.content], reason: 'the close button, then the first result');
    });

    testWidgets('the results, or that there are none, are said by one live line that stays', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pumpPage(tester);
      await search(tester, 'cats');
      final id = tester.getSemantics(find.byKey(ChannelKeys.searchStatus)).id;
      expect(status(tester), 'Searching for "cats"…');
      await tester.pumpAndSettle();
      final node = tester.getSemantics(find.byKey(ChannelKeys.searchStatus));
      expect(node.label, 'Results for "cats"');
      expect(node.flagsCollection.isLiveRegion, isTrue);
      expect(node.id, id, reason: 'a new node is not announced on Windows, only a changed one');

      await search(tester, 'nothing');
      await tester.pumpAndSettle();
      expect(status(tester), 'No results for "nothing"');
      expect(find.semantics.byPredicate((n) => n.label.contains('No results')).evaluate(), hasLength(1));
      semantics.dispose();
    });

    testWidgets('Escape closes the field and leaves focus on the search button', (tester) async {
      await _pumpPage(tester);
      await search(tester, 'cats');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(ChannelKeys.searchField), findsNothing);
      expect(_focusedAmong([ChannelKeys.searchButton]), ChannelKeys.searchButton);
    });

    testWidgets('choosing a tab leaves the search, its words included', (tester) async {
      await _pumpPage(tester);
      await search(tester, 'cats');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ChannelKeys.tab(ChannelTabKind.posts)));
      await tester.pumpAndSettle();
      expect(find.byKey(ChannelKeys.searchField), findsNothing);
      expect(find.text('cats'), findsNothing);
    });
  });

  group('the Posts tab', () {
    Future<ProviderContainer> posts(WidgetTester tester) async {
      final container = await _pumpPage(tester);
      await tester.tap(find.byKey(ChannelKeys.tab(ChannelTabKind.posts)));
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('a list of posts all as wide as each other, however little one says', (tester) async {
      await posts(tester);
      final widths = {for (final card in find.byType(PostListCard).evaluate()) card.size!.width};
      final lefts = {for (var i = 0; i < 3; i++) tester.getTopLeft(find.byType(PostListCard).at(i)).dx};
      expect(find.byType(PostListCard), findsNWidgets(3));
      expect(widths, hasLength(1));
      expect(lefts, hasLength(1));
      // In the middle of the page, which is wider than a post.
      final page = tester.getRect(find.byKey(ChannelKeys.content));
      expect(page.width, greaterThan(widths.single + 100));
      expect(tester.getCenter(find.byType(PostListCard).first).dx, moreOrLessEquals(page.center.dx, epsilon: 1));
      // As tall as what it says: no room kept for a picture it does not have.
      expect(tester.getSize(find.byType(PostListCard).first).height, lessThan(140));
    });

    testWidgets('the grid is a choice on the tab, and it is kept', (tester) async {
      final container = await posts(tester);
      await tester.tap(find.byKey(ChannelKeys.postsView(PostsView.grid)));
      await tester.pumpAndSettle();
      expect(find.byType(PostListCard), findsNothing);
      final cards = [for (var i = 0; i < 3; i++) tester.getRect(find.byType(PostCard).at(i))];
      expect({for (final card in cards) card.size}, hasLength(1));
      expect({for (final card in cards) card.top}, hasLength(1), reason: 'side by side in a wide window');
      expect(container.read(postsViewProvider), PostsView.grid);
      expect(await readPostsView(), PostsView.grid);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a link inside a post has a name of its own size, not one spread over the card', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: buildRillTheme(kDefaultAccent),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: PostListCard(
                post: PostItem(id: 'l', authorName: 'Synthetic', text: 'See https://a.example.test/x', postUrl: 'https://p.example.test'),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final named = find.semantics.byLabel('https://a.example.test/x').evaluate();
      expect(named, isNotEmpty);
      for (final node in named) {
        expect(node.rect.height, lessThan(40));
      }
      semantics.dispose();
    });

    testWidgets('the channel\'s own name on its own posts is not a link', (tester) async {
      final semantics = tester.ensureSemantics();
      await posts(tester);
      expect(find.bySemanticsLabel('Go to channel Synthetic Channel'), findsNothing);
      semantics.dispose();
    });

    testWidgets('several pictures are stepped through, round to the first again', (tester) async {
      final semantics = tester.ensureSemantics();
      await posts(tester);
      final next = find.bySemanticsLabel('Next picture');
      for (final expected in ['Picture 2 of 3', 'Picture 3 of 3', 'Picture 1 of 3']) {
        await tester.tap(next);
        await tester.pump();
        expect(find.bySemanticsLabel(expected), findsOneWidget);
      }
      expect(opened, isEmpty, reason: 'the button must not also open the post');
      semantics.dispose();
    });

    testWidgets('nothing in the copy that floats over a card is underlined', (tester) async {
      // The app's page has a `Material`; the overlay the copy is in has none of its own.
      await posts(tester);
      await tester.tap(find.byKey(ChannelKeys.postsView(PostsView.grid)));
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byType(PostCard).last));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      final durations = tester.renderObjectList<RenderParagraph>(find.text('2:12', findRichText: true)).toList();
      expect(durations, hasLength(2), reason: 'the card and its copy');
      for (final paragraph in durations) {
        expect(paragraph.text.style?.decoration ?? TextDecoration.none, TextDecoration.none);
      }
    });
  });

  testWidgets('a row that is a playlist says "See all", and names the row to a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpPage(tester);
    expect(find.text('Play all'), findsNothing);
    expect(find.text('See all'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('See all of Season 8')), findsOneWidget);
    semantics.dispose();
  });

  group('About', () {
    Future<void> about(WidgetTester tester) async {
      await _pumpPage(tester);
      await tester.tap(find.byKey(ChannelKeys.more));
      await tester.pumpAndSettle();
    }

    testWidgets('its email, addresses and links all open, by Tab too', (tester) async {
      final semantics = tester.ensureSemantics();
      await about(tester);
      for (var press = 0; press < 6; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focused = FocusManager.instance.primaryFocus!.context!;
        // Enter on the Close button would end the walk.
        if (focused.findAncestorWidgetOfExactType<IconButton>() != null) continue;
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
      }
      expect(opened, containsAllInOrder([
        'mailto:hola@example.test',
        'https://www.example.test/more',
        'https://www.shop.example.test/',
        'https://www.youtube.com/@synthetic',
      ]));
      expect(find.text('shop.example.test'), findsOneWidget);
      semantics.dispose();
    });

    Future<String> selectAndCopy(WidgetTester tester, Offset from, Offset to) async {
      String copied = '';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final mouse = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await mouse.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump();
      await mouse.moveTo(to);
      await tester.pump();
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      return copied;
    }

    testWidgets('its text selects as one, from the first line to the last', (tester) async {
      await about(tester);
      final top = tester.getTopLeft(find.descendant(of: find.byKey(ChannelKeys.about), matching: find.text('Description')));
      final bottom = tester.getBottomRight(find.text('Joined May 20, 2022'));
      final copied = await selectAndCopy(tester, top + const Offset(1, 4), bottom - const Offset(1, 4));
      for (final part in ['Description', 'hola@example.test', 'Shop', 'shop.example.test', 'www.youtube.com/@synthetic', 'Joined May 20']) {
        expect(copied, contains(part));
      }
    });

    testWidgets('the name and the handle on the page select', (tester) async {
      await _pumpPage(tester);
      final name = find.descendant(of: find.byKey(ChannelKeys.header), matching: find.text('Synthetic Channel'));
      final line = find.textContaining('@synthetic');
      final copied = await selectAndCopy(tester, tester.getTopLeft(name) + const Offset(1, 4), tester.getBottomRight(line) - const Offset(1, 4));
      expect(copied, contains('Synthetic Channel'));
      expect(copied, contains('@synthetic'));
    });
  });
}
