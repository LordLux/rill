/**
 * The docs and the code, checked against each other — offline, no network.
 *
 * `CLAUDE.md`, `docs/architecture.md`, `docs/protocol.md`, `parser.test.ts`'s
 * `SHAPES` table and `corpus.test.ts`'s auditor each independently restate part
 * of the same contract, and nothing checked they agreed. Twice that has cost
 * real time:
 *
 *   - `ChannelItem.descriptionSnippet` was added to the code and left out of
 *     CLAUDE.md's DTO block, so the file the project tells you to read first
 *     described a DTO that no longer existed.
 *   - `ANDROID_VR` was replaced by `VISIONOS` at ladder tier 1 (architecture.md
 *     F11, 2026-08-18). The code, the fixtures and F11 all moved; CLAUDE.md,
 *     seven places in architecture.md, five in protocol.md and one test
 *     assertion did not. CLAUDE.md is loaded into every session, so it went on
 *     teaching the wrong client for months.
 *
 * This is deliberately **one file with two checks**, not a documentation
 * framework. Each compares a doc against the code that is the actual
 * authority, and neither needs a list anyone has to maintain: the first reads
 * whatever shapes the docs declare, the second whatever clients they name.
 */

import { describe, expect, test } from 'bun:test';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { ENVELOPE_ERROR_CODES, retryModeFor, type EnvelopeErrorCode } from '../src/errors.ts';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const SRC = join(ROOT, 'sidecar', 'src');

const DOCS = ['CLAUDE.md', 'docs/architecture.md', 'docs/protocol.md'] as const;

function doc(path: string): string {
  return readFileSync(join(ROOT, path), 'utf8');
}

function sourceFiles(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) =>
    entry.isDirectory() ? sourceFiles(join(dir, entry.name)) : [join(dir, entry.name)],
  );
}

/** Every line of sidecar source, as one string. The authority both checks compare against. */
const SOURCE = sourceFiles(SRC)
  .map((path) => readFileSync(path, 'utf8'))
  .join('\n');

// ---------------------------------------------------------------------------
// 1. The shapes the docs declare vs. the real types
// ---------------------------------------------------------------------------
//
// Every `interface` and `type` inside a fenced ```ts block of CLAUDE.md or
// protocol.md is compared, **field names, optionality and types**, against the
// one declaration of that name in `sidecar/src`. Names alone used to be all this
// compared, so `channelId: string` against `string | null` passed — and that is
// exactly the distinction the DTO rule ("a value or `null`, never omitted")
// exists for.
//
// A small scanner rather than a TypeScript parser, and deliberately so: it has
// to read two things written differently on purpose (`types.ts` puts one field
// per line under a doc comment; CLAUDE.md packs the small DTOs onto two lines),
// and it must never quietly read *less* than is there. Anything it cannot parse
// is reported as a field of its own rather than skipped.

/** The docs whose ```ts blocks are contract, not illustration. */
const SHAPE_DOCS = ['CLAUDE.md', 'docs/protocol.md'] as const;

function tsBlocks(markdown: string): string {
  return [...markdown.matchAll(/^```ts[^\n]*\n([\s\S]*?)^```/gm)].map((m) => m[1]).join('\n');
}

/**
 * Source with comments removed and string literals kept whole.
 *
 * Both halves were learned the hard way. A doc comment can hold braces —
 * `{@link isArtistChannel}` in `types.ts` once closed an interface body early and
 * hid its last five fields — and a naive `//` strip cuts `'https://…'` in half,
 * which unbalances every brace after it. So this walks the text.
 */
function stripComments(src: string): string {
  let out = '';
  let i = 0;
  while (i < src.length) {
    const c = src[i]!;
    const next = src[i + 1];
    if (c === '/' && next === '/') {
      while (i < src.length && src[i] !== '\n') i++;
    } else if (c === '/' && next === '*') {
      const end = src.indexOf('*/', i + 2);
      i = end === -1 ? src.length : end + 2;
      out += ' ';
    } else if (c === "'" || c === '"' || c === '`') {
      const start = i++;
      while (i < src.length && src[i] !== c) i += src[i] === '\\' ? 2 : 1;
      out += src.slice(start, ++i);
    } else {
      out += c;
      i++;
    }
  }
  return out;
}

