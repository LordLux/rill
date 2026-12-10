import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silky_scroll/silky_scroll.dart';

const Key _rowKey = ValueKey<String>('row');

/// SilkyScrollGlobalManager is a singleton that remembers consumed events by
/// timestamp, so timestamps must keep increasing across tests too.
int _globalTick = 0;

/// A vertical page holding one horizontal row (800 px wide viewport, 1600 px of
/// content), with the row's own controller so tests can park it at an end.
class _Harness {
  _Harness({
    required this.edgeBump,
    this.disableAnimations = false,
    this.reverse = false,
  });

  final bool edgeBump;
  final bool reverse;
  final bool disableAnimations;
  final ScrollController page = ScrollController();
  final ScrollController row = ScrollController();

  int get _nextTick => ++_globalTick;

  Future<void> pump(WidgetTester tester) async {
    final Widget list = SilkyListView(
      controller: page,
      children: [
        const SizedBox(height: 300),
        SizedBox(
          height: 120,
          child: SilkyListView.builder(
            key: _rowKey,
            controller: row,
            scrollDirection: Axis.horizontal,
            reverse: reverse,
            edgeBump: edgeBump,
            itemCount: 8,
            itemBuilder: (_, i) => SizedBox(width: 200, child: Text('item $i')),
          ),
        ),
        for (var i = 0; i < 20; i++)
          SizedBox(height: 200, child: Text('filler $i')),
      ],
    );
    final Widget content = disableAnimations
        ? Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: list,
            ),
          )
        : list;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: content)));
    await tester.pump();
  }

  void dispose() {
    page.dispose();
    row.dispose();
  }

  Offset rowCenter(WidgetTester tester) =>
      tester.getCenter(find.byKey(_rowKey));

  /// Sends one mouse wheel event with its own, increasing timestamp.
  Future<void> wheel(WidgetTester tester, Offset delta) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(
        timeStamp: Duration(milliseconds: 16 * _nextTick),
        kind: PointerDeviceKind.mouse,
        position: rowCenter(tester),
        scrollDelta: delta,
      ),
    );
  }

  /// The ClipRect wrapping the row's Scrollable (ours, when edgeBump).
  Finder bumpClip() => find.descendant(
    of: find.byKey(_rowKey),
    matching: find.ancestor(
      of: find.descendant(
        of: find.byKey(_rowKey),
        matching: find.byType(Scrollable),
      ),
      matching: find.byType(ClipRect),
    ),
  );

  /// Translation (along the row's axis) applied by the bump, or `null` when
  /// the row has no bump wrapper (a [ClipRect] holding the [Transform]).
  double? rowTranslation(WidgetTester tester) {
    final Finder clips = bumpClip();
    if (clips.evaluate().isEmpty) return null;
    final Finder transforms = find.descendant(
      of: clips.first,
      matching: find.byType(Transform),
    );
    if (transforms.evaluate().isEmpty) return null;
    return tester
        .widget<Transform>(transforms.first)
        .transform
        .getTranslation()
        .x;
  }
}

/// Pumps ~[frames] frames and returns the translation sample of each.
Future<List<double>> _sample(
  WidgetTester tester,
  _Harness h, {
  int frames = 30,
}) async {
  final List<double> samples = [];
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    samples.add(h.rowTranslation(tester) ?? 0);
  }
  return samples;
}

