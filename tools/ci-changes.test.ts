/**
 * `tools/ci-changes.ts`: which pull requests may skip the Windows gate jobs.
 *
 * The risk runs one way. A file wrongly on the list is a test that silently does not run on a
 * pull request (the release gate still runs it, after the merge). So the table below pins the
 * files a test is known to read as *not* skippable, next to the ones that are.
 */
import { describe, expect, test } from 'bun:test';
import { isNotTested, testsNeeded } from './ci-changes.ts';

describe('isNotTested', () => {
  for (const file of [
    'docs/todo.md',
    'docs/tasks/42-channel-pages.md',
    'docs/configuration.md',
    'app/test/README.md',
    'third_party/silky_scroll/README.md',
    'scratch/probe.ts',
    'sidecar/scratch/measure-audio-hold.ts',
    'spiking/check-raw.ts',
    'tools/todo/parse.ts',
    'tools/ci-changes.ts',
    'rill.ps1',
    '.mcp.json',
  ]) {
    test(`${file} is read by no Windows job`, () => expect(isNotTested(file)).toBe(true));
  }

  for (const file of [
    // sidecar/test/contract-docs.test.ts compares these with the code.
    'CLAUDE.md',
    'docs/architecture.md',
    'docs/protocol.md',
    // The sidecar's tests import release/.
    'release/release-needed.ts',
    'app/lib/main.dart',
    'app/test/queue_test.dart',
    'app/pubspec.yaml',
    'sidecar/src/rpc/server.ts',
    'third_party/media_kit_video/lib/media_kit_video.dart',
    // A workflow change is checked by running the workflow.
    '.github/workflows/pull-request.yml',
    '.github/actions/toolchain/action.yml',
    '.gitattributes',
  ]) {
    test(`${file} is read by a Windows job`, () => expect(isNotTested(file)).toBe(false));
  }

  test('a Windows path is read the same', () => {
    expect(isNotTested('docs\\todo.md')).toBe(true);
    expect(isNotTested('docs\\protocol.md')).toBe(false);
  });
});

describe('testsNeeded', () => {
  test('docs and scratch only: skip', () => {
    expect(testsNeeded(['docs/todo.md', 'spiking/x.ts', 'tools/todo/cli.ts'])).toBe(false);
  });
  test('one tested file among them: run', () => {
    expect(testsNeeded(['docs/todo.md', 'docs/protocol.md'])).toBe(true);
    expect(testsNeeded(['docs/todo.md', 'app/lib/main.dart'])).toBe(true);
  });
  test('an empty diff runs everything rather than nothing', () => {
    expect(testsNeeded([])).toBe(true);
  });
});
