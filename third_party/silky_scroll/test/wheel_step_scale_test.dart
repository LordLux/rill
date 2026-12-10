import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silky_scroll/silky_scroll.dart';

/// The global manager remembers consumed events by timestamp, so they keep increasing.
int _tick = 1000000;

/// Where a vertical list settles after one wheel tick of [delta].
Future<double> _settleAfterTick(WidgetTester tester, double delta) async {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SilkyListView(
          key: UniqueKey(),
          controller: controller,
          children: [for (var i = 0; i < 40; i++) SizedBox(height: 200, child: Text('row $i'))],
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.sendEventToBinding(
    PointerScrollEvent(
      timeStamp: Duration(milliseconds: 16 * ++_tick),
      kind: PointerDeviceKind.mouse,
      position: tester.getCenter(find.text('row 1')),
      scrollDelta: Offset(0, delta),
    ),
  );
  for (var i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  return controller.offset;
}

void main() {
  tearDown(() => SilkyScrollGlobalManager.instance.wheelStepScale = 1);

  testWidgets('wheelStepScale multiplies every wheel tick', (tester) async {
    final plain = await _settleAfterTick(tester, 100);
    expect(plain, closeTo(100, 0.5));

    SilkyScrollGlobalManager.instance.wheelStepScale = 1.5;
    final scaled = await _settleAfterTick(tester, 100);
    expect(scaled, closeTo(150, 0.5));
  });
}
