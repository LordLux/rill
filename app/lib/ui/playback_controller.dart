import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:meta/meta.dart';

import '../data/playback/engine.dart';
import '../data/playback/live_edge.dart';
import '../data/redact.dart';
import '../data/rpc/client.dart';
import '../data/scheduled_starts.dart';
import '../domain/feed_item.dart';
import '../domain/playback_source.dart';
import '../domain/video_detail.dart';
import 'audio_mode_controller.dart';
import 'queue_controller.dart';
import 'video_info.dart';

/// The engine, as a provider so tests can put a fake in its place.
///
/// Overridden in `main.dart` with the real [MediaKitEngine]; the default throws
/// rather than constructing one, because a `Player()` built inside a widget test
/// would try to load libmpv and take the suite down with it.
final playbackEngineProvider = Provider<PlaybackEngine>((ref) {
  throw UnimplementedError(
    'playbackEngineProvider must be overridden — with MediaKitEngine in the app, '
    'with a fake in tests.',
  );
});

/// What the sleep timer needs from the controller, kept out of both so neither depends on the other
/// (Task 38, `architecture.md` §2.18). The controller writes to it and the timer reads it.
class PlaybackSignals {
  /// Asked at a **real** ending, the point where autoplay would advance — after
  /// `PlaybackController._endedShort` has ruled out a dropped read, and never on a recovery reopen.
  /// True keeps the queue where it is: the asker has paused instead.
  bool Function()? holdAtRealEnding;

  /// Every seek the viewer made, as its target. Every seek in the app goes through
  /// [PlaybackController.seek], so this is the one place to hear about them.
  final StreamController<Duration> _seeks = StreamController<Duration>.broadcast(sync: true);
  Stream<Duration> get seeks => _seeks.stream;

  void dispose() {
    unawaited(_seeks.close());
  }
}

final playbackSignalsProvider = Provider<PlaybackSignals>((ref) {
  final signals = PlaybackSignals();
  ref.onDispose(signals.dispose);
  return signals;
});

/// Where the video is, while the engine cannot say.
///
/// **One object, not two nullable fields** (architecture §2.7): holding only the
/// position collapses the scrubber's range to 1 ms and pins the thumb to the far
/// right until the real duration arrives.
@immutable
class PlaybackHold {
  const PlaybackHold({required this.position, required this.duration});

  final Duration position;

  /// The same video's duration, which a switch does not change — so this is the
  /// value from before the reopen, held until the engine reports it again.
  final Duration duration;

  /// The user scrubbed or pressed a seek key while the hold is up. The duration
  /// is unaffected: it is the same video.
  PlaybackHold at(Duration position) =>
      PlaybackHold(position: position, duration: duration);

  @override
  bool operator ==(Object other) =>
      other is PlaybackHold && other.position == position && other.duration == duration;

  @override
  int get hashCode => Object.hash(position, duration);

  @override
  String toString() => 'PlaybackHold($position of $duration)';
}

enum TrailerStage {
  /// Not on the player: the thumbnail, with a button that plays it.
  ready,

  /// On its way to the player, with no picture yet. Still the thumbnail.
  opening,
  onScreen,
}

/// The host's trailer for a video that has not started (`architecture.md` F70).
///
/// **It never becomes the video.** [PlaybackState.item], `source` and `sessionId` go on being the
/// scheduled video's, and that is what keeps it out of the history, the queue, the saved session and
/// the page's title.
@immutable
class PremiereTrailer {
  const PremiereTrailer({required this.videoId, this.stage = TrailerStage.ready, this.muted = true});

  final String videoId;
  final TrailerStage stage;

  /// Silent until the viewer turns its sound on, because it starts by itself. Their own volume does
  /// not move, and the video itself opens with sound.
  final bool muted;

  bool get isOnPlayer => stage != TrailerStage.ready;

  PremiereTrailer copyWith({TrailerStage? stage, bool? muted}) =>
      PremiereTrailer(videoId: videoId, stage: stage ?? this.stage, muted: muted ?? this.muted);

  @override
  bool operator ==(Object other) =>
      other is PremiereTrailer && other.videoId == videoId && other.stage == stage && other.muted == muted;

  @override
  int get hashCode => Object.hash(videoId, stage, muted);

  @override
  String toString() => 'PremiereTrailer($videoId, ${stage.name}${muted ? ', muted' : ''})';
}

class PlaybackState {
  const PlaybackState({
    this.item,
    this.source,
    this.variant,
    this.sessionId,
    this.isLoading = false,
    this.wantPlaying = true,
    this.preferredHeight,
    this.isSwitchingQuality = false,
    this.isSwitchingTrack = false,
    this.isRestoringVideo = false,
    this.audioMissing = false,
    this.switchingAudioTrackId,
    this.isSwitchingAudio = false,
    this.qualityAfterAudioSwitch,
    this.hold,
    this.error,
    this.errorCode,
    this.errorRetry,
    this.reportError,
    this.trailer,
  });

  /// What is loaded, or loading. Null when nothing has ever played.
  final VideoItem? item;
  final PlaybackSource? source;

  /// The rung of `variants[]` currently open — what the quality menu ticks.
  ///
  /// Not `source.best`: that is always `variants[0]`, and the whole point of
  /// this task is that the client stopped being obliged to take it.
  final PlaybackVariant? variant;

  final String? sessionId;
  final bool isLoading;

  /// What the viewer wants while [isLoading]: false once they pressed pause,
  /// so the video opens paused on its first frame. The play button shows this,
  /// not the engine's state, for as long as the open is in flight (todo 98).
  final bool wantPlaying;

  /// The height the viewer last chose, for the quality menu to mark while a video is
  /// still opening and has no ladder to mark (todo 98). Null until something is chosen.
  final int? preferredHeight;

  /// A quality change in flight. Distinct from [isLoading] because it must not
  /// draw the "opening a video" spinner over a video that is already playing.
  final bool isSwitchingQuality;

  /// A quality change done in place, as an added video track (todo 103). The old picture keeps
  /// showing and the sound holds for the second or two it takes, so there is no cover: this is
  /// only what the quality button and menu show as busy. See [isChangingQuality].
  final bool isSwitchingTrack;

  /// Either way of changing quality is under way: what shows busy, as opposed to what covers.
  bool get isChangingQuality => isSwitchingQuality || isSwitchingTrack;

  /// Leaving audio-only, with no picture yet.
  ///
  /// **`vid=no` is not a pause, it is a teardown.** Measured 2026-09-22: it
  /// drops the demuxer cache to zero (36 MB and ~30 minutes of read-ahead, to
  /// `total-bytes: 0`) and stops reading the video stream entirely. Coming back
  /// is therefore a cold refetch and re-decode, not a resume — observed between
  /// half a second and ten. Until this shipped the surface just sat black for
  /// that whole time, which reads as a broken video rather than as a wait.
  ///
  /// Distinct from [isSwitchingQuality]: that one holds an opaque cover over
  /// the surface, which here would replace the artwork the viewer is already
  /// looking at with a black rectangle. This only raises the spinner, and only
  /// once the spinner's own grace delay has passed, so the fast case shows
  /// nothing at all.
  final bool isRestoringVideo;

  /// The video is playing in silence: its audio stream did not load, and mpv does not call
  /// that a failure. The player says so and offers [PlaybackController.retryAudio].
  final bool audioMissing;

  /// The audio track being switched to (Task 39), from the pick until it plays or the switch is
  /// given up. The menu ticks it at once and shows it busy.
  final String? switchingAudioTrackId;

  /// The track switch itself is under way (Task 39): the video is stopped on its frame, the
  /// player's spinner shows, and playback resumes, if it was playing, once the new track is in.
  /// Unlike a quality switch nothing plays on meanwhile: hearing the old language carry on after
  /// picking another reads as the pick not taking. False while a pick only waits its turn.
  final bool isSwitchingAudio;

  /// A quality picked while an audio track switch is under way (Task 39): that switch is about to
  /// replace the ladder, so the pick is switched to from the new one once it lands. The quality
  /// menu ticks it meanwhile, as busy.
  final PlaybackVariant? qualityAfterAudioSwitch;

  /// The audio tracks the menu lists, original first. Empty when there is nothing to choose.
  List<AudioTrackOption> get audioTracks => source?.audioTracks ?? const [];

  /// The track the menu ticks: the one being switched to, else the one playing.
  String? get audioTrackId => switchingAudioTrackId ?? source?.audioTrackId;

  /// Where the video is while the engine cannot say — see [PlaybackHold].
  ///
  /// Everything that displays a position prefers this while set, and so does
  /// `playback.report`, or a switch posts 0:00 to the account's history.
  ///
  /// **Not a freeze**: a seek during the hold moves it (see [seek]). Null
  /// whenever the engine's own values are trustworthy, which is nearly always.
  final PlaybackHold? hold;

  final String? error;

  /// The envelope's code, kept alongside its message.
  ///
  /// The message is for a human; this is what the UI switches on. Added for
  /// `VIDEO_UPCOMING`, which needs a different screen entirely rather than a
  /// differently-worded failure — see [isUpcoming].
  final String? errorCode;

  /// From `protocol.md` §4. `STREAM_UNAVAILABLE` is `user`: show the error with
  /// a retry affordance, never loop silently — the ladder's floor is a very good
  /// bet and not a promise (F9), so "Unavailable" is a state a user can retry
  /// out of rather than a verdict on the video.
  final RpcRetryMode? errorRetry;

  /// The last `playback.report` failure, if reporting has stopped working.
  ///
  /// Surfaced rather than swallowed. If watch events stop landing the recommender
  /// stops training and the homepage drifts from the real one, and the failure
  /// mode this project keeps getting bitten by is the one nothing says out loud.
  final String? reportError;

  bool get hasVideo => source?.best != null;
  bool get canRetry => error != null && errorRetry != RpcRetryMode.no;

  /// Nothing is open, and nothing can be: a premiere, a members-only video, a
  /// rate limit, or a plain failure.
  ///
  /// The engine was stopped by `_failOpen`, so there is no position to scrub and
  /// nothing to play or pause. The on-screen controls that would say otherwise
  /// are disabled, and [PlaybackController] refuses the same requests from the
  /// keyboard, the taskbar and the media keys — one rule, so they cannot
  /// disagree about whether a press does anything.
  ///
  /// A scheduled video whose trailer is on screen is the exception: there is something to play then.
  bool get isUnplayable => error != null && trailer?.stage != TrailerStage.onScreen;

  /// A premiere: the video is fine, it has not started.
  ///
  /// Not an error state the user can act on by retrying — `retry` is `no` — so
  /// the watch page shows the scheduled time and a reminder rather than
  /// "This video would not open" over a *Try again* that cannot work yet.
  bool get isUpcoming => errorCode == 'VIDEO_UPCOMING';

  /// Null when there is none, or it was withdrawn, or nothing is waited for.
  final PremiereTrailer? trailer;

  /// The volume controls show silence while this is so, whatever the volume is set to.
  bool get isTrailerMuted => (trailer?.isOnPlayer ?? false) && trailer!.muted;

  /// The video whose picture and clock the engine has.
  String? get videoOnPlayer => (trailer?.isOnPlayer ?? false) ? trailer!.videoId : item?.id;

  /// Members-only: the video is fine, it is behind the channel's paid tier.
  ///
  /// Same shape as [isUpcoming] and for the same reason — `retry` is `no`,
  /// because retrying cannot buy a membership, so the page owes the user an
  /// explanation rather than a *Try again*.
  bool get isMembersOnly => errorCode == 'VIDEO_MEMBERS_ONLY';

