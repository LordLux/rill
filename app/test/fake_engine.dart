import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:rill/data/playback/engine.dart';
import 'package:rill/data/zoom/zoom_geometry.dart';
import 'package:rill/data/zoom/zoomed_video.dart';
import 'package:rill/domain/playback_source.dart';

/// A [PlaybackEngine] with no libmpv behind it.
///
/// `flutter test` has no native player, so this is the only way to test what the
/// playback controller *does* — which variant it opens, when it opens one at
/// all, and what it does when a media ends. It also records enough to assert the
/// things that would otherwise only be visible on screen.
class FakeEngine implements PlaybackEngine {
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _buffer = StreamController<Duration>.broadcast();
  final _width = StreamController<int?>.broadcast();
  final _videoOutput = StreamController<bool>.broadcast();
  final _height = StreamController<int?>.broadcast();
  final _volume = StreamController<double>.broadcast();
  final _completed = StreamController<bool>.broadcast();

  /// Every variant handed to [open], in order.
  final List<PlaybackVariant> opened = [];
  int stopCount = 0;
  int disposeCount = 0;
  final List<Duration> seeks = [];

  /// Every [stepFrame] direction, in order. `-1` and `1` — the `,` and `.` keys.
  final List<int> frameSteps = [];

  /// Every volume handed to [setVolume], in order — "it looked silent" is not an assertion.
  final List<double> volumes = [];

  Duration _positionValue = Duration.zero;
  Duration _durationValue = Duration.zero;
  bool _playingValue = false;
  bool _bufferingValue = false;
  Duration _bufferValue = Duration.zero;
  int? _widthValue;
  int? _heightValue;
  double _volumeValue = 100;

  @override
  Stream<Duration> get positionStream => _position.stream;
  @override
  Stream<Duration> get durationStream => _duration.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<Duration> get bufferStream => _buffer.stream;
  @override
  Stream<int?> get widthStream => _width.stream;
  @override
  Stream<int?> get heightStream => _height.stream;
  @override
  Stream<double> get volumeStream => _volume.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Duration get position => _positionValue;
  @override
  Duration get duration => _durationValue;
  @override
  bool get playing => _playingValue;
  @override
  bool get buffering => _bufferingValue;
  @override
  Duration get buffer => _bufferValue;
  @override
  int? get width => _widthValue;
  @override
  int? get height => _heightValue;
  @override
  double get volume => _volumeValue;

  /// Stands in for the `Texture` widget. Keyed so a test can find it wherever
  /// it is currently mounted — which is the point: there is one surface, and it
  /// moves between the watch page and the mini-player.
  static const Key surfaceKey = ValueKey('fake-video-surface');

  @override
  final LayerLink videoLayerLink = LayerLink();

  @override
  Widget videoWidget({BoxFit fit = BoxFit.contain}) {
    return ZoomedVideo(zoom: zoom, child: const SizedBox.expand(key: pictureKey));
  }

  /// What the zoom transforms: a test measures it on screen.
  static const Key pictureKey = ValueKey('fake-video-picture');

  @override
  final ValueNotifier<ZoomView> zoom = ValueNotifier(ZoomView.none);

  @override
  int? frameHandle = 1;

  @override
  Widget videoSurface({BoxFit fit = BoxFit.contain}) =>
      CompositedTransformTarget(
        link: videoLayerLink,
        child: SizedBox.expand(key: surfaceKey, child: videoWidget(fit: fit)),
      );

  /// False makes every open with a separate audio stream behave as a dead audio URL does.
  bool audioLoads = true;

  bool _audioMissing = false;
  final _audioMissingChanges = StreamController<bool>.broadcast();

  @override
  bool get audioMissing => _audioMissing;

  @override
  Stream<bool> get audioMissingStream => _audioMissingChanges.stream;

  bool _seeking = false;
  final _seekingChanges = StreamController<bool>.broadcast();

  @override
  bool get seeking => _seeking;

  @override
  Stream<bool> get seekingStream => _seekingChanges.stream;

  /// mpv reporting a seek in progress, or over.
  void setSeeking(bool value) {
    _seeking = value;
    _seekingChanges.add(value);
  }

