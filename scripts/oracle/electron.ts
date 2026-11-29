/**
 * Electron companion fixtures and goldens for the native import (Step 2b, plan D12).
 *
 * Each fixture is the text of an OLD-format file (`*.appdata.json`, `*.bible.json`, the snapshots
 * `index.json`), valid or damaged. The oracle runs the frozen TypeScript sanitizers on it and
 * dumps the sanitized old model; the Swift side must reproduce it field by field before mapping
 * it to the new companion folder.
 */
import { parseAppData } from '../../src/shared/appdata/index.js';
import { parseBible } from '../../src/shared/bible/index.js';
import {
  createdAtFromSnapshotStamp,
  interpretSnapshotIndex,
  parseSnapshotFileName,
  sanitizeSnapshotName,
  snapshotFileName,
  snapshotSlug,
  snapshotStamp,
} from '../../src/shared/snapshots/index.js';

export type ElectronKind = 'appdata' | 'bible' | 'snapshots';

export interface ElectronFixture {
  kind: ElectronKind;
  name: string;
  text: string;
}

const json = (value: unknown): string => `${JSON.stringify(value, null, 2)}\n`;

/** An object written in the given key order (JSON.stringify would reorder integer-like keys). */
const orderedObject = (entries: [string, unknown][]): string =>
  `{${entries.map(([key, value]) => `${JSON.stringify(key)}:${JSON.stringify(value)}`).join(',')}}`;

const finding = (overrides: Record<string, unknown> = {}): Record<string, unknown> => ({
  id: 'f1',
  type: 'continuity',
  severity: 'minor',
  description: 'Le verre change de main.',
  suggestion: 'Conserver la même main.',
  status: 'open',
  references: [{ sceneNumber: '2', heading: 'INT. BAR - NUIT', quote: 'Elle tient le verre.' }],
  ...overrides,
});

