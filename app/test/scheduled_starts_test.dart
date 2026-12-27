/// A scheduled tile turns live by itself once the stream has started (todo 121).
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/scheduled_starts.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/domain/video_detail.dart';

void main() {
  late DateTime now;
  late List<String> asked;
  late List<VideoItem> changed;
  late VideoDetail Function(String id) answer;
  late ScheduledStarts starts;
  late ScheduledStarts waiting;

  final begins = DateTime(2026, 12, 23, 20);

  VideoItem tile(String id, DateTime? at, {int? length}) => VideoItem(
        kind: 'video',
        id: id,
        title: id,
        channelName: 'Channel',
        thumbnailUrl: '',
        isLive: false,
        durationSeconds: length,
        viewCountText: '12 waiting',
        premiereAtMs: at?.millisecondsSinceEpoch,
        canWatchLater: true,
        canAddToQueue: true,
      );
  VideoDetail detail(String id, {bool isLive = false, DateTime? at, int? length}) => VideoDetail(
        id: id,
        title: id,
        description: '',
        channelName: 'Channel',
        isLive: isLive,
        isSubscribed: false,
        myRating: VideoRating.none,
        durationSeconds: length,
        viewCountText: '340 watching now',
        premiereAtMs: at?.millisecondsSinceEpoch,
      );

  setUp(() {
    now = DateTime(2026, 12, 23, 19);
    asked = [];
    changed = [];
    answer = (id) => detail(id, isLive: true);
    starts = ScheduledStarts(
      now: () => now,
      lookUp: (id) async {
        asked.add(id);
        return answer(id);
      },
      onChanged: changed.add,
    );
    waiting = ScheduledStarts(now: () => now, lookUp: starts.lookUp, onChanged: changed.add, pace: ScheduledStarts.waitingPace);
  });

  /// The timers' clock and the wall clock, moved together.
  Future<void> pass(WidgetTester tester, Duration time) async {
    const step = Duration(seconds: 5);
    for (var gone = Duration.zero; gone < time; gone += step) {
      now = now.add(step);
      await tester.pump(step);
    }
  }

  Future<void> finish(WidgetTester tester) async {
    starts.dispose();
    waiting.dispose();
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets('nothing is asked before the start, and once after it the tile is live', (tester) async {
    starts.watch([tile('a', begins), tile('ordinary', null, length: 600)]);
    await pass(tester, const Duration(minutes: 59));
    expect(asked, isEmpty, reason: 'one look at the start, not a poll');

    await pass(tester, const Duration(minutes: 2));
    expect(asked, ['a']);
    expect(changed.single.isLive, isTrue);
    expect(changed.single.premiereAtMs, isNull);
    expect(changed.single.viewCountText, '340 watching now');

    await pass(tester, const Duration(hours: 1));
    expect(asked, ['a']);
    await finish(tester);
  });

  testWidgets('a late host is waited for, and then given up on', (tester) async {
    answer = (id) => detail(id, at: begins);
    starts.watch([tile('a', begins)]);
    await pass(tester, const Duration(hours: 1, minutes: 3));
    expect(asked.length, greaterThan(1));
    expect(changed, isEmpty);

    answer = (id) => detail(id, isLive: true);
    await pass(tester, const Duration(minutes: 5));
    expect(changed.single.isLive, isTrue);

    asked.clear();
    answer = (id) => detail(id, at: begins);
    starts.watch([tile('b', begins)]);
    await pass(tester, const Duration(hours: 3));
    expect(asked, hasLength(ScheduledStarts.lateRetries.length + 1));
    await finish(tester);
  });

  testWidgets('a start that was moved is followed to its new time', (tester) async {
    final later = begins.add(const Duration(hours: 2));
    answer = (id) => detail(id, at: later);
    starts.watch([tile('a', begins)]);
    await pass(tester, const Duration(hours: 1, minutes: 1));
    expect(changed.single.premiereAtMs, later.millisecondsSinceEpoch);

    answer = (id) => detail(id, isLive: true);
    await pass(tester, const Duration(hours: 1, minutes: 50));
    expect(asked, hasLength(1));
    await pass(tester, const Duration(minutes: 15));
    expect(changed.last.isLive, isTrue);
    await finish(tester);
  });

  testWidgets('an answer with neither a time nor a length is not a start', (tester) async {
    answer = (id) => detail(id);
    starts.watch([tile('a', begins)]);
    await pass(tester, const Duration(hours: 1, minutes: 1));
    expect(asked, isNotEmpty);
    expect(changed, isEmpty);

    answer = (id) => detail(id, length: 900);
    await pass(tester, const Duration(minutes: 5));
    expect(changed.single.durationSeconds, 900);
    expect(changed.single.isLive, isFalse);
    await finish(tester);
  });

  testWidgets('the wall clock decides, not the timer: a computer that slept asks on waking', (tester) async {
    starts.watch([tile('a', begins)]);
    now = begins.add(const Duration(hours: 5)); // asleep; no timer ran
    // MUTATION: one timer for the whole wait and this is an hour late.
    await tester.pump(const Duration(minutes: 5));
    await tester.pump();
    expect(changed.single.isLive, isTrue);
    await finish(tester);
  });

  testWidgets('one that is late already is not asked about at once, on a list or on the waiting screen', (tester) async {
    now = begins.add(const Duration(minutes: 1));
    answer = (id) => detail(id, at: begins);
    starts.watch([tile('list', begins)]);
    waiting.watch([tile('screen', begins)]);
    // MUTATION: make it due at its start, which has passed, and an answer that disagrees with the open
    // is asked for again and again with no pause.
    await pass(tester, const Duration(seconds: 10));
    expect(asked, isEmpty);
    await pass(tester, const Duration(seconds: 25));
    expect(asked, containsAll(['list', 'screen']));
    await finish(tester);
  });

  testWidgets('the waiting screen sees a host who goes on early', (tester) async {
    answer = (id) => detail(id, isLive: !now.isBefore(begins.subtract(const Duration(minutes: 12))), at: begins);
    waiting.watch([tile('a', begins)]);
    await pass(tester, const Duration(minutes: 48));
    expect(changed, isEmpty);
    // MUTATION: the list's pace here, and nothing is asked until the announced time.
    await pass(tester, const Duration(seconds: 40));
    expect(changed.single.isLive, isTrue);
    await finish(tester);
  });

  testWidgets('and a start that was moved, before the old one comes', (tester) async {
    final later = begins.add(const Duration(minutes: 25));
    answer = (id) => detail(id, at: later);
    waiting.watch([tile('a', begins)]);
    await pass(tester, const Duration(minutes: 5));
    expect(changed.single.premiereAtMs, later.millisecondsSinceEpoch);
    await finish(tester);
  });

  testWidgets('it asks often around the start and stays well under what YouTube throttles at', (tester) async {
    answer = (id) => detail(id, at: begins);
    now = begins.subtract(const Duration(minutes: 30));
    waiting.watch([tile('a', begins)]);
    await pass(tester, const Duration(minutes: 30));
    final before = asked.length;
    await pass(tester, const Duration(minutes: 5));
    expect(asked.length - before, 20, reason: 'every 15 s for the first five minutes');
    await pass(tester, const Duration(minutes: 25));
    expect(asked.length, lessThan(120), reason: 'F20: about 180 an hour');
    await finish(tester);
  });

  testWidgets('a tile that gives its start only in words is looked up for it once, then followed', (tester) async {
    answer = (id) => detail(id, at: begins);
    starts.watch([tile('words', null)]);
    await pass(tester, const Duration(minutes: 59));
    expect(asked, ['words']);
    expect(changed, isEmpty, reason: 'the tile says it already, in its own words');

    // A refreshed list has the same tile, and what was learnt still holds.
    starts.watch([tile('words', null)]);
    answer = (id) => detail(id, isLive: true);
    // MUTATION: follow only tiles that have `premiereAtMs`, and the Subscriptions page never changes.
    await pass(tester, const Duration(minutes: 2));
    expect(asked, ['words', 'words']);
    expect(changed.single.isLive, isTrue);
    await finish(tester);
  });

  testWidgets('and one that is just missing its length is left as it is', (tester) async {
    answer = (id) => detail(id, length: 900);
    starts.watch([tile('ordinary', null)]);
    await pass(tester, const Duration(hours: 2));
    expect(asked, ['ordinary']);
    expect(changed, isEmpty);
    await finish(tester);
  });

  testWidgets('and is looked up again with the next list when that failed', (tester) async {
    answer = (id) => throw StateError('offline');
    starts.watch([tile('words', null)]);
    await pass(tester, const Duration(minutes: 5));
    expect(asked, ['words']);

    answer = (id) => detail(id, isLive: true);
    starts.watch([tile('words', null)]);
    await pass(tester, const Duration(minutes: 1));
    expect(changed.single.isLive, isTrue);
    await finish(tester);
  });

  testWidgets('a layout whose lengths are not read is not a page of scheduled streams', (tester) async {
    starts.watch([for (var i = 0; i < 30; i++) tile('v$i', null)]);
    await pass(tester, const Duration(minutes: 5));
    // MUTATION: look them up all the same, and every page opened costs ten requests.
    expect(asked, isEmpty);
    await finish(tester);
  });

  testWidgets('but a channel\'s Live tab can be full of them, and its next one is the last', (tester) async {
    answer = (id) => detail(id, at: begins);
    starts.watch([for (var i = 0; i < 20; i++) tile('v$i', null), tile('over', null, length: 600)], liveTab: true);
    await pass(tester, const Duration(minutes: 1));
    // MUTATION: treat it like a feed, which looks up none of so many, or begin with the furthest away.
    expect(asked, [for (var i = 19; i >= 10; i--) 'v$i']);
    await finish(tester);
  });

  testWidgets('many of them on one page are not a burst of requests', (tester) async {
    answer = (id) => detail(id, at: begins);
    final page = [for (var i = 0; i < 60; i++) tile('v$i', null, length: i.isEven ? 600 : null)];
    starts.watch(page.take(59));
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(asked.length, lessThanOrEqualTo(2));
    await pass(tester, const Duration(minutes: 1));
    expect(asked, hasLength(ScheduledStarts.mostLookUps));
    await finish(tester);
  });

  testWidgets('a tile that left the list is not asked about', (tester) async {
    starts.watch([tile('a', begins)]);
    starts.watch([tile('b', null, length: 600)]);
    await pass(tester, const Duration(hours: 2));
    expect(asked, isEmpty);
    await finish(tester);
  });
}
