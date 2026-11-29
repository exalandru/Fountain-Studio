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
  gapToTargetIndex,
  planSceneMove,
  planSynopsisEdit,
  sceneBlocks,
} from '../../src/shared/corkboard/index.js';
import { collapseToHunks, diffLines, diffScenes } from '../../src/shared/diff/index.js';
import {
  inlineMarkerRanges,
  lexDocument,
  maskAnnotations,
  parse,
  parseInline,
  stripEmphasis,
} from '../../src/shared/fountain/index.js';
import type { Element, Screenplay } from '../../src/shared/fountain/index.js';
import {
  estimateElementLines,
  paginatePreview,
  paginateScreenplay,
} from '../../src/shared/pagination/index.js';
import type { PaginationOptions } from '../../src/shared/pagination/index.js';
import { buildSceneDigest, findRepeatedPhrases } from '../../src/shared/repetition/index.js';
import {
  REVISION_COLOURS,
  REVISION_PAPER,
  alignLines,
  isRevisionColour,
  nextRevisionColour,
  pageLabel,
  planSceneNumbering,
  revisedElements,
  revisedLines,
  sceneNumbering,
} from '../../src/shared/revision/index.js';
import {
  calculateStatistics,
  statisticsToCsv,
  statisticsToJson,
} from '../../src/shared/stats/index.js';
import type { DocumentEdit } from '../../src/shared/text/index.js';
import {
  aiConstantsGolden,
  aiContractGolden,
  aiModule,
  aiResponseGolden,
  aiResponses,
} from './ai.js';
import { electronFixtures, electronGolden, namingGolden } from './electron.js';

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

/**
 * Pagination corner cases: wrapping (long words, no-space runs, astral characters, non-ASCII
 * spaces), a speech that crosses pages (MORE / CONT'D), keep-with-next rules at several page
 * offsets, forced page breaks, dual dialogue, lyrics, centered text, transitions, notes, sections
 * and synopses.
 */
function generatePaginationEdge(): string {
  const out: string[] = ['Title: Pagination edge', 'Author: Oracle', ''];
  const spoken = (n: number) =>
    Array.from({ length: n }, (_, i) => `spoken line ${i} of a very long speech`).join('\n');
  const filler = (n: number, tag: string) =>
    Array.from({ length: n }, (_, i) => `Filler ${tag} ${i}.`).join('\n\n');

  out.push('# ACT ONE', '', '= The act synopsis.', '');
  for (let offset = 0; offset < 9; offset++) {
    out.push(
      filler(20 + offset, `o${offset}`),
      '',
      `INT. HEADING AT OFFSET ${offset} - DAY`,
      '',
      'One.',
      'Two.',
      '',
      'ALICE',
      '(quietly)',
      'Hello there.',
      '',
      'BOB (V.O.)',
      'A cue near the bottom.',
      '',
    );
  }
  out.push(
    'EXT. THE LONG SPEECH - NIGHT',
    '',
    'ALICE',
    spoken(70),
    '',
    'BOB ^',
    'Dual dialogue is not split specially.',
    '',
    'A CHARACTER WITH A VERY LONG NAME INDEED (O.S.)',
    'Short.',
    '',
  );
  out.push(
    '= A synopsis between blocks.',
    '',
    '## Sequence two',
    '',
    '[[A note between blocks.]]',
    '',
    'An action with a /* boneyard */ and a [[note]] inside, and *italic*, **bold**, _underline_.',
    '',
    `${'word '.repeat(40)}end.`,
    '',
    'x'.repeat(200),
    '',
    `${'\u{1F600}'.repeat(30)} ${'\u{1F600}'.repeat(30)} ${'\u{1D11E}'.repeat(30)} tail`,
    '',
    `${'a\u00a0'.repeat(40)}b\u3000${'c '.repeat(30)}`,
    '',
    `${'caf\u0065\u0301 '.repeat(25)}`,
    '',
    `   leading  spaces   and\ttabs ${'mots '.repeat(30)}`,
    '',
    'Line one of a forced block',
    'line two of the same block',
    'line three.',
    '',
    '===',
    '',
    '~Lyric one sung at a length that will need wrapping at thirty-five columns',
    '~Lyric two',
    '',
    '> CENTERED TEXT THAT IS RATHER LONG FOR A CENTERED LINE OF THE FOUR-HUNDRED KIND <',
    '',
    'CUT TO:',
    '',
    'SMASH CUT TO THE NEXT THING THAT IS LONG:',
    '',
    'INT. LAST - DAY',
    '',
    'ALICE',
    '(a very long parenthetical that has to wrap over several lines of the page)',
    'Done.',
    '',
    '===',
    '===',
    '',
    'After two breaks.',
    '',
  );
  return out.join('\n');
}

