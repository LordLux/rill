/// Runs the Flutter test suite and fails if any file in `test/` produced no
/// tests at all.
///
/// **The failure this exists for.** `player_controls_unit_test.dart` referenced
/// `PlayerAction.toggleCaptions`, renamed in `bf2e288` on 2026-08-18. The file
/// then failed to *load*, and nineteen tests stopped running. Nothing said so.
///
/// It is worth being exact about "nothing said so", because the obvious reading
/// is wrong and would have produced the wrong guard. `flutter test` is not
/// silent here: it exits 1 and lists the file under "Failing tests" as
/// `loading <path>`. What it does not do is distinguish that from an ordinary
/// failed expectation — a whole unloadable file counts as exactly **`-1`**, one
/// tick in the summary line. The suite had two known failures at the time, so
/// `+403 -2` read as "green apart from the known ones", which is what it had
/// read as for weeks. The nineteen missing tests appear nowhere: not in the
/// count, not in the failure list, not in the exit code. Only the *total* moved,
/// and nobody compares totals between runs.
///
/// So the hazard is not "the runner is quiet". It is "the signal is one
/// indistinguishable unit, and it lands in a suite already carrying some". A
/// permanently-red check is what makes it invisible — the same shape as the
/// `no-console` lint that sat red for a session, and the reason both are worth
/// fixing rather than describing.
///
/// **Why zero-result suites rather than a committed test-count floor.** A floor
/// catches this too, but it has to be raised by hand every time anyone adds a
/// test, and the first time it is in someone's way it gets lowered instead of
/// investigated — at which point it is worse than nothing, because it looks like
/// a guard. A zero-result suite is a fact about the run that needs no
/// maintenance and has no tuning knob: a file in `test/` either produced tests
/// or it did not, and the second case is never intentional.
///
/// **The sidecar does not need this.** Measured 2026-09-10: `bun test` with an
/// unloadable file in `test/` reports `1 error` separately from the failure
/// count and exits 1. The ambiguity above is specific to `flutter test`'s
/// reporter, so this guard is app-side only and deliberately not mirrored.
///
///     cd app && dart run tool/test_suite_guard.dart
///
/// Arguments are passed through to `flutter test`, except `--shard=K/N`.
///
/// **`--shard=K/N`** (1-based) runs every Nth file of `test/`, starting at the
/// Kth, so CI can spread the suite over N runners (2026-12-18). It splits by
/// *file*, not `flutter test`'s own `--total-shards`, which splits by test: that
/// compiles every file on every shard, and a file whose tests all land on other
/// shards would load, produce nothing, and trip the zero-test check above. Here
/// each file is in exactly one shard, so the check still means what it says.
/// The split is the sorted path list, round-robin, so it is the same on every
/// runner without them talking to each other.
///
/// Every run ends with the slowest files (load + run), because a slow suite is
/// usually a few files, and nobody can find them from a total.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  // The repo pins its Flutter version in `.fvmrc`, so a bare `flutter` here
  // would silently test against whatever is on PATH.
  final useFvm = File('.fvmrc').existsSync() || File('../.fvmrc').existsSync();
  final executable = useFvm ? 'fvm' : 'flutter';

  final shardArgs = args.where((arg) => arg.startsWith('--shard=')).toList();
  final passThrough = args.where((arg) => !arg.startsWith('--shard=')).toList();
  final shardFiles = <String>[];
  if (shardArgs.isNotEmpty) {
    final match = RegExp(r'^--shard=(\d+)/(\d+)$').firstMatch(shardArgs.last);
    final index = int.tryParse(match?.group(1) ?? '');
    final total = int.tryParse(match?.group(2) ?? '');
    if (shardArgs.length > 1 || index == null || total == null || total < 1 || index < 1 || index > total) {
      stderr.writeln('test_suite_guard: expected one --shard=K/N with 1 <= K <= N, got ${shardArgs.join(' ')}');
      exit(64);
    }
    if (passThrough.any((arg) => arg.endsWith('.dart') || Directory(arg).existsSync())) {
      stderr.writeln('test_suite_guard: --shard picks the files itself; do not pass paths with it');
      exit(64);
    }
    final all = _testFiles();
    for (var i = index - 1; i < all.length; i += total) {
      shardFiles.add(all[i]);
    }
    stdout.writeln('test_suite_guard: shard $index/$total, ${shardFiles.length} of ${all.length} files');
    if (shardFiles.isEmpty) {
      // `flutter test` with no paths would run the whole suite, not none of it.
      stdout.writeln('test_suite_guard: more shards than files; nothing to run here');
      exit(0);
    }
  }

  final arguments = <String>[
    if (useFvm) 'flutter',
    'test',
    '--reporter',
    'json',
    ...passThrough,
    ...shardFiles,
  ];

  final process = await Process.start(
    executable,
    arguments,
    // Required on Windows: `fvm` and `flutter` are both shims, not executables.
    runInShell: true,
  );
  unawaited(stderr.addStream(process.stderr));

  final suitePaths = <int, String>{};
  final testsPerSuite = <int, int>{};
  /// Test id -> "<suite>: <name>". Kept so a failure can be *named*.
  ///
  /// It could not be, until 2026-09-21. The guard counted failures and printed
  /// only the count, so "1 not passing" was the whole of what anyone got — and
  /// a run that fails once and passes on a re-run is then impossible to tell
  /// from a real regression without bisecting by hand. That is how one got
  /// waved through as "pre-existing, unrelated" in this repo before.
  final testNames = <int, String>{};
  /// Test id -> the first error the reporter emitted for it, which arrives before
  /// that test's `testDone`. A failure was a name and nothing else, so a red CI run
  /// meant guessing at the cause from the name alone (2026-09-26).
  final testErrors = <int, String>{};
  /// Test id -> what the test printed. Flutter prints a failed expectation's own
  /// text ("Expected: … Actual: …", the finder that matched nothing) as ordinary
  /// output and reports only "Test failed. See exception logs above." as the
  /// error, so a failure that happened once in a long run was a name and nothing
  /// to read (2026-10-19, `todo.md` 94). Kept so the lines can be shown under it.
  final testPrints = <int, List<String>>{};
  /// Suite id -> when it appeared, and when its last test (the load included)
  /// finished, in the reporter's milliseconds since the run began.
  final suiteStarted = <int, int>{};
  final suiteFinished = <int, int>{};
  /// Every test id -> its suite, the synthesised ones too: a load's end is part
  /// of what a file costs.
  final suiteOfTest = <int, int>{};
  final failures = <String>[];
  var sawAnyEvent = false;

  await for (final line in process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())) {
    if (!line.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      continue;
    }
    if (decoded is! Map<String, Object?>) continue;
    sawAnyEvent = true;

    switch (decoded['type']) {
      case 'suite':
        final suite = decoded['suite'] as Map<String, Object?>?;
        final path = suite?['path'] as String?;
        final id = suite?['id'] as int?;
        if (id != null && path != null) {
          suitePaths[id] = path;
          testsPerSuite[id] ??= 0;
          final time = decoded['time'] as int?;
          if (time != null) suiteStarted[id] ??= time;
        }
      case 'testStart':
        final test = decoded['test'] as Map<String, Object?>?;
        final name = test?['name'] as String? ?? '';
        final suiteId = test?['suiteID'] as int?;
        // The runner synthesises a test per suite for the load itself, and one
        // per top-level fixture. Neither is a test anyone wrote.
        if (suiteId == null) continue;
        final anyTestId = test?['id'] as int?;
        if (anyTestId != null) suiteOfTest[anyTestId] = suiteId;
        if (name.startsWith('loading ') ||
            name.startsWith('tearDownAll') ||
            name.startsWith('setUpAll')) {
          continue;
        }
        testsPerSuite[suiteId] = (testsPerSuite[suiteId] ?? 0) + 1;
        final testId = test?['id'] as int?;
        if (testId != null) {
          final suite = suitePaths[suiteId] ?? 'suite $suiteId';
          testNames[testId] = '$suite: $name';
        }
      case 'print':
        final id = decoded['testID'] as int?;
        final message = decoded['message'] as String?;
        if (id != null && message != null) testPrints.putIfAbsent(id, () => []).add(message);
      case 'error':
        final id = decoded['testID'] as int?;
        final message = (decoded['error'] as String? ?? '').trim();
        if (id != null && message.isNotEmpty) testErrors.putIfAbsent(id, () => message);
      case 'testDone':
        final doneSuite = suiteOfTest[decoded['testID'] as int?];
        final doneTime = decoded['time'] as int?;
        if (doneSuite != null && doneTime != null) {
          final previous = suiteFinished[doneSuite];
          if (previous == null || doneTime > previous) suiteFinished[doneSuite] = doneTime;
        }
        if (decoded['result'] != 'success' && decoded['hidden'] != true) {
          final id = decoded['testID'] as int?;
          final name = testNames[id] ??
              // A synthesised test (a load, a setUpAll, a tearDownAll) has no
              // `testStart` this guard recorded, because those are skipped
              // above. Naming it as such is still far better than an id: a
              // failure here is a teardown problem, not a test's own.
              'unnamed test $id (a load, setUpAll or tearDownAll — '
                  'result: ${decoded['result']})';
          final why = testErrors[id];
          final printed = _printedTail(testPrints[id]);
          failures.add([name, if (why != null) _indented(why), if (printed.isNotEmpty) printed].join('\n'));
        }
        // Only a failure reads them, and a run prints tens of thousands of lines.
        testPrints.remove(decoded['testID'] as int?);
    }
  }

  final testExit = await process.exitCode;

  if (!sawAnyEvent) {
    stderr.writeln(
      'test_suite_guard: the runner emitted no JSON events at all — treating '
      'that as a failure rather than a pass, because a guard that cannot see '
      'the run must not bless it. Exit code was $testExit.',
    );
    exit(testExit == 0 ? 1 : testExit);
  }

  final empty = <String>[
    for (final entry in suitePaths.entries)
      if ((testsPerSuite[entry.key] ?? 0) == 0) entry.value,
  ]..sort();

  final total = testsPerSuite.values.fold<int>(0, (a, b) => a + b);
  stdout.writeln(
    'test_suite_guard: ${suitePaths.length} suites, $total tests, '
    '${failures.length} not passing.',
  );
  _printSlowest(suitePaths, suiteStarted, suiteFinished);

  if (failures.isNotEmpty) {
    stderr.writeln('');
    stderr.writeln('test_suite_guard: not passing:');
    for (final failure in failures) {
      stderr.writeln('  $failure');
    }
  }

  if (empty.isNotEmpty) {
    stderr.writeln('');
    stderr.writeln(
      'test_suite_guard: ${empty.length} file(s) in test/ produced no tests. '
      'A file that fails to compile fails to *load*, which costs every test in '
      'it while showing up as a single -1 in the summary:',
    );
    for (final path in empty) {
      stderr.writeln('  $path');
    }
    stderr.writeln(
      '\nRun `flutter test <path>` on one of them to see the compile error.',
    );
    exit(1);
  }

  exit(testExit);
}

