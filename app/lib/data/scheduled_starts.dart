import 'dart:async';
import 'dart:math';

import '../domain/feed_item.dart';
import '../domain/video_detail.dart';
import 'rpc/client.dart';

/// How long to wait before looking at a scheduled video again. [late] is how long ago its announced
/// start was, negative before it; [asked] is how many looks found it still waiting. Null stops looking.
typedef StartPace = Duration? Function(Duration late, int asked);

/// `video.info`: a read, never a watch.
Future<VideoDetail> lookUpVideo(String videoId) async =>
    VideoDetail.fromJson(await RpcClient.instance.call('video.info', {'videoId': videoId}) as Map<String, dynamic>);

/// Asks again about scheduled videos around their start time (todo 121).
///
/// A list is fetched before the start and nothing re-reads it, so its tile went on saying
/// "Scheduled for…" over a stream that was on. This holds **one** timer for the soonest of the
/// videos it was given, looks that video up when [pace] says to, and hands back the tile it is now.
///
/// A tile of the newer kind gives its start only in words, so it is first looked up for the time.
class ScheduledStarts {
  ScheduledStarts({this.lookUp = lookUpVideo, required this.onChanged, StartPace? pace, DateTime Function()? now})
      : pace = pace ?? listPace,
        _now = now ?? DateTime.now;

  final Future<VideoDetail> Function(String videoId) lookUp;

  /// The tile as it is now: live, already over, or moved to another time.
  final void Function(VideoItem item) onChanged;
  final StartPace pace;
  final DateTime Function() _now;

  /// YouTube flips a stream over a few seconds after its host does.
  static const Duration startGrace = Duration(seconds: 10);