function appdataFixtures(): ElectronFixture[] {
  const make = (name: string, text: string): ElectronFixture => ({ kind: 'appdata', name, text });
  const out: ElectronFixture[] = [];

  out.push(
    make(
      'valid-full',
      json({
        version: 1,
        sidebar: {
          visible: false,
          activeTab: 'characters',
          width: 300,
          filter: 'garage é😀',
          showSynopses: false,
        },
        preview: { visible: false, width: 400, syncScroll: true, activeTab: 'preview' },
        timeline: { visible: false, uniformWidth: true, colorMode: 'timeOfDay', zoom: 1.7 },
        corkboard: { visible: true, colorMode: 'none', cardWidth: 320 },
        revision: { snapshotId: 'snap-3f2a', lockedAt: 1_700_000_000_000, colour: 'pink' },
        rewrite: { lastTone: 'custom', customStyle: 'Sec et elliptique' },
        inconsistencies: { analyzedAt: 42, items: [finding({ status: 'resolved' })] },
        voiceConsistency: {
          ALICE: {
            analyzedAt: 12,
            items: [finding({ id: 'v1', type: 'voice', severity: 'major', references: [] })],
          },
        },
        repetitions: {
          analyzedAt: 7,
          items: [finding({ id: 'r1', type: 'repetition', status: 'ignored' })],
        },
      }),
    ),
    make('defaults-only', '{"version":1}\n'),
    make(
      'out-of-range',
      json({
        version: 1,
        sidebar: { width: -100, filter: 'x'.repeat(300) },
        preview: { width: 10000 },
        timeline: { zoom: 99 },
        corkboard: { cardWidth: 4 },
      }),
    ),
    make(
      'rounding',
      json({
        version: 1,
        sidebar: { width: 220.5 },
        preview: { width: 239.5 },
        timeline: { zoom: 1.234 },
        corkboard: { cardWidth: 419.5 },
      }),
    ),
    make(
      'rounding-negative',
      json({
        version: 1,
        sidebar: { width: -0.5 },
        preview: { width: 760.4 },
        timeline: { zoom: 0.004 },
        corkboard: { cardWidth: 180.49 },
      }),
    ),
    make(
      'bad-types',
      json({
        version: 1,
        sidebar: { visible: 'yes', activeTab: 3, width: '300', filter: 7, showSynopses: 1 },
        preview: { visible: null, width: [], syncScroll: 'true', activeTab: {} },
        timeline: { visible: 0, uniformWidth: 'x', colorMode: 'rainbow', zoom: '2' },
        corkboard: { visible: 'yes', colorMode: 'rainbow', cardWidth: true },
        revision: { snapshotId: 12, lockedAt: '5', colour: 7 },
        rewrite: { lastTone: 'sarcastic', customStyle: 4 },
      }),
    ),
    make(
      'not-objects',
      json({
        version: 1,
        sidebar: [],
        preview: 'x',
        timeline: null,
        corkboard: 5,
        revision: [],
        rewrite: true,
        inconsistencies: 'no',
        voiceConsistency: 'no',
        repetitions: [],
      }),
    ),
    make(
      'retired-tabs',
      json({
        version: 1,
        sidebar: { activeTab: 'syntax' },
        preview: { activeTab: 'inconsistencies' },
      }),
    ),
    make(
      'retired-tabs-brainstorm',
      json({
        version: 1,
        sidebar: { activeTab: 'brainstorm' },
        preview: { activeTab: 'brainstorm' },
      }),
    ),
    make(
      'revision-escape',
      json({
        version: 1,
        revision: { snapshotId: '../escape', lockedAt: 12, colour: 'turquoise' },
      }),
    ),
    make(
      'revision-locked',
      json({ version: 1, revision: { snapshotId: 'snap-abc123', lockedAt: 99, colour: 'cherry' } }),
    ),
    make(
      'revision-locked-no-date',
      json({ version: 1, revision: { snapshotId: 'snap-abc123', colour: 'white' } }),
    ),
    make(
      'revision-id-length',
      json({
        version: 1,
        revision: { snapshotId: 'a'.repeat(80), lockedAt: 1.5, colour: 'goldenrod' },
        inconsistencies: { analyzedAt: -3.25 },
      }),
    ),
    make(
      'revision-id-too-long',
      json({ version: 1, revision: { snapshotId: 'a'.repeat(81), lockedAt: 1, colour: 'buff' } }),
    ),
    make(
      'infinite-numbers',
      '{"version":1,"revision":{"snapshotId":"snap-1","lockedAt":1e999,"colour":"green"},' +
        '"sidebar":{"width":1e999},"timeline":{"zoom":-1e999},' +
        '"inconsistencies":{"analyzedAt":1e999},"repetitions":{"analyzedAt":-1e999},' +
        '"voiceConsistency":{"ALICE":{"analyzedAt":1e999,"items":[]}}}\n',
    ),
    make(
      'unknown-fields',
      json({
        version: 1,
        theme: 'dark',
        sidebar: { visible: true, mood: 1 },
        preview: { extra: [1, 2] },
        timeline: { future: { nested: true } },
        corkboard: { lane: 'a' },
        revision: { snapshotId: 'snap-1', lockedAt: 5, colour: 'blue', note: 'x' },
        rewrite: { lastTone: 'formal', history: [] },
        inconsistencies: { items: [], analyzedAt: 3, cursor: 9 },
        voiceConsistency: { BOB: { items: [], analyzedAt: 1, tag: 'x' } },
        repetitions: { items: [], extra: null },
      }),
    ),
    make(
      'findings-edge',
      json({
        version: 1,
        inconsistencies: {
          items: [
            finding(),
            finding({ id: 'f2', status: 'resolved' }),
            finding({ id: 'f3', status: 'ignored' }),
            finding({ id: 'f4', status: 'weird' }),
            finding({ id: 'f5', type: 'bogus' }),
            finding({ id: 'f6', severity: 'huge' }),
            finding({ id: 7 }),
            finding({ id: 'f8', description: null }),
            'text',
            null,
            5,
            [],
            finding({ id: 'f9', suggestion: 42 }),
            finding({ id: 'x'.repeat(150) }),
            finding({ id: 'f10', description: 'd'.repeat(4500), suggestion: 's'.repeat(4500) }),
            finding({
              id: 'f11',
              references: Array.from({ length: 25 }, (_, i) => ({
                sceneNumber: String(i),
                heading: 'h',
                quote: 'q',
              })),
            }),
            finding({
              id: 'f12',
              references: [
                { sceneNumber: 1, heading: 'h', quote: 'q' },
                null,
                'x',
                { sceneNumber: '9'.repeat(60), heading: 'H'.repeat(400), quote: 'Q'.repeat(700) },
                { sceneNumber: '3', heading: 'EXT. RUE - JOUR', quote: 'Le 😀 sourit é' },
              ],
            }),
            finding({ id: 'f13', references: 'no' }),
            finding({ id: 'f14', type: 'voice' }),
            finding({ id: 'f15', type: 'repetition' }),
            finding({ id: 'f16', type: 'dialogue', severity: 'info' }),
            finding({ id: 'f17', type: 'plot', severity: 'major' }),
            finding({ id: 'f18', type: 'location' }),
            finding({ id: 'f19', type: 'chronology' }),
            finding({ id: 'f20', type: 'character' }),
          ],
        },
        repetitions: { items: 'not a list', analyzedAt: 'later' },
      }),
    ),
    make(
      'findings-many',
      json({
        version: 1,
        inconsistencies: {
          items: Array.from({ length: 520 }, (_, i) => finding({ id: `f${i}` })),
          analyzedAt: 1,
        },
      }),
    ),
    make(
      'voices-edge',
      orderedObject([
        ['version', 1],
        [
          'voiceConsistency',
          {
            ALICE: {
              analyzedAt: 12,
              items: [finding({ id: 'v1', type: 'voice', severity: 'major', references: [] })],
            },
            '': { items: [] },
            [`${'x'.repeat(400)}`]: { items: [] },
            [`${'y'.repeat(200)}a`]: { items: [finding({ id: 'first' })], analyzedAt: 1 },
            [`${'y'.repeat(200)}b`]: { items: [finding({ id: 'second' })], analyzedAt: 2 },
            BOB: 'not an object',
            CARL: null,
            DORA: [],
            ÉMILE: { items: [], analyzedAt: 'x' },
            'e\u0301mile': { items: [finding({ id: 'nfd' })] },
          },
        ],
      ]) + '\n',
    ),
    make(
      'voices-proto',
      '{"version":1,"voiceConsistency":{"__proto__":{"items":[],"analyzedAt":1},' +
        '"ALICE":{"items":[]},"constructor":{"items":[]},"toString":{"analyzedAt":4}}}\n',
    ),
    make(
      'voices-numeric-order',
      `{"version":1,"voiceConsistency":${orderedObject([
        ...Array.from({ length: 295 }, (_, i): [string, unknown] => [
          `c${String(i).padStart(3, '0')}`,
          { items: [], analyzedAt: i },
        ]),
        ['7', { items: [], analyzedAt: 7 }],
        ['3', { items: [], analyzedAt: 3 }],
        ['100000', { items: [], analyzedAt: 100000 }],
        ['007', { items: [], analyzedAt: 0.7 }],
        ['4294967295', { items: [], analyzedAt: 4294967295 }],
        ['4294967294', { items: [], analyzedAt: 4294967294 }],
        ...Array.from({ length: 10 }, (_, i): [string, unknown] => [
          `d${i}`,
          { items: [], analyzedAt: 1000 + i },
        ]),
      ])}}\n`,
    ),
    make(
      'voices-array',
      json({ version: 1, voiceConsistency: [{ items: [], analyzedAt: 1 }, 5, { items: [] }] }),
    ),
    make(
      'rewrite-edge',
      json({
        version: 1,
        rewrite: { lastTone: 'custom', customStyle: 'Ç'.repeat(600) },
      }),
    ),
    make('version-2', '{"version":2,"sidebar":{"width":300}}\n'),
    make('version-string', '{"version":"1"}\n'),
    make('version-float', '{"version":1.0,"sidebar":{"width":250}}\n'),
    make('version-missing', '{"sidebar":{"width":250}}\n'),
    make('truncated', '{"version":1,"sidebar":'),
    make('empty', ''),
    make('array-root', '[]\n'),
    make('null-root', 'null\n'),
    make('string-root', '"x"\n'),
    make('trailing-garbage', '{"version":1} x'),
    make('bom', '\uFEFF{"version":1}\n'),
  );
  return out;
}