  /// YouTube is throttling this connection — `RATE_LIMITED`, `retry: user`.
  ///
  /// The video is not the problem, so the failure screen must not say it is.
  /// A retry is still offered: the limit lifts after minutes, and the user is
  /// the one who knows when to try again.
  bool get isRateLimited => errorCode == 'RATE_LIMITED';

  /// An account-level age gate — `AGE_VERIFICATION_REQUIRED`, `retry: user`.
  ///
  /// `docs/todo.md` 54, `architecture.md` A12. `retry: user` is honest the
  /// same way [isRateLimited]'s is: an external condition (signing in, or
  /// completing YouTube's own age-verification on youtube.com) can make the
  /// next attempt succeed, even though pressing the button right now usually
  /// will not. Which of those two conditions applies is not something the
  /// sidecar can know from one video's refusal — it depends on whether *this
  /// app* is signed in, which is [AuthState.isSignedIn], not anything on this
  /// class — so `AgeVerificationRequiredSlate` reads that separately rather
  /// than this class trying to fold it into one flag.
  bool get isAgeVerificationRequired => errorCode == 'AGE_VERIFICATION_REQUIRED';

  /// The ladder the quality menu lists. Empty when nothing is open.
  List<PlaybackVariant> get variants => source?.variants ?? const [];

  PlaybackState copyWith({
    Object? item = _unchanged,
    Object? source = _unchanged,
    Object? variant = _unchanged,
    Object? sessionId = _unchanged,
    bool? isLoading,
    bool? wantPlaying,
    Object? preferredHeight = _unchanged,
    bool? isSwitchingQuality,
    bool? isSwitchingTrack,
    bool? isRestoringVideo,
    bool? audioMissing,
    Object? switchingAudioTrackId = _unchanged,
    bool? isSwitchingAudio,
    Object? qualityAfterAudioSwitch = _unchanged,
    Object? hold = _unchanged,
    Object? error = _unchanged,
    Object? errorCode = _unchanged,
    Object? errorRetry = _unchanged,
    Object? reportError = _unchanged,
    Object? trailer = _unchanged,
  }) {
    return PlaybackState(
      // Sentinel like every other nullable field here — hard invariant 10. It
      // was the one exception, so `copyWith(item: null)` was a no-op that read
      // like a clear.
      item: identical(item, _unchanged) ? this.item : item as VideoItem?,
      source: identical(source, _unchanged) ? this.source : source as PlaybackSource?,
      variant: identical(variant, _unchanged) ? this.variant : variant as PlaybackVariant?,
      sessionId: identical(sessionId, _unchanged) ? this.sessionId : sessionId as String?,
      isLoading: isLoading ?? this.isLoading,
      wantPlaying: wantPlaying ?? this.wantPlaying,
      preferredHeight: identical(preferredHeight, _unchanged) ? this.preferredHeight : preferredHeight as int?,
      isSwitchingQuality: isSwitchingQuality ?? this.isSwitchingQuality,
      isSwitchingTrack: isSwitchingTrack ?? this.isSwitchingTrack,
      isRestoringVideo: isRestoringVideo ?? this.isRestoringVideo,
      audioMissing: audioMissing ?? this.audioMissing,
      switchingAudioTrackId: identical(switchingAudioTrackId, _unchanged)
          ? this.switchingAudioTrackId
          : switchingAudioTrackId as String?,
      isSwitchingAudio: isSwitchingAudio ?? this.isSwitchingAudio,
      qualityAfterAudioSwitch: identical(qualityAfterAudioSwitch, _unchanged)
          ? this.qualityAfterAudioSwitch
          : qualityAfterAudioSwitch as PlaybackVariant?,
      // Sentinel, not `??` — hard invariant 10. This field's whole job is to be
      // *cleared* when the switch finishes, and `??` cannot clear anything.
      hold: identical(hold, _unchanged) ? this.hold : hold as PlaybackHold?,
      error: identical(error, _unchanged) ? this.error : error as String?,
      errorCode: identical(errorCode, _unchanged) ? this.errorCode : errorCode as String?,
      errorRetry: identical(errorRetry, _unchanged) ? this.errorRetry : errorRetry as RpcRetryMode?,
      reportError:
          identical(reportError, _unchanged) ? this.reportError : reportError as String?,
      trailer: identical(trailer, _unchanged) ? this.trailer : trailer as PremiereTrailer?,
    );
  }
}

/// The rung to open, given whatever height the user last chose.
///
/// `variants` arrives ranked best-first (§3.5), so the first entry at or under
/// the preference is the best one that honours it. When nothing is low enough —
/// a 360p preference against a ladder that starts at 720p — the **smallest** rung
/// wins: taking the top would be the furthest possible answer from what was
/// asked for. Null preference means `variants[0]`, which is what every video did
/// before this task and remains the default.
@visibleForTesting
PlaybackVariant? variantFor(List<PlaybackVariant> variants, int? preferredHeight) {
  if (variants.isEmpty) return null;
  if (preferredHeight == null) return variants.first;
  for (final variant in variants) {
    if (variant.height <= preferredHeight) return variant;
  }
  return variants.last;
}

/// `copyWith` sentinel — hard invariant 10. `value ?? this.value` cannot clear a
/// field, so `error: null` on a fresh open would silently keep the old error and
/// the retry button would outlive the failure that produced it.
const Object _unchanged = Object();

/// Opens what the queue points at, keeps the engine fed, and reports the watch.
///
/// It listens to the queue rather than being called by the UI, so every path
/// that can start a video — a feed tile, a related tile, the queue panel,
/// autoplay at the end of a video — goes through one place.
class PlaybackController extends Notifier<PlaybackState> {
  /// The `playback.report` cadence. §3.5 asks for every 10–30 s plus state
  /// changes; a single ping at completion is a weak training signal.
  ///
  /// Mutable only so a test need not spend 15 real seconds proving the cadence
  /// exists. Nothing in the app writes to it.
  @visibleForTesting
  static Duration reportInterval = const Duration(seconds: 15);

  PlaybackEngine get _engine => ref.read(playbackEngineProvider);

  int _generation = 0;

  /// Bumped by [open] alone. [_generation] also moves on a quality switch, which must not end an
  /// audio track switch: the two are serialised instead (see [chooseAudioTrack]).
  int _opens = 0;

  /// Videos whose last addresses did not play. The next `playback.open` for one says so
  /// (`refused`, `protocol.md` §3.5), or the sidecar would answer the same ones again.
  final _refused = <String>{};

  /// That parameter, for the one call about to go out.
  bool? _takeRefused(String videoId) => _refused.remove(videoId) ? true : null;

  /// How many times one [open] has the sidecar ask as somebody new. It answers with addresses the
  /// stream server does not refuse (`architecture.md` F71), so the second time is for when it could
  /// not tell.
  static const int _newcomers = 3;

  /// Videos the sidecar has been restarted for. Once each per session: it takes seconds and loses
  /// every playback session the sidecar holds (`todo.md` 96).
  final _restartedFor = <String>{};

  /// The audio track the viewer chose, and for which video (Task 39). Sent on every
  /// `playback.open` for that video and dropped by an open of another, like [_resumeAt].
  ({String videoId, String trackId})? _audioChoice;

  /// The track chosen for the video on screen, for the session snapshot. Null when the viewer
  /// has chosen none, which is the original.
  String? get chosenAudioTrackId => _audioChoice?.videoId == state.item?.id ? _audioChoice?.trackId : null;

  /// Bumped by every pick, so the latest one wins.
  int _audioSwitch = 0;

  /// The pick being switched to is still waiting its turn (a quality switch or a held clock is
  /// under way), so another pick may still replace it.
  bool _audioPickWaiting = false;

  /// Whether playback resumes when the track switch ends: what was playing when it began, then
  /// whatever play or pause was pressed while it ran.
  bool _playAfterAudioSwitch = false;

  /// The choice from before the pending pick, put back if it is given up.
  ({String videoId, String trackId})? _choiceBeforeSwitch;

  /// Bumped by every audio-only toggle, so a restore that is still waiting for
  /// a picture can tell it has been superseded. Separate from [_generation],
  /// which tracks the *media* — toggling the mode does not open anything.
  int _audioModeToggle = 0;

  Timer? _reportTimer;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  String? _preloadedVideoId;
  bool? _lastReportedPlaying;

  /// The height the user last chose, remembered **for the session** (§3 of the
  /// task). Persisting it is explicitly a later decision, so this is a field and
  /// not a `SharedPreferences` key.
  ///
  /// Null means "whatever the sidecar ranked first", which is what every video
  /// has done until now.
  int? _preferredHeight;

  /// Whether the video was playing when the switch now in flight began, for a second
  /// pick made before it lands: the engine says nothing useful until its open ends.
  bool _playingBeforeSwitch = false;

  /// The volume to come back to when unmuting. Null until something is muted.
  double? _volumeBeforeMute;

  /// The grace period before deciding a stream that is allegedly playing at 0:00
  /// is actually dead and needs a reopen.
  ///
  /// Mutable only so tests do not have to sleep 5 seconds.
  @visibleForTesting
  static Duration stallGrace = const Duration(seconds: 5);

  Timer? _stallWatchdogTimer;

  /// How long playback may claim to be playing without moving, after leaving
  /// audio-only, before it is treated as stuck rather than slow.
  ///
  /// Above the restores §2.4 measured (2.9-8.0 s) with room to spare, because
  /// the recovery drops the video cache again: firing on a restore that was
  /// merely slow would make it slower. Mutable only for tests.
  @visibleForTesting
  static Duration restoreStallGrace = const Duration(seconds: 15);

  /// How often the restore watchdog samples. Mutable only for tests.
  @visibleForTesting
  static Duration restoreStallTick = const Duration(seconds: 1);

  Timer? _restoreWatchdog;

  /// The height the viewer last chose, or null for "whatever ranks first". The session snapshot keeps it.
  int? get preferredHeight => _preferredHeight;

  /// A report can be on the wire when the container goes away — at app exit, or
  /// between tests. Assigning to `state` on a disposed `Notifier` throws, and it
  /// throws from inside a `catch`-less async gap, so it lands as an unhandled
  /// zone error with a stack trace pointing at a timer rather than at anything a
  /// reader would recognise.
  bool _disposed = false;