const OPEN = '({[';
const CLOSE = ')}]';

/** Split at `separator` wherever no bracket is open. `=>` is not a bracket. */
function splitTopLevel(text: string, separator: string): string[] {
  const parts: string[] = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i]!;
    if (OPEN.includes(c)) depth++;
    else if (CLOSE.includes(c)) depth--;
    else if (c === separator && depth === 0) {
      parts.push(text.slice(start, i));
      start = i + 1;
    }
  }
  parts.push(text.slice(start));
  return parts;
}

/**
 * A type, spelled one canonical way: no whitespace, one quote style, and the
 * members of a top-level union in sorted order — `null | string` and
 * `string | null` are the same type, `string` is not.
 */
function normaliseType(type: string): string {
  const flat = type.replace(/\s+/g, '').replace(/"/g, "'");
  return splitTopLevel(flat, '|')
    .filter((member) => member.length > 0)
    .sort()
    .join('|');
}

/** `name` or `name?` → canonical type. Unparseable members are kept, keyed as such. */
function members(body: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const raw of splitTopLevel(body, ';')) {
    const member = raw.trim();
    if (!member) continue;
    const m = /^(?:readonly\s+)?(\w+)(\?)?\s*:\s*([\s\S]+)$/.exec(member);
    if (m) out[`${m[1]}${m[2] ?? ''}`] = normaliseType(m[3]!);
    else out[`(unparsed) ${member.replace(/\s+/g, ' ')}`] = '';
  }
  return out;
}

interface Declarations {
  interfaces: Map<string, Record<string, string>>;
  aliases: Map<string, string>;
}