const bibleEntry = (overrides: Record<string, unknown> = {}): Record<string, unknown> => ({
  id: 'bib-1',
  kind: 'character',
  name: 'Alice',
  aliases: [],
  image: null,
  fields: {},
  draftedAt: null,
  updatedAt: 1_770_000_000_000,
  ...overrides,
});

function bibleFixtures(): ElectronFixture[] {
  const make = (name: string, text: string): ElectronFixture => ({ kind: 'bible', name, text });
  const out: ElectronFixture[] = [];
  out.push(
    make(
      'valid-full',
      json({
        version: 1,
        entries: [
          bibleEntry({
            id: 'bib-abc123',
            name: 'ALICE',
            aliases: ['LA FILLE', 'ALIX'],
            image: 'bib-abc123.webp',
            fields: {
              role: 'Protagonist',
              wants: 'Survival\nand more',
              fears: 'Le noir 😀',
              arc: 'a',
              voice: 'v',
              background: 'b',
            },
            draftedAt: 1_770_000_100_000,
          }),
          bibleEntry({
            id: 'bib-loc',
            kind: 'location',
            name: 'MÉGALOPOLE',
            aliases: ['MÉGALOPOLE - REMPARTS'],
            fields: { atmosphere: 'Brume', meaning: 'm', history: 'h' },
          }),
          bibleEntry({
            id: 'bib-key',
            kind: 'object',
            name: 'The Key',
            fields: { significance: 'Important', history: 'old' },
          }),
          bibleEntry({
            id: 'bib-idea',
            kind: 'concept',
            name: 'Le Pacte',
            fields: { definition: 'd', rules: 'r' },
            updatedAt: 0,
          }),
        ],
      }),
    ),
    make('empty-bible', '{"version":1,"entries":[]}\n'),
    make(
      'drops',
      json({
        version: 1,
        entries: [
          bibleEntry({ id: 'bib-1' }),
          bibleEntry({ id: '', name: 'Bob' }),
          bibleEntry({ id: 'bib-3', kind: 'unknown', name: 'Charlie' }),
          bibleEntry({ id: 'bib-4', name: '' }),
          { id: 'bib-5', kind: 'object', name: 'The Key', fields: { significance: 'Important' } },
          'text',
          null,
          7,
          [],
          bibleEntry({ id: 'bib 6', name: 'Spaces in id' }),
          bibleEntry({ id: 'a'.repeat(81), name: 'Long id' }),
          bibleEntry({ id: 'bib-7', name: 12 }),
          bibleEntry({ id: 'bib-8', name: {} }),
          bibleEntry({ id: 'bib-9', name: '   ' }),
          bibleEntry({ id: 'bib-10', kind: 'Character', name: 'Case' }),
        ],
      }),
    ),
    make(
      'duplicates',
      json({
        version: 1,
        entries: [
          bibleEntry({ id: 'bib-same', name: 'First' }),
          bibleEntry({ id: 'bib-same', name: 'Second', updatedAt: 2 }),
          // An invalid entry still claims its id: the valid one after it is dropped.
          bibleEntry({ id: 'bib-claimed', kind: 'unknown', name: 'Invalid' }),
          bibleEntry({ id: 'bib-claimed', name: 'Valid but late' }),
          bibleEntry({ id: 'bib-named', name: '' }),
          bibleEntry({ id: 'bib-named', name: 'Named later' }),
        ],
      }),
    ),
    make(
      'sanitising',
      json({
        version: 1,
        entries: [
          bibleEntry({
            id: 'bib-san',
            name: '  spaced \u00A0 \u2003 name\t\n  ',
            fields: {
              role: 'r'.repeat(4100),
              wants: '  kept as is  \n',
              invented: 'dropped',
              fears: 12,
              arc: null,
              voice: [],
            },
          }),
          bibleEntry({ id: 'bib-long', name: 'N'.repeat(150) }),
          bibleEntry({
            id: 'bib-obj',
            kind: 'object',
            name: 'Objet',
            fields: { role: 'not an object field', significance: 's' },
          }),
          bibleEntry({ id: 'bib-farr', name: 'Fields array', fields: ['role'] }),
          bibleEntry({ id: 'bib-fnone', name: 'No fields', fields: undefined }),
          bibleEntry({ id: 'bib-fnull', name: 'Null fields', fields: null }),
        ],
      }),
    ),
    make(
      'aliases',
      json({
        version: 1,
        entries: [
          bibleEntry({
            id: 'bib-1',
            kind: 'location',
            name: 'MÉGALOPOLE',
            aliases: [
              'MÉGALOPOLE - REMPARTS',
              'MEGALOPOLE - REMPARTS',
              'megalopole',
              '   ',
              42,
              { name: 'nope' },
              null,
              '  spaced   alias ',
              'e\u0301bauche',
              'ÉBAUCHE',
            ],
          }),
          bibleEntry({
            id: 'bib-2',
            kind: 'location',
            name: 'LIEU',
            aliases: Array.from({ length: 70 }, (_, i) => `ALIAS ${i}`),
          }),
          bibleEntry({
            id: 'bib-3',
            name: 'Late valid alias',
            aliases: [...Array.from({ length: 50 }, () => 42), 'beyond the limit'],
          }),
          bibleEntry({ id: 'bib-4', name: 'Not a list', aliases: 'ALIAS' }),
          bibleEntry({ id: 'bib-5', name: 'Missing aliases', aliases: undefined }),
        ],
      }),
    ),
    make(
      'images',
      json({
        version: 1,
        entries: [
          bibleEntry({ id: 'bib-1', name: 'A', image: 'bib-1.webp' }),
          bibleEntry({ id: 'bib-2', name: 'B', image: '../../secret.webp' }),
          bibleEntry({ id: 'bib-3', name: 'C', image: 'bib-9.webp' }),
          bibleEntry({ id: 'bib-4', name: 'D', image: 'bib-4.png' }),
          bibleEntry({ id: 'bib-5', name: 'E', image: 'bib-5.webp/' }),
          bibleEntry({ id: 'bib-6', name: 'F', image: 7 }),
          bibleEntry({ id: 'bib-7', name: 'G', image: '' }),
          bibleEntry({ id: 'bib-8', name: 'H', image: 'BIB-8.webp' }),
          bibleEntry({ id: 'bib-9', name: 'I', image: '/etc/passwd' }),
          bibleEntry({ id: 'bib-10', name: 'J', image: 'bib-10.webp\u0000' }),
        ],
      }),
    ),
    make(
      'numbers',
      '{"version":1,"entries":[' +
        '{"id":"bib-1","kind":"character","name":"A","draftedAt":1e999,"updatedAt":1e999},' +
        '{"id":"bib-2","kind":"character","name":"B","draftedAt":"x","updatedAt":"y"},' +
        '{"id":"bib-3","kind":"character","name":"C","draftedAt":-5.5,"updatedAt":-1},' +
        '{"id":"bib-4","kind":"character","name":"D","draftedAt":0,"updatedAt":1.25}]}\n',
    ),
    make(
      'unknown-fields',
      json({
        version: 1,
        schema: 'future',
        entries: [
          bibleEntry({
            id: 'bib-1',
            mood: 'calm',
            tags: ['x'],
            fields: { role: 'r', mystery: 'm' },
          }),
        ],
      }),
    ),
    make(
      'many-entries',
      json({
        version: 1,
        entries: Array.from({ length: 510 }, (_, i) =>
          bibleEntry({ id: `bib-entry-${i}`, name: `Character ${i}`, updatedAt: i }),
        ),
      }),
    ),
    make('version-2', '{"version":2,"entries":[]}\n'),
    make('version-missing', '{"entries":[]}\n'),
    make('entries-missing', '{"version":1}\n'),
    make('entries-object', '{"version":1,"entries":{}}\n'),
    make('array-root', '[]\n'),
    make('null-root', 'null\n'),
    make('not-json', 'not json'),
    make('truncated', '{"version":1,"entries":[{'),
    make('empty', ''),
    make('bom', '\uFEFF{"version":1,"entries":[]}\n'),
  );
  return out;
}

