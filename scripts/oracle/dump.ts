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
import {
  inlineMarkerRanges,
  lexDocument,
  maskAnnotations,
  parse,
  parseInline,
  stripEmphasis,
} from '../../src/shared/fountain/index.js';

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
  // One emphasis edge case per paragraph: escapes, crossed nesting, spacing rules, unpaired
  // delimiters, non-BMP and combining characters, non-ASCII whitespace.
  'inline-edge.fountain': Buffer.from(
    [
      'Plain text.',
      '*italic*',
      '**bold**',
      '***bold italic***',
      '_underline_',
      '_**both**_',
      '**_both_**',
      '*_mixed_*',
      '*a* and **b** and _c_ and ***d***',
      '2 * 3 * 4',
      '5 * 3 = 15',
      'Note\\*',
      '\\*not italic\\*',
      '\\\\*x*',
      '\\_x\\_ and _y_',
      'a\\b and a trailing backslash\\',
      '*unterminated',
      '**un*',
      '***a** b*',
      '* spaced *',
      '*x *',
      '** **',
      '****',
      '__',
      '_ _',
      '*_*_',
      'snake_case_name and _real underline_',
      '_a b_ then *c d*',
      '\u00c9lodie s\u2019*\u00e9loigne*',
      'E\u0301*e\u0301* a\u0300 _la\u0300_',
      '\u{1F600} *\u{1F600}* \u{1D11E} _\u{1D11E}_',
      '*\u{1F600}*_\u{1D11E}_',
      '*a\u00a0b* *\u00a0a* *a\u3000* * a*',
      '!*forced* action',
      '> **centered** <',
      '',
    ].join('\n\n'),
    'utf8',
  ),
  // Blank lines before a title page: the lexer still classifies it, the parser drops it.
  'title-late.fountain': Buffer.from(
    '\n\nTitle: Late title\nAuthor: X\n    indented value\n\nINT. A - DAY\n\nAction.\n',
    'utf8',
  ),
  // Title-page edge cases: empty key, tab / NBSP indentation, duplicate key, a key line holding
  // U+2028 (the regexp `.` stops there, which ends the title page), non-key line.
  'title-edge.fountain': Buffer.from(
    [
      'Title: Ok',
      'Draft date: 1',
      'Credit:',
      '\tWritten by',
      '\u00a0\u00a0A\u00a0B',
      'Title: Replaced',
      'D\u00e9dicace: \u00e0 vous',
      'Bad: line\u2028with separator',
      'Not a key',
      '',
      'INT. A - DAY',
      '',
      'Action.',
      '',
    ].join('\n'),
    'utf8',
  ),
  // Lexer / parser corner cases: prefixes, forcing characters, Unicode case rules, separators,
  // masking, heading dashes, duplicate numbers, transitions, notes and boneyard.
  'quirks-body.fountain': Buffer.from(
    [
      'int. lower case heading - day',
      '',
      'INT./EXT. CAR - DAY #1A#',
      '',
      'INT/EXT. CAR - NIGHT',
      '',
      'I/E CAR - DAWN #1A#',
      '',
      'INT.CAR - DUSK',
      '',
      'INTERIOR OF A HOUSE',
      '',
      'EXTRA SCENE',
      '',
      'EST. TOWN \u2013 AUBE',
      '',
      'EXT. PLACE -- CR\u00c9PUSCULE',
      '',
      'INT. HOUSE-KITCHEN - JOUR',
      '',
      'INT. HALL \u2014 NUIT TOMB\u00c9E',
      '',
      'INT. ROOM - SUB - ROOM - FIN DE JOURN\u00c9E',
      '',
      '.forced heading #7#',
      '',
      '..not a heading',
      '',
      '!INT. forced action',
      '',
      '@McCoy (V.O.) (CONT\u2019D)',
      '(sotto)',
      'Line one.',
      'Line two with *emphasis*.',
      '',
      'M\u00c9LANIE (O.S.) ^',
      'Dual.',
      '',
      'STRA\u00dfE',
      'Not a cue: sharp s does not upper-case to itself.',
      '',
      '\u01c5ZE',
      'Titlecase letter is not upper case.',
      '',
      '\u0130STANBUL',
      'Dotted capital I.',
      '',
      '\u03a3A\u03a3',
      'Greek capitals.',
      '',
      'R2D2',
      'Digits and letters.',
      '',
      '2001',
      'Digits only.',
      '',
      '(parenthetical outside a dialogue)',
      '',
      '~Lyric line one',
      '~Lyric line two',
      '',
      '> CENTERED <',
      '> not centered',
      '><',
      '',
      '===',
      '==',
      '= synopsis A',
      '=synopsis B',
      '',
      '#######  seven hashes',
      '# Section with *emphasis* #',
      '## Sous-section',
      '#',
      '',
      'FADE OUT.',
      '',
      'CUT TO BLACK',
      '',
      'THE END',
      '',
      'G\u00c9N\u00c9RIQUE FIN',
      '',
      'SMASH CUT TO:',
      '',
      'cut to:',
      '',
      'INT. A - DAY #2#',
      '',
      'INT. B - DAY #2#',
      '',
      'Notes: a [[note]] inside, a /* boneyard */ too, [[multi',
      'line note]] and more.',
      '',
      'Tab\tseparated and trailing spaces   ',
      '   indented action',
      '\u00a0NBSP-led action',
      'Line with\u2028separator and a lone\rCR.',
      '# Section\rwith CR',
      '',
      'JULIE',
      '',
      'Previous cue had no dialogue.',
      '',
      'JULIE',
      'A cue followed by a blank-looking line:',
      '   ',
      'After.',
      '',
      '/* closed boneyard',
      'JULIE',
      'hidden */',
      'Visible after boneyard.',
      '',
      '[[ never closed note',
      'and it runs to the end',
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
  inline: (source) => {
    const { masked } = maskAnnotations(source);
    const entries: unknown[] = [];
    for (const line of lexDocument(masked)) {
      // Both the lexer's `text` (what the parser feeds to parseInline) and, when it differs,
      // the raw line, so indentation and forcing characters are exercised too.
      for (const [origin, input] of [
        ['text', line.text],
        ['raw', line.raw],
      ] as const) {
        if (input.length === 0 || (origin === 'raw' && input === line.text)) continue;
        entries.push({
          line: line.line,
          origin,
          offset: line.from,
          input,
          spans: parseInline(input, line.from),
          markers: inlineMarkerRanges(input, line.from),
          stripped: stripEmphasis(input),
        });
      }
    }
    return entries;
  },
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
