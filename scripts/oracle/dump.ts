/**
 * Parity oracle for the native port (docs/adr/0002-native-port.md, D3).
 *
 * Runs the frozen TypeScript domain on the oracle set and writes golden JSON next to the
 * Swift tests. Run from the repository root:
 *
 *   npx tsx scripts/oracle/dump.ts
 *
 * Fixtures are written to native/Tests/Fixtures, goldens to native/Tests/Golden as
 * `<fixture>.<module>.json`. Output is deterministic: keys are sorted, Maps and Sets are
 * encoded explicitly, and nothing time- or machine-dependent is recorded.
 */
import { copyFileSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { lexDocument, maskAnnotations, parse } from '../../src/shared/fountain/index.js';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const fixturesDir = join(root, 'native/Tests/Fixtures');
const goldenDir = join(root, 'native/Tests/Golden');

/** ~120 pages of screenplay: same generator as test/unit/performance.test.ts. */
function generateScreenplay(pages: number): string {
  const out: string[] = ['Title: Test de charge', 'Author: Fountain Studio', '', '# ACTE I', ''];
  const characters = ['JULIE', 'MARC', 'LE GARDIEN', 'ÉLODIE'];
  const places = ['CUISINE', 'RUE PRINCIPALE', 'BUREAU', 'TOIT'];
  const times = ['JOUR', 'NUIT', 'AUBE'];
  let line = 0;
  let scene = 0;

  while (line < pages * 54) {
    scene++;
    const inOut = scene % 3 === 0 ? 'EXT.' : 'INT.';
    out.push(
      `${inOut} ${places[scene % places.length]} - ${times[scene % times.length]} #${scene}#`,
      '',
      '= Scene synopsis for the sidebar.',
      '',
      'An action paragraph describing what the camera sees, with one *italic* word',
      'and a second line for good measure.',
      '',
    );
    line += 7;

    for (let i = 0; i < 4; i++) {
      const who = characters[(scene + i) % characters.length];
      out.push(
        who ?? 'JULIE',
        '(quietly)',
        'A speech of reasonable length, the kind a real screenplay contains.',
        '',
      );
      line += 4;
    }

    if (scene % 10 === 0) {
      out.push('[[Review note to deal with later.]]', '', '## New sequence', '');
      line += 4;
    }
  }

  return out.join('\n');
}

const BASIC = [
  'Title: Edge',
  'Author: Oracle',
  '',
  'INT. KITCHEN - DAY',
  '',
  'Julie pours coffee.',
  '',
  'JULIE',
  '(softly)',
  'Good morning.',
  '',
  'CUT TO:',
  '',
];

/** Edge-case fixtures, as exact bytes. */
const edgeFiles: Record<string, Buffer> = {
  'crlf.fountain': Buffer.from(BASIC.join('\r\n'), 'utf8'),
  'bom.fountain': Buffer.concat([
    Buffer.from([0xef, 0xbb, 0xbf]),
    Buffer.from(BASIC.join('\n'), 'utf8'),
  ]),
  // "é" written as e + U+0301 throughout.
  'nfd.fountain': Buffer.from(
    [
      'Title: Caf\u0065\u0301',
      '',
      'INT. CAF\u0065\u0301 - NUIT',
      '',
      'E\u0301lodie sert un cafe\u0301 a\u0300 Marc.',
      '',
      'E\u0301LODIE',
      'Voila\u0300 le the\u0301.',
      '',
    ].join('\n'),
    'utf8',
  ),
  // U+1F600 and U+1D11E are outside the BMP: two UTF-16 code units each.
  'astral.fountain': Buffer.from(
    [
      'INT. STUDIO - DAY',
      '',
      'Julie smiles \u{1F600} and plays \u{1D11E} twice.',
      '',
      'JULIE',
      'Quel jour \u{1F600} magnifique!',
      '',
      'MARC',
      '(\u{1F44D})',
      'Encore \u{1D11E} une fois.',
      '',
    ].join('\n'),
    'utf8',
  ),
  'empty.fountain': Buffer.alloc(0),
  'title-only.fountain': Buffer.from(
    'Title: Only A Title\nCredit: Written by\nAuthor: Nobody\nDraft date: 2026-11-29\n',
    'utf8',
  ),
  'dual-dialogue.fountain': Buffer.from(
    [
      'INT. HALL - DAY',
      '',
      'BRICK',
      'Screw retirement.',
      '',
      'STEEL ^',
      'Screw retirement too.',
      '',
      'ALICE',
      '(whispering)',
      'Quiet.',
      '',
    ].join('\n'),
    'utf8',
  ),
  'boneyard-nested.fountain': Buffer.from(
    [
      'INT. ROOM - DAY',
      '',
      'Visible action.',
      '',
      '/* This scene is cut',
      '',
      'INT. HIDDEN - NIGHT',
      '',
      'JULIE',
      'Never heard. [[a note inside the boneyard]]',
      '',
      'still inside */',
      '',
      'More action with a [[margin note]] inline.',
      '',
    ].join('\n'),
    'utf8',
  ),
  'no-trailing-newline.fountain': Buffer.from(
    'INT. ROOM - DAY\n\nAction without a final newline.\n\nJULIE\nLast line',
    'utf8',
  ),
};

type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

/** Canonical form: sorted object keys, Maps as ordered entry lists, Sets as sorted lists. */
function canonical(value: unknown): Json {
  if (value === null) return null;
  if (value === undefined) return null;
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) throw new Error(`non-finite number in oracle output: ${value}`);
    return value;
  }
  if (typeof value === 'string' || typeof value === 'boolean') return value;
  if (value instanceof Map) {
    return {
      $map: [...value.entries()].map(([k, v]) => [canonical(k), canonical(v)]),
    };
  }
  if (value instanceof Set) {
    return { $set: [...value.values()].map(canonical).sort(compareJson) };
  }
  if (Array.isArray(value)) return value.map(canonical);
  if (typeof value === 'object') {
    const result: { [key: string]: Json } = {};
    for (const key of Object.keys(value).sort()) {
      const entry = (value as Record<string, unknown>)[key];
      if (entry === undefined) continue; // absent, as JSON.stringify would drop it
      result[key] = canonical(entry);
    }
    return result;
  }
  throw new Error(`unsupported value in oracle output: ${typeof value}`);
}

