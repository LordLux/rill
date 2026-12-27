/// A text with links (`LinkedText`), in a description and in a comment. For a screen reader each link is one item, in its
/// place in the text; for the keyboard it is a Tab stop that lies over it. `architecture.md` F74.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/domain/comment.dart';
import 'package:rill/ui/focus_surface.dart';
import 'package:rill/ui/link_router.dart' show externalBrowserOpenerForTest;
import 'package:rill/ui/pages/watch.dart' show LinkifiedText;
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/widgets/comments_section.dart' show CommentTile;
import 'package:rill/ui/widgets/linked_text.dart';

import 'fake_engine.dart';
import 'windows_reader.dart';

const _page = 'https://example.test/page';
const _mail = 'me@example.test';

void main() {
  late List<String> opened;
  setUp(() => opened = []);

  List<String> read(WidgetTester tester) => [
    for (final node in foundOnWindows(tester))
      if (nameOnWindows(node).isNotEmpty) '${nameOnWindows(node).trim()} (${roleOnWindows(node)})',
  ];
  List<String> focused(WidgetTester tester) => [
    for (final node in foundOnWindows(tester))
      if (isFocusedOnWindows(node)) nameOnWindows(node),
  ];
  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
  }

  LinkifiedText text(String body, {Color? linkColor}) => LinkifiedText(
    text: body,
    baseStyle: const TextStyle(fontSize: 13, height: 1.4),
    linkStyle: TextStyle(fontSize: 13, height: 1.4, color: linkColor),
    onLinkTap: opened.add,
  );

  /// As in a description that opens: the box around the text has a height, and the text knows nothing of it.
  Future<void> pump(WidgetTester tester, Widget text, {double height = 300}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 500,
                height: height,
                child: ClipRect(child: Align(alignment: Alignment.topLeft, child: text)),
              ),
              TextButton(onPressed: () {}, child: const Text('after')),
            ],
          ),
        ),
      ),
    );
    await tester.pump(); // the stops, once the links have a place
  }

  testWidgets('each link is read once, in its place in the text', (tester) async {
    final semantics = tester.ensureSemantics();
    // What stands between the two begins behind the first and further left than it: going by place alone reads it first.
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait'));
    expect(read(tester), ['See (text)', '$_page (link)', ', or\nwrite to (text)', '$_mail (link)', 'and wait (text)', 'after (button)']);
    await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
    semantics.dispose();
  });

  testWidgets('Tab goes from link to link, and the link says that it has the keyboard', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait'));
    expect(focused(tester), isEmpty);
    for (final stop in [_page, _mail, 'after']) {
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(tester), [stop]);
    }
    semantics.dispose();
  });

  testWidgets('it opens with Enter, with a press of a screen reader and with a click', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait'));
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [_page]);
    pressOnWindows(tester, _mail);
    expect(opened, [_page, 'mailto:$_mail']);
    // A click goes to the text itself, so that a drag from there selects.
    expect(find.byType(KeyboardTap).hitTestable(), findsNothing);
    await tester.tapAt(tester.getCenter(find.byType(KeyboardTap).first));
    await tester.pump(kDoubleTapTimeout);
    expect(opened, [_page, 'mailto:$_mail', _page]);
    semantics.dispose();
  });

  testWidgets('a link that comes into view as the text opens is a stop then', (tester) async {
    final semantics = tester.ensureSemantics();
    final body = text('See $_page\ntwo\nthree\nfour\nor write to $_mail'); // one and the same while it opens
    String second() {
      final flags = foundOnWindows(tester).singleWhere((node) => nameOnWindows(node) == _mail).getSemanticsData().flagsCollection;
      return '${flags.isHidden ? 'out of sight' : 'in sight'}, ${flags.isFocused == Tristate.none ? 'no stop' : 'a stop'}';
    }

    await pump(tester, body, height: 56);
    expect(find.byType(KeyboardTap), findsOneWidget);
    expect(second(), 'out of sight, no stop');

    await pump(tester, body);
    expect(find.byType(KeyboardTap), findsNWidgets(2));
    expect(second(), 'in sight, a stop');
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.tab);
    expect(focused(tester), [_mail]);

    // It closes while that link has the keyboard. Flutter gives it back to what had it before, and says nothing to the link.
    await press(tester, LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(tester, LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(focused(tester), [_mail]);
    await pump(tester, body, height: 56);
    await tester.pump(); // the stop is gone, and the keyboard goes on
    expect(focused(tester), ['after']);
    await pump(tester, body);
    expect(find.byType(KeyboardTap), findsNWidgets(2));
    expect(focused(tester), ['after'], reason: 'and not the link, which is back');
    semantics.dispose();
  });

  testWidgets('another text has the stops of its own links, and another colour changes nothing', (tester) async {
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait'));
    expect(find.byType(KeyboardTap), findsNWidgets(2));
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait', linkColor: Colors.red));
    expect(find.byType(KeyboardTap), findsNWidgets(2));
    await pump(tester, text('Write to $_mail'));
    expect(find.byType(KeyboardTap), findsOneWidget);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, ['mailto:$_mail']);
    await pump(tester, text('Nothing to open'));
    expect(find.byType(KeyboardTap), findsNothing);
  });

  testWidgets('a press that began on one text opens nothing in the next', (tester) async {
    await pump(tester, text('$_page is the old one'));
    final mouse = await tester.startGesture(tester.getCenter(find.byType(KeyboardTap)), kind: PointerDeviceKind.mouse);
    await pump(tester, text('$_mail is the new one'));
    await mouse.up();
    await tester.pump(kDoubleTapTimeout);
    expect(opened, isEmpty);
  });

  testWidgets('an empty link is none, and the one behind it does its own', (tester) async {
    final semantics = tester.ensureSemantics();
    TextPiece link(String shown, String target) => TextPiece(shown, onTap: () => opened.add(target));
    await pump(tester, LinkedText([link('', 'nothing'), link(_page, _page)]));
    await press(tester, LogicalKeyboardKey.tab);
    expect(focused(tester), [_page]);
    await press(tester, LogicalKeyboardKey.enter);
    pressOnWindows(tester, _page);
    expect(opened, [_page, _page]);
    semantics.dispose();
  });

  testWidgets('after a click into the text, Tab goes on to its first link', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, text('See $_page, or\nwrite to $_mail\nand wait'));
    await tester.tapAt(const Offset(5, 10), kind: PointerDeviceKind.mouse);
    await tester.pump(kDoubleTapTimeout);
    await press(tester, LogicalKeyboardKey.tab);
    expect(focused(tester), [_page]);
    semantics.dispose();
  });

  testWidgets('Tab takes the links as they come in the text, also when one wraps', (tester) async {
    final semantics = tester.ensureSemantics();
    final wide = 'https://example.test/${'long' * 25}';
    await pump(tester, text('Look at a.com and also $wide please'));
    final stops = [for (final stop in find.byType(KeyboardTap).evaluate()) tester.getRect(find.byWidget(stop.widget))];
    // The second begins on the first line and goes on at the far left of the next, so by place it comes first.
    expect(stops[1].left, lessThan(stops[0].left));
    expect(stops[1].top, stops[0].top);
    for (final stop in ['a.com', wide, 'after']) {
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(tester), [stop]);
    }
    semantics.dispose();
  });

  group('in a comment', () {
    late FakeEngine engine;
    setUp(() {
      engine = FakeEngine();
      externalBrowserOpenerForTest = opened.add;
    });
    tearDown(() => externalBrowserOpenerForTest = null);

    /// [content] with its links: what is shown, and where it leads.
    Comment comment(String content, List<(String, {String? url, String? videoId, int? seconds})> links) => Comment(
      id: 'c',
      authorName: 'Author',
      authorAvatarUrl: '',
      authorChannelId: 'UCsynthetic000000000000a',
      likeCount: '1',
      replyCount: 0,
      text: CommentText(
        content: content,
        commandRuns: [
          for (final (shown, :url, :videoId, :seconds) in links)
            CommentCommandRun(startIndex: content.indexOf(shown), length: shown.length, url: url, videoId: videoId, startTimeSeconds: seconds),
        ],
      ),
    );

    /// "Read more" opens it, as in the list.
    Future<void> pumpComment(WidgetTester tester, Comment comment, {double textSize = 1}) async {
      var open = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [playbackEngineProvider.overrideWithValue(engine)],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 500,
                    child: StatefulBuilder(
                      builder: (context, setState) => MediaQuery(
                        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textSize)),
                        child: CommentTile(
                          comment: comment,
                          videoId: 'thisVideo00',
                          textExpanded: open,
                          onToggleText: () => setState(() => open = !open),
                        ),
                      ),
                    ),
                  ),
                  TextButton(onPressed: () {}, child: const Text('after')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// The paragraph with this in it: where there is a time, in the words that stand for it.
    Finder body(String content) => find.textContaining(content, findRichText: true);

    testWidgets('each time and link is read once, in its place, and a time in words', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpComment(
        tester,
        comment('At 1:05, then 1:02:03. See $_page or #tag', [
          ('1:05', url: null, videoId: 'thisVideo00', seconds: 65),
          ('1:02:03', url: null, videoId: null, seconds: 3723),
          (_page, url: _page, videoId: null, seconds: null),
          ('#tag', url: null, videoId: null, seconds: null), // it leads nowhere, so it is no link
        ]),
      );
      final said = read(tester);
      expect(said.sublist(said.indexOf('Author (text)') + 1, said.indexWhere((item) => item.startsWith('Like'))), [
        'At (text)',
        '1 minute and 5 seconds (link)',
        ', then (text)',
        '1 hour, 2 minutes and 3 seconds (link)',
        '. See (text)',
        '$_page (link)',
        'or #tag (text)',
      ]);
      await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
      semantics.dispose();
    });

    testWidgets('Tab goes from the author to each of them, and Enter seeks or opens', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpComment(
        tester,
        comment('At 1:05, then 1:10. See $_page', [
          ('1:05', url: null, videoId: 'thisVideo00', seconds: 65),
          ('1:10', url: null, videoId: null, seconds: 70),
          (_page, url: _page, videoId: null, seconds: null),
        ]),
      );
      final stops = <String>[];
      for (var i = 0; i < 5; i++) {
        await press(tester, LogicalKeyboardKey.tab);
        stops.addAll(focused(tester));
        if (i > 0 && i < 4) await press(tester, LogicalKeyboardKey.enter);
      }
      expect(stops, ['Go to channel Author', '1 minute and 5 seconds', '1 minute and 10 seconds', _page, 'after']);
      expect(engine.seeks, const [Duration(seconds: 65), Duration(seconds: 70)]);
      expect(opened, [_page]);
      await tester.pumpAndSettle();
      semantics.dispose();
    });

    testWidgets('what leads nowhere in front of a link does not take its place', (tester) async {
      final semantics = tester.ensureSemantics();
      final tagged = comment('#tag and $_page', [
        ('#tag', url: null, videoId: null, seconds: null),
        (_page, url: _page, videoId: null, seconds: null),
      ]);
      await pumpComment(tester, tagged);
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(tester), [_page]);
      await press(tester, LogicalKeyboardKey.enter);
      pressOnWindows(tester, _page);
      expect(opened, [_page, _page]);
      semantics.dispose();
    });

    testWidgets('a click still counts when the comment is built anew between press and release', (tester) async {
      Comment at(int seconds) => comment('At 1:05', [('1:05', url: null, videoId: null, seconds: seconds)]);
      await pumpComment(tester, at(64));
      final time = tester.getRect(body('At 1 minute and 5 seconds'));
      final mouse = await tester.startGesture(time.centerRight - const Offset(10, 0), kind: PointerDeviceKind.mouse);
      await pumpComment(tester, at(65));
      await mouse.up();
      await tester.pump(kDoubleTapTimeout);
      expect(engine.seeks, const [Duration(seconds: 65)], reason: 'and it does what the link does now');
      await tester.pumpAndSettle();
    });

    testWidgets('its text can be selected with the mouse and copied, a time as it is written', (tester) async {
      final copied = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text']);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpComment(tester, comment('At 1:05 it starts', [('1:05', url: null, videoId: null, seconds: 65)]));
      final text = tester.getRect(body('it starts'));
      final mouse = await tester.startGesture(text.centerLeft + const Offset(1, 0), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await mouse.moveTo(text.center);
      await tester.pump();
      await mouse.moveTo(text.centerRight + const Offset(20, 0));
      await tester.pump();
      await mouse.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await press(tester, LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(copied, ['At 1:05 it starts']);
      expect(engine.seeks, isEmpty, reason: 'a drag over a time is no click on it');
    });

    testWidgets('a link below "Read more" is a stop once it shows', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpComment(tester, comment('one\ntwo\nthree\nfour\nfive\n$_page', [(_page, url: _page, videoId: null, seconds: null)]));
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(tester), ['Read more']);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      expect(focused(tester), ['Read less']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await press(tester, LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(focused(tester), [_page]);
      semantics.dispose();
    });

    testWidgets('the text grows with the text size of Windows, and "Read more" goes by that', (tester) async {
      final words = 'some words ' * 8;
      for (final (size, cut) in [(1.0, false), (2.0, true)]) {
        await pumpComment(tester, comment(words, []), textSize: size);
        expect(tester.renderObject<RenderParagraph>(body('some words')).didExceedMaxLines, cut);
        expect(find.text('Read more'), cut ? findsOneWidget : findsNothing);
      }
    });
  });
}
