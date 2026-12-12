import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show FramePhase;

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/playback/engine.dart';
import '../data/playback/swapping_engine.dart';
import '../data/rpc/client.dart';
import '../data/zoom/bar_detect.dart';
import '../data/zoom/frame_grab.dart';
import '../data/zoom/zoom_geometry.dart';
import '../domain/feed_item.dart';
import '../domain/playback_source.dart';
import '../theme/accent.dart';
import '../theme/app_theme.dart';
import 'playback_controller.dart';
import 'player/view_mode.dart';
import 'player/window_chrome.dart';
import 'zoom/zoom_controller.dart';
import 'zoom/zoom_settings.dart';

/// Task 41's probes, on a release build: `RILL_ZOOM_PROBE=survey|perf|all|feature`.
///
/// * **feature** runs the zoom itself, with the real engine, controller and surface in a 21:9
///   box, over test videos, and logs what it decides. It prints `zoom: shot <name>` and waits
///   whenever the picture is worth looking at (`app/tool/capture_window.ps1` takes it).
/// * **survey** plays each test video, grabs the playing frame at sixteen points and records the
///   bars found at several thresholds, the noise inside true bars and the darkest content beside
///   them.
/// * **perf** plays 1080p60 and 2160p60 HDR and measures, per scan interval, the longest UI-isolate
///   gap, the process's CPU, dropped frames and the time from grab to answer, with and without
///   seeks, volume changes and pauses running at the same time.
///
/// `RILL_ZOOM_PROBE_OUT` names the JSON file; `RILL_ZOOM_PROBE_VIDEOS` (comma separated)
/// replaces the survey's list; `RILL_ZOOM_PROBE_PERF` the perf subjects; `RILL_ZOOM_PROBE_SECONDS`
/// the length of a perf phase (30); `RILL_ZOOM_PROBE_MPV` sets mpv properties first.
/// Nothing is reported to YouTube: the probe never calls `playback.report`.
const Map<String, String> kZoomProbeVideos = {
  '9dntlW6tXpk': '2.39:1 film letterboxed in 16:9',
  'i-8q17tBYrs': '4:3 pillarboxed in 16:9',
  'xSwZvoEJXW4': 'windowboxed',
  'HxYELfW24PY': 'burned-in subtitles in the bottom bar',
  'FUQhNGEu2KA': 'long dark scenes and fades',
  'O5hRiWSdp8I': 'aspect changes (IMAX transition)',
  'aqz-KE-bpKQ': 'normal 16:9',
  'LXb3EKWsInQ': 'HDR',
  'x0-Wqu_IrmI': 'HDR, letterboxed, with IMAX sequences',
};

/// The two perf subjects: a video, and the itags to look for in order.
const List<(String, String, List<int>)> _perfSubjects = [
  ('aqz-KE-bpKQ', '1080p60', [303, 299]),
  ('LXb3EKWsInQ', '2160p60 HDR', [337, 701]),
];

void runZoomProbe(String mode, void Function(Widget) run, void Function(int) exit) {
  if (mode == 'feature') {
    _runFeature(run, exit);
    return;
  }
  final engine = MediaKitEngine();
  final probe = _ZoomProbe(engine, Platform.environment['RILL_ZOOM_PROBE_OUT']?.trim() ?? 'zoom-probe.json');
  run(_ProbeApp(engine: engine));
  doWhenWindowReady(() {
    appWindow.size = const Size(1600, 900);
    appWindow.alignment = Alignment.center;
    appWindow.title = 'Rill zoom probe';
    appWindow.show();
  });
  unawaited(probe.run(mode).then((_) => exit(0)).catchError((Object e, StackTrace s) {
    stderr.writeln('zoom probe: failed: $e\n$s');
    probe.write();
    exit(1);
  }));
}

class _ProbeApp extends StatelessWidget {
  const _ProbeApp({required this.engine});

