/// The zoom of the video playing now — Task 41, `architecture.md` §2.21: which mode, how far
/// zoomed in, what auto mode crops, and the scanning that decides it.
///
/// Nothing here is remembered. A different video starts from the settings' default; the same
/// video keeps its zoom through a quality switch, a second-player swap, a reopen and audio-only.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/playback/engine.dart';
import '../../data/zoom/auto_crop.dart';
import '../../data/zoom/bar_detect.dart';
import '../../data/zoom/frame_grab.dart';
import '../../data/zoom/zoom_geometry.dart';
import '../audio_mode_controller.dart';
import '../playback_controller.dart';
import '../player/view_mode.dart';
import '../player_shell.dart';
import 'zoom_settings.dart';

/// Reads the picture of the video output named [handle] and measures it. Null when there is none.
typedef ZoomScan = Future<BarMeasurement?> Function(int handle, int threshold);

final zoomScanProvider = Provider<ZoomScan>(
  (ref) => (handle, threshold) async => (await FrameGrabber.instance.grab(handle, threshold: threshold))?.measurement,
);

/// The crop's rules, with their waits. Overridden by tests that cannot wait six seconds.
final zoomAutoCropProvider = Provider<AutoCrop Function()>((ref) => AutoCrop.new);

/// Whether the app's window can be seen at all. Overridden by tests.
final zoomOnScreenProvider = Provider<bool Function()>((ref) => () {
      final state = WidgetsBinding.instance.lifecycleState;
      return state != AppLifecycleState.hidden && state != AppLifecycleState.paused && state != AppLifecycleState.detached;
    });

/// While a crop is waiting to be confirmed, scans are no further apart than this.
const Duration kConfirmInterval = Duration(seconds: 2);

@immutable
class ZoomState {
  const ZoomState({this.mode = ZoomMode.original, this.steps = 0, this.crop = Crop.none});

  final ZoomMode mode;

  /// Zoom-in steps of 10% on top of [mode].
  final int steps;

  /// What [ZoomMode.auto] crops.
  final Crop crop;

  /// "100%".
  int get percent => 100 + steps * 10;

  ZoomState copyWith({ZoomMode? mode, int? steps, Crop? crop}) =>
      ZoomState(mode: mode ?? this.mode, steps: steps ?? this.steps, crop: crop ?? this.crop);

  @override
  bool operator ==(Object other) => other is ZoomState && other.mode == mode && other.steps == steps && other.crop == crop;

  @override
  int get hashCode => Object.hash(mode, steps, crop);

  @override
  String toString() => 'ZoomState($mode, steps: $steps, $crop)';
}

/// Whether a crop is drawn: where the player is wider than the video, in fullscreen and in theatre
/// on the watch page. The theatre flag outlives the page, hence the route.
final zoomCropsProvider = Provider<bool>((ref) {
  final view = ref.watch(playerViewProvider);
  return view.fullscreen || (view.theatre && ref.watch(currentRouteProvider) == watchRouteName);
});

class ZoomController extends Notifier<ZoomState> {
  late PlaybackEngine _engine;
  late AutoCrop _auto;

  /// The video the state above belongs to.
  String? _videoId;
  double? _aspect;

  Timer? _timer;
  bool _scanning = false;

  /// The viewer picked *Auto* and has not had a crop for it yet.
  bool _asked = false;

  /// Runs only while scans do, so a pause does not count toward the time a crop must hold.
  Duration _scanClock = Duration.zero;

  @override
  ZoomState build() {
    _engine = ref.watch(playbackEngineProvider);
    _auto = ref.watch(zoomAutoCropProvider)();
    final width = _engine.widthStream.listen((_) => _aspectChanged());
    final height = _engine.heightStream.listen((_) => _aspectChanged());
    final playing = _engine.playingStream.listen((_) => _schedule(soon: true));
    ref.onDispose(() {
      _timer?.cancel();
      width.cancel();
      height.cancel();
      playing.cancel();
    });

    // **Only a change of video resets.** A reopen of the same one (quality, recovery, retry) and a
    // second-player swap leave the item alone, and so the zoom. A trailer is a video of its own.
    ref.listen(playbackProvider.select((playback) => playback.videoOnPlayer), (previous, next) => _videoChanged(next));
    ref.listen(zoomSettingsProvider, _settingsChanged);
    ref.listen(audioModeProvider, (previous, next) => _schedule(soon: true));
    // **Crops are drawn in fullscreen and theatre alone; zoom steps everywhere.** The mode and the
    // crop are kept, and scanning goes on, so entering either shows them at once.
    ref.listen(zoomCropsProvider, (previous, next) => _publish());

    _videoId = ref.read(playbackProvider).videoOnPlayer;
    _aspect = _decodedAspect();
    final initial = ZoomState(mode: ref.read(zoomSettingsProvider).defaultMode);
    scheduleMicrotask(() {
      _publish();
      _schedule(soon: true);
    });
    return initial;
  }

  // --- What the viewer picks, for this video ---

  /// Whether [mode] can be picked now: a crop only where one is drawn, [ZoomMode.original] anywhere.
  bool canPick(ZoomMode mode) =>
      ref.read(zoomSettingsProvider).enabled && (mode == ZoomMode.original || ref.read(zoomCropsProvider));