const meta = (overrides: Record<string, unknown> = {}): Record<string, unknown> => ({
  id: 'snap-1',
  name: 'Avant l’acte III',
  createdAt: 1_770_000_000_000,
  byteLength: 1_024,
  lineCount: 42,
  sceneCount: 3,
  ...overrides,
});

function snapshotFixtures(): ElectronFixture[] {
  const make = (name: string, text: string): ElectronFixture => ({
    kind: 'snapshots',
    name,
    text,
  });
  const out: ElectronFixture[] = [];
  out.push(
    make(
      'valid',
      JSON.stringify(
        {
          version: 1,
          snapshots: [
            meta({ id: 'snap-3', name: 'Version producteur', createdAt: 1_785_000_000_000 }),
            meta({ id: 'snap-2', name: 'Réécriture — séquence 12', createdAt: 1_780_000_000_000 }),
            meta(),
          ],
        },
        null,
        2,
      ),
    ),
    make('empty-list', JSON.stringify({ version: 1, snapshots: [] }, null, 2)),
    make(
      'edge',
      JSON.stringify({
        version: 1,
        snapshots: [
          meta({ id: 'good-1' }),
          { id: 'no timestamp' },
          { id: 'spaces not allowed', createdAt: 1 },
          { createdAt: 1_770_000_000_000 },
          meta({ id: 'good-2', createdAt: 1_770_000_100_000 }),
          meta({ id: 'same', name: 'Premier' }),
          meta({ id: 'same', name: 'Second' }),
          'text',
          null,
          [],
          meta({ id: 'zero', createdAt: 0 }),
          meta({ id: 'fraction', createdAt: 0.9 }),
          meta({ id: 'negative', createdAt: -5 }),
          meta({ id: 'string-date', createdAt: '1770000000000' }),
        ],
      }),
    ),
    make(
      'numeric-repair',
      JSON.stringify({
        version: 1,
        snapshots: [
          meta({ id: 'snap-1', byteLength: -5, lineCount: 'x', sceneCount: 3.7 }),
          meta({ id: 'snap-2', createdAt: 1_770_000_000_000.9, byteLength: 1e300 }),
          meta({ id: 'snap-3', createdAt: 1_770_000_000_001, lineCount: null, sceneCount: 0.2 }),
        ],
      }),
    ),
    make(
      'names',
      JSON.stringify({
        version: 1,
        snapshots: [
          meta({ id: 'n1', name: undefined, createdAt: 1_770_000_000_001 }),
          meta({ id: 'n2', name: '   ', createdAt: 1_770_000_000_002 }),
          meta({ id: 'n3', name: 42, createdAt: 1_770_000_000_003 }),
          meta({ id: 'n4', name: '  deux   espaces  ', createdAt: 1_770_000_000_004 }),
          meta({ id: 'n5', name: 'x'.repeat(400), createdAt: 1_770_000_000_005 }),
          meta({ id: 'n6', name: '../../../etc/passwd', createdAt: 1_770_000_000_006 }),
          meta({ id: 'n7', name: '???', createdAt: 1_770_000_000_007 }),
          meta({ id: 'n8', name: `${'y'.repeat(119)}   z`, createdAt: 1_770_000_000_008 }),
          meta({ id: 'n9', name: 'nul\u0000byte', createdAt: 1_770_000_000_009 }),
          meta({ id: 'n10', name: 'accentué — ponctué !', createdAt: 1_770_000_000_010 }),
          meta({ id: 'n11', name: '.hidden', createdAt: 1_770_000_000_011 }),
        ],
      }),
    ),
    make(
      'ties',
      JSON.stringify({
        version: 1,
        snapshots: [
          meta({ id: 'b', name: 'second listed', createdAt: 1_770_000_000_000 }),
          meta({ id: 'a', name: 'first listed', createdAt: 1_770_000_000_000 }),
          meta({ id: 'c', name: 'newer', createdAt: 1_770_000_000_001 }),
          meta({ id: 'd', name: 'same as b', createdAt: 1_770_000_000_000 }),
        ],
      }),
    ),
    make(
      'too-many',
      JSON.stringify({
        version: 1,
        snapshots: Array.from({ length: 70 }, (_, i) =>
          meta({ id: `snap-${i}`, name: `v${i}`, createdAt: 1_770_000_000_000 + i * 1_000 }),
        ),
      }),
    ),
    make(
      'huge-date',
      '{"version":1,"snapshots":[{"id":"huge","name":"Huge","createdAt":1e300,"byteLength":1,' +
        '"lineCount":1,"sceneCount":1},{"id":"inf","name":"Inf","createdAt":1e999},' +
        '{"id":"max","name":"Max date","createdAt":8640000000000000,"byteLength":1},' +
        '{"id":"over","name":"Over","createdAt":8640000000000001}]}',
    ),
    make(
      'unknown-fields',
      JSON.stringify({
        version: 1,
        note: 'x',
        snapshots: [meta({ id: 'snap-1', color: 'red', pinned: true })],
      }),
    ),
    make(
      'dst',
      JSON.stringify({
        version: 1,
        snapshots: [
          // 2027-03-28 01:30 and 03:30 UTC are around the Paris spring gap; 2027-10-31 00:30 and
          // 01:30 UTC around the autumn fold.
          meta({ id: 'gap-a', name: 'gap a', createdAt: Date.UTC(2027, 2, 28, 0, 30) }),
          meta({ id: 'gap-b', name: 'gap b', createdAt: Date.UTC(2027, 2, 28, 1, 30) }),
          meta({ id: 'fold-a', name: 'fold a', createdAt: Date.UTC(2027, 9, 31, 0, 30) }),
          meta({ id: 'fold-b', name: 'fold b', createdAt: Date.UTC(2027, 9, 31, 1, 30) }),
          meta({ id: 'newyear', name: 'new year', createdAt: Date.UTC(2026, 11, 31, 23, 59) }),
        ],
      }),
    ),
    make('version-2', '{"version":2,"snapshots":[]}'),
    make('version-missing', '{"snapshots":[]}'),
    make('snapshots-missing', '{"version":1}'),
    make('snapshots-object', '{"version":1,"snapshots":{}}'),
    make('array-root', '[]'),
    make('null-root', 'null'),
    make('number-root', '5'),
    make('not-json', 'not json'),
    make('truncated', '{"version":1,"snapshots":[{"id":'),
    make('empty', ''),
  );
  return out;
}

