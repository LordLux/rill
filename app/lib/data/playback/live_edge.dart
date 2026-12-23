/// How far behind live a live stream is playing (issue #58).
///
/// **Measured against the clock, because mpv cannot say.** Its `duration` for a live stream is how
/// much it has read so far: it stops when the cache is full, so after a minute paused it reads
/// "10 s behind" for ever (measured 2026-12-23, `architecture.md` F69). A stream that is keeping up
/// advances one second per second, so `now − position` stays put; whatever it has grown by since
/// the open is time lost to a pause, a seek back or rebuffering.
///
/// "Live" is where the open started, which is some 15 s behind the broadcast (the player starts a
/// few segments back so it has something to buffer), and that is what YouTube calls live too.
class LiveEdge {
  LiveEdge({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Under this, a stream counts as live: a hiccup is not worth a clock.
  static const Duration threshold = Duration(milliseconds: 1500);

  /// Buffering this soon after playback starts belongs to the start, not to the viewer.
  static const Duration _settling = Duration(seconds: 5);

  /// How long after a seek a jump in the position is that seek's.
  static const Duration _seekWindow = Duration(seconds: 3);

  /// The wall-clock time position zero went out, for a viewer who is live.
  DateTime? _anchor;
  DateTime? _startedAt;
  DateTime? _seekedAt;
  DateTime? _lastAt;
  Duration _position = Duration.zero;

  /// A different media, or the same stream opened again.
  void reset() {
    _anchor = null;
    _startedAt = null;
    _seekedAt = null;
    _lastAt = null;
    _position = Duration.zero;
  }

  /// The stream is open and **paused**: it falls behind from now, though no position arrives.
  void openedPaused(Duration position) {
    if (_anchor != null) return;
    _position = position;
    _lastAt = _now();
    _startedAt = DateTime.fromMillisecondsSinceEpoch(0);
    _anchor = _lastAt!.subtract(position);
  }

  /// The app is about to seek, so the jump that follows is a real move.
  void seeked() => _seekedAt = _now();

  void onPosition(Duration position) {
    final now = _now();
    final before = _position;
    final elapsed = _lastAt == null ? Duration.zero : now.difference(_lastAt!);
    _position = position;
    _lastAt = now;

    if (_anchor == null) {
      // Zero is what an open resets to, not a frame.
      if (position <= Duration.zero) return;
      _startedAt = now;
      _anchor = now.subtract(position);
      return;
    }
    final asIfLive = now.subtract(position);
    if (now.difference(_startedAt!) < _settling) {
      _anchor = asIfLive;
      return;
    }
    // A jump nobody asked for is the broadcaster's timestamps restarting (an advert break), and
    // moves the picture by nothing: the distance behind stays what it was.
    final moved = position - before;
    final seekedAt = _seekedAt;
    final ours = seekedAt != null && now.difference(seekedAt) < _seekWindow;
    if (!ours && (moved < const Duration(seconds: -1) || moved > elapsed + const Duration(seconds: 3))) {
      _anchor = _anchor!.subtract(moved - elapsed);
    }
    // Nearer than the open started: that is the new "live", never a negative distance.
    if (asIfLive.isBefore(_anchor!)) _anchor = asIfLive;
  }

  /// Zero when live, and before the stream has started.
  Duration get lag {
    final anchor = _anchor;
    if (anchor == null) return Duration.zero;
    final lag = _now().difference(anchor) - _position;
    return lag.isNegative ? Duration.zero : lag;
  }

  bool get isBehind => lag >= threshold;
}