  @override
  PlaybackState build() {
    final engine = ref.read(playbackEngineProvider);

    _subscriptions.addAll([
      // Autoplay. A media that reaches its end reports as ended, closes its
      // session, and hands over to the queue — which stops when it runs out.
      engine.completedStream.listen((completed) {
        if (completed) unawaited(_onCompleted());
      }),
      // A seek that never finishes is a read that is not coming (an expired URL answers 403 and
      // mpv waits for ever, with no error). Recovered like a cut-off file.
      engine.seekingStream.listen((seeking) {
        _seekStuckTimer?.cancel();
        if (!seeking) return;
        _seekStuckTimer = Timer(seekStuckAfter, () {
          if (_disposed || !_engine.seeking) return;
          if (_trailerOnEngine) return unawaited(_endTrailer());
          // A switch has its own seek and its own deadline, and a load is not a seek.
          if (state.isLoading || state.isSwitchingQuality || state.isSwitchingTrack || state.isUnplayable) return;
          unawaited(_recoverRead('a seek never finished', playing: _engine.playing));
        });
      }),
      // A "No sound" notice raised because the track list trailed its grace comes down when
      // the audio turns up. Only clears: raising it is `open`'s job, once the open has ended.
      engine.audioMissingStream.listen((missing) {
        if (!missing && state.audioMissing) state = state.copyWith(audioMissing: false);
      }),
      engine.positionStream.listen((position) {
        // The reset an open begins with is not a move, and neither is anything during one.
        if (_isLive && !state.isLoading && !state.isSwitchingQuality) liveEdge.onPosition(position);
        if (position > Duration.zero) {
          _stallWatchdogTimer?.cancel();
          _stallWatchdogTimer = null;
        }
      }),
      // A state change is half of what §3.5 means by cadence. Filtered, because
      // media_kit emits `playing` again on things that are not transitions.
      engine.playingStream.listen((playing) {
        if (!playing) {
          _stallWatchdogTimer?.cancel();
          _stallWatchdogTimer = null;
        }
        if (_lastReportedPlaying == playing) return;
        _lastReportedPlaying = playing;
        unawaited(_report(playing ? 'playing' : 'paused'));
      }),
    ]);

    ref.listen(audioModeProvider, (previous, next) {
      if (previous == next) return;
      if (state.source != null && state.variant != null) {
        unawaited(_applyAudioMode(next));
      } else if (next) {
        unawaited(_endTrailer());
      } else {
        _startTrailer();
      }
    });

    // One place decides what plays. Every caller moves the queue's cursor.
    //
    // Keyed on the queue's `version`, which increments *only* when the playhead
    // logically moves to a new track (e.g. advance, playNow). This prevents
    // queue reshuffles or clear operations from accidentally restarting the
    // current video.
    ref.listen(queueProvider.select((q) => q.version), (_, _) {
      final item = ref.read(queueProvider).current;
      _trailerStarted = null;
      if (item == null) {
        _endSession(reportState: 'ended');
        unawaited(_endTrailer());
        _stopWaiting();
        _engine.pause();
        state = const PlaybackState();
        return;
      }
      // A restored session opens its video paused (`restoreNext`); everything else plays.
      final paused = _openPausedFor == item.id;
      _openPausedFor = null;
      unawaited(open(item, wantPlaying: !paused));
    });

    // Preload the item after the current one so the transition is instant
    // (§3.6: `preload: true` resolves and caches without opening a session).
    ref.listen(queueProvider.select((q) => q.next), (previous, next) {
      if (next != null) unawaited(_preload(next.id));
    });

    ref.onDispose(() {
      _disposed = true;
      _reportTimer?.cancel();
      _stallWatchdogTimer?.cancel();
      _restoreWatchdog?.cancel();
      _premiere?.dispose();
      _seekStuckTimer?.cancel();
      _recoveryResetTimer?.cancel();
      for (final subscription in _subscriptions) {
        unawaited(subscription.cancel());
      }
    });

    return const PlaybackState();
  }

  /// Resolve and play one video.
  ///
  /// Guarded by a generation counter for the same reason the feed is: two taps
  /// in quick succession put two `playback.open` calls on the wire, and the
  /// slower one must not open its video over the newer one's.
  ///
  /// [keepClock] is for reloading the video that is on screen (the "No sound" retry): the clock
  /// keeps showing where it was, as a [PlaybackHold], through the load and the seek back, instead
  /// of going to 0:00 of 0:00 for as long as the engine takes. A first load has no clock to keep.
  ///
  /// **Addresses that will not open are not the end of it** (`architecture.md` F71). YouTube's
  /// stream server refuses everything some of its visitors are given, so the sidecar is told and
  /// finds others, [_newcomers] times, and is restarted after that, before the viewer hears of it.
  /// The log says which of them it took.
  Future<void> open(VideoItem item, {bool wantPlaying = true, bool keepClock = false}) async {
    // *Try again* and the "No sound" retry ask as somebody new from the first try on.
    var asked = _refused.contains(item.id) ? 1 : 0;
    var opens = 0;
    // [_opens] and not [_generation], which a quality picked during the load moves as well.
    bool ours() => !_disposed && _opens == opens && state.item?.id == item.id;

    // One try. True when its addresses would not open and that is still ours to deal with.
    Future<bool> refused(bool wantPlaying, {String? after}) async {
      final trying = _openOnce(item, wantPlaying: wantPlaying, keepClock: keepClock);
      opens = _opens;
      final refused = await trying;
      if (!ours()) return false;
      if (after != null) stderr.writeln('rill: open failed; $after; retry ${state.source != null ? 'ok' : 'failed'}');
      return refused;
    }

    // `state.wantPlaying` from the second try on: a pause pressed during the one before it counts.
    if (!await refused(wantPlaying)) return;
    while (asked < _newcomers) {
      asked++;
      if (!await refused(state.wantPlaying, after: 'new addresses ($asked of $_newcomers)')) return;
    }
    if (_restartedFor.add(item.id) && await _restartSidecar()) {
      if (!ours() || !await refused(state.wantPlaying, after: 'sidecar restarted')) return;
    }
    if (ours()) await _failOpen('The stream would not open.', RpcRetryMode.user);
  }

  /// False when it would not start again.
  Future<bool> _restartSidecar() async {
    try {
      await RpcClient.instance.restart();
    } on Object catch (e) {
      stderr.writeln('rill: open failed; sidecar restart threw: ${redactStreamIp('$e')}');
      return false;
    }
    // A new process has none of the old answers, for any video.
    _refused.clear();
    return true;
  }

  /// One try at [open]. True when mpv could not open the addresses it was given, with the video
  /// still loading as far as the viewer can tell: what comes next is the caller's.
  Future<bool> _openOnce(VideoItem item, {required bool wantPlaying, required bool keepClock}) async {
    final generation = ++_generation;
    _opens++;
    _heldAtEnd = false;
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = null;
    // Taken first: the engine's own position is the one thing the load is about to zero.
    PlaybackHold? clock;
    if (keepClock && state.item?.id == item.id && state.error == null) {
      final position = currentPosition;
      final known = state.hold?.duration ?? _engine.duration;
      final duration = known > Duration.zero ? known : (state.source?.duration ?? Duration.zero);
      if (position > Duration.zero && duration > Duration.zero) clock = PlaybackHold(position: position, duration: duration);
    }
    // A pending resume belongs to one video. Dropped the moment a different one
    // opens — otherwise an open superseded before it resolved (a quick tap on
    // something else during an undo) returns at its generation check without
    // consuming it, and the *next* video seeks to that position.
    if (_resumeAt?.videoId != item.id) _resumeAt = null;
    // The audio track chosen belongs to its video too, and only to it (Task 39).
    if (_audioChoice?.videoId != item.id) _audioChoice = null;

    // The final report reads the position here, before anything below can reset it.
    _endSession(reportState: 'paused');

    // **A different video stops the one before it at once** (todo 105). The engine used to
    // keep playing it, and showing its last frame, until `playback.open` answered, about half
    // a second later. A retry or a replay of the same video keeps what it has. The session was
    // closed above, so this is not an ending: nothing reports, nothing advances, and the queue
    // does not hear of it.
    // A trailer is a different video too, though the item is the one it belongs to.
    final previous = state.item;
    if (previous != null && (previous.id != item.id || (state.trailer?.isOnPlayer ?? false))) {
      unawaited(_engine.stop());
      _recoveries = 0;
      _lastRecovery = null;
    }

    liveEdge.reset();
    _stopWaiting();
    _forgetOldDetails(item.id);
    state = state.copyWith(
      item: item,
      source: null,
      variant: null,
      sessionId: null,
      isLoading: true,
      // A new video starts playing unless the viewer pauses during the load.
      wantPlaying: wantPlaying,
      audioMissing: false,
      // What the quality menu marks while there is no ladder yet.
      preferredHeight: _preferredHeight,
      isSwitchingQuality: false,
      isSwitchingTrack: false,
      // **A restore belongs to the media it started on.** Without this, a
      // restore still waiting when a different video opens keeps the flag up
      // until its own 30 s timeout — and its `finally` will not clear it,
      // because by then the generation has moved and clearing would stamp on
      // the new media's state. The artwork then sits over a video whose
      // audio-only switch is off, which is what it looked like from outside.
      isRestoringVideo: false,
      switchingAudioTrackId: null,
      isSwitchingAudio: false,
      qualityAfterAudioSwitch: null,
      hold: clock,
      error: null,
      errorCode: null,
      errorRetry: null,
      reportError: null,
      trailer: null,
    );

    try {
      // The mix or playlist this watch belongs to, if any. It does not change resolution —
      // the sidecar keeps it off the ladder for exactly that reason — it is
      // recorded on the playback session so `playback.report` can put `list=`
      // on the watchtime ping. Without it a mix watch trains the recommender
      // as a standalone watch, which is the signal F6 exists to protect.
      final playlistId = ref.read(queueProvider).mix?.playlistId;
      final response = await RpcClient.instance.call('playback.open', {
        'videoId': item.id,
        'playlistId': ?playlistId,
        // The track chosen for this video, so a reopen (a dropped read, the "no sound" retry, a
        // restored session) comes back with it (Task 39). The sidecar ignores one it no longer has.
        'audioTrackId': ?_audioChoice?.trackId,
        'refused': ?_takeRefused(item.id),
      });
      if (generation != _generation || _disposed) return false;

      final source = PlaybackSource.fromJson(response as Map<String, dynamic>);
      // **The choice is what plays, not what was asked for** (Task 39). The sidecar ignores a track
      // it no longer has, and a lower tier (the itag 18 floor) has none to honour: kept, the choice
      // would sit in the session snapshot and ride every later reopen while the menu ticked another.
      if (_audioChoice != null && _audioChoice!.trackId != source.audioTrackId) _audioChoice = null;
      // "The client starts at its preferred variant" (§3.5). Until this task
      // that sentence had no implementation and every video opened `variants[0]`.
      final variant = variantFor(source.variants, _preferredHeight);
      if (variant == null) {
        // An empty ladder is the same dead end as `STREAM_UNAVAILABLE` and gets
        // the same affordance: the user may try again.
        await _failOpen('No playable stream for this video.', RpcRetryMode.user);
        return false;
      }
      
      // **Set before the open, so the engine loads the right way round** — with
      // audio attached at load and video never read, rather than loading video
      // and dropping it afterwards (see `MediaKitEngine.open`).
      final audioOnlyAtOpen = ref.read(audioModeProvider);
      await _engine.setVideoTrack(!audioOnlyAtOpen);
      // The trailer's mute ends here and not when it was stopped, or its last moment could be heard.
      if (_engine.muted) await _engine.setMuted(false);
      _trailerOnEngine = false;
      // `shouldPlay`, not a snapshot: a pause pressed while the engine is still
      // loading has to win over the `play` the engine would otherwise end with.
      await _engine.open(variant, isLive: source.durationMs == null, play: state.wantPlaying, shouldPlay: () => state.wantPlaying);
      if (generation != _generation || _disposed) return false;

      // Re-read after the await: the user may have toggled audio-only while the
      // engine was loading, and the listener is guarded out (state.source is
      // still null), so only a fresh read picks up the current intent. Both
      // directions — this used to reconcile only *into* audio-only, so a toggle
      // out of it mid-open left the video off.
      final audioOnlyNow = ref.read(audioModeProvider);
      if (audioOnlyNow != audioOnlyAtOpen) {
        await _engine.setVideoTrack(!audioOnlyNow);
      }

      // The undo's restored position, if one is pending. After the engine has
      // the media open, so the seek has something to seek in.
      final resume = _resumeAt;
      _resumeAt = null;
      // Never on a live stream: every open of one starts a new timeline at the live moment.
      final resuming = resume != null && resume.videoId == item.id && source.durationMs != null;

      state = state.copyWith(
        source: source,
        variant: variant,
        sessionId: source.sessionId,
        isLoading: false,
        audioMissing: _engine.audioMissing,
        // The clock held through a reload stays until the seek back has landed.
        hold: resuming ? state.hold : null,
      );
      final startedPlaying = state.wantPlaying;
      if (_isLive && !startedPlaying) liveEdge.openedPaused(_engine.position);
      _lastReportedPlaying = startedPlaying;

      if (resuming) unawaited(_seekThenRelease(resume.position, generation));

      // Immediately, not on the first tick: this is the report that registers
      // the view at all, and a 15 s wait would lose every short watch.
      unawaited(_report(startedPlaying ? 'playing' : 'paused'));
      _reportTimer?.cancel();
      _reportTimer = Timer.periodic(reportInterval, (_) => unawaited(_report(null)));

      _armStallWatchdog(generation, variant);

      // A quality picked while the engine was opening the one chosen before it: a normal
      // switch to it now, since the open in flight cannot be changed (todo 98).
      final wanted = variantFor(source.variants, _preferredHeight);
      if (wanted != null && _preferredHeight != null && (wanted.height != variant.height || wanted.fps != variant.fps)) {
        unawaited(switchQuality(wanted));
      }
    } on RpcException catch (e) {
      if (generation != _generation || _disposed) return false;
      await _failOpen(e.message, e.retry, code: e.code);
    } catch (e) {
      if (generation != _generation || _disposed) return false;
      // Not an envelope — a bug on this side, or the engine refusing the stream.
      //
      // The detail goes to the log, not the screen (todo 119): an engine failure quotes
      // what it was opening, and what it was opening is a signed URL whose `ip=` is the
      // viewer's own address. The log strikes that address (`redactStreamIp`) and keeps
      // the rest, which is the diagnostic; the slate gets plain words instead.
      stderr.writeln('rill: open failed: ${redactStreamIp('$e')}');
      if ('$e'.contains(mpvOpenFailed)) {
        _refused.add(item.id);
        return true;
      }
      // `user` is the honest reading: nothing will fix itself, but letting the user try
      // again costs nothing. [AudioUnavailable] says its own plain words, and is documented as
      // safe to show; anything else is a bug on this side, and its detail is in the log.
      await _failOpen(e is AudioUnavailable ? '$e' : 'Opening the video failed.', RpcRetryMode.user);
    }
    return false;
  }