export function electronFixtures(): ElectronFixture[] {
  return [...appdataFixtures(), ...bibleFixtures(), ...snapshotFixtures()];
}

// ── Sanitized old models ────────────────────────────────────────────────────

/** Time zones the file-name goldens are computed in (`TZ` is switched around each call). */
export const NAMING_ZONES = [
  'UTC',
  'Europe/Paris',
  'America/New_York',
  'Pacific/Auckland',
] as const;

function withTimeZone<T>(zone: string, run: () => T): T {
  const previous = process.env['TZ'];
  process.env['TZ'] = zone;
  try {
    return run();
  } finally {
    if (previous === undefined) delete process.env['TZ'];
    else process.env['TZ'] = previous;
  }
}

/** JSON round trip: infinities become null, undefined disappears, like the file would. */
const plain = (value: unknown): unknown => JSON.parse(JSON.stringify(value) ?? 'null');

export function electronGolden(fixture: ElectronFixture): unknown {
  if (fixture.kind === 'appdata') return { model: plain(parseAppData(fixture.text)) };
  if (fixture.kind === 'bible') return { model: plain(parseBible(fixture.text)) };
  const interpreted = interpretSnapshotIndex(fixture.text);
  const fileNames: Record<string, string[]> = {};
  if (interpreted.status === 'ok') {
    for (const zone of NAMING_ZONES) {
      fileNames[zone] = withTimeZone(zone, () => interpreted.index.snapshots.map(snapshotFileName));
    }
  }
  return { model: plain(interpreted), fileNames };
}

