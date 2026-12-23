// Whether a pull request changed anything the Windows gate jobs read. Run by pull-request.yml's
// `changes` job:
//
//   bun tools/ci-changes.ts --base HEAD^1   # prints true or false
//
// A pull request's checkout is the merge commit, so `HEAD^1..HEAD` is exactly what the pull
// request changes against the main it would merge into.
//
// `repo-checks` always runs, and it is what covers docs/todo.md (the todo test), every tracked
// text file (the control-character scan) and tools/. So the list below is what *only* that job
// reads, or nothing in CI reads at all. When every changed file is on it, the Windows jobs
// (sidecar, app lint, app tests) are skipped; one file off it and they all run.
//
// It is not release-needed.ts's list, and must not be merged with it: that one is what the
// installer does not ship, and several of those files are tested. contract-docs.test.ts reads
// CLAUDE.md, docs/architecture.md and docs/protocol.md, and the sidecar's tests import release/.
// A doc a test starts reading belongs in READ_BY_TESTS, or its edits stop being checked on PRs.
//
// An unknown answer is `true`: the jobs run rather than being skipped on a guess. The release
// gate does not ask at all; it always runs everything.

import { parseArgs } from 'node:util';

/** What no Windows gate job reads. */
export const NOT_TESTED: readonly string[] = [
  'docs/**',
  '**/*.md',
  'scratch/**',
  'sidecar/scratch/**',
  'spiking/**',
  'tools/**',
  '.mcp.json',
  'setup.bat',
  'rill.ps1',
  'rill.bat',
];

/** Matched by NOT_TESTED, but read by a test (sidecar/test/contract-docs.test.ts). */
export const READ_BY_TESTS: readonly string[] = ['CLAUDE.md', 'docs/architecture.md', 'docs/protocol.md'];

const ignored = NOT_TESTED.map((pattern) => new Bun.Glob(pattern));

export function isNotTested(file: string): boolean {
  const normal = file.replaceAll('\\', '/');
  if (READ_BY_TESTS.includes(normal)) return false;
  return ignored.some((glob) => glob.match(normal));
}

/** True when `files` holds something the Windows jobs read. An empty change runs them: it is unexpected. */
export function testsNeeded(files: readonly string[]): boolean {
  return files.length === 0 || files.some((file) => !isNotTested(file));
}

function changedFiles(base: string, cwd?: string): string[] {
  const result = Bun.spawnSync(['git', 'diff', '--name-only', '--no-renames', `${base}..HEAD`], {
    cwd,
    stdout: 'pipe',
    stderr: 'pipe',
  });
  if (!result.success) throw new Error(`git diff failed: ${result.stderr.toString().trim()}`);
  return result.stdout
    .toString()
    .split('\n')
    .filter((line) => line !== '');
}

function main(): void {
  const { values } = parseArgs({ options: { base: { type: 'string' } } });
  let files: string[];
  try {
    if (!values.base) throw new Error('no --base');
    files = changedFiles(values.base);
  } catch (error) {
    process.stderr.write(`ci-changes: ${error instanceof Error ? error.message : error}; running everything\n`);
    process.stdout.write('true\n');
    return;
  }
  const needed = testsNeeded(files);
  const tested = files.filter((file) => !isNotTested(file));
  process.stderr.write(
    needed
      ? `ci-changes: ${files.length} file(s) changed, ${tested.length} read by the Windows jobs, e.g. ${tested.slice(0, 5).join(', ') || '(none: empty diff)'}\n`
      : `ci-changes: ${files.length} file(s) changed, none read by the Windows jobs: skipping them\n`,
  );
  process.stdout.write(`${needed}\n`);
}

if (import.meta.main) main();