  final MediaKitEngine engine;

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              engine.videoSurface(),
              // Keeps a frame scheduled every vsync, so a stalled UI isolate shows in the frame times.
              const Positioned(left: 8, top: 8, width: 16, height: 16, child: CircularProgressIndicator()),
            ],
          ),
        ),
      );
}

class _ZoomProbe {
  _ZoomProbe(this.engine, this.outPath);

  final MediaKitEngine engine;
  final String outPath;
  final Map<String, Object?> report = {};
  final Map<String, String> _latest = {};
  late final int _handle;

  void _say(String line) => stderr.writeln('zoom: $line');

  void write() => File(outPath).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));

  Future<void> run(String mode) async {
    await engine.setVolume(0);
    _handle = await engine.diagnostics.handle;
    for (final property in const [
      'video-params/w',
      'video-params/h',
      'video-params/gamma',
      'video-params/primaries',
      'video-params/pixelformat',
      'hwdec-current',
      'container-fps',
      'video-format',
      'mpv-version',
    ]) {
      await engine.diagnostics.observeProperty(property, (value) async => _latest[property] = value);
    }
    // `RILL_ZOOM_PROBE_MPV="name=value,..."`: mpv properties set before anything opens.
    final options = Platform.environment['RILL_ZOOM_PROBE_MPV']?.trim() ?? '';
    for (final pair in options.split(',').where((p) => p.contains('='))) {
      await engine.diagnostics.setProperty(pair.split('=').first, pair.split('=').last);
    }
    report['mpvOptions'] = options;
    report['machine'] = {'cpus': Platform.numberOfProcessors, 'os': Platform.operatingSystemVersion};
    if (mode == 'survey' || mode == 'all') await _survey();
    if (mode == 'perf' || mode == 'all') await _perf();
    if (mode == 'isolate') await _isolate();
    write();
    _say('done -> $outPath');
  }

  // -------------------------------------------------------------------------
  // Opening
  // -------------------------------------------------------------------------

  Future<PlaybackSource> _source(String videoId) async {
    final response = await RpcClient.instance.call('playback.open', {'videoId': videoId});
    return PlaybackSource.fromJson(Map<String, Object?>.from(response! as Map));
  }

  String _name(PlaybackVariant v) => '${v.height}p${v.fps} ${v.videoCodec} itag=${v.itag}';

  PlaybackVariant _pick(PlaybackSource source, List<int> itags) {
    for (final itag in itags) {
      for (final variant in source.variants) {
        if (variant.itag == itag) return variant;
      }
    }
    return source.variants.firstWhere((v) => v.height <= 1080, orElse: () => source.variants.last);
  }

  Future<void> _openAndWait(PlaybackVariant variant) async {
    await engine.open(variant);
    await engine.play();
    await _waitFor(() => engine.videoOutputReady && engine.position > const Duration(milliseconds: 500), 20000);
  }

  Future<bool> _waitFor(bool Function() done, int timeoutMs) async {
    final clock = Stopwatch()..start();
    while (!done()) {
      if (clock.elapsedMilliseconds > timeoutMs) return false;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return true;
  }

  // -------------------------------------------------------------------------
  // Survey
  // -------------------------------------------------------------------------

  Future<void> _survey() async {
    final listed = Platform.environment['RILL_ZOOM_PROBE_VIDEOS']?.trim();
    final ids = (listed == null || listed.isEmpty) ? kZoomProbeVideos.keys.toList() : listed.split(',');
    final videos = <Map<String, Object?>>[];
    report['survey'] = videos;
    for (final id in ids) {
      final entry = <String, Object?>{'id': id, 'why': kZoomProbeVideos[id]};
      videos.add(entry);
      try {
        await _surveyOne(id, entry);
      } on Object catch (e) {
        entry['error'] = '$e';
        _say('$id: $e');
      }
      write();
    }
  }

  Future<void> _surveyOne(String id, Map<String, Object?> entry) async {
    final source = await _source(id);
    final hdr = kZoomProbeVideos[id]?.startsWith('HDR') ?? false;
    final variant = hdr ? _pick(source, [337, 701]) : _pick(source, [303, 299, 248, 137]);
    await _openAndWait(variant);
    await Future<void>.delayed(const Duration(seconds: 2));
    entry['variant'] = _name(variant);
    entry['video'] = Map<String, String>.from(_latest);
    _say('$id ${_name(variant)} ${_latest['video-params/gamma']}/${_latest['video-params/primaries']}');

    final duration = source.duration ?? engine.duration;
    final samples = <Map<String, Object?>>[];
    entry['samples'] = samples;
    for (var k = 1; k <= 16; k++) {
      final at = duration * (k / 17);
      await engine.seekAndWait(at);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      final position = engine.position;
      final grab = await FrameGrabber.instance.grab(_handle, peaks: true);
      if (grab == null) {
        samples.add({'atMs': position.inMilliseconds, 'error': 'no frame'});
        continue;
      }
      final m = grab.measurement;
      final sample = <String, Object?>{
        'atMs': position.inMilliseconds,
        'size': '${m.width}x${m.height}',
        'grabMs': grab.grabMicros / 1000,
        'measured': '${grab.measurement.width}x${grab.measurement.height}',
        'measureMs': grab.measureMicros / 1000,
        'bars': _insets(m.bars),
        'picture': _insets(m.picture),
        'lit': _round(m.lit),
        'blank': m.blank,
        'sweep': {
          for (final threshold in const [4, 8, 16, 24, 32, 48]) '$threshold': _sweep(grab, threshold),
        },
        'noise': _noise(grab),
        'frameMean': _mean(grab.rowPeak!),
      };
      samples.add(sample);
      _say('$id ${position.inSeconds}s ${m.width}x${m.height} bars=${_short(m.bars)} lit=${_round(m.lit)}');
    }

    // What sampling along a line buys: the same frame measured at 1, 2, 4 and 8.
    entry['stepCost'] = {
      for (final step in const [1, 2, 4, 8])
        '$step': (await FrameGrabber.instance.grab(_handle, step: step))?.measureMicros,
    };
    await engine.stop();
  }

  double _round(double v) => (v * 1000).roundToDouble() / 1000;

  List<double> _insets(BarInsets i) => [_round(i.left), _round(i.top), _round(i.right), _round(i.bottom)];

  String _short(BarInsets i) => _insets(i).join(',');

  int _mean(List<int> values) => (values.reduce((a, b) => a + b) / values.length).round();

  /// Leading lines whose peak is at or below [threshold], from each side, in pixels: left, top,
  /// right, bottom.
  List<int> _sweep(FrameGrab grab, int threshold) {
    int run(List<int> peaks, bool reversed) {
      var n = 0;
      while (n < peaks.length && peaks[reversed ? peaks.length - 1 - n : n] <= threshold) {
        n++;
      }
      return n;
    }

    return [
      run(grab.columnPeak!, false),
      run(grab.rowPeak!, false),
      run(grab.columnPeak!, true),
      run(grab.rowPeak!, true),
    ];
  }

  /// For each side with a bar at threshold 48: the brightest pixel inside it (its last two lines,
  /// the compressed edge, left out), those two lines' peak, and the peaks of the content beside it.
  Map<String, Object?> _noise(FrameGrab grab) {
    final out = <String, Object?>{};
    void side(String name, List<int> peaks, bool reversed) {
      int at(int i) => peaks[reversed ? peaks.length - 1 - i : i];
      var n = 0;
      while (n < peaks.length * kMaxBarFraction && at(n) <= 48) {
        n++;
      }
      if (n < 8 || n >= peaks.length * kMaxBarFraction) return;
      var inside = 0;
      for (var i = 0; i < n - 2; i++) {
        inside = math.max(inside, at(i));
      }
      final content = [for (var i = n; i < math.min(n + 8, peaks.length); i++) at(i)];
      out[name] = {
        'px': n,
        'insideMax': inside,
        'edge': [at(n - 2), at(n - 1)],
        'contentNext8Min': content.reduce(math.min),
        'contentNext8': content,
      };
    }

    side('left', grab.columnPeak!, false);
    side('top', grab.rowPeak!, false);
    side('right', grab.columnPeak!, true);
    side('bottom', grab.rowPeak!, true);
    return out;
  }

  // -------------------------------------------------------------------------
  // Performance
  // -------------------------------------------------------------------------

  Future<void> _perf() async {
    final seconds = int.tryParse(Platform.environment['RILL_ZOOM_PROBE_SECONDS'] ?? '') ?? 30;
    final runs = <Map<String, Object?>>[];
    report['perf'] = runs;
    // `RILL_ZOOM_PROBE_PERF="videoId:label:itag;..."` replaces the two subjects.
    final listed = Platform.environment['RILL_ZOOM_PROBE_PERF']?.trim() ?? '';
    final subjects = listed.isEmpty
        ? _perfSubjects
        : [
            for (final entry in listed.split(';').map((e) => e.split(':')))
              (entry[0], entry[1], [int.parse(entry[2])]),
          ];
    for (final (id, label, itags) in subjects) {
      final source = await _source(id);
      final variant = _pick(source, itags);
      await _openAndWait(variant);
      await Future<void>.delayed(const Duration(seconds: 6));
      final subject = <String, Object?>{
        'id': id,
        'asked': label,
        'variant': _name(variant),
        'ladder': source.variants.map(_name).toList(),
        'video': Map<String, String>.from(_latest),
      };
      runs.add(subject);
      _say('perf $id ${_name(variant)} gamma=${_latest['video-params/gamma']} hwdec=${_latest['hwdec-current']}');
      final phases = <Map<String, Object?>>[];
      subject['phases'] = phases;
      for (final (name, interval, kind, actions) in const [
        ('no scan', 0, _Scan.none, false),
        ('scan 5 s', 5000, _Scan.worker, false),
        ('scan 1 s', 1000, _Scan.worker, false),
        ('scan 0.5 s', 500, _Scan.worker, false),
        ('media_kit screenshot 1 s', 1000, _Scan.mediaKit, false),
        ('no scan (again)', 0, _Scan.none, false),
        ('no scan + actions', 0, _Scan.none, true),
        ('scan 0.5 s + actions', 500, _Scan.worker, true),
      ]) {
        await engine.seekAndWait(const Duration(seconds: 60));
        await engine.play();
        await Future<void>.delayed(const Duration(seconds: 4));
        final result = await _phase(Duration(seconds: seconds), Duration(milliseconds: interval), kind, actions);
        result['phase'] = name;
        phases.add(result);
        _say('perf $label | $name | ${jsonEncode(result)}');
        write();
      }
      await engine.stop();
    }
  }

  /// What makes a grab expensive: the same video at 1080p and 2160p, SDR and HDR, and the 2160p HDR
  /// one again under the mpv options that touch a screenshot's conversion.
  Future<void> _isolate() async {
    final runs = <Map<String, Object?>>[];
    report['isolate'] = runs;
    final source = await _source('LXb3EKWsInQ');
    for (final (label, itags, options) in const <(String, List<int>, Map<String, String>)>[
      ('1080p60 SDR', [303], {}),
      ('1080p60 HDR', [335], {}),
      ('2160p60 SDR', [315], {}),
      ('2160p60 HDR', [337], {}),
      ('2160p60 HDR zimg-fast', [337], {'zimg-fast': 'yes', 'sws-fast': 'yes', 'zimg-scaler': 'point', 'zimg-scaler-chroma': 'point', 'zimg-dither': 'no'}),
      ('2160p60 HDR sws', [337], {'sws-allow-zimg': 'no', 'sws-scaler': 'point', 'sws-fast': 'yes'}),
      ('2160p60 HDR high-bit-depth off', [337], {'screenshot-high-bit-depth': 'no', 'screenshot-tag-colorspace': 'no'}),
    ]) {
      final variant = _pick(source, itags);
      final defaults = <String, String>{
        'zimg-fast': 'yes', 'sws-fast': 'no', 'zimg-scaler': 'lanczos', 'zimg-scaler-chroma': 'bilinear',
        'zimg-dither': 'random', 'sws-allow-zimg': 'yes', 'sws-scaler': 'lanczos',
        'screenshot-high-bit-depth': 'yes', 'screenshot-tag-colorspace': 'no',
      };
      final native = engine.diagnostics;
      for (final entry in {...defaults, ...options}.entries) {
        await native.setProperty(entry.key, entry.value);
      }
      await _openAndWait(variant);
      await engine.seekAndWait(const Duration(seconds: 60));
      await engine.play();
      await Future<void>.delayed(const Duration(seconds: 5));
      final result = await _phase(const Duration(seconds: 20), const Duration(seconds: 2), _Scan.worker, false);
      result['phase'] = label;
      result['variant'] = _name(variant);
      runs.add(result);
      _say('isolate $label ${_name(variant)} | ${jsonEncode(result)}');
      write();
      await engine.stop();
    }
  }

  Future<Map<String, Object?>> _phase(Duration length, Duration interval, _Scan scan, bool actions) async {
    final grabMs = <double>[];
    final measureMs = <double>[];
    final answerMs = <double>[];
    var skipped = 0;

    // The UI isolate's own heartbeat: how late a 1 ms timer fires. Windows ticks about every 15.6 ms.
    final beat = Stopwatch()..start();
    var last = 0;
    final gaps = <int>[];
    final heartbeat = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final now = beat.elapsedMicroseconds;
      gaps.add(now - last);
      last = now;
    });

    final builds = <int>[];
    final vsyncs = <int>[];
    void timings(List<FrameTiming> list) {
      for (final t in list) {
        builds.add(t.buildDuration.inMicroseconds);
        vsyncs.add(t.timestampInMicroseconds(ui.FramePhase.vsyncStart));
      }
    }

    SchedulerBinding.instance.addTimingsCallback(timings);

    var inFlight = false;
    Future<void> grabOnce() async {
      if (inFlight) {
        skipped++;
        return;
      }
      inFlight = true;
      final clock = Stopwatch()..start();
      if (scan == _Scan.worker) {
        final grab = await FrameGrabber.instance.grab(_handle);
        if (grab != null) {
          grabMs.add(grab.grabMicros / 1000);
          measureMs.add(grab.measureMicros / 1000);
        }
      } else {
        await engine.diagnostics.screenshot(format: null);
      }
      answerMs.add(clock.elapsedMicroseconds / 1000);
      inFlight = false;
    }

    final scanner = scan == _Scan.none ? null : Timer.periodic(interval, (_) => unawaited(grabOnce()));

    // Calls the UI makes into mpv while a grab may be holding its core.
    final calls = <String, List<double>>{'setVolume': [], 'pause': [], 'play': [], 'seek': []};
    Future<void> timed(String name, Future<void> Function() call) async {
      final clock = Stopwatch()..start();
      await call();
      calls[name]!.add(clock.elapsedMicroseconds / 1000);
    }

    var tick = 0;
    var acting = false;
    final actor = !actions
        ? null
        : Timer.periodic(const Duration(milliseconds: 730), (_) async {
            if (acting) return;
            acting = true;
            tick++;
            if (tick % 7 == 0) {
              await timed('seek', () => engine.seek(engine.position + const Duration(seconds: 3)));
            } else if (tick % 3 == 0) {
              await timed('pause', engine.pause);
              await Future<void>.delayed(const Duration(milliseconds: 150));
              await timed('play', engine.play);
            } else {
              await timed('setVolume', () => engine.setVolume(tick.isEven ? 1 : 0));
            }
            acting = false;
          });

    final drops = engine.droppedFrames;
    final cpu = _cpuMicros();
    final wall = Stopwatch()..start();
    final startPosition = engine.position;
    await Future<void>.delayed(length);
    final wallMicros = wall.elapsedMicroseconds;
    final cpuUsed = _cpuMicros() - cpu;
    final dropped = engine.droppedFrames - drops;
    final played = engine.position - startPosition;

    heartbeat.cancel();
    scanner?.cancel();
    actor?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(timings);
    await _waitFor(() => !inFlight && !acting, 5000);
    await engine.setVolume(0);

    Map<String, Object?> stats(List<num> values) {
      if (values.isEmpty) return {'n': 0};
      final sorted = [...values]..sort();
      return {
        'n': sorted.length,
        'median': sorted[sorted.length ~/ 2],
        'p99': sorted[((sorted.length - 1) * 0.99).floor()],
        'max': sorted.last,
      };
    }

    final frameGaps = [for (var i = 1; i < vsyncs.length; i++) (vsyncs[i] - vsyncs[i - 1]) / 1000];
    return {
      'seconds': wallMicros / 1e6,
      'playedSeconds': played.inMilliseconds / 1000,
      'droppedFrames': dropped,
      // Of one core; divide by the core count for the share of the machine.
      'cpuPercentOfOneCore': (cpuUsed * 1000 / wallMicros).roundToDouble() / 10,
      'uiTimerGapMs': stats([for (final g in gaps) g / 1000]),
      'frameGapMs': stats(frameGaps),
      'frameBuildMs': stats([for (final b in builds) b / 1000]),
      if (scan != _Scan.none) 'grabMs': stats(grabMs),
      if (scan != _Scan.none) 'measureMs': stats(measureMs),
      if (scan != _Scan.none) 'answerMs': stats(answerMs),
      if (scan != _Scan.none) 'skippedBusy': skipped,
      if (actions) 'callMs': {for (final e in calls.entries) e.key: stats(e.value)},
    };
  }
}

