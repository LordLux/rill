/**
 * `tools/model-code.ts`: when `rill` generates the app's model code again.
 *
 * Both mistakes are quiet ones. Missing a change leaves the build failing on old code, with an
 * error that names something else; seeing one where there is none costs every build a minute.
 */
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { begin, modelFiles, outdated, record } from './model-code.ts';

const CHANGED = 'a model or a package version changed';
const OTHER_OUTPUT = 'the generated files changed or are missing';

let app: string;

const write = (file: string, content: string) => {
  const full = path.join(app, file);
  fs.mkdirSync(path.dirname(full), { recursive: true });
  fs.writeFileSync(full, content);
};
const reason = () => outdated(app)?.reason ?? null;
const exists = (file: string) => fs.existsSync(path.join(app, file));

/** What `rill` does around a run. This one brings back what is missing and changes nothing else. */
const generate = (meanwhile: () => void = () => {}) => {
  const before = begin(app);
  for (const file of modelFiles(app).outputs) if (!exists(file)) write(file, '// generated\n');
  meanwhile();
  record(app, before!.inputs);
};

const MODEL = "import 'style.dart';\npart 'video.freezed.dart';\npart 'video.g.dart';\nclass Video {}\n";

beforeEach(() => {
  app = fs.mkdtempSync(path.join(os.tmpdir(), 'rill-model-code-'));
  write('pubspec.lock', 'freezed: 3.2.6\n');
  write('lib/domain/video.dart', MODEL);
  write('lib/domain/video.freezed.dart', '// from an unknown time\n');
  write('lib/domain/video.g.dart', '// from an unknown time\n');
  write('lib/domain/style.dart', 'enum Style { plain }\n');
  write('lib/ui/pages/watch.dart', "import '../../domain/video.dart';\n");
});
afterEach(() => fs.rmSync(app, { recursive: true, force: true }));

describe('outdated', () => {
  test('in a folder without a record, whatever the files look like', () => {
    expect(reason()).toBe('first time in this folder');
  });

  test('not after a run', () => {
    generate();
    expect(reason()).toBeNull();
  });

  test('when a model changed, as after a pull', () => {
    generate();
    write('lib/domain/video.dart', MODEL.replace('{}', '{ final String? trailerVideoId; }'));
    expect(reason()).toBe(CHANGED);
  });

  test('once, when the change leaves the generated code as it was', () => {
    generate();
    write('lib/domain/video.dart', MODEL.replace('{}', '{ bool get isLong => true; }'));
    expect(reason()).toBe(CHANGED);
    generate();
    expect(reason()).toBeNull();
  });

  test('when a file that a model imports changed, though it has no generated code', () => {
    generate();
    write('lib/domain/style.dart', 'enum Style { plain, bold }\n');
    expect(reason()).toBe(CHANGED);
  });

  test('when a model was added or removed', () => {
    generate();
    write('lib/domain/post.dart', "part 'post.g.dart';\n");
    expect(reason()).toBe(CHANGED);
    generate();
    expect(reason()).toBeNull();
    fs.rmSync(path.join(app, 'lib/domain/post.dart'));
    expect(reason()).toBe(CHANGED);
  });

  test('when a model outside lib/domain changed', () => {
    write('lib/data/state.dart', 'part "state.freezed.dart";\nclass State {}\n');
    generate();
    write('lib/data/state.dart', 'part "state.freezed.dart";\nclass State { final int? id; }\n');
    expect(reason()).toBe(CHANGED);
  });

  test('when a package version changed, or the generators got settings', () => {
    generate();
    write('pubspec.lock', 'freezed: 4.0.0\n');
    expect(reason()).toBe(CHANGED);
    generate();
    write('build.yaml', 'targets:\n');
    expect(reason()).toBe(CHANGED);
  });

  test('when a generated file is gone, or somebody generated it from something else', () => {
    generate();
    fs.rmSync(path.join(app, 'lib/domain/video.g.dart'));
    expect(reason()).toBe(OTHER_OUTPUT);
    write('lib/domain/video.g.dart', '// of another branch\n');
    expect(reason()).toBe(OTHER_OUTPUT);
    write('lib/domain/video.g.dart', '// generated\n');
    expect(reason()).toBeNull();
  });

  test('when a model was saved while the generator was running', () => {
    generate(() => write('lib/domain/video.dart', MODEL.replace('{}', '{ final int? late; }')));
    expect(reason()).toBe(CHANGED);
  });

  test('not when only a page changed', () => {
    generate();
    write('lib/ui/pages/watch.dart', "import '../../domain/video.dart';\n// changed\n");
    write('lib/ui/pages/channel.dart', "part of 'watch.dart';\n");
    expect(reason()).toBeNull();
  });

  test('not when files only got a new date, as from switching branches and back', () => {
    generate();
    const later = new Date(Date.now() + 60_000);
    for (const file of ['lib/domain/video.dart', 'lib/domain/video.g.dart', 'pubspec.lock']) fs.utimesSync(path.join(app, file), later, later);
    expect(reason()).toBeNull();
  });

  test('when the record is damaged', () => {
    generate();
    for (const content of ['', '{"inputs": "', 'null', '{}']) {
      write('.dart_tool/rill-model-code.json', content);
      expect(reason()).not.toBeNull();
    }
  });
});

