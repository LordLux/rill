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

  final begins = DateTime(2026, 12, 23, 20);

  VideoItem tile(String id, DateTime? at) => VideoItem(
        kind: 'video',
        id: id,
        title: id,
        channelName: 'Channel',
        thumbnailUrl: '',
        isLive: false,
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
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets('nothing is asked before the start, and once after it the tile is live', (tester) async {
    starts.watch([tile('a', begins), tile('ordinary', null)]);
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

  testWidgets('a tile that left the list is not asked about', (tester) async {
    starts.watch([tile('a', begins)]);
    starts.watch([tile('b', null)]);
    await pass(tester, const Duration(hours: 2));
    expect(asked, isEmpty);
    await finish(tester);
  });
}