enum _Scan { none, worker, mediaKit }

/// This process's kernel plus user CPU time, in microseconds.
int _cpuMicros() {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final current = kernel32.lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
  final times = kernel32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
      int Function(int, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)>('GetProcessTimes');
  final buffer = calloc<Uint64>(4);
  try {
    times(current(), buffer, buffer + 1, buffer + 2, buffer + 3);
    return (buffer[2] + buffer[3]) ~/ 10;
  } finally {
    calloc.free(buffer);
  }
}

// ---------------------------------------------------------------------------
// The feature itself
// ---------------------------------------------------------------------------

/// A playback state with whatever item the probe says, and nothing behind it.
class _ProbePlayback extends PlaybackController {
  @override
  PlaybackState build() => const PlaybackState();

  void show(String id) => state = PlaybackState(
        item: VideoItem(
          kind: 'video',
          id: id,
          title: id,
          channelName: '',
          thumbnailUrl: '',
          isLive: false,
          canWatchLater: false,
          canAddToQueue: false,
        ),
      );
}

void _runFeature(void Function(Widget) run, void Function(int) exit) {
  final engine = SwappingEngine(MediaKitEngine.new, trace: (line) => stderr.writeln('zoom: $line'));
  final container = ProviderContainer(overrides: [
    windowChromeProvider.overrideWithValue(NoWindowChrome()),
    playbackEngineProvider.overrideWithValue(engine),
    playbackProvider.overrideWith(_ProbePlayback.new),
    zoomSettingsProvider.overrideWith(() => ZoomSettingsController(initial: ZoomSettings(autoDetect: true, scanSeconds: 0.5))),
  ]);
  container.listen(zoomProvider, (_, next) => stderr.writeln('zoom: state $next'));
  container.read(playerViewProvider.notifier).setFullscreen(true);
  run(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildRillTheme(kDefaultAccent),
      home: Builder(
        builder: (context) => Scaffold(
          // Not black, so the player's own edges and any bar left show against it.
          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
          body: Center(child: AspectRatio(aspectRatio: 21 / 9, child: engine.videoSurface())),
        ),
      ),
    ),
  ));
  doWhenWindowReady(() {
    appWindow.size = const Size(1600, 900);
    appWindow.alignment = Alignment.center;
    appWindow.title = 'Rill zoom probe';
    appWindow.show();
  });

  Future<void> wait(int seconds) => Future<void>.delayed(Duration(seconds: seconds));
  Future<void> shot(String name) async {
    stderr.writeln('zoom: shot $name');
    await wait(3);
  }

  Future<void> scenario() async {
    await engine.setVolume(0);
    await wait(8); // The window's first frames, before anything is worth a picture.
    final playback = container.read(playbackProvider.notifier) as _ProbePlayback;
    final zoom = container.read(zoomProvider.notifier);
    for (final (name, id, at) in const [
      ('letterbox', '9dntlW6tXpk', 7),
      ('pillarbox', 'i-8q17tBYrs', 30),
      ('windowbox', 'xSwZvoEJXW4', 6),
      ('subtitles', 'HxYELfW24PY', 12),
      ('normal', 'aqz-KE-bpKQ', 75),
      ('hdr', 'LXb3EKWsInQ', 56),
    ]) {
      final response = await RpcClient.instance.call('playback.open', {'videoId': id});
      final source = PlaybackSource.fromJson(Map<String, Object?>.from(response! as Map));
      final variant = source.variants.firstWhere((v) => v.height <= 1080, orElse: () => source.variants.last);
      playback.show(id);
      await engine.open(variant);
      await engine.seek(Duration(seconds: at));
      await engine.play();
      stderr.writeln('zoom: video $name $id ${engine.width}x${engine.height}');
      await wait(3);
      await shot('$name-before');
      await wait(9);
      stderr.writeln('zoom: after $name at ${engine.position.inSeconds}s ${container.read(zoomProvider)} drops=${engine.active.droppedFrames}');
      await shot('$name-auto');
      if (name == 'letterbox') {
        zoom.setMode(ZoomMode.original);
        await wait(1);
        await shot('$name-original');
        zoom.setMode(ZoomMode.cover);
        zoom.zoomBy(2);
        await wait(1);
        await shot('$name-cover120');
      }
      if (name == 'letterbox') {
        // The second player, under a crop: the picture must not move and the crop must hold.
        zoom.setMode(ZoomMode.auto);
        await wait(10);
        await shot('swap-before');
        final other = source.variants.firstWhere((v) => v.height < variant.height && v.audioUrl == variant.audioUrl);
        final before = engine.active;
        final answer = await engine.switchVideo(other);
        stderr.writeln('zoom: swap $answer ${other.height}p swapped=${!identical(before, engine.active)} ${container.read(zoomProvider)}');
        await shot('swap-after');
      }
      await engine.stop();
    }

    // 2160p60 HDR through the real controller and transform, scanning twice a second.
    final response = await RpcClient.instance.call('playback.open', {'videoId': 'LXb3EKWsInQ'});
    final source = PlaybackSource.fromJson(Map<String, Object?>.from(response! as Map));
    final variant = source.variants.firstWhere((v) => v.itag == 337);
    playback.show('hdr4k');
    await engine.open(variant);
    await engine.play();
    for (final (label, mode, steps) in const [
      ('original, no scan', ZoomMode.original, 0),
      ('cover 120%, no scan', ZoomMode.cover, 2),
      ('auto 120%, scanning', ZoomMode.auto, 2),
      ('original, no scan (again)', ZoomMode.original, 0),
    ]) {
      zoom.setMode(mode);
      zoom.zoomBy(steps);
      await engine.seek(const Duration(seconds: 60));
      await wait(6);
      final drops = engine.active.droppedFrames;
      await wait(30);
      stderr.writeln('zoom: hdr4k ${engine.width}x${engine.height} | $label | dropped in 30 s: ${engine.active.droppedFrames - drops}');
    }
    stderr.writeln('zoom: shot hdr4k');
    await wait(3);
  }

  unawaited(scenario().then((_) => exit(0)).catchError((Object e, StackTrace s) {
    stderr.writeln('zoom probe: failed: $e\n$s');
    exit(1);
  }));
}