/**
 * Repetition corner cases: the vitest screenplay (a tic in one mouth, the same words in two, an
 * action formula), a passage longer than the window, a block reused in most scenes, apostrophe
 * and case variants, NFC / NFD spellings, Greek final sigma, and several phrases that tie on
 * every sort key (the locale comparison decides).
 */
function generateRepetitionEdge(): string {
  const scene = (heading: string, ...blocks: string[]) => [
    heading,
    '',
    ...blocks.flatMap((b) => [b, '']),
  ];
  const out: string[] = [
    ...scene(
      'INT. LABO - NUIT',
      'Alice pousse la porte et reste sur le seuil.',
      'ALICE\nJe te le dis franchement, \u00e7a ne tiendra pas.',
      'BOB\nLes serveurs tiennent depuis six mois.',
      'CUT TO:',
    ),
    ...scene(
      'EXT. RUE - JOUR',
      'Bob pousse la porte et reste sur le seuil.',
      'ALICE\nJe te le dis franchement, il faut tout couper.',
      'CUT TO:',
    ),
    ...scene(
      'INT. LABO - NUIT',
      'Chlo\u00e9 regarde les serveurs sans rien dire.',
      'ALICE\nJe te le dis franchement, tu exag\u00e8res.',
      'CHLOE\nLes serveurs tiennent depuis six mois.',
    ),
  ];
  const passage =
    'Il pousse la porte, regarde le couloir vide et referme derri\u00e8re lui sans bruit.';
  for (let i = 1; i <= 3; i++) out.push(...scene(`INT. COULOIR ${i} - NUIT`, passage));
  for (let i = 0; i < 12; i++) {
    out.push(...scene(`INT. LIEU ${i} - JOUR`, 'MARC\nRien ne se passe comme pr\u00e9vu ici.'));
  }
  out.push(
    ...scene(
      'INT. VARIANTES - JOUR',
      'JULIE\nL\u2019homme qui marche toujours seul revient demain.',
      "MARC\nL'homme qui marche toujours seul revient demain.",
      'JULIE\nJE NE SAIS PAS QUOI DIRE MAINTENANT.',
      'MARC\nje ne sais pas quoi dire maintenant.',
      'JULIE\nCaf\u00e9 br\u00fblant sur la table basse.',
      'MARC\nCafe\u0301 bru\u0302lant sur la table basse.',
      'JULIE\n\u039f\u0394\u039f\u03a3 \u039c\u039f\u03a5 \u03a0\u0391\u039b\u0399 \u039a\u0391\u0399 \u03a0\u0391\u039b\u0399 \u03a3\u0397\u039c\u0395\u03a1\u0391.',
      'MARC\n\u039f\u0394\u039f\u03a3 \u039c\u039f\u03a5 \u03a0\u0391\u039b\u0399 \u039a\u0391\u0399 \u03a0\u0391\u039b\u0399 \u03a3\u0397\u039c\u0395\u03a1\u0391.',
    ),
  );
  const tied = [
    'alpha beta gamma delta',
    'zebre yack xylophone wombat',
    '\u00e9l\u00e8ve \u00e9cole \u00e9t\u00e9 \u00e9toile',
    'eleve ecole ete etoile',
    'Apple apple Banana banana',
    'z\u00e8bre z\u00e9bu zoo zone',
  ];
  for (const heading of ['INT. EGAL UN - JOUR', 'INT. EGAL DEUX - JOUR']) {
    out.push(
      ...scene(heading, ...tied.map((words, i) => `${i % 2 === 0 ? 'ALICE' : 'BOB'}\n${words}.`)),
    );
  }
  return out.join('\n');
}