function declarations(src: string): Declarations {
  const text = stripComments(src);
  const interfaces = new Map<string, Record<string, string>>();
  // `extends` is matched so the declaration is found at all. Inherited fields
  // are not merged in; a documented shape that extends another would show up
  // here as missing fields, which is loud, not silent.
  const head = /\binterface\s+(\w+)\s*(?:<[^{]*?>)?\s*(?:extends\s+[^{]+)?\{/g;
  for (const m of text.matchAll(head)) {
    const open = m.index! + m[0].length - 1;
    let depth = 0;
    let close = open;
    for (; close < text.length; close++) {
      if (text[close] === '{') depth++;
      else if (text[close] === '}' && --depth === 0) break;
    }
    interfaces.set(m[1]!, members(text.slice(open + 1, close)));
  }
  const aliases = new Map<string, string>();
  for (const m of text.matchAll(/\btype\s+(\w+)\s*=\s*([^;]+);/g)) {
    aliases.set(m[1]!, normaliseType(m[2]!));
  }
  return { interfaces, aliases };
}

/**
 * The single `sidecar/src` declaration of `name`. More than one is an error in
 * its own right: the docs would be describing whichever one this happened to
 * read.
 */
type DeclOf<K extends keyof Declarations> = Declarations[K] extends Map<string, infer V> ? V : never;

function codeDeclaration<K extends keyof Declarations>(
  kind: K,
  name: string,
): Array<{ path: string; decl: DeclOf<K> }> {
  const token = new RegExp(`\\b${kind === 'interfaces' ? 'interface' : 'type'}\\s+${name}\\b`);
  return sourceFiles(SRC)
    .filter((path) => path.endsWith('.ts'))
    .map((path) => ({ path, text: readFileSync(path, 'utf8') }))
    .filter(({ text }) => token.test(text))
    .flatMap(({ path, text }) => {
      const decl = (declarations(text)[kind] as Map<string, DeclOf<K>>).get(name);
      return decl === undefined ? [] : [{ path, decl }];
    });
}

const DOCUMENTED = SHAPE_DOCS.map((path) => ({ path, ...declarations(tsBlocks(doc(path))) }));

describe('the shapes the docs declare are the shapes the code ships', () => {
  test('the shape blocks were found at all', () => {
    // Guards against every assertion below passing because a block moved, was
    // renamed, or stopped being a fenced `ts` block.
    const byDoc = Object.fromEntries(
      DOCUMENTED.map(({ path, interfaces, aliases }) => [
        path,
        [...interfaces.keys(), ...aliases.keys()].sort(),
      ]),
    );
    expect(byDoc['CLAUDE.md']).toEqual(
      expect.arrayContaining(['FeedItem', 'VideoItem', 'MixItem', 'PlaylistItem', 'ChannelItem', 'Chip']),
    );
    // `VideoDetail` is the whole of `video.info` and had no written shape
    // anywhere until 2026-09-16 — which is where live drift landed.
    expect(byDoc['docs/protocol.md']).toEqual(
      expect.arrayContaining(['VideoDetail', 'PlaylistMembership', 'PlaylistPrivacy', 'SearchFilters']),
    );
  });

  for (const { path, interfaces, aliases } of DOCUMENTED) {
    for (const [name, documented] of interfaces) {
      test(`${path}: interface ${name}`, () => {
        const found = codeDeclaration('interfaces', name);
        expect(
          found.map((f) => f.path),
          `\`${name}\` must be declared exactly once in sidecar/src`,
        ).toHaveLength(1);
        expect(documented, `\`${name}\` in ${path} and in ${found[0]!.path}`).toEqual(found[0]!.decl);
      });
    }
    for (const [name, documented] of aliases) {
      test(`${path}: type ${name}`, () => {
        const found = codeDeclaration('aliases', name);
        expect(
          found.map((f) => f.path),
          `\`${name}\` must be declared exactly once in sidecar/src`,
        ).toHaveLength(1);
        expect(documented, `\`${name}\` in ${path} and in ${found[0]!.path}`).toBe(found[0]!.decl);
      });
    }
  }
});

describe('the shape check can actually fail', () => {
  // An auditor that cannot fail converts an unchecked property into a
  // checked-looking one, which is worse than no auditor. One control per
  // property the check claims to see.
  const shape = (src: string, name = 'X') => declarations(src).interfaces.get(name);

  test('nullability is compared, not just names', () => {
    expect(shape('interface X { a: string | null; }')).not.toEqual(shape('interface X { a: string; }'));
  });

  test('an optional field is not a required one', () => {
    expect(shape('interface X { a?: string; }')).not.toEqual(shape('interface X { a: string; }'));
  });

  test('union order does not matter; union membership does', () => {
    expect(shape("interface X { a: 'x' | 'y'; }")).toEqual(shape("interface X { a: 'y' | 'x'; }"));
    expect(shape("interface X { a: 'x' | 'y'; }")).not.toEqual(shape("interface X { a: 'x' | 'z'; }"));
    expect(declarations('type U = A | B;').aliases.get('U')).not.toBe(
      declarations('type U = A | B | C;').aliases.get('U'),
    );
  });

  test('braces in comments and slashes in strings do not cut a body short', () => {
    const src = [
      'interface X {',
      '  /** see {@link b} */',
      "  a: 'https://example.com/{x}';",
      '  // a } in a line comment',
      '  b: { inner: number; };',
      '  c: boolean;',
      '}',
    ].join('\n');
    expect(Object.keys(shape(src)!)).toEqual(['a', 'b', 'c']);
  });

  test('a declaration with `extends` or type parameters is still found', () => {
    expect(shape('export interface X<T> extends Y<T> { a: T; }')).toEqual({ a: 'T' });
  });

  test('a member the scanner cannot read is reported, not dropped', () => {
    expect(Object.keys(shape('interface X { a: string; [key: string]: number; }')!)).toHaveLength(2);
  });
});

// ---------------------------------------------------------------------------
// 2. No normative doc line names an InnerTube client the code does not use
// ---------------------------------------------------------------------------

/**
 * Anything shaped like an InnerTube client id. Matched by shape rather than
 * against a list, so a client retired in future is caught without anyone
 * remembering to add it here.
 */
const CLIENT_TOKEN = /\b(?:ANDROID|IOS|MWEB|WEB|TV|VISIONOS)[A-Z0-9_]*\b/g;

/**
 * A claim about what happened on a date, rather than about what the code does.
 *
 * Both markers are the docs' own existing conventions: architecture.md's
 * findings carry `F<n>` ids, and anything amended carries the date it was
 * measured. A dated claim about a retired client is history and must survive —
 * deleting it is how the reasoning gets lost. An *undated* one is a claim
 * about the present, and if the code disagrees, the doc is wrong.
 */
const HISTORICAL = /\bF\d+\b|\b20\d\d-\d\d-\d\d\b/;

/**
 * The docs split into the units a claim actually occupies. Hard-wrapped prose
 * puts the client on one line and the `F11` that dates it on the next, so a
 * per-line check misreads history as a live claim; a per-file one exempts a
 * whole document because it mentions one finding somewhere.
 *
 * A unit is a table row, a list item, or a paragraph — which is as much
 * structure as this needs, and all of it is markdown's, not ours.
 */
function claims(markdown: string): Array<{ line: number; text: string }> {
  const lines = markdown.split(/\r?\n/);
  const units: Array<{ line: number; text: string }> = [];
  let current: { line: number; text: string } | null = null;

  lines.forEach((raw, index) => {
    const startsUnit = /^\s*$/.test(raw) || /^\s*[-*|]/.test(raw) || /^\s*\d+\.\s/.test(raw);
    if (startsUnit || current === null) {
      current = { line: index + 1, text: raw };
      units.push(current);
      return;
    }
    current.text += `\n${raw}`;
  });

  return units;
}

/**
 * The spans a `F<n>`/date marker is allowed to vouch for.
 *
 * A table row is a finding whole — architecture.md's findings table is one row
 * per measurement, carrying its own id — so the row vouches for itself. In
 * prose, the sentence is the unit: a paragraph is free to say what was true in
 * August *and* what is true now, and the dated half must not excuse the other.
 * Without this split, adding "tier 1 was X until <date>" to a bullet exempts
 * the very sentence that says what tier 1 is today.
 */
function vouchingSpans(unit: string): string[] {
  if (/^\s*\|/.test(unit)) return [unit];
  return unit.split(/(?<=[.:!?])\s+/);
}

test('no doc claims a client the sidecar does not use', () => {
  const stale: string[] = [];

  for (const path of DOCS) {
    for (const claim of claims(doc(path))) {
      for (const span of vouchingSpans(claim.text)) {
        if (HISTORICAL.test(span)) continue;
        for (const token of new Set(span.match(CLIENT_TOKEN) ?? [])) {
          if (SOURCE.includes(token)) continue;
          stale.push(
            `${path}:${claim.line} names \`${token}\`, which appears nowhere in sidecar/src`,
          );
        }
      }
    }
  }

  // Named rather than counted: the failure has to say which line to open.
  expect(stale).toEqual([]);
});

test('the client check can actually fail', () => {
  // An auditor that cannot fail converts an unchecked property into a
  // checked-looking one, which is worse than no auditor — `corpus.test.ts`
  // makes the same argument and keeps the same kind of control.
  const invented = 'ANDROID_HOLOLENS';
  expect(SOURCE.includes(invented)).toBe(false);
  expect(`resolve as \`${invented}\` at tier 1`.match(CLIENT_TOKEN)).toContain(invented);
  expect(HISTORICAL.test(`resolve as \`${invented}\` at tier 1`)).toBe(false);
});

// ---------------------------------------------------------------------------
// 3. Every method is implemented, documented, and called
// ---------------------------------------------------------------------------

function scanProtocolMethods(text: string): Set<string> {
  const methods = new Set<string>();
  for (const m of text.matchAll(/^\s*\|([^|]+)\|([^|]*)\|([^|]*)\|/gm)) {
    const col1 = m[1]!;
    const resultCol = m[3]!;
    if (resultCol.includes('**not implemented**')) continue;
    
    for (const match of col1.matchAll(/`([^`]+)`/g)) {
      if (match[1]!.includes('.')) {
        methods.add(match[1]!);
      }
    }
  }
  return methods;
}

function scanServerHandlers(text: string): Set<string> {
  const handlers = new Set<string>();
  for (const m of text.matchAll(/if \(method === '([^']+)'\)/g)) {
    handlers.add(m[1]!);
  }
  return handlers;
}

const DYNAMIC_ALLOWLIST = [
  { file: 'account_actions.dart', expression: 'method', reason: 'Dispatches like/dislike/removeRating from an enum' },
  { file: 'account_actions.dart', expression: 'subscribe', reason: 'Ternary between action.subscribe and action.unsubscribe' },
  { file: 'feed_controller.dart', expression: 'config.method', reason: 'Dispatches feed types (feed.home, subscriptions, etc.)' },
];

function scanDartCalls(files: Array<{name: string, content: string}>, namespaces: Set<string>): Set<string> {
  const calls = new Set<string>();
  
  for (const {name, content} of files) {
    for (const m of content.matchAll(/(?:RpcClient\.instance|rpc)\.call(?:Cancelable)?\(\s*([^,)\s]+)/g)) {
      const arg = m[1]!;
      if (arg.startsWith("'") || arg.startsWith('"')) {
        const method = arg.replace(/['"]/g, '');
        calls.add(method);
      } else {
        const basename = name.split('/').pop()!;
        const allowed = DYNAMIC_ALLOWLIST.find(e => e.file === basename && e.expression === arg);
        if (!allowed) {
          throw new Error(`Dynamic call site found in ${basename} not in allowlist: .call(${arg})`);
        }
      }
    }
    
    for (const m of content.matchAll(/['"]([a-zA-Z]+\.[a-zA-Z0-9]+)['"]/g)) {
      const literal = m[1]!;
      const parts = literal.split('.');
      // `import 'playlist.dart'` from a file beside it is a file, not a method.
      if (parts[1] === 'dart') continue;
      if (parts.length === 2 && namespaces.has(parts[0]!)) {
        calls.add(literal);
      }
    }
  }
  return calls;
}

describe('method existence in protocol.md, server.ts, and Dart calls', () => {
  const protocolMd = doc('docs/protocol.md');
  const serverTs = readFileSync(join(SRC, 'rpc', 'server.ts'), 'utf8');
  const APP_LIB = join(ROOT, 'app', 'lib');
  
  const dartFiles = sourceFiles(APP_LIB)
    .filter((p) => p.endsWith('.dart'))
    .map(p => ({
      name: p.replace(/\\/g, '/'),
      content: readFileSync(p, 'utf8')
    }));

  const protocolMethods = scanProtocolMethods(protocolMd);
  const serverHandlers = scanServerHandlers(serverTs);
  
  const namespaces = new Set([...serverHandlers].map(m => m.split('.')[0]!));
  const dartCalls = scanDartCalls(dartFiles, namespaces);

  test('found enough items to be checking something real', () => {
    expect(protocolMethods.size).toBeGreaterThanOrEqual(20);
    expect(serverHandlers.size).toBeGreaterThanOrEqual(20);
    expect(dartCalls.size).toBeGreaterThanOrEqual(10);
  });

  test('Direction 1: Every method in protocol.md has a handler in server.ts', () => {
    const missing: string[] = [];
    for (const method of protocolMethods) {
      if (!serverHandlers.has(method)) {
        missing.push(`protocol.md specifies ${method} but it has no handler in server.ts`);
      }
    }
    expect(missing).toEqual([]);
  });

  test('Direction 2: Every method the Dart client calls has a handler', () => {
    const missing: string[] = [];
    for (const method of dartCalls) {
      if (method === '$cancel' || method.startsWith('event.')) continue;
      if (!serverHandlers.has(method)) {
        missing.push(`Dart client calls ${method} but it has no handler in server.ts`);
      }
    }
    expect(missing).toEqual([]);
  });

  test('Direction 3: Every handler in server.ts appears in protocol.md', () => {
    const missing: string[] = [];
    for (const method of serverHandlers) {
      if (method === '$cancel' || method.startsWith('event.')) continue;
      if (!protocolMethods.has(method)) {
        missing.push(`server.ts handles ${method} but it is undocumented in protocol.md`);
      }
    }
    expect(missing).toEqual([]);
  });
});

// ---------------------------------------------------------------------------
// 4. The error table is the error table
// ---------------------------------------------------------------------------

/**
 * `protocol.md` §4's "Envelope errors" table, as `code -> retry`.
 *
 * The app's whole reaction to a failure hangs off `retry`, and the doc is where
 * a new handler's author reads what a code means. A code added to `errors.ts`
 * and not to the table is undocumented; one whose `retry` differs between the
 * two tells the app one thing and its author another.
 */
function scanErrorTable(markdown: string): Map<string, string> {
  const start = markdown.indexOf('**Envelope errors.**');
  const rows = new Map<string, string>();
  if (start < 0) return rows;
  let inTable = false;
  for (const line of markdown.slice(start).split(/\r?\n/)) {
    const row = /^\|\s*`([A-Z_]+)`\s*\|\s*`(auto|user|no)`\s*\|/.exec(line);
    if (row) {
      inTable = true;
      rows.set(row[1]!, row[2]!);
    } else if (inTable && !line.startsWith('|')) {
      break;
    }
  }
  return rows;
}

function errorTableMismatches(table: Map<string, string>, codes: readonly string[], retryOf: (code: string) => string): string[] {
  const problems: string[] = [];
  for (const code of codes) {
    if (!table.has(code)) problems.push(`errors.ts has ${code} but protocol.md §4's table does not`);
    else if (table.get(code) !== retryOf(code)) {
      problems.push(`${code} is \`${retryOf(code)}\` in errors.ts and \`${table.get(code)}\` in protocol.md §4`);
    }
  }
  for (const code of table.keys()) {
    if (!codes.includes(code)) problems.push(`protocol.md §4's table lists ${code}, which errors.ts does not define`);
  }
  return problems;
}

describe('the error codes in protocol.md §4 are the ones errors.ts ships', () => {
  const table = scanErrorTable(doc('docs/protocol.md'));
  const retryOf = (code: string) => retryModeFor(code as EnvelopeErrorCode);

  test('the table was found at all', () => {
    expect(table.size).toBeGreaterThanOrEqual(8);
  });

  test('the same codes, each with the same retry', () => {
    expect(errorTableMismatches(table, ENVELOPE_ERROR_CODES, retryOf)).toEqual([]);
  });

  test('the check can actually fail', () => {
    const codes = ['A', 'B'];
    const retry = (code: string) => (code === 'A' ? 'no' : 'user');
    expect(errorTableMismatches(new Map([['A', 'no'], ['B', 'user']]), codes, retry)).toEqual([]);
    // A row dropped from the table, a retry that disagrees, a row for nothing.
    expect(errorTableMismatches(new Map([['A', 'no']]), codes, retry)).toHaveLength(1);
    expect(errorTableMismatches(new Map([['A', 'user'], ['B', 'user']]), codes, retry)).toHaveLength(1);
    expect(errorTableMismatches(new Map([['A', 'no'], ['B', 'user'], ['C', 'no']]), codes, retry)).toHaveLength(1);
    // And the scanner stops at the table's end rather than reading the next one.
    expect([...scanErrorTable('**Envelope errors.**\n\n| Code | `retry` | UI |\n| --- | --- | --- |\n| `A` | `no` | x |\n\ntext\n\n| `B` | `user` | y |').keys()]).toEqual(['A']);
  });
});

describe('mutation controls', () => {
  test('a renamed handler would be caught (direction 3)', () => {
    const syntheticServer = `} else if (method === 'x.y2') {`;
    const handlers = scanServerHandlers(syntheticServer);
    const protocol = new Set(['x.y']);
    const missing = [...handlers].filter(m => !protocol.has(m) && m !== '$cancel' && !m.startsWith('event.'));
    expect(missing).toEqual(['x.y2']);
  });

  test('a Dart call with a digit in the name would be caught (direction 2)', () => {
    const syntheticDart = `rpc.call('secret.handler2', args);`;
    const calls = scanDartCalls([{name: 'test.dart', content: syntheticDart}], new Set(['secret']));
    const server = new Set(['secret.handler']);
    const missing = [...calls].filter(m => !server.has(m));
    expect(missing).toEqual(['secret.handler2']);
  });

  test('a protocol row with a digit would be caught (direction 1)', () => {
    const syntheticProtocol = `| \`x.y2\` | {} | {} |`;
    const methods = scanProtocolMethods(syntheticProtocol);
    const server = new Set(['x.y']);
    const missing = [...methods].filter(m => !server.has(m));
    expect(missing).toEqual(['x.y2']);
  });

  test('a not implemented row is correctly ignored', () => {
    const syntheticProtocol = `| \`x.y\` | {} | {} — **not implemented** |`;
    const methods = scanProtocolMethods(syntheticProtocol);
    expect(methods.size).toBe(0);
  });
  
  test('empty scans fail (scanner returns 0 items)', () => {
    expect(scanServerHandlers('no handlers here').size).toBe(0);
    expect(scanProtocolMethods('no table here').size).toBe(0);
    expect(scanDartCalls([{name: 'test.dart', content: 'no calls here'}], new Set()).size).toBe(0);
  });
});