  /// The seek back after an undo or a reload, and the end of the held clock when it has landed.
  /// A cap, because a clock held forever over a seek that never finishes is worse than a jump.
  Future<void> _seekThenRelease(Duration position, int generation) async {
    await seek(position);
    final landed = position - const Duration(seconds: 1);
    try {
      // The position may already be there: the event for it is gone by the time this listens.
      if (_engine.position < landed) {
        await _engine.positionStream.firstWhere((p) => p >= landed).timeout(const Duration(seconds: 20));
      }
    } on Object {
      // Released below all the same.
    }
    if (_disposed || generation != _generation) return;
    if (state.hold != null) state = state.copyWith(hold: null);
  }

  void _armStallWatchdog(int generation, PlaybackVariant variant) {
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = Timer(stallGrace, () {
      if (_disposed || generation != _generation) return;
      if (_engine.position > Duration.zero || !_engine.playing || state.error != null || state.isUpcoming) return;

      stderr.writeln('rill: stream never started after ${stallGrace.inMilliseconds}ms, reopening');
      unawaited(_reopenStalled(generation, variant));
    });
  }

  Future<void> _reopenStalled(int generation, PlaybackVariant variant) async {
    try {
      await _engine.open(
        variant,
        play: true,
        retainSubtitle: true,
        isLive: state.source?.durationMs == null,
      );
      if (_disposed || generation != _generation) return;
      state = state.copyWith(audioMissing: _engine.audioMissing);

      _stallWatchdogTimer = Timer(stallGrace, () {
        if (_disposed || generation != _generation) return;
        if (_engine.position > Duration.zero || !_engine.playing || state.error != null || state.isUpcoming) return;

        stderr.writeln('rill: reopen did not start either — giving up');
        unawaited(_failOpen('Stream stalled and would not play.', RpcRetryMode.user));
      });
    } on Object catch (e) {
      if (_disposed || generation != _generation) return;
      // The detail goes to stderr, not to the screen — and even there an engine failure
      // can quote what it was opening: a signed URL whose `ip=` is the viewer's own
      // address. One helper strikes it on the way out (`redactStreamIp`, todo 119).
      stderr.writeln('rill: stalled-stream reopen threw: ${redactStreamIp('$e')}');
      unawaited(_failOpen('Stream stalled and would not play.', RpcRetryMode.user));
    }
  }

  void _fail(String message, RpcRetryMode retry, {String? code}) {
    if (_disposed) return;
    // No [code], no envelope: the sidecar had answered, and what it answered did not play.
    if (state.item case final item? when code == null) _refused.add(item.id);
    state = state.copyWith(
      isLoading: false,
      source: null,
      sessionId: null,
      hold: null,
      error: message,
      errorCode: code,
      errorRetry: retry,
    );
  }

  /// `_fail`, plus actually stopping the video — for `open()` only.
  ///
  /// A premiere, a members-only slate, a dead ladder or any other `open()`
  /// failure all mean the same thing: this navigation produced no video to
  /// show. Until this fix, none of them told `_engine` that — `_engine.open`
  /// is only ever called on the *success* path, so a failed `open()` left
  /// whatever was already loaded (the previous video) playing silently under
  /// the slate or the error screen. Reported live: click a video, then a
  /// premiere from the sidebar, and the first video kept playing underneath
  /// the "Premieres in…" card.
  ///
  /// **Not folded into `_fail` itself** — `switchQuality`'s own failure path
  /// shares that helper, and there the previous stream is already gone by the
  /// time it fails (`engine.open` has already replaced the source before
  /// erroring out), so stopping again would be redundant at best and a
  /// regression at worst if that ever changes to keep the old stream alive on
  /// a failed switch.
  ///
  /// If the user has already navigated again by the time this runs, the
  /// caller's own generation check has already returned before reaching
  /// here, so nothing has to be re-checked — `_engine.stop()` racing a newer
  /// `_engine.open()` is left to media_kit's own command ordering, the same
  /// trust every other overlapping engine call in this file already extends.
  Future<void> _failOpen(String message, RpcRetryMode retry, {String? code}) async {
    // A pending resume belongs to the open that just failed. Left set, it would
    // seek the *next* video the user opens to a position from a different one.
    _resumeAt = null;
    _fail(message, retry, code: code);
    if (_disposed) return;
    final stopped = _waitingStop = _engine.stop();
    if (state.isUpcoming) unawaited(_waitForPremiere());
    await stopped;
  }

  /// A scheduled or live video's details are fetched again when it is opened again (see [videoInfoProvider]).
  void _forgetOldDetails(String videoId) {
    final details = videoInfoProvider(videoId);
    if (!ref.exists(details)) return;
    final AsyncValue(:isLoading, :value) = ref.read(details);
    if (!isLoading && value != null && (value.isLive || value.premiereAtMs != null)) ref.invalidate(details);
  }

  /// The slate of a video that has not started opens it once it does, however early or late (todo 121).
  ScheduledStarts? _premiere;

  Future<void> _waitForPremiere() async {
    final item = state.item;
    if (item is! VideoItem) return;
    final generation = _generation;
    bool stillHere() => !_disposed && generation == _generation && state.isUpcoming;
    Future<VideoDetail> lookUp(String id) async {
      final detail =
          VideoDetail.fromJson(await RpcClient.instance.call('video.info', {'videoId': id}) as Map<String, dynamic>);
      if (stillHere()) _noteTrailer(detail);
      return detail;
    }

    int? at;
    try {
      final detail = await ref.read(videoInfoProvider(item.id).future);
      at = detail.premiereAtMs;
      if (stillHere()) _noteTrailer(detail);
    } on Object {
      // The tile's own time, then.
    }
    if (!stillHere()) return;
    // The slate says "soon" with no time at all, and that is looked at like one that is due now.
    at ??= item.premiereAtMs ?? DateTime.now().millisecondsSinceEpoch;
    _premiere?.dispose();
    _premiere = ScheduledStarts(
      lookUp: lookUp,
      pace: ScheduledStarts.waitingPace,
      onChanged: (next) {
        if (!stillHere()) return;
        ref.invalidate(videoInfoProvider(next.id));
        if (next.premiereAtMs == null) unawaited(open(next, wantPlaying: state.wantPlaying));
      },
    )..watch([item.copyWith(premiereAtMs: at)]);
  }

  /// Nothing is waited for any more: a video opened, or the player was closed.
  void _stopWaiting() {
    _premiere?.dispose();
    _premiere = null;
    _trailerTurn++;
  }

  // --- The trailer on the waiting screen (`architecture.md` F70) ---

  /// The engine was last given a trailer, so an ending or a stuck seek is the trailer's. It outlives
  /// the trailer itself, up to the next video's own open: an ending can arrive after the handover, and
  /// taken for the video's it would end the watch and play the next in the queue.
  bool _trailerOnEngine = false;

  /// The trailer that has started by itself since the viewer came here: once is enough. The queue
  /// moving clears it, and not [open], which the waiting screen calls again for each answer that
  /// says "it is on" (two of YouTube's answers can disagree about that).
  String? _trailerStarted;

  /// Bumped by whatever ends the trailer, so one still opening does not come up afterwards.
  int _trailerTurn = 0;

  /// The last stop asked for while waiting. A trailer opens after it, or it would be what is stopped.
  Future<void> _waitingStop = Future<void>.value();

  /// How long a trailer that is open may take to show a picture before the thumbnail goes anyway.
  /// Mutable only for tests.
  @visibleForTesting
  static Duration trailerPictureGrace = const Duration(seconds: 10);

  /// What a look at the waiting video says about its trailer.
  void _noteTrailer(VideoDetail detail) {
    final id = detail.trailerVideoId;
    if (id == null) {
      // Withdrawn, which happens minutes before the start. Without a start time it is the part of the
      // answer that carries both which is missing, and that says nothing.
      if (detail.premiereAtMs != null) unawaited(_endTrailer(withdrawn: true));
      return;
    }
    if (state.trailer?.videoId != id) {
      unawaited(_endTrailer(withdrawn: true));
      state = state.copyWith(trailer: PremiereTrailer(videoId: id));
    }
    _startTrailer();
  }

  /// By itself, once. Not where the video itself would not start by itself either (a restored session
  /// opens paused), and not in audio-only, which has no picture to show it on.
  void _startTrailer() {
    final trailer = state.trailer;
    if (trailer == null || trailer.isOnPlayer || trailer.videoId == _trailerStarted) return;
    if (!state.wantPlaying || ref.read(audioModeProvider)) return;
    unawaited(_openTrailer(trailer.videoId));
  }

  /// The waiting screen's button. A press while it is already on its way does nothing.
  Future<void> playTrailer() async {
    final trailer = state.trailer;
    if (trailer == null || trailer.isOnPlayer) return;
    // Somebody who presses play here wants the video to play too, restored session or not.
    state = state.copyWith(wantPlaying: true);
    await _openTrailer(trailer.videoId);
  }