/** Scene numbers a parser has to read as numbers, and some it must not. */
const NUMBERING_EDGE = [
  'INT. ONE - DAY #1#',
  'Action.',
  'EXT. TWO - DAY #1.0#',
  'Action.',
  'INT. THREE - NIGHT #0x10#',
  'Action.',
  'INT. FOUR - DAY #1e3#',
  'Action.',
  'EXT. FIVE - DAY #A5#',
  'Action.',
  'INT. SIX - DAY #007#',
  'Action.',
  'INT. SEVEN - DAY',
  'Action.',
  'INT. EIGHT - DAY #9007199254740993#',
  'Action.',
  'INT. NINE - DAY',
  'Action.',
  'INT. TEN - DAY #-5#',
  'Action.',
  'INT. ELEVEN - DAY  #  7 #  ',
  'Action.',
  'INT. TWELVE - DAY #1_000#',
  'Action.',
  'INT. THIRTEEN - DAY #Infinity#',
  'Action.',
  'INT. FOURTEEN - DAY',
  'Action.',
  'INT. FIFTEEN - DAY',
  'Action.',
  'INT. SIXTEEN - DAY #2# #3#',
  'Action.',
  'INT. SEVENTEEN - DAY',
  'Action.',
]
  .join('\n\n')
  .concat('\n');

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
  'pagination-edge.fountain': Buffer.from(generatePaginationEdge(), 'utf8'),
  'numbering-edge.fountain': Buffer.from(NUMBERING_EDGE, 'utf8'),
  'repetition-edge.fountain': Buffer.from(generateRepetitionEdge(), 'utf8'),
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

// ── Derived models (Step 2a) ─────────────────────────────────────────────────

/** Past this size a fixture gets a reduced operation set, to keep the goldens small. */
const BIG_SOURCE = 100_000;

interface Variant {
  name: string;
  before: string;
  after: string;
}

/**
 * Deterministic scripted edits of a fixture: every variant is a pure function of the source, so
 * the pairs are identical on every run. Used by the diff and revision modules.
 */
function variantsOf(source: string): Variant[] {
  const big = source.length > BIG_SOURCE;
  const lines = source.split('\n');
  const scenes = parse(source).scenes;
  const variants: Variant[] = big ? [] : [{ name: 'same', before: source, after: source }];
  const add = (name: string, after: string) => {
    if (after !== source) variants.push({ name, before: source, after });
  };
  const join = (parts: readonly string[]) => parts.join('\n');
  const blockOf = (index: number): [number, number] => [
    scenes[index]?.line ?? 0,
    scenes[index + 1]?.line ?? lines.length,
  ];

  // A line in the middle that holds text.
  let middle = Math.floor(lines.length / 2);
  while (middle < lines.length && (lines[middle] ?? '').trim().length === 0) middle++;
  if (middle < lines.length) {
    add('line-changed', join(lines.map((l, i) => (i === middle ? `${l} (edited)` : l))));
  }

  if (scenes.length >= 2) {
    const k = Math.floor(scenes.length / 2);
    const [from, to] = blockOf(k);
    add('scene-deleted', join([...lines.slice(0, from), ...lines.slice(to)]));
    const [first, second] = blockOf(0);
    if (!big)
      add(
        'scene-moved',
        join([...lines.slice(0, first), ...lines.slice(second), '', ...lines.slice(first, second)]),
      );
  }
  if (!big) {
    if (scenes.length >= 1) {
      const at = scenes[Math.min(1, scenes.length - 1)]?.line ?? 0;
      add(
        'scene-inserted',
        join([
          ...lines.slice(0, at),
          'INT. INSERTED SCENE - DAY',
          '',
          'A line added by the oracle.',
          '',
          ...lines.slice(at),
        ]),
      );
      const [from, to] = blockOf(0);
      let last = to - 1;
      while (last > from && (lines[last] ?? '').trim().length === 0) last--;
      add(
        'body-modified',
        join(lines.map((l, i) => (i === last && last > from ? `${l} revised` : l))),
      );
      add('retitled', join(lines.map((l, i) => (i === from ? `${l} BIS` : l))));
    }
    const target = source.normalize('NFC') === source ? 'NFD' : 'NFC';
    add('normalization', source.normalize(target));
    add('crlf', source.replace(/\r?\n/g, '\r\n'));
    variants.push({ name: 'to-empty', before: source, after: '' });
    variants.push({ name: 'from-empty', before: '', after: source });
  }
  add('julie-clara', source.replace(/JULIE/g, 'CLARA').replace(/INT\./g, 'EXT.'));
  return variants;
}