const HOSTILE_NAMES = [
  '../../../etc/passwd',
  '..',
  '.',
  '....//....//evasion',
  '/absolute/path',
  'C:\\Windows\\System32',
  'nom\\avec\\antislash',
  'nom/avec/slash',
  '.hidden',
  'espaces   partout',
  'accentué — ponctué !',
  'nul\u0000byte',
  '',
  '   ',
  '...',
  '///',
  '???',
  '\u0000',
  'Avant l’acte III',
  'Réécriture — séquence 12',
  'a'.repeat(500),
  `${'ab '.repeat(30)}end`,
  'İstanbul KELVIN \u212A',
  'ÀÉÎÕÜ ß œ æ',
];

const STAMPS = [
  '20260730-1912',
  '20260731-0840',
  '20270328-0230',
  '20270328-0330',
  '20271031-0230',
  '20271031-0130',
  '20261231-2359',
  '20260230-1200',
  '20261301-1200',
  '20260101-2460',
  '20260101-1260',
  '00001231-1200',
  '00991231-1200',
  '01001231-1200',
  '19700101-0000',
  '20260101-12',
  '2026010-11200',
  'abcdefgh-ijkl',
  '',
];

/** Names handed to `parseSnapshotFileName`, besides the ones the oracle generates itself. */
const PARSE_NAMES = [
  'notes.fountain',
  '20260101-1200-hello.fountain',
  '20260101-1200-hello-snap-1.fountain',
  '20260101-1200-hello-snap-.fountain',
  '20260101-1200--snap-1.fountain',
  '20260101-1200-hello-snap-1.txt',
  '.20260101-1200-hello-snap-1.fountain',
  '20260101-1200-.hidden-snap-1.fountain',
  '20260101-1200-a..b-snap-1.fountain',
  '20260101-1200-Hello-snap-1.fountain',
  '20260101-1200-hello-world-snap-1.fountain',
  '20260101-1200-hello-snap-x-snap-y.fountain',
  '20260101-1200-snap-snap-1.fountain',
  '20260101-1200-instantane-snap-1.fountain',
  '20260101-1200-version-snap-1.fountain',
  '20260101-1200-hello-snap-1/x.fountain',
  '20260101-1200-hello-snap-1\\x.fountain',
  '20260101-1200-hello-snap-1\u0000.fountain',
  '20260101-1200-hello-snap-é.fountain',
  `20260101-1200-hello-snap-${'a'.repeat(75)}.fountain`,
  `20260101-1200-hello-snap-${'a'.repeat(76)}.fountain`,
  '20260101-1200-hello-trailing--snap-1.fountain',
  '20260101-1200-a-b-c-snap-1.fountain',
  '20270328-0230-gap-snap-1.fountain',
  '20271031-0230-fold-snap-1.fountain',
  '20260230-1200-feb-snap-1.fountain',
  '.fountain',
  'snap-1.fountain',
  '',
];