// build_runner brings back a generated file that is missing, but leaves one alone that somebody
// changed. Recording such a run would call the wrong code current from then on.
describe('begin', () => {
  const FREEZED = 'lib/domain/video.freezed.dart';
  const JSON_CODE = 'lib/domain/video.g.dart';

  test('removes the generated files when nothing says where they are from', () => {
    expect(begin(app)!.reason).toBe('first time in this folder');
    expect([FREEZED, JSON_CODE].filter(exists)).toEqual([]);
  });

  test('removes them when somebody changed one, whether or not a model changed too', () => {
    for (const model of [MODEL, MODEL.replace('{}', '{ final int? id; }')]) {
      generate();
      write(FREEZED, '// of another branch\n');
      write('lib/domain/video.dart', model);
      expect(begin(app)).not.toBeNull();
      expect([FREEZED, JSON_CODE].filter(exists)).toEqual([]);
    }
  });

  test('leaves what the last run wrote, in case this one fails', () => {
    generate();
    write('lib/domain/video.dart', MODEL.replace('{}', '{ final int? id; }'));
    expect(begin(app)!.reason).toBe(CHANGED);
    expect([FREEZED, JSON_CODE].filter(exists)).toEqual([FREEZED, JSON_CODE]);
  });

  test('says nothing and leaves everything when it is current', () => {
    generate();
    expect(begin(app)).toBeNull();
    expect([FREEZED, JSON_CODE].filter(exists)).toEqual([FREEZED, JSON_CODE]);
  });
});

test('record refuses a run that left a generated file missing, and says which', () => {
  const before = begin(app)!;
  write('lib/domain/video.freezed.dart', '// generated\n');
  expect(() => record(app, before.inputs)).toThrow('did not write lib/domain/video.g.dart');
  expect(reason()).toBe('first time in this folder');
});

describe("the app's own models", () => {
  const root = path.resolve(import.meta.dir, '..', 'app');
  const { inputs, outputs } = modelFiles(root);
  const sources = inputs.filter((file) => file.endsWith('.dart'));
  const read = (file: string) => fs.readFileSync(path.join(root, file), 'utf8');

  test('are found', () => {
    expect(inputs).toContain('lib/domain/video_detail.dart');
    expect(outputs).toContain('lib/domain/video_detail.freezed.dart');
    expect(outputs).toContain('lib/domain/update/update_state.freezed.dart');
    expect(outputs.length).toBeGreaterThan(20);
  });

  // The generated code depends on what a model imports. An import from a file that is not
  // looked at would let a change there go unnoticed: put that type in lib/domain.
  test('import nothing from the app that is not looked at', () => {
    const missed: string[] = [];
    let imports = 0;
    for (const file of sources) {
      for (const [, uri] of read(file).matchAll(/^(?:import|export)\s+['"]([^'"]+)['"]/gm)) {
        const target = uri!.startsWith('package:rill/')
          ? `lib/${uri!.slice('package:rill/'.length)}`
          : uri!.includes(':') ? null : path.posix.join(path.posix.dirname(file), uri!);
        if (target === null) continue;
        imports++;
        if (!inputs.includes(target)) missed.push(`${file} imports ${target}`);
      }
    }
    expect(missed).toEqual([]);
    expect(imports).toBeGreaterThan(5);
  });
});