  void setMode(ZoomMode mode) {
    if (!canPick(mode)) return;
    // Picking a mode starts it unzoomed.
    _asked = mode.kind == ZoomKind.auto;
    _set(state.copyWith(mode: mode, steps: 0));
    // *Auto* asked for by hand is answered from the frame on screen, paused or not.
    if (_asked && !_scanning) {
      _timer?.cancel();
      unawaited(_scan(Duration.zero));
    }
  }

  void zoomBy(int steps) {
    if (!ref.read(zoomSettingsProvider).enabled) return;
    _set(state.copyWith(steps: (state.steps + steps).clamp(0, kMaxZoomSteps)));
  }

  void resetSteps() => _set(state.copyWith(steps: 0));

  // --- Inside ---

  void _set(ZoomState next) {
    if (next == state) return;
    state = next;
    _publish();
    _schedule(soon: true);
  }

  void _publish() {
    if (!ref.mounted) return;
    final crops = ref.read(zoomCropsProvider);
    _engine.zoom.value = ref.read(zoomSettingsProvider).enabled
        ? ZoomView(mode: crops ? state.mode : ZoomMode.original, crop: state.crop, steps: state.steps, aspect: _aspect)
        : ZoomView.none;
  }

  double? _decodedAspect() {
    final width = _engine.width, height = _engine.height;
    return width == null || height == null || width <= 0 || height <= 0 ? null : width / height;
  }

  /// A reopen reports no size for a moment; the video's shape is the one it had.
  void _aspectChanged() {
    final aspect = _decodedAspect();
    if (aspect == null || aspect == _aspect) return;
    _aspect = aspect;
    _publish();
  }

  void _videoChanged(String? id) {
    if (id == _videoId) return;
    _videoId = id;
    _aspect = null;
    _asked = false;
    _auto.reset();
    state = ZoomState(mode: ref.read(zoomSettingsProvider).defaultMode);
    _publish();
    _schedule(soon: true);
  }

  void _settingsChanged(ZoomSettings? previous, ZoomSettings next) {
    if (!next.enabled) {
      _auto.reset();
      state = const ZoomState();
    } else if (previous != null &&
        (!previous.enabled || (previous.autoDetect != next.autoDetect && state.mode == previous.defaultMode))) {
      // The new default reaches a video still on the old one; a mode picked by hand stays.
      state = state.copyWith(mode: next.defaultMode);
    }
    if (previous?.blackThreshold != next.blackThreshold) {
      _auto.reset();
      state = state.copyWith(crop: Crop.none);
    }
    _publish();
    _timer?.cancel();
    _timer = null;
    _schedule(soon: true);
  }

  /// Whether a scan could change anything on screen right now.
  bool get _wanted {
    final playback = ref.read(playbackProvider);
    return ref.read(zoomSettingsProvider).enabled &&
        state.mode.kind == ZoomKind.auto &&
        playback.item != null &&
        !playback.isLoading &&
        (_engine.playing || _asked) &&
        !ref.read(audioModeProvider) &&
        ref.read(zoomOnScreenProvider)();
  }

  /// Arranges the next scan. [soon] brings it forward after something changed.
  void _schedule({bool soon = false}) {
    if (!ref.mounted) return;
    final settings = ref.read(zoomSettingsProvider);
    if (!settings.enabled || state.mode.kind != ZoomKind.auto) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_scanning) return;
    var wait = settings.scanInterval;
    if (_auto.pending && wait > kConfirmInterval) wait = kConfirmInterval;
    if (soon && wait > const Duration(milliseconds: 500)) wait = const Duration(milliseconds: 500);
    if (_timer?.isActive ?? false) {
      if (!soon) return;
      _timer!.cancel();
    }
    _timer = Timer(wait, () => unawaited(_scan(wait)));
  }

  /// One scan, [waited] after the last. While nothing can be scanned the timer keeps ticking: a
  /// minimised window and a loading video end without saying so.
  Future<void> _scan(Duration waited) async {
    _timer = null;
    if (!_wanted) {
      _schedule();
      return;
    }
    final handle = _engine.frameHandle;
    final video = _videoId;
    if (handle == null) {
      _schedule();
      return;
    }
    _scanning = true;
    BarMeasurement? measurement;
    try {
      measurement = await ref.read(zoomScanProvider)(handle, ref.read(zoomSettingsProvider).blackThreshold);
    } finally {
      _scanning = false;
    }
    if (!ref.mounted) return;
    // An answer about another video, or about the player that was swapped out, is dropped.
    if (measurement != null && video == _videoId && handle == _engine.frameHandle && _wanted) {
      _scanClock += waited;
      final changed = _auto.add(measurement, _scanClock, now: _asked);
      // A frame too dark to say anything leaves the question open for the next one.
      if (AutoCrop.usable(measurement)) _asked = false;
      if (changed) {
        state = state.copyWith(crop: _auto.crop);
        _publish();
      }
    }
    _schedule();
  }
}

final zoomProvider = NotifierProvider<ZoomController, ZoomState>(ZoomController.new);