  Future<void> _openTrailer(String id) async {
    final turn = ++_trailerTurn;
    bool current() => !_disposed && turn == _trailerTurn && state.trailer?.videoId == id;
    _trailerStarted = id;
    state = state.copyWith(trailer: state.trailer!.copyWith(stage: TrailerStage.opening));
    try {
      await _waitingStop;
      // A preload opens no session, so there is nothing a report could be sent for.
      final response = await RpcClient.instance.call('playback.open', {'videoId': id, 'preload': true, 'refused': ?_takeRefused(id)});
      if (!current()) return;
      final variant = variantFor(PlaybackSource.fromJson(response as Map<String, dynamic>).variants, _preferredHeight);
      if (variant == null) throw StateError('no playable stream');
      await _engine.setMuted(state.trailer!.muted);
      await _engine.setVideoTrack(true);
      if (!current()) return;
      _trailerOnEngine = true;
      await _engine.open(variant, shouldPlay: current);
      if (!_engine.videoOutputReady) {
        await _engine.videoOutputStream.firstWhere((ready) => ready).timeout(trailerPictureGrace, onTimeout: () => true);
      }
      if (!current()) return;
      state = state.copyWith(trailer: state.trailer!.copyWith(stage: TrailerStage.onScreen));
    } on Object catch (e) {
      if (!current()) return;
      stderr.writeln('rill: the trailer would not open: ${redactStreamIp('$e')}');
      if (e is! RpcException) _refused.add(id);
      await _endTrailer();
    }
  }

  /// Back to the thumbnail, with the button that plays it again unless it was [withdrawn].
  ///
  /// The engine is let go rather than left at the trailer's end, where a media key would play it
  /// again behind the thumbnail.
  Future<void> _endTrailer({bool withdrawn = false}) async {
    final trailer = state.trailer;
    if (trailer == null) return;
    _trailerTurn++;
    state = state.copyWith(trailer: withdrawn ? null : trailer.copyWith(stage: TrailerStage.ready));
    if (trailer.isOnPlayer) await (_waitingStop = _engine.stop());
  }

  Future<void> _muteTrailer(bool muted) {
    state = state.copyWith(trailer: state.trailer!.copyWith(muted: muted));
    return _engine.setMuted(muted);
  }

  /// Where the video is right now — the value an undo has to put back.
  ///
  /// Reads the hold first for the same reason `_report` does: during a quality
  /// switch the engine's own position is zero, and a snapshot taken then would
  /// "restore" the user to the start of the video they were watching.
  Duration get currentPosition => state.isUpcoming ? Duration.zero : state.hold?.position ?? _engine.position;

  /// Seek the *next* open to [position] — the queue-replacement undo (§3).
  ///
  /// One-shot and consumed by the next successful open, because that is the
  /// shape of the problem: restoring a queue snapshot moves the playhead, which
  /// reopens the video asynchronously, so there is nothing to seek yet at the
  /// moment Undo is pressed. Seeking here directly would land on the mix's
  /// first video, not the restored one.
  ///
  /// Cleared on any failure path too, so a resume cannot leak into a later,
  /// unrelated open.
  void resumeAt(Duration position) {
    if (position <= Duration.zero) return;
    // Bound to the video the queue is on now — the one the restore reopens.
    final videoId = ref.read(queueProvider).current?.id;
    if (videoId != null) _resumeAt = (videoId: videoId, position: position);
  }

  ({String videoId, Duration position})? _resumeAt;

  /// The video the next queue move opens **paused**, once. Sound starting by itself on launch is a surprise.
  String? _openPausedFor;

  /// The last session's video, to open at [position] and paused (`architecture.md` §2.17).
  ///
  /// Called with the id the queue is about to move to, *before* it moves: the open is what consumes both.
  /// One-shot, and dropped by any open of a different video, like [resumeAt].
  void restoreNext({required String videoId, Duration position = Duration.zero, String? audioTrackId}) {
    _openPausedFor = videoId;
    _resumeAt = position > Duration.zero ? (videoId: videoId, position: position) : null;
    _audioChoice = audioTrackId == null ? null : (videoId: videoId, trackId: audioTrackId);
  }

  /// The quality the last session was on, for the next open to pick the rung for.
  void restorePreferredHeight(int? height) => _preferredHeight = height;

  /// The user answering a `retry: "user"` error (§4).
  Future<void> retry() async {
    final item = state.item;
    if (item == null) return;
    await open(item);
  }

  /// The "no sound" notice's retry: ask for other addresses, since the audio URL may have
  /// expired or been refused, and carry on from where the viewer is, paused if they are.
  ///
  /// Not a quality switch: that reuses the URLs it already holds, and a dead one stays dead.
  Future<void> retryAudio() async {
    final item = state.item;
    if (item == null || !state.audioMissing || state.isLoading) return;
    final position = currentPosition;
    final playing = _engine.playing;
    if (position > Duration.zero) _resumeAt = (videoId: item.id, position: position);
    _refused.add(item.id);
    await open(item, wantPlaying: playing, keepClock: true);
  }

  Future<void> _preload(String videoId) async {
    if (_preloadedVideoId == videoId) return;
    _preloadedVideoId = videoId;
    try {
      await RpcClient.instance.call('playback.open', {'videoId': videoId, 'preload': true});
    } on Object catch (e) {
      // A preload that fails costs the transition its instantness and nothing
      // else — the real open runs the whole ladder again. The detail is struck on the
      // way out like every other error log (`redactStreamIp`, todo 119).
      stderr.writeln('preload $videoId failed: ${redactStreamIp('$e')}');
    }
  }

  /// How far short of its duration a file may end before the end is taken for a failed read.
  /// Mutable only for tests.
  @visibleForTesting
  static Duration shortEndBy = const Duration(seconds: 5);

  /// How long a seek may stay in progress before it is taken for dead. A far seek is a network
  /// fetch of 6 to 12 s in ordinary life (F19), so this is well above that. Mutable for tests.
  @visibleForTesting
  static Duration seekStuckAfter = const Duration(seconds: 20);

  int _recoveries = 0;
  Timer? _recoveryResetTimer;
  Timer? _seekStuckTimer;
  bool _recovering = false;

  /// Where the last recovery was made from, to tell a file that really ends early from one that
  /// is cut off: the same place twice is its end.
  ({String videoId, Duration position})? _lastRecovery;

  /// The file ended well short of its duration. Not an ending: a dropped connection is an end of
  /// file to mpv, whether or not the URL has expired (`todo.md` 107), and reporting it as the
  /// video finishing plays the next one over a video the viewer was in the middle of.
  bool _endedShort() {
    final item = state.item;
    if (item == null || state.isLoading || state.isUnplayable) return false;
    if (state.source?.durationMs == null) return false; // a live stream has no end to fall short of
    final duration = _engine.duration > Duration.zero ? _engine.duration : (state.source?.duration ?? Duration.zero);
    if (duration <= Duration.zero) return false;
    final position = state.hold?.position ?? _engine.position;
    if (duration - position <= shortEndBy) return false;
    final last = _lastRecovery;
    if (last != null && last.videoId == item.id && (position - last.position).abs() < const Duration(seconds: 3)) {
      // It ended here after being reopened here: this is where the file ends, whatever it said.
      return false;
    }
    return true;
  }

  /// Resolve the video again and reopen it where the viewer was, paused if they were paused: the
  /// same recovery as the "No sound" retry. At most three in a minute, then it is an error with a
  /// retry button rather than a loop.
  Future<void> _recoverRead(String why, {required bool playing}) async {
    final item = state.item;
    if (item == null || _recovering || state.isLoading) return;
    if (_recoveries >= 3) {
      stderr.writeln('rill: $why, and reopening has not helped three times — giving up');
      await _failOpen('The stream was cut off and would not come back.', RpcRetryMode.user);
      return;
    }
    _recovering = true;
    try {
      _recoveries++;
      _recoveryResetTimer?.cancel();
      _recoveryResetTimer = Timer(const Duration(minutes: 1), () => _recoveries = 0);
      final position = currentPosition;
      _lastRecovery = (videoId: item.id, position: position);
      stderr.writeln('rill: $why at ${position.inSeconds}s — resolving again and reopening there');
      if (position > Duration.zero) _resumeAt = (videoId: item.id, position: position);
      await open(item, wantPlaying: playing, keepClock: true);
    } finally {
      _recovering = false;
    }
  }

  /// The sleep timer held the queue at this video's real end, and its session is closed. Play from
  /// here opens the video again (a new session, so the replay is reported like any watch) instead
  /// of unpausing the player parked at its end, which would replay it with no session at all.
  bool _heldAtEnd = false;

  Future<void> _replayHeld() {
    _heldAtEnd = false;
    final item = state.item;
    if (item == null) return Future<void>.value();
    // A seek made while held (back into the video with the scrubber) is where to start; at the
    // end itself, from the beginning.
    final position = currentPosition;
    final duration = _engine.duration > Duration.zero ? _engine.duration : (state.source?.duration ?? Duration.zero);
    if (position > Duration.zero && duration - position > const Duration(seconds: 2)) _resumeAt = (videoId: item.id, position: position);
    return open(item);
  }

  Future<void> _onCompleted() async {
    if (_trailerOnEngine) return _endTrailer();
    if (_endedShort()) {
      unawaited(_recoverRead('the file ended ${(_engine.duration - _engine.position).inSeconds}s short', playing: true));
      return;
    }
    _endSession(reportState: 'ended');
    // The sleep timer's "end of video" and its kin (Task 38): it pauses here, and nothing moves on.
    // After `_endedShort`, so a dropped read can never fire it.
    if (ref.read(playbackSignalsProvider).holdAtRealEnding?.call() ?? false) {
      _heldAtEnd = true;
      return;
    }
    // Autoplay, or stop. `advance` answers false at the end of the queue — and
    // at the end of a mix with a top-up still out, the queue remembers and
    // advances itself when it lands (`QueueController._advanceWhenExtended`).
    final queue = ref.read(queueProvider.notifier);
    if (!queue.advance()) queue.playedOut();
  }

  /// Final report and `playback.close` for whatever session is open.
  ///
  /// Synchronous up to the point where everything it needs is captured — the
  /// session id and the position it ended at — and asynchronous after. Opening
  /// the next video must not wait on two round trips to YouTube, and the final
  /// report must not read a position the *next* video has already reset to zero,
  /// which is what awaiting it later would have produced.
  void _endSession({required String reportState}) {
    final sessionId = state.sessionId;
    _reportTimer?.cancel();
    _reportTimer = null;
    if (sessionId == null) return;

    final positionMs = _engine.position.inMilliseconds;
    if (state.sessionId == sessionId) {
      state = state.copyWith(sessionId: null);
    }

    unawaited(() async {
      await _report(reportState, sessionId: sessionId, positionMs: positionMs);
      try {
        await RpcClient.instance.call('playback.close', {'sessionId': sessionId});
      } on Object catch (e) {
        stderr.writeln('playback.close failed: $e');
      }
    }());
  }