  /// The audio track turning up after the open had decided it was missing: the track list
  /// trailing its grace on a loaded machine.
  void audioArrivesLate() {
    _audioMissing = false;
    _audioMissingChanges.add(false);
  }

  /// Whether [switchVideo] works in place. Off by default so the tests written for the reopen
  /// keep testing it; the in-place ones turn it on.
  bool inPlaceSwitch = false;

  /// Every variant handed to [switchVideo] that was accepted, in order.
  final List<PlaybackVariant> switched = [];

  /// What the next [switchVideo] answers, once.
  VideoSwitch? nextSwitchResult;

  /// Held by a test that needs a switch to still be in flight.
  Future<void>? switchGate;

  /// What a switch leaves the playing state as when it ends, whatever it was: a switch ends by
  /// restarting playback, so on the real engine it can undo a pause pressed meanwhile.
  bool? playingAfterSwitch;

  /// Switches begun and not yet ended: more than one means the caller did not serialise.
  int switchesInFlight = 0;
  int maxSwitchesInFlight = 0;

  PlaybackVariant? _current;

  @override
  bool canSwitchVideo(PlaybackVariant variant) => inPlaceSwitch && variant.audioUrl != null && variant.audioUrl == _current?.audioUrl;

  @override
  Future<VideoSwitch> switchVideo(PlaybackVariant variant) async {
    if (!canSwitchVideo(variant)) return VideoSwitch.unsupported;
    switchesInFlight++;
    if (switchesInFlight > maxSwitchesInFlight) maxSwitchesInFlight = switchesInFlight;
    try {
      final gate = switchGate;
      if (gate != null) await gate;
      final result = nextSwitchResult ?? VideoSwitch.done;
      nextSwitchResult = null;
      if (result == VideoSwitch.done) {
        switched.add(variant);
        _current = variant;
        setWidth(variant.height * 16 ~/ 9);
        setHeight(variant.height);
        if (playingAfterSwitch != null) setPlaying(playingAfterSwitch!);
      }
      return result;
    } finally {
      switchesInFlight--;
    }
  }

  /// Every variant handed to [switchAudio], in order, whatever it answered.
  final List<PlaybackVariant> audioSwitches = [];

  /// What [switchAudio] answers. `unsupported` by default, as a plain engine does: the caller
  /// reopens. A test of the second player's path sets `done`.
  VideoSwitch audioSwitchResult = VideoSwitch.unsupported;

  /// Held by a test that needs a track switch to still be in flight.
  Future<void>? audioSwitchGate;

  @override
  Future<VideoSwitch> switchAudio(PlaybackVariant variant) async {
    audioSwitches.add(variant);
    final gate = audioSwitchGate;
    if (gate != null) await gate;
    final result = audioSwitchResult;
    if (result == VideoSwitch.done) _current = variant;
    return result;
  }

  /// Held open by a test that needs `open` to still be in flight later. media_kit really can
  /// take ~20 s here, waiting on a duration before it attaches the audio track.
  Future<void>? openGate;

  /// What this engine's upcoming [open] calls throw instead of succeeding, in order, consumed
  /// as thrown. The failures the controller has to survive (todo 119: the slate's text, the
  /// log's redaction, and the restart experiment's two verdicts). Empty by default.
  final List<Object> openErrors = [];

  /// Every ASS document handed to [setSubtitle], nulls included.
  ///
  /// A log rather than just the current value: "the caption survived a quality
  /// switch" is a claim about the *sequence* — detached by the reopen, then put
  /// back — and a test reading only the final value cannot tell that from one
  /// where nothing ever happened.
  final List<String?> subtitles = [];

  String? _subtitle;

  @override
  String? get subtitle => _subtitle;

  @override
  Future<void> setSubtitle(String? ass) async {
    _subtitle = ass;
    subtitles.add(ass);
  }

  bool? subtitleVisible;

  @override
  Future<void> setSubtitleVisible(bool visible) async {
    subtitleVisible = visible;
  }

  /// What a test pushes to stand in for mpv's `sub-text`.
  ///
  /// Broadcast, because the drag layer and a test can both be listening, and a
  /// single-subscription stream would make the second listener an error rather
  /// than a second listener.
  final StreamController<String?> subtitleText = StreamController<String?>.broadcast();

