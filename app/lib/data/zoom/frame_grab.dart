/// Reading the picture on screen and measuring its bars off the UI isolate — Task 41,
/// `architecture.md` §2.18.
///
/// One long-lived isolate asks the video plugin for the frame it last drew, shrunk on the GPU to at
/// most [kSampleHeight] lines (`rill_video_sample`, our patch to `third_party/media_kit_video`), and
/// measures it. Only the measurement comes back.
///
/// **Not mpv's `screenshot-raw`.** That converts the whole frame on the CPU while holding mpv's
/// core: 175 ms on 2160p HDR, dropped frames and a stalled UI isolate (`architecture.md` F65). The
/// plugin's texture is already converted, and tone-mapped, by the GPU.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bar_detect.dart';

/// The tallest picture read back. 1080p and 2160p both come out near 540 lines.
const int kSampleHeight = 600;

/// One grab's answer.
class FrameGrab {
  const FrameGrab({
    required this.measurement,
    required this.grabMicros,
    required this.measureMicros,
    this.rowPeak,
    this.columnPeak,
  });

  final BarMeasurement measurement;

  /// Time inside the read from the GPU, and inside the measurement.
  final int grabMicros;
  final int measureMicros;

  /// The brightest value of every row and every column. Asked for by the probe only.
  final Uint8List? rowPeak;
  final Uint8List? columnPeak;
}

typedef _SampleNative = Int32 Function(
    Int64 handle, Pointer<Uint8> out, Uint64 capacity, Int32 maxHeight, Pointer<Int32> width, Pointer<Int32> height);
typedef _Sample = int Function(
    int handle, Pointer<Uint8> out, int capacity, int maxHeight, Pointer<Int32> width, Pointer<Int32> height);

class _Request {
  const _Request(this.id, this.handle, this.threshold, this.step, this.peaks);
  final int id;
  final int handle;
  final int threshold;
  final int step;
  final bool peaks;
}

/// The grab isolate. One per process: grabs are rare and are never run side by side.
class FrameGrabber {
  FrameGrabber._();

  static final FrameGrabber instance = FrameGrabber._();

  Future<SendPort>? _worker;
  final Map<int, Completer<FrameGrab?>> _waiting = {};
  int _nextId = 0;

  /// Measure the picture the player with the mpv [handle] is showing, or null when there is none:
  /// no frame yet, no video output, or software rendering. The handle only names the output; mpv is
  /// not called, so a disposed player answers null.
  Future<FrameGrab?> grab(int handle, {int threshold = kDefaultBlackThreshold, int step = 1, bool peaks = false}) async {
    final port = await (_worker ??= _start());
    final id = _nextId++;
    final answer = Completer<FrameGrab?>();
    _waiting[id] = answer;
    port.send(_Request(id, handle, threshold, step, peaks));
    return answer.future;
  }

  Future<SendPort> _start() async {
    final inbox = ReceivePort();
    final ready = Completer<SendPort>();
    inbox.listen((message) {
      if (message is SendPort) {
        ready.complete(message);
      } else {
        final (id, result) = message as (int, FrameGrab?);
        _waiting.remove(id)?.complete(result);
      }
    });
    await Isolate.spawn(_run, inbox.sendPort, debugName: 'rill-frame-grab');
    return ready.future;
  }

  static void _run(SendPort reply) {
    // Room for any picture [kSampleHeight] lines tall and up to four times as wide.
    const capacity = kSampleHeight * kSampleHeight * 4 * 4;
    final buffer = calloc<Uint8>(capacity);
    final size = calloc<Int32>(2);
    _Sample? sample;
    final inbox = ReceivePort();
    reply.send(inbox.sendPort);
    inbox.listen((message) {
      final request = message as _Request;
      FrameGrab? result;
      try {
        sample ??= DynamicLibrary.open('media_kit_video_plugin.dll')
            .lookupFunction<_SampleNative, _Sample>('rill_video_sample');
        final clock = Stopwatch()..start();
        final ok = sample!(request.handle, buffer, capacity, kSampleHeight, size, size + 1);
        final grabMicros = clock.elapsedMicroseconds;
        if (ok == 1) {
          final width = size[0];
          final height = size[1];
          result = _measure(buffer.asTypedList(width * height * 4), width, height, request, grabMicros);
        }
      } on Object {
        result = null;
      }
      reply.send((request.id, result));
    });
  }

  static FrameGrab _measure(Uint8List pixels, int width, int height, _Request request, int grabMicros) {
    final clock = Stopwatch()..start();
    final measurement = measureBars(
      pixels,
      width: width,
      height: height,
      stride: width * 4,
      threshold: request.threshold,
      step: request.step,
    );
    final measureMicros = clock.elapsedMicroseconds;
    Uint8List? rows;
    Uint8List? columns;
    if (request.peaks) {
      (rows, columns) = peakProfiles(pixels, width: width, height: height, stride: width * 4);
    }
    return FrameGrab(
      measurement: measurement,
      grabMicros: grabMicros,
      measureMicros: measureMicros,
      rowPeak: rows,
      columnPeak: columns,
    );
  }
}
