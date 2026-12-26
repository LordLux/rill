/// A text with links (`LinkifiedText`). For a screen reader each link is one item, in its place in the text; for the
/// keyboard it is a Tab stop that lies over it. `architecture.md` F74.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/ui/focus_surface.dart';
import 'package:rill/ui/pages/watch.dart' show LinkifiedText;

import 'windows_reader.dart';

const _page = 'https://example.test/page';
const _mail = 'me@example.test';

void main() {
  late List<String> opened;
  setUp(() => opened = []);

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
}