  @override
  Stream<String?> get subtitleTextStream => subtitleText.stream;

  @override
  Future<void> open(
    PlaybackVariant variant, {
    bool play = true,
    bool Function()? shouldPlay,
    bool retainSubtitle = false,
    bool isLive = false,
  }) async {
    opened.add(variant);
    audibleAtOpen.add(audibleVolume);
    if (openErrors.isNotEmpty) throw openErrors.removeAt(0);
    _current = variant;
    // Exactly `MediaKitEngine`'s behaviour: the reopen drops mpv's external
    // subtitle track, and only `retainSubtitle` puts it back. Modelled here
    // rather than assumed away, because "captions survive a quality switch" is
    // otherwise a test that passes against an engine that never dropped them.
    // The document stays through a retained reopen, as in `MediaKitEngine`: the caption layer
    // draws from it, and it is mpv's own track that the reopen drops.
    final retained = retainSubtitle ? _subtitle : null;
    if (!retainSubtitle) _subtitle = null;

    // **Cleared on the way in, before anything is awaited — as `MediaKitEngine`
    // does.** A reopened media reports nothing valid until it loads, and that is
    // the whole hazard a quality switch has to paper over. The fake used to keep
    // the previous duration and set the new one only on the way *out*, so the
    // window where the engine says `0 of 0` did not exist here at all — and the
    // bug where the scrubber's range collapses to 1 ms and pins the thumb to the
    // far right was invisible to every test in this file.
    emitPosition(Duration.zero);
    _durationValue = Duration.zero;
    _duration.add(_durationValue);
    setWidth(null);
    setHeight(null);
    _audioMissing = false;

    // As `MediaKitEngine`: a stop (or a newer open) while this one waits ends it.
    final stopsAtStart = stopCount;
    final gate = openGate;
    if (gate != null) await gate;
    if (stopCount != stopsAtStart) throw const OpenSuperseded();

    // The audio did not load. Video mode plays on without it and says so; audio-only has
    // nothing left to play and fails, with the engine stopped.
    if (variant.audioUrl != null && !audioLoads) {
      if (!videoTrackEnabled) {
        await stop();
        throw const AudioUnavailable();
      }
      _audioMissing = true;
    }

    _durationValue = const Duration(minutes: 10);
    _duration.add(_durationValue);
    // The real engine clears this and lets mpv report what it actually decodes.
    // Here the variant is taken at its word, which is enough for "the menu marks
    // what is playing" without pretending to model a mid-stream downgrade.
    setWidth(variant.height * 16 ~/ 9); // Best guess for fake
    setHeight(variant.height);
    // Asked after the gate, as `MediaKitEngine` asks it after its own waits.
    setPlaying(play && (shouldPlay?.call() ?? true));
    if (retained != null) await setSubtitle(retained);
  }

  /// Track whether video track was toggled, for test assertions.
  bool videoTrackEnabled = true;

  @override
  Stream<bool> get videoOutputStream => _videoOutput.stream;

  @override
  bool get videoOutputReady => _videoOutputReady;
  bool _videoOutputReady = true;

  /// The first frame after the video output is reconfigured.
  ///
  /// Separate from [setVideoTrack] on purpose: on the real engine re-enabling
  /// the track and having a picture are 5 seconds apart, and that gap is the
  /// whole thing under test.
  void setVideoOutputReady(bool ready) {
    _videoOutputReady = ready;
    _videoOutput.add(ready);
  }

  /// Every [setVideoTrack] call in order — a recovery is an off-and-on that the
  /// final value alone cannot show.
  final videoTrackCalls = <bool>[];

  @override
  Future<void> setVideoTrack(bool enabled) async {
    videoTrackEnabled = enabled;
    videoTrackCalls.add(enabled);
    // Models `vid=no`: mpv tears the video output down, so `vo-configured`
    // goes false immediately. Re-enabling does *not* bring it back here —
    // the test decides when the picture lands, because that delay is the
    // behaviour being modelled.
    if (!enabled) {
      _videoOutputReady = false;
      _videoOutput.add(false);
    }
  }