/** The three scale cases of test/unit/diff.test.ts, as texts. */
function syntheticDiffCases(): Variant[] {
  const block = (label: string, size: number) =>
    Array.from({ length: size }, (_, i) => `${label} line ${i}`);
  const head = Array.from({ length: 2_000 }, (_, i) => `head ${i}`);
  const tail = Array.from({ length: 2_000 }, (_, i) => `tail ${i}`);
  return [
    {
      name: 'synthetic-trim',
      before: [...head, 'MIDDLE BEFORE', ...tail].join('\n'),
      after: [...head, 'MIDDLE AFTER', ...tail].join('\n'),
    },
    {
      name: 'synthetic-anchor',
      before: [
        ...block('alpha', 1_200),
        'INT. UNIQUE ANCHOR - NIGHT',
        ...block('beta', 1_200),
      ].join('\n'),
      after: [
        ...block('gamma', 1_200),
        'INT. UNIQUE ANCHOR - NIGHT',
        ...block('delta', 1_200),
      ].join('\n'),
    },
    {
      name: 'synthetic-coarse',
      before: Array.from({ length: 2_400 }, (_, i) => `before ${i % 1_200}`).join('\n'),
      after: Array.from({ length: 2_400 }, (_, i) => `after ${i % 1_200}`).join('\n'),
    },
  ];
}

function applyEdits(source: string, edits: readonly DocumentEdit[]): string {
  let result = '';
  let cursor = 0;
  for (const edit of [...edits].sort((left, right) => left.from - right.from)) {
    result += source.slice(cursor, edit.from) + edit.insert;
    cursor = edit.to;
  }
  return result + source.slice(cursor);
}

const sorted = (values: Iterable<number>): number[] => [...values].sort((a, b) => a - b);

function paginationVariants(
  source: string,
  screenplay: Screenplay,
): { name: string; options: PaginationOptions }[] {
  const big = source.length > BIG_SOURCE;
  const startsOf = (format: 'letter' | 'a4'): number[] =>
    paginateScreenplay(screenplay, { format }).pages.flatMap((page) => {
      const first = page.items.find((item) => item.elementIndex !== null);
      const element =
        first?.elementIndex === null ? undefined : screenplay.elements[first?.elementIndex ?? -1];
      return element ? [element.line + 1] : [];
    });
  const letterStarts = startsOf('letter');
  const everyOther = letterStarts.filter((_, index) => index % 2 === 0);
  const variants: { name: string; options: PaginationOptions }[] = [
    ...(big ? [] : [{ name: 'default', options: {} }]),
    { name: 'a4', options: { format: 'a4' } },
    { name: 'letter', options: { format: 'letter' } },
    {
      name: 'letter-all',
      options: {
        format: 'letter',
        includeSections: true,
        includeSynopses: true,
        includeNotes: true,
      },
    },
    {
      name: 'letter-sparse-locks',
      options: { format: 'letter', lockedPageStarts: [...everyOther, 99_999] },
    },
  ];
  if (!big) {
    variants.push(
      {
        name: 'a4-all',
        options: { format: 'a4', includeSections: true, includeSynopses: true, includeNotes: true },
      },
      { name: 'letter-exact-locks', options: { format: 'letter', lockedPageStarts: letterStarts } },
      { name: 'a4-letter-locks', options: { format: 'a4', lockedPageStarts: letterStarts } },
      {
        name: 'letter-duplicate-locks',
        options: {
          format: 'letter',
          lockedPageStarts: [1, ...letterStarts.slice(1, 3), ...letterStarts.slice(1, 3)],
        },
      },
    );
  }
  return variants;
}

