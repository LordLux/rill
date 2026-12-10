import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/rpc/client.dart';

/// `RpcClient._spawn`'s guarded zone (`architecture.md` §2.20).
///
/// The Windows failure it guards — `SocketException: Write failed (OS Error: The pipe is
/// being closed, errno = 232)` — arrives as an async error, not out of the awaited
/// `Process.start`, so the retry around it cannot see it. These tests *force* it: a starter
/// that raises the same error from a timer, which is an async error with nothing awaiting it.
/// The real one, a write to a dying sidecar, is reproduced by `rpc_client_test.dart` ("a write
/// the sidecar cannot take"). Without the guard every test here but the `stdin` one fails with
/// that error unhandled; that one is then caught by `_startInternal`'s `stdin.done` listener.
void main() {
  final original = RpcClient.processStarter;
  final launched = <Process>[];

  setUp(() async {
    RpcClient.instance.killForTest();
    RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
    launched.clear();
  });

  tearDown(() async {
    RpcClient.processStarter = original;
    await RpcClient.instance.killForTestAndWait();
    for (final p in launched) {
      p.kill();
    }
  });

  SocketException pipeClosed() => SocketException(
        'Write failed',
        osError: OSError('The pipe is being closed', 232),
      );

  Future<Process> realStart(
    String exe,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final p = await original(exe, args, workingDirectory: workingDirectory, environment: environment);
    launched.add(p);
    return p;
  }

  test('an async pipe error before the start completes fails that attempt and is retried', () async {
    var calls = 0;
    Process? abandonedProcess;
    RpcClient.processStarter = (exe, args, {workingDirectory, environment}) {
      calls++;
      if (calls == 1) {
        Timer.run(() => throw pipeClosed());
        // The process still arrives, late, after its attempt was abandoned.
        return Future.delayed(
          const Duration(milliseconds: 150),
          () async {
            abandonedProcess = await realStart(exe, args, workingDirectory: workingDirectory, environment: environment);
            return abandonedProcess!;
          },
        );
      }
      return realStart(exe, args, workingDirectory: workingDirectory, environment: environment);
    };

    final reply = await RpcClient.instance.call('test.echo', {'msg': 'hi'});

    expect(reply, 'hi');
    expect(calls, 2, reason: 'the failed attempt is retried once, not more');
    // The abandoned attempt's process arrives after the retry succeeded; it must not be leaked.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(abandonedProcess, isNotNull);
    await abandonedProcess!.exitCode.timeout(const Duration(seconds: 10));
  });

  test('an async pipe error after the start completes is logged, not raised on whatever is running', () async {
    var calls = 0;
    RpcClient.processStarter = (exe, args, {workingDirectory, environment}) async {
      calls++;
      final p = await realStart(exe, args, workingDirectory: workingDirectory, environment: environment);
      Timer(const Duration(milliseconds: 50), () => throw pipeClosed());
      return p;
    };

    final reply = await RpcClient.instance.call('test.echo', {'msg': 'hi'});
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(reply, 'hi');
    expect(calls, 1, reason: 'a process that started is kept');
  });

  // MUTATION: drop the `identical(started, _process)` test in `_startGuarded` and the replaced
  // sidecar's line is logged too, so `pipeLines` has two entries.
  test('a late pipe error is logged for the live sidecar only, not for one it replaced', () async {
    final log = _CapturedStderr();
    final fail = <int, Completer<void>>{};
    await IOOverrides.runZoned(() async {
      var calls = 0;
      RpcClient.processStarter = (exe, args, {workingDirectory, environment}) async {
        final n = ++calls;
        final p = await realStart(exe, args, workingDirectory: workingDirectory, environment: environment);
        // Registered here, inside the guarded zone, so the throw is an async error of that zone,
        // raised only when the test says so.
        final trigger = fail[n] = Completer<void>();
        unawaited(trigger.future.then((_) => throw SocketException(
              'Write failed',
              osError: OSError('The pipe is being closed (sidecar $n)', 232),
            )));
        return p;
      };

      expect(await RpcClient.instance.call('test.echo', {'msg': 'a'}), 'a');
      await RpcClient.instance.killForTestAndWait();
      RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
      expect(await RpcClient.instance.call('test.echo', {'msg': 'b'}), 'b');

      fail[1]!.complete(); // the replaced sidecar
      fail[2]!.complete(); // the live one
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }, stderr: () => log);

    final pipeLines = log.lines.where((l) => l.contains('sidecar pipe error after start')).toList();
    expect(pipeLines, hasLength(1), reason: pipeLines.join('\n'));
    expect(pipeLines.single, contains('sidecar 2'));
  });

  test('a stdin write that fails asynchronously, as the real pipe does, is not raised on whatever is running', () async {
    var calls = 0;
    RpcClient.processStarter = (exe, args, {workingDirectory, environment}) async {
      calls++;
      final real = await realStart(exe, args, workingDirectory: workingDirectory, environment: environment);
      // Built here, inside the guarded zone, as the real `Process.stdin` is.
      return _WriteFailsProcess(real, IOSink(_FailingConsumer(pipeClosed())));
    };

    // The write fails, so no reply ever comes: the call is allowed to time out. What is
    // under test is where the error goes, and flutter_test fails the test if it is unhandled.
    final reply = RpcClient.instance.call('test.echo', {'msg': 'hi'});
    await expectLater(reply.timeout(const Duration(seconds: 2)), throwsA(isA<TimeoutException>()));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(calls, 1);
  });
}

/// A pipe whose consumer fails the way a closing Windows pipe does: asynchronously, on write.
/// A hand-built [IOSink] approximates the real pipe's sink, it is not the same object.
class _FailingConsumer implements StreamConsumer<List<int>> {
  _FailingConsumer(this.error);
  final Object error;

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) =>
      Future<void>.delayed(const Duration(milliseconds: 10), () => throw error);

  @override
  Future<dynamic> close() => Future<void>.value();
}

class _WriteFailsProcess implements Process {
  _WriteFailsProcess(this._real, this.stdin);
  final Process _real;

  @override
  final IOSink stdin;
  @override
  Stream<List<int>> get stdout => _real.stdout;
  @override
  Stream<List<int>> get stderr => _real.stderr;
  @override
  Future<int> get exitCode => _real.exitCode;
  @override
  int get pid => _real.pid;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => _real.kill(signal);
}

/// Collects what `RpcClient` writes to stderr; it only ever calls `writeln`.
class _CapturedStderr implements Stdout {
  final lines = <String>[];

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
