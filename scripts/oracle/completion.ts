/**
 * Parity oracle for the editor autocomplete (native port, Step 3c).
 *
 * Runs the REAL completion source of `src/renderer/editor/autocomplete.ts` (the function the
 * CodeMirror `autocompletion` extension is configured with) on every caret position of a set of
 * documents, and records what it answers: where the replaced text starts, the options with their
 * type and boost, and the `validFor` pattern. Also records `buildCompletionIndex` of the parse.
 *
 * The ranking CodeMirror applies afterwards (fuzzy match on the typed text + boost, label order)
 * is internal to CodeMirror and is covered by the Swift tests that cite its source.
 *
 * Needs the tsconfig path aliases, so it is run with the flag, from the repository root:
 *
 *   npx tsx --tsconfig tsconfig.base.json scripts/oracle/completion.ts
 *
 * Writes native/Tests/Golden/completion-<name>.cases.json (only those; `dump.ts` leaves them).
 */
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { EditorState } from '@codemirror/state';
import { CompletionContext } from '@codemirror/autocomplete';
import type { CompletionResult } from '@codemirror/autocomplete';
import type { CompletionIndex } from '@shared/analysis/index.js';
import { buildCompletionIndex } from '@shared/analysis/index.js';
import { parse } from '@shared/fountain/index.js';
import { fountainCompletion } from '../../src/renderer/editor/autocomplete.js';
import { fountainLexField } from '../../src/renderer/editor/fountain-highlight.js';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const fixturesDir = join(root, 'native/Tests/Fixtures');
const goldenDir = join(root, 'native/Tests/Golden');

type Source = (context: CompletionContext) => CompletionResult | null;

function sourceOf(index: CompletionIndex): Source {
  const walk = (extension: unknown): Source | null => {
    if (Array.isArray(extension)) {
      for (const inner of extension) {
        const found = walk(inner);
        if (found) return found;
      }
      return null;
    }
    const value = (extension as { value?: { override?: Source[] } } | null)?.value;
    return value?.override?.[0] ?? null;
  };
  const found = walk(fountainCompletion(index));
  if (!found) throw new Error('the completion source was not found in the extension');
  return found;
}

interface Case {
  name: string;
  fixture?: string;
  text?: string;
  /** Absent: the index of the parse of the text. */
  index?: CompletionIndex;
  /** Probe every caret position of the first `lines` lines (and every `step`-th line after). */
  lines?: number;
  step?: number;
}

const synthetic: Case[] = [
  {
    name: 'title-keys',
    text: [
      'Ti',
      'Title: A',
      '    continued',
      'Cr',
      'Credit: B',
      'Draft d',
      '',
      'Au',
      'Author: C',
      '',
      '',
      'Consé',
      'INT. ROOM - DAY',
      '',
      'Ti',
      '',
    ].join('\n'),
  },
  {
    name: 'title-late',
    text: ['', '', 'Ti', 'Title: Z', '', 'So', 'x: y'].join('\n'),
  },
  {
    name: 'headings',
    text: [
      'INT. CINÉMA - HALL - JOUR',
      '',
      'EXT. RUE - NU',
      '',
      'int. cave - ',
      '',
      'int./ext. car - d',
      '',
      'I/E. truck',
      '',
      'EST. tower - ',
      '',
      '.NIGHT CLUB - SO',
      '',
      '. ',
      '',
      'INT',
      '',
      'INTERNAL AFFAIRS',
      '',
      'EXTRA SCENE',
      '',
      'INT. A - B - C',
      '',
      'INT. WAIT -- ',
      '  INT. INDENTED - MA',
      '',
      'EXT.CRAMPED - x',
    ].join('\n'),
  },
  {
    name: 'headings-no-locations',
    text: ['INT. ', '', 'EXT. WHERE - ', '', '.', ''].join('\n'),
    index: { characters: [], locations: [], times: [] },
  },
  {
    name: 'forced-and-blocks',
    text: [
      'Action line.',
      '@ju',
      'dialogue',
      '',
      '@',
      '',
      '  @MA',
      '',
      'CUT',
      'JU',
      '',
      'jul',
      '',
      'FADE',
      '',
      'L\'AUBE ( ',
      '',
      '(V.O.) 12',
      '',
      '  ÉL',
      '',
      '> CENTRED',
      '',
      '',
      '',
      'x',
      '',
      '',
      '',
    ].join('\n'),
  },
  {
    name: 'no-index',
    text: ['', 'A', '', 'I', '', '@', '', ''].join('\n'),
    index: { characters: [], locations: [], times: [] },
  },
  {
    name: 'index-order',
    text: ['Ti', '', 'ALPHA', '', 'INT. X - ', '', '@', '', 'EXT. '].join('\n'),
    index: {
      characters: ['ZED', 'ALPHA', 'MARC', 'JULIE'],
      locations: ['CINÉMA', 'RUE', 'CAVE'],
      times: ['NUIT', 'JOUR', 'MIDI', 'SOIR'],
    },
  },
];

const fixtureCases: Case[] = [
  'complet',
  'title-late',
  'title-edge',
  'title-only',
  'quirks-body',
  'inline-edge',
  'dual-dialogue',
  'boneyard-nested',
  'crlf',
  'empty',
  'no-trailing-newline',
  'numbering-edge',
].map((fixture) => ({ name: fixture, fixture }));

fixtureCases.push({ name: 'generated-120pages', fixture: 'generated-120pages', lines: 40, step: 53 });

function run(testCase: Case): unknown {
  const text =
    testCase.text ?? readFileSync(join(fixturesDir, `${testCase.fixture}.fountain`), 'utf8');
  const index = testCase.index ?? buildCompletionIndex(parse(text));
  const source = sourceOf(index);
  const state = EditorState.create({ doc: text, extensions: [fountainLexField] });

  const lists: Array<Array<[string, string, number]>> = [];
  const listIds = new Map<string, number>();
  const probes: Array<[number, number, null | [number, number, string]]> = [];
  const doc = state.doc;
  for (let number = 1; number <= doc.lines; number++) {
    const line = doc.line(number);
    const dense = testCase.lines === undefined || number <= testCase.lines;
    if (!dense && (testCase.step === undefined || number % testCase.step !== 0)) continue;
    for (let column = 0; column <= line.length; column++) {
      const result = source(new CompletionContext(state, line.from + column, false));
      if (!result) {
        probes.push([number - 1, column, null]);
        continue;
      }
      const options = result.options.map(
        (option) => [option.label, option.type ?? '', option.boost ?? 0] as [string, string, number],
      );
      const key = JSON.stringify(options);
      let id = listIds.get(key);
      if (id === undefined) {
        id = lists.length;
        listIds.set(key, id);
        lists.push(options);
      }
      const validFor = result.validFor;
      const pattern = validFor instanceof RegExp ? `${validFor.source}/${validFor.flags}` : '';
      // `from` as a column of the line: line breaks differ between the CodeMirror document and the file.
      probes.push([number - 1, column, [result.from - line.from, id, pattern]]);
    }
  }
  return { name: testCase.name, text, index, lists, probes };
}

function main(): void {
  mkdirSync(goldenDir, { recursive: true });
  let total = 0;
  for (const testCase of [...fixtureCases, ...synthetic]) {
    const out = run(testCase) as { probes: unknown[] };
    total += out.probes.length;
    writeFileSync(
      join(goldenDir, `completion-${testCase.name}.cases.json`),
      JSON.stringify(out) + '\n',
    );
  }
  console.log(`completion oracle: ${fixtureCases.length + synthetic.length} documents, ${total} probes`);
}

main();