function numberingVariants(source: string): { name: string; source: string }[] {
  // Every third heading loses its declared number, so the lettering has something to name.
  const scenes = parse(source).scenes;
  const edits: DocumentEdit[] = [];
  scenes.forEach((scene, index) => {
    const heading = scene.elements[0];
    if (!heading || index % 3 !== 1) return;
    const text = source.slice(heading.range.from, heading.range.to);
    const stripped = text.replace(/\s+#[^#\r\n]+#\s*$/, '');
    if (stripped !== text) {
      edits.push({ from: heading.range.from, to: heading.range.to, insert: stripped });
    }
  });
  return [
    { name: 'as-is', source },
    { name: 'thinned', source: applyEdits(source, edits) },
  ];
}

function moveOperations(count: number, big: boolean): [number, number][] {
  const ops: [number, number][] = [];
  if (count <= 4) {
    for (let from = -1; from <= count; from++) {
      for (let to = -1; to <= count; to++) ops.push([from, to]);
    }
    return ops;
  }
  const mid = Math.floor(count / 2);
  const wanted: [number, number][] = [
    [0, count - 1],
    [count - 1, 0],
    [0, 1],
    [1, 0],
    [mid, 0],
    [0, mid],
    [count - 2, count - 1],
    [count - 1, count - 2],
    [mid, count - 1],
    [-1, 0],
    [2, 2],
    [0, count],
  ];
  const seen = new Set<string>();
  for (const op of wanted) {
    if (seen.has(op.join())) continue;
    seen.add(op.join());
    ops.push(op);
  }
  return big ? ops.slice(0, 5).concat(ops.slice(-3)) : ops;
}

const derivedModules: Record<string, (source: string) => unknown> = {
  pagination: (source) => {
    const screenplay = parse(source);
    return {
      estimates: screenplay.elements.map(estimateElementLines),
      preview: [{}, { includeSections: true, includeSynopses: true }].map((options) => ({
        options,
        pages: paginatePreview(screenplay.elements, options),
      })),
      variants: paginationVariants(source, screenplay).map(({ name, options }) => ({
        name,
        options,
        result: paginateScreenplay(screenplay, options),
      })),
    };
  },

  stats: (source) => {
    const screenplay = parse(source);
    const cases = [
      { format: 'a4', minutesPerPage: 1 },
      { format: 'letter', minutesPerPage: 1.5 },
      { format: 'letter', minutesPerPage: 0.75 },
      { format: 'a4', minutesPerPage: 2 },
    ] as const;
    return cases.map(({ format, minutesPerPage }) => {
      const { statistics } = calculateStatistics(screenplay, format, minutesPerPage);
      return {
        format,
        minutesPerPage,
        statistics,
        csv: statisticsToCsv(statistics),
        json: statisticsToJson(statistics),
      };
    });
  },

  diff: (source) => {
    const cases = [...variantsOf(source)];
    if (source === readFileSync(join(fixturesDir, 'generated-120pages.fountain'), 'utf8')) {
      cases.push(...syntheticDiffCases());
    }
    return cases.map(({ name, before, after }) => {
      const diff = diffLines(before, after);
      const synthetic = name.startsWith('synthetic-');
      return {
        name,
        // The inputs, so the Swift test does not re-implement the scripted edits: `before` is
        // the fixture itself unless stated.
        beforeText: before === source ? null : before,
        afterText: after,
        diff,
        hunks: collapseToHunks(diff.lines),
        tightHunks: collapseToHunks(diff.lines, 0),
        scenes: synthetic ? null : diffScenes(parse(before), parse(after)),
      };
    });
  },

  repetition: (source) => {
    const views = parse(source).scenes.map((scene) => ({
      number: scene.number,
      heading: scene.heading,
      location: scene.location,
      elements: scene.elements,
    }));
    return {
      report: findRepeatedPhrases(views),
      custom: findRepeatedPhrases(views, { minLength: 3, maxLength: 6, minOccurrences: 3 }),
      short: findRepeatedPhrases(views, { minLength: 0, maxLength: 3 }),
      digest: buildSceneDigest(views),
    };
  },

  revision: (source) => {
    const pairs = variantsOf(source)
      .filter((variant) => !variant.name.startsWith('synthetic-'))
      .map(({ name, before, after }) => {
        const marked = revisedLines(before, after);
        const elements: Element[] = parse(after).elements;
        return {
          name,
          revisedLines: sorted(marked),
          align: [...alignLines(before, after).entries()].sort((a, b) => a[0] - b[0]),
          revisedElements: sorted(revisedElements(elements, marked)),
        };
      });
    const numbering = numberingVariants(source).flatMap((variant) =>
      (['lock', 'letters'] as const).map((mode) => {
        const scenes = parse(variant.source).scenes;
        return {
          name: variant.name,
          mode,
          sourceText: variant.source === source ? null : variant.source,
          numbers: sceneNumbering(scenes, mode),
          edits: planSceneNumbering(variant.source, scenes, mode),
        };
      }),
    );
    return {
      colours: REVISION_COLOURS.map((colour) => ({
        colour,
        paper: REVISION_PAPER[colour],
        next: nextRevisionColour(colour),
        is: isRevisionColour(colour),
      })),
      notColours: ['turquoise', '', 'WHITE', ' blue'].map((value) => [
        value,
        isRevisionColour(value),
      ]),
      pageLabels: [1, 12, 99].flatMap((base) =>
        Array.from({ length: 62 }, (_, index) => [base, index - 1, pageLabel(base, index - 1)]),
      ),
      pairs,
      numbering,
    };
  },

  corkboard: (source) => {
    const big = source.length > BIG_SOURCE;
    const screenplay = parse(source);
    const scenes = screenplay.scenes;
    const moves = moveOperations(scenes.length, big).map(([from, to]) => {
      const plan = planSceneMove(source, scenes, from, to);
      return { from, to, plan, result: plan ? applyEdits(source, plan.changes) : null };
    });
    const mid = Math.floor(scenes.length / 2);
    const targets = big ? [mid] : [...new Set([0, mid, scenes.length - 1])];
    const synopses = targets.flatMap((index) => {
      const scene = scenes[index];
      if (!scene) return [];
      const heading = scene.elements[0];
      const synopsis = scene.elements.find((element) => element.kind === 'synopsis');
      const target = {
        headingTo: heading?.range.to ?? 0,
        synopsis: synopsis ? { ...synopsis.range } : null,
      };
      const texts = [
        'New synopsis text.',
        '',
        '   ',
        ' multi\n\nline  text ',
        scene.synopsis ?? 'x',
      ];
      return (big ? texts.slice(0, 3) : texts).map((text) => {
        const edit = planSynopsisEdit(source, target, text);
        return {
          scene: index,
          text,
          target,
          edit,
          result: edit ? applyEdits(source, [edit]) : null,
        };
      });
    });
    return {
      blocks: sceneBlocks(source, scenes),
      moves,
      gaps: Array.from({ length: 5 }, (_, from) =>
        Array.from({ length: 6 }, (_, gap) => [from, gap, gapToTargetIndex(from, gap)]),
      ).flat(),
      synopses,
    };
  },
};

/** Modules written without indentation: their goldens are large and nobody reads them. */
const compactModules = new Set([...Object.keys(derivedModules), 'ai']);

/** Modules computed from a `.fountain` fixture: the Step 1/2a domain and the Step 2b prompts. */
const fixtureModules: Record<string, (source: string) => unknown> = {
  ...modules,
  ...derivedModules,
  ai: aiModule,
};

/**
 * Step 2b: Electron companion fixtures (old formats) and AI response texts, with the goldens of
 * the frozen TypeScript sanitizers and parsers. Fixtures live in their own sub-folders; the
 * script removes and rewrites only those.
 */
function writeCompanionOracle(): void {
  const electronDir = join(fixturesDir, 'electron');
  const aiDir = join(fixturesDir, 'ai');
  rmSync(electronDir, { recursive: true, force: true });
  rmSync(aiDir, { recursive: true, force: true });
  mkdirSync(aiDir, { recursive: true });

  const write = (name: string, value: unknown, indent = 1): void => {
    writeFileSync(join(goldenDir, name), JSON.stringify(canonical(value), null, indent) + '\n');
  };

  for (const fixture of electronFixtures()) {
    const dir = join(electronDir, fixture.kind);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, `${fixture.name}.json`), fixture.text, 'utf8');
    // The golden is computed from the bytes the Swift tests will read.
    const text = readFileSync(join(dir, `${fixture.name}.json`), 'utf8');
    write(
      `electron-${fixture.kind}-${fixture.name}.sanitized.json`,
      electronGolden({ ...fixture, text }),
    );
  }
  write('electron-snapshot-names.names.json', namingGolden());

  for (const response of aiResponses()) {
    writeFileSync(join(aiDir, `${response.name}.txt`), response.text, 'utf8');
    const text = readFileSync(join(aiDir, `${response.name}.txt`), 'utf8');
    write(`ai-response-${response.name}.parsers.json`, aiResponseGolden(text));
  }
  write('ai-constants.static.json', aiConstantsGolden());
  write('ai-contract.cases.json', aiContractGolden());
}

function main(): void {
  mkdirSync(fixturesDir, { recursive: true });
  mkdirSync(goldenDir, { recursive: true });
  // Only generated files go: the README beside them is hand-written.
  // (`completion-*` belong to scripts/oracle/completion.ts, which needs the tsconfig aliases.)
  for (const stale of readdirSync(goldenDir).filter(
    (name) => name.endsWith('.json') && !name.startsWith('completion-'),
  )) {
    rmSync(join(goldenDir, stale));
  }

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
    for (const [module, run] of Object.entries(fixtureModules)) {
      const indent = compactModules.has(module) ? undefined : 1;
      const out = JSON.stringify(canonical(run(source)), null, indent) + '\n';
      writeFileSync(join(goldenDir, `${fixture.replace(/\.fountain$/, '')}.${module}.json`), out);
    }
  }
  writeCompanionOracle();
  console.log(
    `oracle: ${fixtures.length} fixtures x ${Object.keys(fixtureModules).length} modules, ` +
      `${electronFixtures().length} electron fixtures, ${aiResponses().length} ai responses`,
  );
}

main();
