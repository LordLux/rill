/// The share dialog as a screen reader on Windows gets it (`windows_reader.dart`). Its name for Copy used to sit on the
/// dialog, "Start at" was a row of plain text with a nameless box in it, and X was called "X" (F74).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/widgets/share_dialog.dart';

import 'focus_traversal_test.dart' show tabThrough;
import 'windows_reader.dart';

const _video = VideoItem(
  kind: 'video',
  id: 'aaaaaaaaaaa',
  title: 'A video',
  channelName: 'Channel',
  thumbnailUrl: '',
  isLive: false,
  canWatchLater: true,
  canAddToQueue: true,
);

/// What was last copied.
String? _copied;

Future<void> _pump(WidgetTester tester, {Duration position = Duration.zero}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _copied = null;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') _copied = (call.arguments as Map)['text'] as String?;
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: ShareDialog(item: _video, position: position))));
  await tester.pump();
}

void main() {
  testWidgets('everything in it has a name and says what it is', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, position: const Duration(minutes: 1, seconds: 5));
    expect(controlsOnWindows(tester), [
      'Close (button)',
      'Copy embed code (button)',
      for (final target in ['X', 'Reddit', 'Facebook', 'Messages', 'Telegram']) 'Send to $target (button)',
      'Send by email (button)',
      'Copy link (button)',
      'Start at 1 minute and 5 seconds (checkbox, not ticked)',
    ]);
    await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
    semantics.dispose();
  });

  testWidgets('"Start at" is one checkbox: one Tab stop, and the box itself answers the mouse', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, position: const Duration(minutes: 1, seconds: 5));
    String startAt() => controlsOnWindows(tester).singleWhere((control) => control.startsWith('Start at'));

    final stops = <String>[];
    for (var i = 0; i < 12; i++) {
      await tabThrough(tester, 1);
      stops.add(_focused(tester).singleOrNull ?? 'nothing that can be heard');
    }
    expect(stops, contains(startsWith('Start at')));
    expect(stops, isNot(contains('nothing that can be heard')), reason: 'the box in the row would be a stop of its own');

    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(startAt(), endsWith('(checkbox, ticked)'));
    await tester.tap(find.text('Start at'));
    await tester.pump();
    expect(startAt(), endsWith('(checkbox, not ticked)'));
    semantics.dispose();
  });

  testWidgets('the embed target copies the code', (tester) async {
    await _pump(tester);
    await tester.tap(find.byIcon(Icons.code));
    await tester.pump();
    expect(_copied, startsWith('<iframe '));
  });
}

/// The names of what has the keyboard's focus.
List<String> _focused(WidgetTester tester) => [
  for (final node in foundOnWindows(tester))
    if (isFocusedOnWindows(node)) nameOnWindows(node),
];