  @override
  Future<void> play() async => setPlaying(true);
  @override
  Future<void> pause() async => setPlaying(false);
  @override
  Future<void> playOrPause() async => setPlaying(!_playingValue);
  /// Record the seek and go nowhere. Stands in for mpv taking its time — which
  /// is the ordinary case, not a pathological one: F19 measured a median 4.1 s
  /// between a seek being issued and the position coming back.
  bool swallowSeeks = false;

  /// Reports the target and stops there, which is what a seek does. Playback
  /// carrying on *past* the target is a separate thing a test drives with
  /// [emitPosition] — modelling it in here silently added 100 ms to every
  /// subsequent relative seek and broke the arithmetic the shortcut tests pin.
  @override
  Future<void> seek(Duration to) async {
    seeks.add(to);
    if (!swallowSeeks) emitPosition(to);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    _volumeValue = volume;
    _volume.add(volume);
  }

  /// Every gain handed to [setOutputGain], in order: the sleep timer's fade, which must never show
  /// in [volumes] (it fades the output, not the setting).
  final List<double> gains = [];
  double _gain = 1;

  @override
  double get outputGain => _gain;

  @override
  Future<void> setOutputGain(double gain) async {
    gains.add(gain);
    _gain = gain;
  }

  bool _muted = false;

  @override
  bool get muted => _muted;

  @override
  Future<void> setMuted(bool muted) async => _muted = muted;

  /// What would reach the speakers: the setting times the gain, and nothing while muted.
  double get audibleVolume => _muted ? 0 : _volumeValue * _gain;

  /// [audibleVolume] as each media in [opened] began to load.
  final List<double> audibleAtOpen = [];

  /// mpv's `frame-step` pauses; so does this, or the assertion "stepping a frame
  /// leaves a still picture" would pass here and fail in front of a user.
  @override
  Future<void> stepFrame(int direction) async {
    frameSteps.add(direction);
    setPlaying(false);
  }

  /// One of the hover preview's two "there is a picture now" signals, and what
  /// the busy spinner watches.
  void setBuffering(bool value) {
    _bufferingValue = value;
    _buffering.add(value);
  }

  /// Held, a stop is asked for and has not happened yet, as while the second player is let go.
  Future<void>? stopGate;

  @override
  Future<void> stop() async {
    if (stopGate != null) await stopGate;
    stopCount++;
    _current = null;
    _audioMissing = false;
    setPlaying(false);
    // As media_kit's `stop`: the clock goes back to zero, so anything reading the position
    // after one is reading a media that is gone.
    emitPosition(Duration.zero);
    _durationValue = Duration.zero;
    _duration.add(_durationValue);
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    await _position.close();
    await _duration.close();
    await _playing.close();
    await _buffering.close();
    await _buffer.close();
    await _width.close();
    await _videoOutput.close();
    await _height.close();
    await _volume.close();
    await _completed.close();
  }

  // --- test drivers ---

  void emitPosition(Duration value) {
    _positionValue = value;
    _position.add(value);
  }

  void emitBuffer(Duration value) {
    _bufferValue = value;
    _buffer.add(value);
  }

  void emitDuration(Duration value) {
    _durationValue = value;
    _duration.add(value);
  }

  /// The audio being reported missing (or not) as it happens, as opposed to [audioArrivesLate].
  void emitAudioMissing(bool value) {
    _audioMissing = value;
    _audioMissingChanges.add(value);
  }

  void setWidth(int? value) {
    _widthValue = value;
    _width.add(value);
  }

  void setHeight(int? value) {
    _heightValue = value;
    _height.add(value);
  }

  void setPlaying(bool value) {
    _playingValue = value;
    _playing.add(value);
  }

  /// The media reached its end — what drives queue autoplay — wherever the position happens to be.
  void complete() => _completed.add(true);

  /// The media reached its end as a real file does: the position goes to the duration first. What
  /// the playback controller's tests mean by "the video ended", since it now tells that from
  /// [cutOff].
  void completeAtEnd() {
    emitPosition(_durationValue);
    _completed.add(true);
  }

  /// The file ended where it was, short of its duration: a dropped connection is an end of file
  /// to mpv (`todo.md` 107).
  void cutOff() => _completed.add(true);
}
