/**
 * The pull request workflow runs the release gate's jobs, copied (`.github/workflows/`), and
 * nothing else makes the two stay the same. This does: each gate job in release.yml and in
 * pull-request.yml is the same text, apart from `needs:` and `if:` (release.yml waits on `plan`,
 * pull-request.yml on `changes`) and comment lines, and so are the pinned versions.
 */
import { describe, expect, test } from 'bun:test';
import * as fs from 'node:fs';
import * as path from 'node:path';

const root = path.resolve(import.meta.dir, '..');
const read = (name: string) => fs.readFileSync(path.join(root, '.github', 'workflows', name), 'utf8').replace(/\r\n/g, '\n');

/** The jobs that make up the gate, in both workflows. */
export const GATE_JOBS = ['repo-checks', 'sidecar', 'app-lint', 'app-tests'] as const;

/** The job's whole text: from its key to the next line at the jobs' indent, or the end. */
export function jobText(workflow: string, name: string): string {
  const start = workflow.search(new RegExp(`^ {2}${name}:\\n`, 'm'));
  if (start < 0) throw new Error(`no ${name} job`);
  const body = workflow.slice(start);
  const next = body.slice(1).search(/^ {2}\S/m);
  return (next < 0 ? body : body.slice(0, next + 1)).trimEnd();
}

/** What has to match: the job without its `needs:`/`if:` lines, comment lines and blank lines. */
export function comparable(job: string): string {
  return job
    .split('\n')
    .filter((line) => line.trim() !== '' && !/^\s*#/.test(line) && !/^ {4}(needs|if):/.test(line))
    .join('\n');
}

/** The job keys under `jobs:`. */
function jobNames(workflow: string): string[] {
  const jobs = workflow.slice(workflow.search(/^jobs:\n/m));
  return [...jobs.matchAll(/^ {2}([A-Za-z0-9_-]+):\n/gm)].map((match) => match[1]!);
}

const pin = (workflow: string, name: string) => new RegExp(`^ {2}${name}: '([^']+)'`, 'm').exec(workflow)?.[1];

describe('the pull request gate', () => {
  const release = read('release.yml');
  const pullRequest = read('pull-request.yml');

  for (const job of GATE_JOBS) {
    test(`has the release gate's ${job} job, word for word`, () => {
      expect(comparable(jobText(pullRequest, job))).toBe(comparable(jobText(release, job)));
    });
  }

  test('has no job besides the gate and the change check, so nothing is run on one side only', () => {
    expect(jobNames(pullRequest).sort()).toEqual([...GATE_JOBS, 'changes'].sort());
  });

  test('the release waits on every gate job before it publishes', () => {
    const needs = /^ {4}needs: \[(.*)\]$/m.exec(jobText(release, 'publish'))?.[1]?.split(/,\s*/) ?? [];
    for (const job of GATE_JOBS) expect(needs).toContain(job);
    expect(needs).toContain('build');
  });

  test('pins the same Bun and the same fvm', () => {
    expect(pin(pullRequest, 'BUN_VERSION')).toBeDefined();
    expect(pin(pullRequest, 'BUN_VERSION')).toBe(pin(release, 'BUN_VERSION'));
    expect(pin(pullRequest, 'FVM_VERSION')).toBe(pin(release, 'FVM_VERSION'));
  });

  test('runs on the Windows runner', () => {
    for (const workflow of [release, pullRequest]) {
      for (const job of GATE_JOBS) expect(jobText(workflow, job)).toMatch(/runs-on: windows-latest/);
    }
  });

  test('a skip on a pull request runs the jobs when the change check fails, rather than skipping them', () => {
    for (const job of GATE_JOBS.filter((name) => name !== 'repo-checks')) {
      expect(jobText(pullRequest, job)).toContain("if: ${{ !cancelled() && needs.changes.outputs.tests != 'false' }}");
    }
    // repo-checks is cheap and covers the files the change check lets the others skip.
    expect(jobText(pullRequest, 'repo-checks')).not.toMatch(/^ {4}if:/m);
  });

  test('is triggered by pull requests to main and cancels what it supersedes', () => {
    expect(pullRequest).toMatch(/on:\n {2}pull_request:\n {4}branches: \[main\]/);
    expect(pullRequest).toMatch(/cancel-in-progress: true/);
  });

  test('the extraction itself finds the steps, so a rename cannot make the comparison vacuous', () => {
    const all = GATE_JOBS.map((job) => comparable(jobText(release, job))).join('\n');
    expect(all).toContain('bun run check');
    expect(all).toContain('test_suite_guard.dart');
    expect(all).toContain('lint_gate.dart');
    expect(all).toContain('tools/todo/parse.test.ts');
    expect(comparable(jobText(release, 'app-tests'))).toContain('--shard=');
    expect(all.split('\n').length).toBeGreaterThan(60);
  });
});