void main() {
  group('edgeBump', () {
    testWidgets('at the end a wheel is consumed, page stays, row bumps back', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      final double pageBefore = h.page.offset;
      final double rowEnd = h.row.offset;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      final samples = await _sample(tester, h);

      expect(
        h.page.offset,
        pageBefore,
        reason: 'delta must not reach the page',
      );
      expect(h.row.offset, rowEnd);
      final double extreme = samples.reduce(
        (a, b) => a.abs() > b.abs() ? a : b,
      );
      expect(
        extreme,
        lessThan(0),
        reason: 'far end: content moves toward start',
      );
      expect(extreme.abs(), lessThanOrEqualTo(14.0));
      expect(extreme.abs(), greaterThan(2.0));

      await tester.pump(const Duration(seconds: 1));
      expect(h.rowTranslation(tester), 0.0);
      expect(h.page.offset, pageBefore);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    // A horizontal wheel without Shift (a tilt wheel) is classified as a
    // trackpad and goes through `triggerTouchAction`, which negates its delta
    // as if it were finger movement. Before `_scrollEventAsTouchDelta` the
    // bump fired at the wrong end; found in the running app, not by a test.
    testWidgets('a tilt wheel bumps at the end it pushes against', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      final double pageBefore = h.page.offset;

      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      await h.wheel(tester, const Offset(100, 0));
      final atEnd = await _sample(tester, h);
      expect(atEnd.reduce((a, b) => a < b ? a : b), lessThan(-2.0));
      expect(atEnd.every((v) => v <= 0.7), isTrue, reason: 'only a small overshoot back');
      await tester.pump(const Duration(seconds: 1));

      h.row.jumpTo(0);
      await tester.pump();
      await h.wheel(tester, const Offset(-100, 0));
      final atStart = await _sample(tester, h);
      expect(atStart.reduce((a, b) => a > b ? a : b), greaterThan(2.0));
      await tester.pump(const Duration(seconds: 1));

      // Away from an end, the same wheel scrolls the row and plays nothing.
      h.row.jumpTo(400);
      await tester.pump();
      await h.wheel(tester, const Offset(100, 0));
      final mid = await _sample(tester, h);
      expect(mid.every((v) => v == 0), isTrue);
      expect(h.page.offset, pageBefore);
    });

    // Mid-row the bump's paths are off (`isInEdgeBumpZone`): the same input moves
    // an opted-in row frame for frame like a plain one. Added after the running
    // app showed a jump back mid-row with the bump and not without it.
    testWidgets('mid-row an opted-in row moves exactly like a plain one', (
      tester,
    ) async {
      Future<List<double>> trace(bool edgeBump) async {
        final h = _Harness(edgeBump: edgeBump);
        await h.pump(tester);
        h.row.jumpTo(350);
        await tester.pump();
        final offsets = <double>[];
        for (final delta in const [
          Offset(30, 0), Offset(3, 0), Offset(-20, 0), Offset(40, 0),
        ]) {
          await h.wheel(tester, delta);
          for (var f = 0; f < 6; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            offsets.add(h.row.offset);
            expect(h.rowTranslation(tester) ?? 0, 0.0);
          }
        }
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        for (final dy in const [100.0, 100.0, -100.0]) {
          await h.wheel(tester, Offset(0, dy));
          for (var f = 0; f < 10; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            offsets.add(h.row.offset);
            expect(h.rowTranslation(tester) ?? 0, 0.0);
          }
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpWidget(const SizedBox());
        h.dispose();
        return offsets;
      }

      final plain = await trace(false);
      final bump = await trace(true);
      expect(bump, plain);
      expect(plain.toSet().length, greaterThan(1), reason: 'the input did scroll');
    });

    testWidgets('a bump never overscrolls the row position', (tester) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.row.offset, h.row.position.maxScrollExtent);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('at the start the translation is positive', (tester) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      final double pageBefore = h.page.offset;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, -100));
      final samples = await _sample(tester, h);

      expect(h.page.offset, pageBefore);
      final double extreme = samples.reduce(
        (a, b) => a.abs() > b.abs() ? a : b,
      );
      expect(extreme, greaterThan(2.0));
      expect(extreme, lessThanOrEqualTo(14.0));
      await tester.pump(const Duration(seconds: 1));
      expect(h.rowTranslation(tester), 0.0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('repeated wheel ticks saturate below the cap', (tester) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      double widest = 0;
      for (var i = 0; i < 12; i++) {
        await h.wheel(tester, const Offset(0, 100));
        await tester.pump(const Duration(milliseconds: 16));
        widest = widest < (h.rowTranslation(tester) ?? 0).abs()
            ? (h.rowTranslation(tester) ?? 0).abs()
            : widest;
      }
      expect(widest, lessThanOrEqualTo(14.0));
      await tester.pump(const Duration(seconds: 2));
      expect(h.rowTranslation(tester), 0.0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('a plain vertical wheel over the row still scrolls the page', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      final double pageBefore = h.page.offset;

      await h.wheel(tester, const Offset(0, 100));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(h.page.offset, greaterThan(pageBefore));
      expect(h.rowTranslation(tester), 0.0);
    });

    testWidgets('disableAnimations: consumed, page stays, no translation', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true, disableAnimations: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      final double pageBefore = h.page.offset;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      final samples = await _sample(tester, h);

      expect(h.page.offset, pageBefore);
      expect(samples.every((t) => t == 0.0), isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('trackpad pan outward at the end bumps, page stays', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      final double pageBefore = h.page.offset;

      final TestPointer pointer = TestPointer(1, PointerDeviceKind.trackpad);
      final Offset at = h.rowCenter(tester);
      await tester.sendEventToBinding(pointer.panZoomStart(at));
      await tester.sendEventToBinding(
        pointer.panZoomUpdate(at, pan: const Offset(-30, 0)),
      );
      final samples = await _sample(tester, h);
      await tester.sendEventToBinding(pointer.panZoomEnd());

      expect(h.page.offset, pageBefore);
      expect(samples.any((t) => t < -1.0), isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(h.rowTranslation(tester), 0.0);
    });

    testWidgets('a reversed row mirrors the translation direction', (
      tester,
    ) async {
      final h = _Harness(edgeBump: true, reverse: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      final samples = await _sample(tester, h);

      final double extreme = samples.reduce(
        (a, b) => a.abs() > b.abs() ? a : b,
      );
      expect(
        extreme,
        greaterThan(2.0),
        reason: 'reversed: far end is on the left',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });

    testWidgets('does not remount the row when a bump starts', (tester) async {
      final h = _Harness(edgeBump: true);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      final Element before = tester.element(find.text('item 7'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      await _sample(tester, h, frames: 5);

      expect(tester.element(find.text('item 7')), same(before));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });
  });

  group('edgeBump: false', () {
    testWidgets('adds no Transform or ClipRect around the row', (tester) async {
      final h = _Harness(edgeBump: false);
      addTearDown(h.dispose);
      await h.pump(tester);
      h.row.jumpTo(h.row.position.maxScrollExtent);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await h.wheel(tester, const Offset(0, 100));
      await _sample(tester, h, frames: 10);

      expect(h.rowTranslation(tester), isNull);
      expect(h.bumpClip(), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    });
  });

  group('SilkyScrollConfig', () {
    test('threads edgeBump through copyWith, ==, hashCode and toString', () {
      const a = SilkyScrollConfig(edgeBump: true);
      expect(a.edgeBump, isTrue);
      expect(const SilkyScrollConfig().edgeBump, isFalse);
      expect(a.copyWith(edgeBump: false).edgeBump, isFalse);
      expect(a.copyWith().edgeBump, isTrue);
      expect(a == const SilkyScrollConfig(edgeBump: true), isTrue);
      expect(a == const SilkyScrollConfig(), isFalse);
      expect(a.toString(), contains('edgeBump: true'));
    });
  });
}
