/// How far behind live a stream is, from positions and a clock (issue #58).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/playback/live_edge.dart';

void main() {
  late DateTime now;
  late LiveEdge edge;
  Duration position = Duration.zero;

  setUp(() {
    now = DateTime(2026, 12, 23, 8);
    position = Duration.zero;
    edge = LiveEdge(now: () => now);
  });

  /// [seconds] of ordinary playback, with a position event every quarter of a second.
  void play(int seconds) {
    for (var i = 0; i < seconds * 4; i++) {
      now = now.add(const Duration(milliseconds: 250));
      position += const Duration(milliseconds: 250);
      edge.onPosition(position);
    }
  }

  void wait(int seconds) => now = now.add(Duration(seconds: seconds));

  test('a stream that keeps up is live, however long it plays', () {
    play(600);
    expect(edge.lag, Duration.zero);
    expect(edge.isBehind, isFalse);
  });

  test('a pause falls behind while it lasts, and playing on keeps the distance', () {
    play(20);
    wait(13);
    // MUTATION: measure from the last event instead of from now and this reads zero.
    expect(edge.lag, const Duration(seconds: 13));
    expect(edge.isBehind, isTrue);
    play(60);
    expect(edge.lag.inMilliseconds, closeTo(13000, 300));
  });

  test('buffering while it starts is not falling behind; buffering later is', () {
    play(1);
    wait(3);
    play(10);
    expect(edge.isBehind, isFalse);
    wait(4);
    play(10);
    expect(edge.lag.inMilliseconds, closeTo(4000, 300));
  });

  test('a seek back counts, and a new open is live again', () {
    play(60);
    edge.seeked();
    position -= const Duration(seconds: 20);
    edge.onPosition(position);
    play(10);
    expect(edge.lag.inMilliseconds, closeTo(20000, 300));
    edge.reset();
    expect(edge.lag, Duration.zero);
    position = Duration.zero;
    play(10);
    expect(edge.isBehind, isFalse);
  });

  test("the broadcaster's clock restarting changes nothing", () {
    play(60);
    wait(30);
    play(10);
    final before = edge.lag;
    // MUTATION: drop the jump handling and the first reads live, the second 40 minutes behind.
    position += const Duration(minutes: 40);
    edge.onPosition(position);
    play(5);
    expect(edge.lag.inMilliseconds, closeTo(before.inMilliseconds, 300));
    position = const Duration(seconds: 1);
    edge.onPosition(position);
    play(5);
    expect(edge.lag.inMilliseconds, closeTo(before.inMilliseconds, 300));
  });

  test('opened paused, it falls behind though no position ever arrives', () {
    edge.openedPaused(Duration.zero);
    wait(90);
    expect(edge.lag, const Duration(seconds: 90));
    play(10);
    expect(edge.lag.inMilliseconds, closeTo(90000, 300));
  });
}
