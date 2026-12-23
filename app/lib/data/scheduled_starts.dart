import 'dart:async';

import '../domain/feed_item.dart';
import '../domain/video_detail.dart';

/// Asks again about scheduled videos once their start time comes (todo 121).
///
/// A list is fetched before the start and nothing re-reads it, so its tile went on saying
/// "Scheduled for…" over a stream that was on. This holds **one** timer for the soonest of the
/// videos it was given, looks that video up when it is due, and hands back the tile it is now.
/// A host is often late, so a video that has not started is asked about again after each of
/// [lateRetries], and then left alone.
class ScheduledStarts {
  ScheduledStarts({required this.lookUp, required this.onChanged, DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// `video.info`: a read, never a watch.
  final Future<VideoDetail> Function(String videoId) lookUp;

  /// The tile as it is now: live, already over, or moved to another time.
  final void Function(VideoItem item) onChanged;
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

  /// The longest one timer runs. A timer does not count the time the computer slept, so the
  /// clock is looked at again at least this often; nothing is requested.
  static const Duration _longestWait = Duration(minutes: 5);

  final Map<String, _Scheduled> _waiting = {};
  Timer? _timer;
  bool _disposed = false;

  /// Follow the scheduled videos among [items], and stop following the rest.
  void watch(Iterable<VideoItem> items) {
    if (_disposed) return;
    final scheduled = {for (final item in items) if (item.premiereAtMs != null) item.id: item};
    _waiting.removeWhere((id, _) => !scheduled.containsKey(id));
    for (final item in scheduled.values) {
      final known = _waiting[item.id];
      if (known != null && known.item.premiereAtMs == item.premiereAtMs) {
        known.item = item;
      } else {
        _waiting[item.id] = _Scheduled(item, _dueFor(item.premiereAtMs!));
      }
    }
    _arm();
  }

  DateTime _dueFor(int premiereAtMs) => DateTime.fromMillisecondsSinceEpoch(premiereAtMs).add(startGrace);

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

    final next = detail == null ? null : _changed(entry.item, detail);
    if (next == null) {
      entry.due = entry.asked < lateRetries.length ? _now().add(lateRetries[entry.asked]) : null;
      entry.asked++;
    } else if (next.premiereAtMs == null) {
      _waiting.remove(next.id);
    } else {
      _waiting[next.id] = _Scheduled(next, _dueFor(next.premiereAtMs!));
    }
    _arm();
    if (next != null) onChanged(next);
  }

  /// [item] as [detail] says it is now, or null when it is still waiting to start.
  VideoItem? _changed(VideoItem item, VideoDetail detail) {
    if (detail.isLive) {
      return item.copyWith(
        isLive: true,
        premiereAtMs: null,
        durationSeconds: null,
        viewCountText: detail.viewCountText,
        publishedText: null,
      );
    }
    final at = detail.premiereAtMs;
    if (at != null) return at > _now().millisecondsSinceEpoch && at != item.premiereAtMs ? item.copyWith(premiereAtMs: at) : null;
    // Neither scheduled nor live. A length says it has been and gone; without one nothing is
    // known, because the half of the answer that carries the time can be missing.
    final length = detail.durationSeconds;
    if (length == null || length <= 0) return null;
    return item.copyWith(
      premiereAtMs: null,
      durationSeconds: length,
      viewCountText: detail.viewCountText,
      publishedText: detail.publishedText,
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
  _Scheduled(this.item, this.due);

  VideoItem item;

  /// When to ask next; null once it has been asked about enough.
  DateTime? due;
  int asked = 0;
  bool asking = false;
}