/// Every `*_test.dart` under `test/`, as `flutter test` would find them, sorted
/// so that every shard computes the same list.
List<String> _testFiles() {
  final root = Directory('test');
  if (!root.existsSync()) {
    stderr.writeln('test_suite_guard: no test/ directory here (run it from app/)');
    exit(64);
  }
  return [
    for (final entity in root.listSync(recursive: true))
      if (entity is File && entity.path.endsWith('_test.dart')) entity.path.replaceAll(r'\', '/'),
  ]..sort();
}

/// The files that took longest, load included. With `--concurrency` above 1
/// they overlap, so these are each file's own span, not shares of the total.
void _printSlowest(Map<int, String> paths, Map<int, int> started, Map<int, int> finished, {int count = 10}) {
  final spans = <(String, int)>[
    for (final entry in paths.entries)
      if (started[entry.key] != null && finished[entry.key] != null)
        (entry.value, finished[entry.key]! - started[entry.key]!),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  if (spans.isEmpty) return;
  final cwd = Directory.current.path.replaceAll(r'\', '/');
  stdout.writeln('test_suite_guard: slowest files (load + run):');
  for (final (path, ms) in spans.take(count)) {
    var shown = path.replaceAll(r'\', '/');
    if (shown.startsWith('$cwd/')) shown = shown.substring(cwd.length + 1);
    stdout.writeln('  ${(ms / 1000).toStringAsFixed(1).padLeft(6)} s  $shown');
  }
}

/// The last of what a failed test printed, which is where its real exception is.
/// Capped, and the `Shell:` lines the sidecar process echoes are left out.
String _printedTail(List<String>? printed, {int maxLines = 30}) {
  if (printed == null) return '';
  final lines = [
    for (final chunk in printed)
      for (final line in chunk.split('\n'))
        if (line.trim().isNotEmpty && !line.startsWith('Shell:')) line,
  ];
  if (lines.isEmpty) return '';
  final shown = lines.length > maxLines ? lines.sublist(lines.length - maxLines) : lines;
  final cut = lines.length > maxLines ? '      … (${lines.length - maxLines} earlier lines)\n' : '';
  return '      printed:\n$cut${shown.map((line) => '        $line').join('\n')}';
}

/// The first lines of an error, indented under the test it belongs to. A whole
/// stack trace would bury the names of the other failures.
String _indented(String message, {int maxLines = 8}) {
  final lines = message.split('\n');
  final shown = lines.take(maxLines).map((line) => '      $line');
  final more = lines.length > maxLines ? '\n      … (${lines.length - maxLines} more lines)' : '';
  return '${shown.join('\n')}$more';
}