  /// One report. A null `reportState` means "whatever the engine is doing".
  ///
  /// Position comes from the engine's cached stream value, never a property read
  /// (invariant 9) — **except while a quality switch holds one**. Not cosmetic
  /// the way the scrubber is: a report of zero tells YouTube the viewer went
  /// back to the start, and that only ever surfaces as a drifting homepage.
  Future<void> _report(String? reportState, {String? sessionId, int? positionMs}) async {
    final id = sessionId ?? state.sessionId;
    if (id == null) return;

    final engine = _engine;
    final resolved = reportState ?? (engine.playing ? 'playing' : 'paused');

    try {
      await RpcClient.instance.call('playback.report', {
        'sessionId': id,
        'positionMs':
            positionMs ?? (state.hold?.position ?? engine.position).inMilliseconds,
        'state': resolved,
      });
      if (!_disposed && state.reportError != null) state = state.copyWith(reportError: null);
    } on Object catch (e) {
      // Never retried here: the next tick is one interval away and carries a
      // superset of this report's segment. Recorded, so a client that has
      // silently stopped contributing to its own recommendations can say so.
      stderr.writeln('playback.report failed: $e');
      if (!_disposed) state = state.copyWith(reportError: e.toString());
    }
  }

  /// One report, now. The cadence timer is 15 s and a test proving *what* a
  /// report carries should not spend 15 s of anyone's life proving *when*.
  @visibleForTesting
  Future<void> reportNow() => _report(null);

  /// **The transport methods below do nothing while [PlaybackState.isUnplayable]**:
  /// the engine is stopped, and a press that reached it would be a seek or a play
  /// on no media. The controls are disabled to match; this is what keeps the
  /// keyboard, the taskbar and the media keys — which have no disabled look to
  /// show — from acting on a video that is not there.
  Future<void> togglePlayPause() {
    if (state.isUnplayable) return Future<void>.value();
    if (_heldAtEnd && !_engine.playing) return _replayHeld();
    if (state.isLoading) return setPlaying(!state.wantPlaying);
    if (state.isSwitchingAudio) return setPlaying(!_playAfterAudioSwitch);
    // Against what the viewer sees, not a toggle the switch could run into.
    if (state.isSwitchingTrack) return setPlaying(!_engine.playing);
    if (_isLive && state.isSwitchingQuality) return setPlaying(!_livePlayIntent);
    return _engine.playOrPause();
  }

  /// While a video is still opening there is no media to play or pause, so a press
  /// records what the viewer wants and the open applies it (todo 98). A pause also
  /// stops whatever the engine is still holding from the previous video.
  Future<void> _wantWhileLoading(bool value) {
    state = state.copyWith(wantPlaying: value);
    return value ? Future<void>.value() : _engine.pause();
  }

  /// Seek, and move the hold with it if one is up.
  ///
  /// Every seek in the app goes through here — the scrubber's release, the
  /// arrow keys, `J`/`L`, the deciles — so "scrubbing during a quality switch
  /// works" is one line rather than a rule each caller has to remember. Without
  /// it the scrubber would spring back to the held value the instant the user
  /// let go, which is worse than the snap-to-zero the hold exists to prevent.
  Future<void> seek(Duration to) {
    // Nothing to seek in until the open has finished.
    if (state.isUnplayable || state.isLoading) return Future<void>.value();
    // In the trailer: not a place in the video, which is what everything below keeps track of.
    if (state.isUpcoming) return _engine.seek(to);
    if (_isLive) {
      if (state.isSwitchingQuality) return Future<void>.value();
      final at = _engine.position;
      if (to > at) {
        if (!liveEdge.isBehind) return Future<void>.value(); // nothing is ahead of live
        // Up to the edge, or past what mpv has read: it cannot seek there, only open again.
        final buffered = _engine.buffer;
        if (to >= at + liveEdge.lag - LiveEdge.threshold || (buffered > Duration.zero && to > buffered)) return jumpToLive();
      }
      liveEdge.seeked();
    }
    final held = state.hold;
    if (held != null) state = state.copyWith(hold: held.at(to));
    ref.read(playbackSignalsProvider)._seeks.add(to);
    return _engine.seek(to);
  }

  /// Play or pause **explicitly**, rather than relative to whatever mpv thinks
  /// it is doing.
  ///
  /// This exists for the double-click undo. `playOrPause()` twice in the ~250 ms
  /// of a double click is not reliably a no-op: the second call reads a `playing`
  /// flag the first has not finished updating, so the pair can land as two
  /// toggles in the same direction and the "undo" pauses a video the click
  /// already paused. Restoring a recorded value has no such race.
  Future<void> setPlaying(bool value) {
    if (state.isUnplayable) return Future<void>.value();
    if (value && _heldAtEnd) return _replayHeld();
    if (state.isLoading) return _wantWhileLoading(value);
    // A track switch holds the video stopped, and a press is the state it ends in.
    if (state.isSwitchingAudio) {
      _playAfterAudioSwitch = value;
      return Future<void>.value();
    }
    if (_isLive && state.isSwitchingQuality) _livePlayIntent = value;
    // A switch in place ends by restarting playback, and a press made meanwhile has to be the
    // state it ends in: noted here, applied when it ends (see [_switchInPlace]).
    if (state.isSwitchingTrack) _playIntentDuringSwitch = value;
    return value ? _engine.play() : _engine.pause();
  }

  /// A relative seek, clamped. The ← → J L keys.
  ///
  /// Clamped rather than left to mpv because seeking past the end fires
  /// `completedStream`, and "press → four times near the end" would autoplay the
  /// next video instead of reaching the last few seconds of this one.
  Future<void> seekBy(Duration delta) {
    // Both from the hold during a quality switch. The engine reports zero for
    // each for those few seconds, so `J` would seek relative to the start of the
    // video, and the end-of-video clamp below would be skipped entirely.
    final hold = state.hold;
    final duration = hold?.duration ?? _engine.duration;
    var target = (hold?.position ?? _engine.position) + delta;
    if (target < Duration.zero) target = Duration.zero;
    // `>=`, not `>`: landing *exactly* on the duration ends the media, fires
    // `completedStream` and autoplays the next video — so pressing `→` near the
    // end could skip the video instead of reaching its last seconds.
    if (!_isLive && duration > Duration.zero && target >= duration) {
      target = duration - const Duration(milliseconds: 500);
      if (target < Duration.zero) target = Duration.zero;
    }
    return seek(target);
  }

  /// The `,` and `.` keys. One frame, from the decoder rather than from
  /// arithmetic — see [PlaybackEngine.stepFrame].
  Future<void> stepFrame(int direction) =>
      state.isUnplayable || state.isLoading ? Future<void>.value() : _engine.stepFrame(direction);

  /// The 0–9 keys: jump to that decile of the video.
  Future<void> seekToFraction(double fraction) {
    // The held duration during a switch, or the deciles are dead for those
    // seconds — the engine's duration is zero and this returns early.
    final duration = state.hold?.duration ?? _engine.duration;
    if (duration <= Duration.zero) return Future<void>.value();
    final clamped = fraction.clamp(0.0, 1.0);
    return seek(Duration(milliseconds: (duration.inMilliseconds * clamped).round()));
  }

  /// What the volume controls show: the setting, or nothing under a muted trailer.
  double get shownVolume => state.isTrailerMuted ? 0 : _engine.volume;

  /// mpv's scale is 0–100, and so is everything above this line.
  Future<void> setVolume(double volume) {
    final clamped = volume.clamp(0.0, 100.0);
    if (state.isTrailerMuted) {
      // Shown at nothing already, so only louder means anything, and it turns the sound on.
      if (clamped <= 0) return Future<void>.value();
      unawaited(_muteTrailer(false));
    }
    // Unmuting by dragging the slider is unmuting. Without this the level to
    // restore stays whatever it was before the *first* mute, forever.
    if (clamped > 0) _volumeBeforeMute = null;
    return _engine.setVolume(clamped);
  }

  /// From the setting even under a muted trailer: louder is heard at the viewer's own level.
  Future<void> nudgeVolume(double delta) =>
      delta < 0 && state.isTrailerMuted ? Future<void>.value() : setVolume(_engine.volume + delta);

  Future<void> toggleMute() {
    if (state.trailer?.isOnPlayer ?? false) {
      if (shownVolume > 0) return _muteTrailer(true);
      final heard = _muteTrailer(false);
      // Unless the viewer's own volume is at nothing as well: then the press is about that too.
      if (_engine.volume > 0) return heard;
    }
    final current = _engine.volume;
    if (current > 0) {
      _volumeBeforeMute = current;
      return _engine.setVolume(0);
    }
    // A restore to zero would be a mute toggle that never unmutes, which is what
    // happens if the video was already silent when it was first muted.
    final restored = _volumeBeforeMute ?? 100;
    _volumeBeforeMute = null;
    return _engine.setVolume(restored > 0 ? restored : 100);
  }

  /// A quality chosen while the video is still opening, when there is no ladder to choose
  /// from yet (todo 98). It is the height `open` picks the rung for when `playback.open`
  /// answers; one chosen after that, while the engine is loading, is switched to once the
  /// load is done.
  void chooseHeightWhileLoading(int height) {
    if (!state.isLoading) return;
    _preferredHeight = height;
    state = state.copyWith(preferredHeight: height);
  }

