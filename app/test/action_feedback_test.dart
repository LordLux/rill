/// The centre action icon and its strip (`architecture.md` §2.8, "Action feedback").
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/zoom/zoom_geometry.dart';
import 'package:rill/ui/player/action_feedback.dart';

void main() {
  late ProviderContainer container;

  Future<void> mount(WidgetTester tester) async {
    container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const Directionality(textDirection: TextDirection.ltr, child: SizedBox(width: 800, height: 450, child: ActionFeedbackOverlay())),
      ),
    );
  }

  ActionFeedbackController feedback() => container.read(actionFeedbackProvider.notifier);

  testWidgets('shows nothing until an action happens', (tester) async {
    await mount(tester);
    expect(find.byType(Icon), findsNothing);
  });

  testWidgets('shows the icon and the strip, then leaves after 900 ms', (tester) async {
    await mount(tester);
    feedback().volume(85);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
    expect(find.text('85%'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget, reason: 'still held at 600 ms');

    await tester.pump(const Duration(milliseconds: 301));
    expect(find.byType(Icon), findsNothing);
  });

  testWidgets('grows from nothing and shrinks back to nothing', (tester) async {
    await mount(tester);
    feedback().playPause(playing: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // getRect, not getSize: the scale is a Transform, which leaves the layout size alone.
    double width() => tester.getRect(find.byIcon(Icons.pause_rounded)).width;
    final growing = width();
    await tester.pump(const Duration(milliseconds: 50));
    final full = width();
    expect(growing, lessThan(full));
    await tester.pump(const Duration(milliseconds: 500 + 150));
    expect(width(), lessThan(full));
  });

  testWidgets('a second action replaces the first at once and restarts the cycle', (tester) async {
    await mount(tester);
    feedback().playPause(playing: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    feedback().captions(on: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    expect(find.byIcon(Icons.closed_caption_rounded), findsOneWidget);
    expect(find.text('Captions on'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byIcon(Icons.closed_caption_rounded), findsOneWidget, reason: 'restarted, so still held');
  });

  testWidgets('the next step of the same thing keeps the icon at full size and restarts the hold', (tester) async {
    await mount(tester);
    double width(IconData icon) => tester.getRect(find.byIcon(icon)).width;
    feedback().volume(60);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final full = width(Icons.volume_up_rounded);

    // Held, then a step that also changes the icon.
    await tester.pump(const Duration(milliseconds: 400));
    feedback().volume(45);
    await tester.pump();
    expect(width(Icons.volume_down_rounded), full, reason: 'no second entrance');
    expect(find.text('45%'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 450));
    expect(width(Icons.volume_down_rounded), full, reason: 'the hold started again');

    // Half way out: back to full size at once.
    await tester.pump(const Duration(milliseconds: 200));
    expect(width(Icons.volume_down_rounded), lessThan(full));
    feedback().volume(40);
    await tester.pump();
    expect(width(Icons.volume_down_rounded), full);

    // Gone, so the next one enters again.
    await tester.pump(const Duration(seconds: 1));
    feedback().volume(35);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(width(Icons.volume_down_rounded), lessThan(full));
  });

  testWidgets('a volume step during the entrance lets it carry on; a repeated seek enters afresh', (tester) async {
    await mount(tester);
    double width(IconData icon) => tester.getRect(find.byIcon(icon)).width;
    feedback().volume(60);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final growing = width(Icons.volume_up_rounded);
    feedback().volume(65);
    await tester.pump();
    expect(width(Icons.volume_up_rounded), moreOrLessEquals(growing, epsilon: 0.5), reason: 'not back to nothing');
    await tester.pump(const Duration(milliseconds: 200));

    feedback().seekBy(5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final full = width(Icons.fast_forward_rounded);
    await tester.pump(const Duration(milliseconds: 200));
    feedback().seekBy(5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(width(Icons.fast_forward_rounded), lessThan(full));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('swallows no pointer and adds nothing to semantics', (tester) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(children: [
            GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++, child: const SizedBox.expand()),
            const ActionFeedbackOverlay(),
          ]),
        ),
      ),
    );
    feedback().muted(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(400, 300));
    expect(taps, 1);
    expect(find.bySemanticsLabel('Muted'), findsNothing);
    handle.dispose();
  });

  test('the volume icon follows the level', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final f = c.read(actionFeedbackProvider.notifier);
    f.volume(0);
    expect(c.read(actionFeedbackProvider)!.icon, Icons.volume_off_rounded);
    f.volume(30);
    expect(c.read(actionFeedbackProvider)!.icon, Icons.volume_down_rounded);
    f.volume(85);
    expect(c.read(actionFeedbackProvider)!.icon, Icons.volume_up_rounded);
    f.muted(0);
    expect(c.read(actionFeedbackProvider)!.detail, 'Muted');
  });

  test('the zoom modes and steps say what they did', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final f = c.read(actionFeedbackProvider.notifier);
    ActionFeedback? now() => c.read(actionFeedbackProvider);
    f.zoomMode(ZoomMode.auto);
    expect(now()!.detail, 'Auto crop');
    f.zoomMode(ZoomMode.cover);
    expect(now()!.detail, 'Fill');
    f.zoomMode(ZoomMode.wide32);
    expect(now()!.detail, '32:9');
    f.zoomMode(ZoomMode.wide21);
    expect(now()!.detail, '21:9');
    f.zoomMode(const ZoomMode.ratioOf(16 / 10), ratioText: '16:10');
    expect(now()!.detail, '16:10');
    f.zoomMode(ZoomMode.original);
    expect(now()!.detail, 'Original');
    f.zoomStep(zoomIn: true, percent: 130);
    expect(now()!.detail, '130%');
    expect(now()!.icon, Icons.zoom_in_rounded);
    f.zoomStep(zoomIn: false, percent: 120);
    expect(now()!.icon, Icons.zoom_out_rounded);
  });

  test('a frame step names the frame', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.read(actionFeedbackProvider.notifier).frameStep(forward: true);
    expect(c.read(actionFeedbackProvider)!.detail, '+1 frame');
    expect((c.read(actionFeedbackProvider)!.glyph as FramesGlyph).forward, isTrue);
    c.read(actionFeedbackProvider.notifier).frameStep(forward: false);
    expect((c.read(actionFeedbackProvider)!.glyph as FramesGlyph).forward, isFalse);
  });

  test('a jump to a time puts the dot where it landed, or shows the clock with no duration', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final f = c.read(actionFeedbackProvider.notifier);
    ActionFeedback now() => c.read(actionFeedbackProvider)!;
    f.seekTo('1:10', fraction: 0.7);
    expect((now().glyph! as SeekBarGlyph).fraction, 0.7);
    expect(now().detail, 'Seeked to 1:10');
    f.seekTo('9:99', fraction: 1.4);
    expect((now().glyph! as SeekBarGlyph).fraction, 1.0);
    f.seekTo('1:10', fraction: null);
    expect(now().glyph, isNull);
    expect(now().icon, Icons.update_rounded);
  });

  testWidgets('a hand-drawn mark is painted in the disc in place of an icon', (tester) async {
    await mount(tester);
    for (final act in [() => feedback().seekTo('0:35', fraction: 0.5), () => feedback().frameStep(forward: true)]) {
      act();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ActionGlyphPainter), findsOneWidget);
      expect(find.byType(Icon), findsNothing);
      expect(tester.takeException(), isNull);
    }
    await tester.pump(const Duration(seconds: 1));
  });
}