  static const List<Duration> lateRetries = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 10),
    Duration(minutes: 20),
  ];

  /// A list's: one look just after the start and, because a host is often late, six more over about
  /// 40 minutes. A video that is late already was fetched a moment ago, so it waits like one just
  /// asked about; asking at once is a loop with no pause in it when two answers disagree.
  ///
  /// Mutable, like [waitingPace], only so a test need not wait for it.
  static StartPace listPace = (late, asked) {
    if (late < startGrace) return startGrace - late;
    return asked <= lateRetries.length ? lateRetries[max(asked, 1) - 1] : null;
  };

  /// The waiting screen's, where someone is sitting in front of it. It looks before the start as well,
  /// because a host can go on early or move it.
  ///
  /// A twentieth of the distance to the announced start: every 15 s around it, which is YouTube's own
  /// `pollDelayMs` (F70), and every 5 minutes at the most. That is some 70 looks in the first
  /// hour after it, and anonymous calls are throttled at about 180 an hour (F20).
  static StartPace waitingPace = (late, _) {
    const least = Duration(seconds: 15);
    const most = Duration(minutes: 5);
    final wait = late.abs() ~/ 20;
    return wait < least ? least : (wait > most ? most : wait);
  };

  /// How many tiles of one page are looked up for their start, and how far apart.
  static const int mostLookUps = 10;
  static const Duration lookUpGap = Duration(milliseconds: 500);

  /// The longest one timer runs. A timer does not count the time the computer slept, so the
  /// clock is looked at again at least this often; nothing is requested.
  static const Duration _longestWait = Duration(minutes: 5);

  final Map<String, _Scheduled> _waiting = {};
  Timer? _timer;
  bool _disposed = false;

  /// Whether [item] looks scheduled and does not say for when. Nothing on the newer kind of tile marks
  /// it, but every other video has a length: of 1 037 recorded tiles four had none and were not live,
  /// one of them scheduled (F70).
  static bool _startUnknown(VideoItem item) =>
      item.premiereAtMs == null && item.durationSeconds == null && !item.isLive && !item.isShort && !item.isPromoted;

  /// Follow the scheduled videos among [items], and stop following the rest.
  ///
  /// [liveTab]: they are a channel's Live tab. Most of one can be scheduled, and the next to start is
  /// the last of those (F70).
  void watch(Iterable<VideoItem> items, {bool liveTab = false}) {
    if (_disposed) return;
    final scheduled = {for (final item in items) if (item.premiereAtMs != null || _startUnknown(item)) item.id: item};
    _waiting.removeWhere((id, _) => !scheduled.containsKey(id));
    // Most of any other long list without a length is a layout whose lengths are not read, not scheduled streams.
    final unknown = items.where(_startUnknown).length;
    var lookUps = !liveTab && unknown > mostLookUps && unknown * 2 > items.length ? mostLookUps : 0;
    for (final item in liveTab ? scheduled.values.toList().reversed : scheduled.values) {
      final known = _waiting[item.id];
      if (known != null && known.item.premiereAtMs == item.premiereAtMs) {
        known.item = item;
      } else if (item.premiereAtMs != null) {
        _waiting[item.id] = _plan(_Scheduled(item));
      } else if (lookUps < mostLookUps) {
        _waiting[item.id] = _Scheduled(item)..due = _now().add(lookUpGap * ++lookUps);
      }
    }
    _arm();
  }

  _Scheduled _plan(_Scheduled entry) {
    final at = entry.at;
    final now = _now();
    final wait = at == null ? null : pace(now.difference(DateTime.fromMillisecondsSinceEpoch(at)), entry.asked);
    return entry..due = wait == null ? null : now.add(wait);
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    DateTime? soonest;
    for (final entry in _waiting.values) {
      final due = entry.due;
      if (due != null && !entry.asking && (soonest == null || due.isBefore(soonest))) soonest = due;
    }
    if (soonest == null) return;
    var wait = soonest.difference(_now());
    if (wait.isNegative) wait = Duration.zero;
    _timer = Timer(wait > _longestWait ? _longestWait : wait, _onTimer);
  }

  void _onTimer() {
    final now = _now();
    for (final entry in _waiting.values.toList()) {
      final due = entry.due;
      if (due != null && !entry.asking && !due.isAfter(now)) unawaited(_ask(entry));
    }
    _arm();
  }

  Future<void> _ask(_Scheduled entry) async {
    entry.asking = true;
    VideoDetail? detail;
    try {
      detail = await lookUp(entry.item.id);
    } on Object {
      // No answer is a reason to ask again later, like "not yet".
    }
    entry.asking = false;
    // The list moved on while this was being asked.
    if (_disposed || !identical(_waiting[entry.item.id], entry)) return;
    // Still no start for it. It is looked up again when the list is next read.
    if (detail == null && entry.at == null) {
      _waiting.remove(entry.item.id);
      return;
    }

    final next = detail == null ? null : _changed(entry, detail);
    if (next == null) {
      // Looked up for its start. Without one it is an ordinary video, and is left alone.
      if (entry.at == null) {
        entry.at = detail?.premiereAtMs;
      } else {
        entry.asked++;
      }
      _plan(entry);
    } else if (next.premiereAtMs == null) {
      _waiting.remove(next.id);
    } else {
      _waiting[next.id] = _plan(_Scheduled(next));
    }
    _arm();
    if (next != null) onChanged(next);
  }

  /// The tile as [detail] says it is now, or null when it is still waiting to start.
  VideoItem? _changed(_Scheduled entry, VideoDetail detail) {
    final item = entry.item;
    if (detail.isLive) {
      return item.copyWith(
        isLive: true,
        premiereAtMs: null,
        durationSeconds: null,
        viewCountText: detail.viewCountText,
        publishedText: null,
        badges: const [], // "Upcoming"
      );
    }
    final known = entry.at;
    if (known == null) return null;
    final at = detail.premiereAtMs;
    if (at != null) {
      // The words on the newer kind of tile are the old time.
      return at > _now().millisecondsSinceEpoch && at != known ? item.copyWith(premiereAtMs: at, publishedText: null) : null;
    }
    // Neither scheduled nor live. A length says it has been and gone; without one nothing is
    // known, because the half of the answer that carries the time can be missing.
    final length = detail.durationSeconds;
    if (length == null || length <= 0) return null;
    return item.copyWith(
      premiereAtMs: null,
      durationSeconds: length,
      viewCountText: detail.viewCountText,
      publishedText: detail.publishedText,
      badges: const [],
    );
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _waiting.clear();
  }
}

class _Scheduled {
  _Scheduled(this.item) : at = item.premiereAtMs;

  VideoItem item;

  /// The announced start; null until it has been looked up, on a tile that gives it only in words.
  int? at;

  /// When to ask next; null once it has been asked about enough.
  DateTime? due;
  int asked = 0;
  bool asking = false;
}