export function namingGolden(): unknown {
  const generated: string[] = [];
  const zones: Record<string, unknown> = {};
  for (const zone of NAMING_ZONES) {
    zones[zone] = withTimeZone(zone, () => {
      const names = HOSTILE_NAMES.map((name, i) => ({
        name,
        slug: snapshotSlug(name),
        sanitized: sanitizeSnapshotName(name, 'Défaut'),
        fileName: snapshotFileName({
          id: `snap-${i}`,
          name,
          createdAt: 1_770_000_000_000 + i * 86_400_000,
          byteLength: 0,
          lineCount: 0,
          sceneCount: 0,
        }),
      }));
      for (const entry of names) generated.push(entry.fileName);
      return {
        names,
        stamps: STAMPS.map((stamp) => ({ stamp, createdAt: createdAtFromSnapshotStamp(stamp) })),
        createdAts: [
          0,
          1,
          1_770_000_000_000,
          1_770_000_000_000.5,
          8.64e15,
          8.64e15 + 1,
          -1,
          1e300,
          Date.UTC(2027, 2, 28, 1, 30),
          Date.UTC(2027, 9, 31, 0, 30),
        ].map((createdAt) => ({ createdAt, stamp: snapshotStamp(createdAt) })),
      };
    });
  }
  // Names parsed in every zone, the generated ones included (round trip in their own zone).
  const parseCases = [...new Set([...PARSE_NAMES, ...generated])].sort();
  const parsed: Record<string, unknown> = {};
  for (const zone of NAMING_ZONES) {
    parsed[zone] = withTimeZone(zone, () =>
      parseCases.map((fileName) => ({ fileName, parsed: parseSnapshotFileName(fileName) })),
    );
  }
  return { zones, parsed, slugFallback: snapshotSlug('???') };
}