  /// Switch quality without reopening the *video*.
  ///
  /// **No RPC** (§3.5): asking the sidecar again would mint a second session for
  /// one watch and double the history entry. It does cost a media reopen inside
  /// mpv — capture position and play state, open the new URLs, seek back.
  ///
  /// **`isSwitchingQuality` stays true until the picture is back**, not until
  /// the calls are issued: F19 measured those at 306–743 ms against a median
  /// 4.1 s. It is what holds the black cover over the surface.
  Future<void> switchQuality(PlaybackVariant variant, {bool force = false, bool hideCover = false, bool reopen = false}) async {
    if (!force && state.variant == variant) return;
    // An audio track switch is under way and its new ladder is not here yet: the height is kept,
    // and [chooseAudioTrack] switches to it from the new ladder when it lands.
    if (!force && state.switchingAudioTrackId != null) {
      _preferredHeight = variant.height;
      state = state.copyWith(preferredHeight: variant.height, qualityAfterAudioSwitch: variant);
      return;
    }
    if (_isLive) {
      _preferredHeight = variant.height;
      state = state.copyWith(preferredHeight: variant.height);
      // While one is opening, the engine is stopped: that is not the viewer pausing.
      return _reopenLive(variant, play: state.isSwitchingQuality ? _livePlayIntent : _engine.playing);
    }
    // In place when the engine can: no cover, no reopen. [force] and [reopen] are the callers
    // that want the media opened again (a stuck restore, the fallback below).
    if (!force && !reopen && !state.isLoading && !state.isSwitchingQuality && state.hold == null) {
      if (_inPlaceBusy || _engine.canSwitchVideo(variant)) {
        await _switchInPlace(variant);
        return;
      }
    }
    // **Incremented, not merely read.** Two picks in quick succession — 1080 then
    // 720 — otherwise captured the *same* generation, so neither guard fired and
    // both ran `engine.open` against the same player, racing over which stream
    // won and both clearing the cover on the way out. Claiming a generation makes
    // the newer pick supersede the older one, exactly as it does in `open`.
    final generation = ++_generation;
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = null;
    final engine = _engine;

    _preferredHeight = variant.height;

    // **From the hold when another switch is still in flight.** That one's reopen has
    // already reset the engine's position and duration to zero, so a pick made
    // meanwhile read zero here and the video restarted from 0:00 when it landed
    // (measured 2026-10-24), and `engine.playing` is false until that open ends.
    final inFlight = state.hold;
    final position = inFlight?.position ?? engine.position;
    final duration = inFlight?.duration ?? engine.duration;
    final wasPlaying = inFlight != null ? _playingBeforeSwitch : engine.playing;
    _playingBeforeSwitch = wasPlaying;
    final started = DateTime.now();

    state = state.copyWith(
      variant: variant,
      preferredHeight: variant.height,
      isSwitchingQuality: !hideCover,
      // Set *before* the reopen, not after: `engine.open` resets the position
      // **and the duration** to zero on its way in, and anything watching would
      // paint both.
      hold: PlaybackHold(position: position, duration: duration),
    );

    try {
      // `retainSubtitle` because the reopen drops mpv's external subtitle track
      // (F19 reopens the media; §2.9). Reattaching inside `engine.open` rather
      // than here puts it after the audio attach, on the same freshly-loaded
      // file, instead of racing the load from out here.
      await engine.open(variant, play: wasPlaying, retainSubtitle: true, isLive: state.source?.durationMs == null);
      if (generation != _generation || _disposed) return;
      state = state.copyWith(audioMissing: engine.audioMissing);

      // **Subscribed before the seek is issued**: `positionStream` is a
      // broadcast stream, so attaching afterwards misses the seek's own event
      // and the cover sits there until the timeout.
      //
      // **The target is where the user is *now*** — the reopen takes seconds and
      // `seek` moves the hold during it, so a scrub mid-switch has named a newer
      // one. The captured local would drag them back to where they just left.
      final target = state.hold?.position ?? position;
      final picture =
          target > Duration.zero ? _waitForPicture(engine, target, wasPlaying) : null;
      if (target > Duration.zero) await engine.seek(target);
      if (generation != _generation || _disposed) return;
      final reopened = DateTime.now().difference(started).inMilliseconds;

      await picture;
      if (generation != _generation || _disposed) return;

      // The numbers the task asks for, from the app rather than from a stopwatch
      // held against the screen. Both of them: what the call cost, and what the
      // *viewer* waited for. Only the second one is the answer.
      stderr.writeln(
        'rill: quality -> ${variant.height}p${variant.fps} itag=${variant.itag} '
        'reopened in $reopened ms, picture back in '
        '${DateTime.now().difference(started).inMilliseconds} ms '
        '(resumed at ${position.inSeconds}s, playing=$wasPlaying)',
      );
    } on Object catch (e) {
      if (generation != _generation || _disposed) return;
      // The stream that was playing a moment ago is gone and this one would not
      // open. That is the same dead end as an empty ladder, and the same offer.
      stderr.writeln('rill: quality -> ${variant.height}p failed: ${redactStreamIp('$e')}');
      _fail('Could not switch to ${variant.height}p.', RpcRetryMode.user);
      return;
    } finally {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(isSwitchingQuality: false, hold: null);
      }
    }
  }

  bool get _isLive => state.source != null && state.source!.durationMs == null;

  /// How far behind live the stream is playing; meaningless for an ordinary video.
  final LiveEdge liveEdge = LiveEdge(now: () => liveNow());

  /// The clock [liveEdge] reads. Mutable only for tests.
  @visibleForTesting
  static DateTime Function() liveNow = DateTime.now;

  /// Back to the live moment, and playing: the LIVE button, and a seek that reaches the edge.
  ///
  /// **By opening the stream again, never by seeking.** A live HLS stream is not seekable to mpv
  /// beyond what it has cached, and after a pause the cache ends in the past (`architecture.md`
  /// F69). No RPC: the address is still good, and a second `playback.open` would be a second watch.
  Future<void> jumpToLive() {
    final variant = state.variant;
    if (!_isLive || variant == null || state.isLoading || state.isUnplayable || state.isSwitchingQuality) return Future<void>.value();
    if (!liveEdge.isBehind) return setPlaying(true);
    return _reopenLive(variant, play: true);
  }

  /// Open [variant] at the live moment. A quality switch on a live stream is this too: a position
  /// from the old timeline names nothing in the new one, so nothing is held and nothing is sought.
  Future<void> _reopenLive(PlaybackVariant variant, {required bool play}) async {
    final item = state.item;
    final generation = ++_generation;
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = null;
    _livePlayIntent = play;
    state = state.copyWith(variant: variant, isSwitchingQuality: true, hold: null);
    try {
      await _engine.open(variant, play: play, shouldPlay: () => _livePlayIntent, retainSubtitle: true, isLive: true);
      if (generation != _generation || _disposed) return;
      liveEdge.reset();
      state = state.copyWith(audioMissing: _engine.audioMissing, isSwitchingQuality: false);
      if (_livePlayIntent) {
        _armStallWatchdog(generation, variant);
      } else {
        liveEdge.openedPaused(_engine.position);
      }
    } on Object catch (e) {
      if (generation != _generation || _disposed) return;
      // The address may have run out (they last about six hours), so ask for a new one.
      stderr.writeln('rill: the live stream would not reopen (${redactStreamIp('$e')}), resolving it again');
      if (item == null) return;
      _refused.add(item.id);
      await open(item, wantPlaying: _livePlayIntent);
    }
  }

  /// What the viewer wants while a live stream is being opened again.
  bool _livePlayIntent = true;

  /// A switch in place is under way. Only one runs at a time: a pick made meanwhile is kept
  /// in [_queuedPick], and a later one replaces it, so the latest wins and those in between
  /// are dropped. (PR 27's mid-switch clock reset was the other way round: a second reopen
  /// started from the first one's zeroed clock.)
  bool _inPlaceBusy = false;
  PlaybackVariant? _queuedPick;

  /// Play or pause pressed while a switch is in flight: the state the switch must end in, the
  /// way [PlaybackState.wantPlaying] works during a load. Null when nothing was pressed.
  bool? _playIntentDuringSwitch;

  Future<void> _applyPlayIntent() async {
    final intent = _playIntentDuringSwitch;
    _playIntentDuringSwitch = null;
    if (intent == null || _disposed || _engine.playing == intent) return;
    await (intent ? _engine.play() : _engine.pause());
  }

  /// `switchQuality` without a reopen: the engine adds the new video, seeks to where the clock
  /// is, and removes the old one. If the engine says no, or the stream would not open, the
  /// media is reopened the old way with the cover, which is the smaller fallback.
  Future<void> _switchInPlace(PlaybackVariant variant) async {
    _preferredHeight = variant.height;
    if (_inPlaceBusy) {
      // The menu moves to the latest pick at once; the engine gets it when the switch ends.
      _queuedPick = variant;
      state = state.copyWith(variant: variant, preferredHeight: variant.height);
      return;
    }
    _inPlaceBusy = true;
    _playIntentDuringSwitch = null;
    final generation = _generation;
    final restore = state.variant;
    var next = variant;
    try {
      while (true) {
        state = state.copyWith(variant: next, preferredHeight: next.height, isSwitchingTrack: true);
        final started = DateTime.now();
        VideoSwitch result;
        try {
          result = await _engine.switchVideo(next);
        } on Object catch (e) {
          if (generation != _generation || _disposed) return;
          stderr.writeln('rill: in-place switch threw: ${redactStreamIp('$e')}');
          result = VideoSwitch.refused;
        }
        if (generation != _generation || _disposed) return;
        stderr.writeln(
          'rill: quality -> ${next.height}p${next.fps} itag=${next.itag} in place: ${result.name} in '
          '${DateTime.now().difference(started).inMilliseconds} ms',
        );
        if (result != VideoSwitch.done) {
          // Back to the old way for this pick; whatever was queued behind it is the newer wish,
          // so that is what the reopen goes to.
          final target = _queuedPick ?? next;
          _queuedPick = null;
          _inPlaceBusy = false;
          state = state.copyWith(isSwitchingTrack: false, variant: restore);
          await _applyPlayIntent();
          await switchQuality(target, reopen: true);
          return;
        }
        // The switch ends by restarting playback; what the viewer pressed meanwhile wins.
        // The switch ends by restarting playback; what the viewer pressed meanwhile wins.
        await _applyPlayIntent();
        final queued = _queuedPick;
        _queuedPick = null;
        if (queued == null || queued == next) break;
        next = queued;
      }
    } finally {
      _inPlaceBusy = false;
      _queuedPick = null;
      if (!_disposed && generation == _generation) state = state.copyWith(isSwitchingTrack: false);
    }
  }

  /// Play the video with another of its audio tracks (Task 39, `protocol.md` §3.5).
  ///
  /// **`playback.open` with `preload: true` and the track**: a whole new source whose variants
  /// carry it, signed on demand from the `/player` response the sidecar already holds, and no
  /// second session (a preload opens none), so the watch is not counted twice and the reports keep
  /// going to this one. Then the media changes the way a quality switch does: the engine's second
  /// player opens the same video with the new audio, aims it past the clock and swaps there
  /// ([PlaybackEngine.switchAudio]); where it cannot, the media is reopened at the position, with
  /// the play state, the captions and the volume as they were. The clock never goes back.
  ///
  /// **The video stops while it switches** ([PlaybackState.isSwitchingAudio]): the frame holds, the
  /// spinner shows, and it plays again once the new track is in, if it was playing.
  ///
  /// Only once the new audio is in does [PlaybackState.source] become the new one, so every
  /// later quality switch, recovery reopen and audio-only toggle stays on the chosen track.
  ///
  /// **A pick made while the player is busy waits its turn** (a quality switch, or the clock held
  /// after a restore or a reopen): the menu ticks it, as busy, at once, a later pick replaces it,
  /// and picking the playing track again cancels it. Once its switch has started, another pick is
  /// ignored (two swaps in flight would drop each other's standby). A quality picked during a track
  /// switch is kept, ticked, and switched to from the new ladder afterwards.
  Future<void> chooseAudioTrack(String trackId) async {
    final item = state.item;
    final source = state.source;
    if (item == null || source == null || state.isLoading || state.error != null) return;
    if (!source.audioTracks.any((track) => track.id == trackId)) return;
    final pending = state.switchingAudioTrackId;
    if (pending != null && !_audioPickWaiting) return;
    if (trackId == (pending ?? source.audioTrackId)) return;

    final token = ++_audioSwitch;
    final previousChoice = pending != null ? _choiceBeforeSwitch : _audioChoice;
    _choiceBeforeSwitch = previousChoice;
    if (trackId == source.audioTrackId) {
      // Back to the track that plays, while another pick waited: that pick is called off.
      _audioPickWaiting = false;
      _audioChoice = previousChoice;
      await _finishAudioSwitch();
      return;
    }
    final opens = _opens;
    _audioChoice = (videoId: item.id, trackId: trackId);
    state = state.copyWith(switchingAudioTrackId: trackId);
    bool stillWanted() => !_disposed && token == _audioSwitch && opens == _opens && state.item?.id == item.id;

    try {
      // Its turn: a reopen, a quality switch or a seek back holding the clock would race the swap.
      // A Dart field read, not the engine's (invariant 9), and capped like the hold itself.
      _audioPickWaiting = true;
      final giveUpAt = DateTime.now().add(const Duration(seconds: 30));
      while (state.isChangingQuality || state.hold != null || _inPlaceBusy) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (!stillWanted()) return;
        if (DateTime.now().isAfter(giveUpAt)) {
          stderr.writeln('rill: audio track $trackId waited 30 s for the player and was given up');
          _audioChoice = previousChoice;
          return;
        }
      }
      _audioPickWaiting = false;
      final playing = state.source;
      if (playing == null) return;
      final started = DateTime.now();

      // **Stopped while it switches**, with the spinner up: the paused swap is then a flip at the
      // exact position (the second player aims at a clock that stands still), and the reopen
      // fallback opens paused. [_finishAudioSwitch] plays again if it was playing.
      _playAfterAudioSwitch = _engine.playing;
      state = state.copyWith(isSwitchingAudio: true);
      if (_playAfterAudioSwitch) await _engine.pause();
      if (!stillWanted()) return;

      final response = await RpcClient.instance.call('playback.open', {
        'videoId': item.id,
        'preload': true,
        'audioTrackId': trackId,
      });
      if (!stillWanted()) return;
      final fresh = PlaybackSource.fromJson(response as Map<String, dynamic>);
      if (fresh.audioTrackId != trackId) {
        // The sidecar no longer has it (`audioTrackId` is always the truth): keep what plays.
        stderr.writeln('rill: audio track $trackId is no longer offered; keeping ${playing.audioTrackId}');
        _audioChoice = previousChoice;
        return;
      }
      // This watch's session, not the preload's, which is not reportable (§3.6).
      final next = fresh.copyWith(sessionId: playing.sessionId);
      final current = state.variant;
      final variant = next.variants.where((v) => current != null && v.height == current.height && v.fps == current.fps).firstOrNull ??
          variantFor(next.variants, _preferredHeight);
      if (variant == null) {
        _audioChoice = previousChoice;
        return;
      }

      final result = await _engine.switchAudio(variant);
      if (!stillWanted()) return;
      if (result == VideoSwitch.done) {
        state = state.copyWith(source: next, variant: variant, audioMissing: _engine.audioMissing);
        stderr.writeln('rill: audio track -> $trackId by the second player in ${DateTime.now().difference(started).inMilliseconds} ms');
      } else {
        // The fallback: the media reopened where the clock is, as a refused quality switch is.
        stderr.writeln('rill: audio track -> $trackId: second player ${result.name}, reopening at the position');
        state = state.copyWith(source: next);
        await switchQuality(variant, force: true);
      }
    } on Object catch (e) {
      if (!stillWanted()) return;
      stderr.writeln('rill: audio track $trackId failed: ${redactStreamIp('$e')}');
      _audioChoice = previousChoice;
    } finally {
      if (token == _audioSwitch) _audioPickWaiting = false;
      if (!_disposed && token == _audioSwitch && opens == _opens) await _finishAudioSwitch();
    }
  }

  /// The end of a track switch, landed or not: the menu and the spinner stop showing it, the video
  /// plays again if it was playing, and a quality picked meanwhile is switched to from the ladder
  /// that plays now. Only that pick: the rung the switch
  /// itself kept (the same height and fps) is not second-guessed by [variantFor], which would move
  /// a viewer on a 1080p30 rung to the 1080p60 one ranked above it.
  Future<void> _finishAudioSwitch() async {
    final picked = state.qualityAfterAudioSwitch;
    final wasSwitching = state.isSwitchingAudio;
    state = state.copyWith(switchingAudioTrackId: null, isSwitchingAudio: false, qualityAfterAudioSwitch: null);
    if (wasSwitching && _playAfterAudioSwitch && !_engine.playing) await _engine.play();
    _playAfterAudioSwitch = false;
    final now = state.variant;
    if (picked == null || now == null || (picked.height == now.height && picked.fps == now.fps)) return;
    final wanted = state.variants.where((v) => v.height == picked.height && v.fps == picked.fps).firstOrNull ??
        variantFor(state.variants, picked.height);
    if (wanted != null && wanted != now) unawaited(switchQuality(wanted));
  }

  /// Turn the video track off or on for audio-only, without reopening.
  ///
  /// Toggling `vid` keeps the position and the audio stream undisturbed, which
  /// is why §2.4 chose it over reopening the media. **The two directions are
  /// not symmetric, though, and §2.4 used to claim they were.** Dropping the
  /// track is immediate. Restoring it is a cold refetch — see
  /// [PlaybackState.isRestoringVideo] — so it gets a spinner and the other
  /// direction does not.
  Future<void> _applyAudioMode(bool audioOnly) async {
    final token = ++_audioModeToggle;
    final generation = _generation;

    if (audioOnly) {
      // Nothing to wait for, and nothing to look at either: the artwork is
      // already over the surface. Also clears a restore this toggle overtook,
      // so a fast off-on-off cannot leave the spinner up.
      if (state.isRestoringVideo) state = state.copyWith(isRestoringVideo: false);
      _restoreWatchdog?.cancel();
      _restoreWatchdog = null;
      await _engine.setVideoTrack(false);
      return;
    }

    state = state.copyWith(isRestoringVideo: true);
    final started = DateTime.now();
    try {
      await _engine.setVideoTrack(true);
      _armRestoreWatchdog(token, generation);
      await _waitForVideoTrack(token);
      // The same number `switchQuality` reports, for the same reason: what the
      // *viewer* waited for, from the app rather than a stopwatch held against
      // the screen. It is also the only way to tell a spinner that correctly
      // stayed hidden from one that is broken.
      if (token == _audioModeToggle) {
        stderr.writeln(
          'rill: audio-only -> video, picture back in '
          '${DateTime.now().difference(started).inMilliseconds} ms',
        );
      }
    } finally {
      // Not if a newer toggle owns the flag — it is responsible for clearing
      // its own, and this one must not clear it out from under it.
      if (!_disposed && generation == _generation && token == _audioModeToggle) {
        state = state.copyWith(isRestoringVideo: false);
      }
    }
  }

  /// Wait until mpv has a picture again.
  ///
  /// **Keyed on `vo-configured`, and nothing else works.** The first version of
  /// this waited on `widthStream` and returned instantly every time, because
  /// media_kit's cached width survives `vid=no` untouched — measured
  /// 2026-09-23, along with the `VideoController`'s `rect`, which is stale for
  /// the same reason, and mpv's own `width`, which comes back the instant the
  /// track is re-enabled and so is 5 seconds early. `vo-configured` is `no` for
  /// the whole audio-only phase and flips when the picture is actually there.
  Future<void> _waitForVideoTrack(int token) async {
    if (_engine.videoOutputReady) return;
    try {
      await _engine.videoOutputStream
          .firstWhere((ready) => ready || _disposed || token != _audioModeToggle)
          .timeout(const Duration(seconds: 30));
    } on Object {
      // Bounded on purpose: a spinner that never comes down is worse than one
      // that gives up on a picture that was never coming.
      stderr.writeln('rill: no picture after leaving audio-only — clearing the spinner');
    }
  }

  /// Watch a restore from audio-only for the state it can occasionally wedge
  /// in: the player says it is playing, nothing is loading, and the position
  /// does not move — no picture, no sound, and play/pause does nothing.
  /// Observed rarely, never caught live, cause unknown; `docs/todo.md` 44.
  ///
  /// Sampled rather than event-driven because the symptom *is* the absence of
  /// events. Reads only the engine's cached values (hard invariant 9). The
  /// clock runs only while the player says it is playing, so a pause is never
  /// mistaken for a stall.
  ///
  /// Done once the picture is back *and* the position has moved forward by
  /// about a tick — both, because either one alone has been seen without the
  /// other: sound over no picture, and a picture that never moved.
  void _armRestoreWatchdog(int token, int generation, {int attempt = 0}) {
    _restoreWatchdog?.cancel();
    var last = _engine.position;
    var stalled = Duration.zero;
    _restoreWatchdog = Timer.periodic(restoreStallTick, (timer) {
      if (_disposed || generation != _generation || token != _audioModeToggle) {
        timer.cancel();
        return;
      }
      final now = _engine.position;
      final moved = now - last;
      last = now;
      // Forward by roughly one tick is playback; a seek jumps further, or back.
      final playing = moved > Duration.zero && moved < restoreStallTick * 3;
      if (playing && _engine.videoOutputReady) {
        timer.cancel();
        _restoreWatchdog = null;
        return;
      }
      if (playing ||
          !_engine.playing ||
          state.isLoading ||
          state.isSwitchingQuality ||
          state.error != null) {
        stalled = Duration.zero;
        return;
      }
      stalled += restoreStallTick;
      if (stalled < restoreStallGrace) return;
      timer.cancel();
      _restoreWatchdog = null;
      unawaited(_recoverStuckRestore(token, generation, attempt, now));
    });
  }

  /// First what fixes it by hand — back to audio-only and out again, which
  /// resumes it at once — then, if that wedges too, a reopen of the same
  /// variant at the same position through the quality-switch path. Nothing
  /// after that: a reopen that still does not play is not this bug.
  Future<void> _recoverStuckRestore(
    int token,
    int generation,
    int attempt,
    Duration at,
  ) async {
    // Everything the engine can say without a blocking read, so a log from a
    // user who hit this tells us which half of the pipeline stopped.
    stderr.writeln(
      'rill: stuck after leaving audio-only at ${at.inMilliseconds} ms '
      '(picture ${_engine.videoOutputReady}, buffering ${_engine.buffering}, '
      'buffer ${_engine.buffer.inMilliseconds} ms) — '
      '${attempt == 0 ? 'toggling the video track off and on' : 'reopening'}',
    );
    if (attempt > 0) {
      final variant = state.variant;
      if (variant != null) await switchQuality(variant, force: true);
      return;
    }
    state = state.copyWith(isRestoringVideo: true);
    try {
      await _engine.setVideoTrack(false);
      if (_disposed || generation != _generation || token != _audioModeToggle) return;
      await _engine.setVideoTrack(true);
      _armRestoreWatchdog(token, generation, attempt: attempt + 1);
      await _waitForVideoTrack(token);
    } finally {
      if (!_disposed && generation == _generation && token == _audioModeToggle) {
        state = state.copyWith(isRestoringVideo: false);
      }
    }
  }

  /// Wait until playback is back where it was.
  ///
  /// **Past [resumeAt] while playing, merely at it while paused, and the
  /// difference is 5 seconds of wrong picture.** mpv reports `time-pos` at the
  /// target as soon as it *accepts* the seek — measured 2026-08-12: reported at
  /// 448 ms, actually moved past it at 5343 ms — so an "at or past" test lifts
  /// the cover in the middle of the stall it exists to hide. A paused switch
  /// never advances, so there "at" is all there is.
  ///
  /// **Bounded**, or a stream that never reaches the position leaves a black
  /// rectangle where the player was. F19's worst resume was 12.0 s.
  ///
  /// **The target is re-read per event, not captured**: a scrub during the
  /// switch moves the hold, and a backward seek would otherwise leave the cover
  /// up waiting to pass a point the user chose to be behind.
  Future<void> _waitForPicture(
    PlaybackEngine engine,
    Duration resumeAt,
    bool playing,
  ) async {
    try {
      await engine.positionStream.firstWhere((position) {
        if (_disposed) return true;
        final target = state.hold?.position ?? resumeAt;
        return playing ? position > target : position >= target;
      }).timeout(const Duration(seconds: 25));
    } on Object {
      // Timed out, or the stream closed under us. Uncovering on a timeout is the
      // deliberate half of the bound above.
      stderr.writeln('rill: quality switch never reached ${resumeAt.inSeconds}s — uncovering');
    }
  }

  /// Move the queue's cursor back one, if there is one. The previous button.
  void previous() => ref.read(queueProvider.notifier).back();

  /// Move it forward. Distinct from autoplay only in what triggers it.
  void next() => ref.read(queueProvider.notifier).advance();

  /// Stop and forget the current video — the mini-player's close button.
  Future<void> stop() async {
    _generation++;
    _stopWaiting();
    _endSession(reportState: 'paused');
    await _engine.stop();
    ref.read(queueProvider.notifier).clear();
    state = const PlaybackState();
  }
}

final playbackProvider =
    NotifierProvider<PlaybackController, PlaybackState>(PlaybackController.new);