function compareJson(a: Json, b: Json): number {
  const sa = JSON.stringify(a);
  const sb = JSON.stringify(b);
  return sa < sb ? -1 : sa > sb ? 1 : 0;
}

const modules: Record<string, (source: string) => unknown> = {
  lexer: (source) => {
    const { masked, annotations } = maskAnnotations(source);
    return { annotations, lines: lexDocument(masked), maskedLength: masked.length };
  },
  parse: (source) => parse(source),
};

function main(): void {
  mkdirSync(fixturesDir, { recursive: true });
  rmSync(goldenDir, { recursive: true, force: true });
  mkdirSync(goldenDir, { recursive: true });

  copyFileSync(join(root, 'test/corpus/complet.fountain'), join(fixturesDir, 'complet.fountain'));
  writeFileSync(join(fixturesDir, 'generated-120pages.fountain'), generateScreenplay(120), 'utf8');
  for (const [name, bytes] of Object.entries(edgeFiles)) {
    writeFileSync(join(fixturesDir, name), bytes);
  }

  const fixtures = readdirSync(fixturesDir)
    .filter((name) => name.endsWith('.fountain'))
    .sort();
  for (const fixture of fixtures) {
    // Decoded as UTF-8 without BOM stripping: a BOM reaches the domain as U+FEFF.
    const source = readFileSync(join(fixturesDir, fixture), 'utf8');
    for (const [module, run] of Object.entries(modules)) {
      const out = JSON.stringify(canonical(run(source)), null, 1) + '\n';
      writeFileSync(join(goldenDir, `${fixture.replace(/\.fountain$/, '')}.${module}.json`), out);
    }
  }
  console.log(`oracle: ${fixtures.length} fixtures x ${Object.keys(modules).length} modules`);
}

main();
