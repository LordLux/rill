/**
 * Whether the app's generated model code (`*.freezed.dart`, `*.g.dart`) has to be generated again.
 * `rill` asks before anything that compiles the app (`Update-ModelCode` in rill.ps1):
 *
 *   bun tools/model-code.ts --begin          prints "<inputs> <reason>", or nothing if it is current
 *   bun tools/model-code.ts --done <inputs>  after a run that worked, records what it was made from
 *
 * That code is not in git, so a pull that changes a model leaves the old code behind, and the
 * Flutter build then fails without naming the reason ("The getter 'trailerVideoId' isn't defined
 * for the type 'VideoDetail'"). build_runner does keep track of what changed, but asking it takes
 * 8 s when nothing did and 21 s when any page did (measured 2026-12-26). This takes a fraction of
 * a second.
 *
 * It goes by content, never by date: the generator leaves a file alone when it would write the
 * same again, so a model can stay newer than its generated code for good, and would be generated
 * again on every build.
 *
 * What counts is what the generators read, and what they wrote:
 *  - every file with a generated part, and all of `lib/domain`, because a generated file also
 *    depends on what its model imports, such as an enum's values (`model-code.test.ts` fails if a
 *    model imports something from elsewhere);
 *  - the package versions, and `build.yaml` if there ever is one;
 *  - the generated files, because the generator may have been run by hand on another branch.
 */
import { createHash } from 'node:crypto';
import * as fs from 'node:fs';
import * as path from 'node:path';

const GENERATED = /\.(?:freezed|g)\.dart$/;
const GENERATED_PART = /^part\s+['"]([^'"]+\.(?:freezed|g)\.dart)['"]\s*;/gm;

/** What the generators read and write, as paths inside `app`, whether they exist or not. */
export function modelFiles(app: string): { inputs: string[]; outputs: string[] } {
  const inputs = ['pubspec.lock', 'build.yaml'];
  const outputs: string[] = [];
  const names = fs.readdirSync(path.join(app, 'lib'), { recursive: true, encoding: 'utf8' });
  for (const name of names.map((name) => name.replaceAll('\\', '/')).sort()) {
    if (!name.endsWith('.dart') || GENERATED.test(name)) continue;
    const file = `lib/${name}`;
    const source = fs.readFileSync(path.join(app, file), 'utf8');
    const parts = [...source.matchAll(GENERATED_PART)].map((match) => match[1]!);
    if (parts.length > 0 || file.startsWith('lib/domain/')) inputs.push(file);
    outputs.push(...parts.map((part) => path.posix.join(path.posix.dirname(file), part)));
  }
  return { inputs, outputs };
}

function digest(app: string, files: readonly string[]): string {
  const all = createHash('sha256');
  for (const file of files) {
    const content = isMissing(app, file)
      ? 'missing'
      : createHash('sha256').update(fs.readFileSync(path.join(app, file))).digest('hex');
    all.update(`${file} ${content}\n`);
  }
  return all.digest('hex');
}

/** Beside build_runner's own state, so `flutter clean` removes both. */
const recordPath = (app: string) => path.join(app, '.dart_tool', 'rill-model-code.json');

function lastRun(app: string): { inputs?: unknown; outputs?: unknown } | null {
  try {
    return JSON.parse(fs.readFileSync(recordPath(app), 'utf8'));
  } catch {
    return null; // Never run here, or a record cut short: either way there is nothing to go by.
  }
}

const isMissing = (app: string, file: string) => !fs.existsSync(path.join(app, file));

/** Why the generator has to run, with the state of what it reads now, or null if it does not. */
export function outdated(app: string): { inputs: string; reason: string } | null {
  const files = modelFiles(app);
  const inputs = digest(app, files.inputs);
  const last = lastRun(app);
  if (!last) return { inputs, reason: 'first time in this folder' };
  if (last.inputs !== inputs) return { inputs, reason: 'a model or a package version changed' };
  if (last.outputs !== digest(app, files.outputs)) return { inputs, reason: 'the generated files changed or are missing' };
  return null;
}

/**
 * `outdated`, right before a run. Generated files that are not the last run's own are removed
 * then: build_runner goes by its own records, brings back a file that is missing, but leaves one
 * alone that somebody changed or copied here (measured 2026-12-26). The last run's own stay,
 * because this one may fail before it writes anything, without a network for example.
 */
export function begin(app: string): ReturnType<typeof outdated> {
  const why = outdated(app);
  const { outputs } = modelFiles(app);
  if (why && lastRun(app)?.outputs !== digest(app, outputs)) {
    for (const file of outputs) fs.rmSync(path.join(app, file), { force: true });
  }
  return why;
}

/**
 * Records a run that worked. `inputs` is what `begin` said before it: a model saved while the
 * generator was running may not be in what it wrote, and must count as changed next time.
 */
export function record(app: string, inputs: string): void {
  const { outputs } = modelFiles(app);
  const missing = outputs.filter((file) => isMissing(app, file));
  if (missing.length > 0) throw new Error(`the generator did not write ${missing.join(', ')}`);
  fs.mkdirSync(path.dirname(recordPath(app)), { recursive: true });
  fs.writeFileSync(recordPath(app), `${JSON.stringify({ inputs, outputs: digest(app, outputs) })}\n`);
}

function main(args: string[]): number {
  const app = path.resolve(import.meta.dir, '..', 'app');
  if (args.length === 1 && args[0] === '--begin') {
    const why = begin(app);
    if (why) console.log(`${why.inputs} ${why.reason}`);
    return 0;
  }
  if (args.length === 2 && args[0] === '--done' && /^[0-9a-f]{64}$/.test(args[1]!)) {
    try {
      record(app, args[1]!);
      return 0;
    } catch (error) {
      console.error(`model-code.ts: ${error instanceof Error ? error.message : error}`);
      return 1;
    }
  }
  console.error('usage: bun tools/model-code.ts --begin | --done <inputs>');
  return 2;
}

if (import.meta.main) process.exit(main(process.argv.slice(2)));
