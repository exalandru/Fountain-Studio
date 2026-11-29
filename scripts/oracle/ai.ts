/**
 * AI prompt and response-parser goldens (Step 2b). Only the pure parts of `src/shared/ai`: no
 * provider, no network. Response fixtures are hand-written provider answers (valid, fenced,
 * wrapped in prose, truncated, malformed); nothing in them is a secret.
 */
import {
  BIBLE_SYSTEM_PROMPT,
  CHARACTER_NAMES_SYSTEM_PROMPT,
  REWRITE_SYSTEM_PROMPT,
  SYNONYM_SYSTEM_PROMPT,
  acceptRewriteVariants,
  approximateTokens,
  buildBibleDraftPrompt,
  buildCharacterNamesPrompt,
  buildCharacterVoiceContext,
  buildFactCrossCheckPrompt,
  buildFactExtractionPrompt,
  buildInconsistencyPrompt,
  buildRewritePrompt,
  buildStructuralRepetitionPrompt,
  buildSynonymPrompt,
  buildVoiceConsistencyPrompt,
  chunkScenes,
  inconsistencySystemPrompt,
  introducesCameraStructure,
  introducesEmphasisDrift,
  introducesStructuralEscape,
  isPlausibleCharacterName,
  modeTemperature,
  parseBibleDraft,
  parseCharacterNameSuggestions,
  parseInconsistencies,
  parseRewriteVariants,
  parseShortSuggestions,
  structuralRepetitionSystemPrompt,
  voiceConsistencySystemPrompt,
} from '../../src/shared/ai/index.js';
import type { RewriteTone } from '../../src/shared/ai/index.js';
import { BIBLE_FIELDS } from '../../src/shared/bible/index.js';
import { parse } from '../../src/shared/fountain/index.js';
import { buildSceneDigest } from '../../src/shared/repetition/index.js';

export interface AiResponseFixture {
  name: string;
  text: string;
}

/** What `Date.now()` returns while the parsers run (it is part of the finding ids). */
const NOW = 1_800_000_000_000;

const SELECTIONS = {
  plain:
    'Un ciel immense, cuivré, figé dans un crépuscule éternel. Une lueur persiste, telle une braise sous les cendres.',
  emphasis: 'Un ciel **cuivré** s’étend.',
  camera: 'CAMÉRA plonge sur le ciel.\n\nUn ciel immense.',
  dialogue: 'ALICE\nJe pars.',
};

const variants = (items: unknown[]): string => JSON.stringify({ variants: items });
const finding = (overrides: Record<string, unknown> = {}): Record<string, unknown> => ({
  type: 'chronology',
  severity: 'major',
  description: 'Le jour change sans transition.',
  references: [{ sceneNumber: '12', heading: 'EXT. RUE - JOUR', quote: 'Le soleil se lève.' }],
  suggestion: 'Ajouter une ellipse.',
  ...overrides,
});

export function aiResponses(): AiResponseFixture[] {
  const make = (name: string, text: string): AiResponseFixture => ({ name, text });
  const three = [
    'Le ciel cuivré s’étend.',
    'Un firmament immense reste figé.',
    'Une lueur persiste.',
  ];
  return [
    make('rewrite-valid', variants(three)),
    make('rewrite-fenced', `\`\`\`json\n${variants(three)}\n\`\`\``),
    make('rewrite-fenced-upper', `\`\`\`JSON\n${variants(three)}\n\`\`\`\n`),
    make('rewrite-fenced-bare', `\`\`\`\n${variants(three)}\n\`\`\``),
    make('rewrite-fenced-spaces', `  \`\`\`json   \n\n${variants(three)}  \n\n \`\`\`  `),
    make('rewrite-fenced-open-only', `\`\`\`json\n${variants(three)}`),
    make('rewrite-fenced-close-only', `${variants(three)}\n\`\`\``),
    make('rewrite-fenced-jsonx', `\`\`\`jsonx\n${variants(three)}\n\`\`\``),
    make('rewrite-prose-before', `Voici trois propositions :\n${variants(three)}`),
    make('rewrite-prose-after', `${variants(three)}\nJ’espère que cela convient.`),
    make('rewrite-truncated', '{"variants":["Le ciel cuivré s’étend.","Un firmament'),
    make('rewrite-malformed-comma', '{"variants":["a","b","c",]}'),
    make('rewrite-single-quotes', "{'variants':['a','b','c']}"),
    make('rewrite-four', variants([...three, 'D'])),
    make('rewrite-two', variants(three.slice(0, 2))),
    make('rewrite-duplicates', variants(['A', 'A', 'B'])),
    make('rewrite-duplicates-after-trim', variants(['A', ' A ', 'B'])),
    make('rewrite-blank', variants(['A', 'B', '   '])),
    make('rewrite-non-string', variants(['A', 'B', 3])),
    make('rewrite-nested-null', '{"variants":null}'),
    make('rewrite-trimmed', variants(['  A\n', '\u00A0B\u3000', '\uFEFFC'])),
    make('rewrite-case-distinct', variants(['a', 'A', 'à'])),
    make('rewrite-nfc-nfd', variants(['\u00E9', 'e\u0301', 'x'])),
    make(
      'rewrite-escapes',
      '{"variants":["caf\\u00e9","\\ud83d\\ude00 smile","tab\\there\\n\\"quoted\\" \\/ \\\\"]}',
    ),
    make('rewrite-duplicate-keys', '{"variants":["x","y","z"],"variants":["A","B","C"],"other":1}'),
    make(
      'rewrite-scope-heading',
      variants(['EXT. MÉTROPOLE MORTE - JOUR\n\nLe ciel.', 'Un ciel.', 'Une lueur.']),
    ),
    make(
      'rewrite-scope-cue',
      variants(['NARRATEUR\nLe ciel cuivré s’étend.', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-scope-transition', variants(['CUT TO:', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-scope-transition-block',
      variants(['CUT TO:\n\nLe ciel.', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-scope-arrow', variants(['> FONDU AU NOIR', 'Un firmament.', 'Une lueur.'])),
    make('rewrite-scope-bare-end', variants(['THE END', 'Un firmament.', 'Une lueur.'])),
    make('rewrite-scope-fade', variants(['Le ciel.\r\nFADE OUT.', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-scope-section',
      variants(['# Acte II\n\nLe ciel.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-scope-synopsis',
      variants(['= Le ciel se couvre.', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-scope-centered', variants(['> Le ciel <', 'Un firmament.', 'Une lueur.'])),
    make('rewrite-scope-lyrics', variants(['~Sous le ciel', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-scope-pagebreak',
      variants(['Le ciel.\n\n===\n\nLa nuit.', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-scope-dialogue', variants(['ALICE\nJe pars.', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-emphasis-bold',
      variants(['Un ciel **cuivré** reste figé.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-emphasis-italic',
      variants(['Un ciel *cuivré* reste figé.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-emphasis-underline',
      variants(['Un ciel _cuivré_ reste figé.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-emphasis-kept',
      variants([
        'Un firmament **cuivré** demeure.',
        'Le ciel **cuivré** reste.',
        'Une voûte **cuivrée**.',
      ]),
    ),
    make(
      'rewrite-camera-accent',
      variants(['CAMÉRA PLONGE sur un ciel cuivré.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-plain',
      variants(['Un firmament.', 'TRAVELLING sur le ciel.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-gros-plan',
      variants(['Un firmament.', 'Une lueur.', 'Gros   plan sur la braise.']),
    ),
    make(
      'rewrite-camera-close-up',
      variants(['close-up de la braise', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-camera-closeup', variants(['CLOSEUP braise', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-camera-close-space-up',
      variants(['CLOSE UP braise', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-close-on',
      variants(['Close on the embers', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-rapproche-space',
      variants(['Plan rapproché sur la braise', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-rapproche-end',
      variants(['Plan rapproché', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-rapproche-ee',
      variants(['Plan rapprochée', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-rapproche-e',
      variants(['Plan rapprocheur', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-camera-pan', variants(['PAN left to the sky', 'PANORAMA du ciel', 'Une lueur.'])),
    make('rewrite-camera-pov-insert', variants(['POV: Alice', 'Un firmament.', 'INSERT - la clé'])),
    make('rewrite-camera-words', variants(['Tilt up', 'Zoom sur le ciel', 'DOLLY in'])),
    make(
      'rewrite-camera-tracking',
      variants(['Tracking shot du ciel', 'Un firmament.', 'Une lueur.']),
    ),
    make('rewrite-camera-wide', variants(['Wide shot du ciel', 'Un firmament.', 'Une lueur.'])),
    make('rewrite-camera-nfd', variants(['CAME\u0301RA plonge', 'Un firmament.', 'Une lueur.'])),
    make(
      'rewrite-camera-mid-line',
      variants(['Le ciel.\nCAMERA plonge.', 'Un firmament.', 'Une lueur.']),
    ),
    make(
      'rewrite-camera-second-line-crlf',
      variants(['Le ciel.\r\n  PLAN SUR la braise', 'Un.', 'Deux.']),
    ),
    make('suggestions-valid', JSON.stringify({ suggestions: ['avance', 'progresse', 'avance'] })),
    make(
      'suggestions-many',
      JSON.stringify({
        suggestions: [
          '  avance ',
          'progresse',
          'avance',
          '',
          '   ',
          7,
          null,
          ...Array.from({ length: 20 }, (_, i) => `s${i}`),
        ],
      }),
    ),
    make(
      'suggestions-fenced',
      `\`\`\`json\n${JSON.stringify({ suggestions: ['a', 'b'] })}\n\`\`\``,
    ),
    make('suggestions-prose', 'Voici des synonymes : marche, avance'),
    make('suggestions-empty-list', '{"suggestions":[]}'),
    make('suggestions-missing', '{"other":["a"]}'),
    make('suggestions-not-array', '{"suggestions":"a, b"}'),
    make('suggestions-array-root', '["a","b"]'),
    make('suggestions-null', 'null'),
    make('suggestions-string-root', '"suggestions"'),
    make('suggestions-nfc-nfd', JSON.stringify({ suggestions: ['\u00E9', 'e\u0301', '\u00E9'] })),
    make('suggestions-astral', JSON.stringify({ suggestions: ['😀', '😀 ', '\u{1F600}x'] })),
    make(
      'names-mixed',
      JSON.stringify({
        suggestions: [
          'Je suggère : CORIN',
          'CORIN',
          'EVELYN STONE',
          'Maybe Nora?',
          'Voici MAYA',
          "Here's JOHN",
          'Heres JOHN',
          'Here is JOHN',
          'Suggestion ANNA',
          'Suggest ANNA',
          'Try LUC',
          'Trying LUC',
          'Consider ZOE',
          'Considered ZOE',
          'Maybe',
          'Maybelline',
          'I am Spartacus',
          'Isaac',
          'Je',
          'Jean',
          'Jérôme',
          'one two three four five',
          'one two three four five six',
          'x'.repeat(80),
          'x'.repeat(81),
          'a\nb',
          'a\rb',
          'semi;colon',
          'bang!',
          'MARIE-CLAIRE',
          'O’Neil',
          '😀 SMILE',
          'ÉLODIE',
          'I.',
          'Voicia',
          'HERE’S NONE',
        ],
      }),
    ),
    make(
      'names-many',
      JSON.stringify({ suggestions: Array.from({ length: 14 }, (_, i) => `NAME ${i}`) }),
    ),
    make(
      'inconsistencies-valid',
      JSON.stringify({ items: [finding(), finding({ type: 'voice' })] }),
    ),
    make('inconsistencies-fenced', `\`\`\`json\n${JSON.stringify({ items: [finding()] })}\n\`\`\``),
    make('inconsistencies-empty', '{"items":[]}'),
    make('inconsistencies-prose', `Voici le rapport:\n${JSON.stringify({ items: [finding()] })}`),
    make('inconsistencies-truncated', '{"items":[{"type":"plot","severity":"major","descr'),
    make(
      'inconsistencies-malformed-items',
      JSON.stringify({
        items: [
          finding(),
          finding({ type: 'invalid' }),
          finding({ severity: 'enormous' }),
          finding({ description: 12 }),
          finding({ type: undefined }),
          'text',
          null,
          7,
          [],
          finding({ suggestion: 9 }),
          finding({ suggestion: undefined, references: undefined }),
          finding({ references: 'no' }),
          finding({ type: 'repetition', severity: 'info' }),
          finding({ type: 'dialogue', severity: 'minor' }),
          finding({ type: 'plot', severity: 'info' }),
        ],
      }),
    ),
    make(
      'inconsistencies-limits',
      JSON.stringify({
        items: [
          finding({
            description: 'd'.repeat(4500),
            suggestion: 's'.repeat(4500),
            references: [
              ...Array.from({ length: 25 }, (_, i) => ({
                sceneNumber: String(i),
                heading: 'h',
                quote: 'q',
              })),
            ],
          }),
          finding({
            references: [
              { sceneNumber: 5, heading: 'h', quote: 'q' },
              { sceneNumber: '9'.repeat(60), heading: 'H'.repeat(400), quote: 'Q'.repeat(700) },
              null,
              'x',
              { sceneNumber: '1', heading: 'é', quote: '😀 ok' },
            ],
          }),
        ],
      }),
    ),
    make(
      'inconsistencies-many',
      JSON.stringify({
        items: Array.from({ length: 520 }, (_, i) => finding({ description: `d${i}` })),
      }),
    ),
    make('inconsistencies-not-object', '"items"'),
    make('inconsistencies-array-root', '[{"type":"plot"}]'),
    make('inconsistencies-items-object', '{"items":{"0":{}}}'),
    make(
      'bible-valid',
      '{"fields":{"role":"Chef de projet.","invented":"n’importe quoi","wants":"Finir à temps."}}',
    ),
    make('bible-fenced', '```json\n{"fields":{"role":"Témoin."}}\n```'),
    make('bible-blank', '{"fields":{"role":"","wants":"   ","fears":"La nuit."}}'),
    make(
      'bible-untrimmed',
      '{"fields":{"role":"  gardé tel quel \\n","wants":"\\u00a0","fears":7}}',
    ),
    make(
      'bible-long',
      JSON.stringify({ fields: { role: 'r'.repeat(5000), wants: 'é'.repeat(4000) } }),
    ),
    make('bible-fields-null', '{"fields":null}'),
    make('bible-fields-array', '{"fields":["role"]}'),
    make('bible-fields-string', '{"fields":"role"}'),
    make('bible-empty-object', '{}'),
    make('bible-not-json', 'not json'),
    make('bible-null', 'null'),
    make('bible-prose', 'Here is the sheet: {"fields":{"role":"x"}}'),
    make('empty', ''),
    make('whitespace', ' \n\t '),
    make('fence-only', '```'),
    make('fence-json-only', '```json'),
    make('bom-wrapped', `\uFEFF${variants(three)}\u00A0`),
    make('nbsp-fence', `\u00A0\`\`\`json\u00A0\n${variants(three)}\n\`\`\`\u00A0`),
    make('deep-nesting', `${'['.repeat(300)}${']'.repeat(300)}`),
    make('big-number', '{"items":[],"x":1e999,"y":-0,"z":1.5e-7}'),
    make('leading-zero', '{"variants":[01,2,3]}'),
    make('control-char', '{"variants":["a\tb","c","d"]}'),
  ];
}

export function aiResponseGolden(text: string): unknown {
  const originalNow = Date.now;
  Date.now = () => NOW;
  try {
    return {
      rewrite: parseRewriteVariants(text),
      accept: Object.fromEntries(
        Object.entries(SELECTIONS).map(([name, selection]) => [
          name,
          acceptRewriteVariants(text, selection),
        ]),
      ),
      suggestions: parseShortSuggestions(text),
      suggestionsMax3: parseShortSuggestions(text, 3),
      names: parseCharacterNameSuggestions(text),
      namesMax2: parseCharacterNameSuggestions(text, 2),
      inconsistencies: parseInconsistencies(text),
      bible: parseBibleDraft(text, ['role', 'wants', 'fears']),
    };
  } finally {
    Date.now = originalNow;
  }
}

export const AI_NOW = NOW;
export const AI_SELECTIONS = SELECTIONS;

/** Constants, static prompts and small pure helpers. */
export function aiConstantsGolden(): unknown {
  const tones: RewriteTone[] = [
    'neutral',
    'concise',
    'cinematic',
    'dramatic',
    'comic',
    'formal',
    'colloquial',
    'custom',
  ];
  return {
    rewriteSystem: REWRITE_SYSTEM_PROMPT,
    synonymSystem: SYNONYM_SYSTEM_PROMPT,
    characterNamesSystem: CHARACTER_NAMES_SYSTEM_PROMPT,
    bibleSystem: BIBLE_SYSTEM_PROMPT,
    inconsistencySystem: {
      en: inconsistencySystemPrompt('en'),
      fr: inconsistencySystemPrompt('fr'),
    },
    voiceSystem: { en: voiceConsistencySystemPrompt('en'), fr: voiceConsistencySystemPrompt('fr') },
    repetitionSystem: {
      en: structuralRepetitionSystemPrompt('en'),
      fr: structuralRepetitionSystemPrompt('fr'),
    },
    temperature: { factual: modeTemperature('factual'), creative: modeTemperature('creative') },
    tokens: ['1234567', '', 'a', 'é😀x', 'a'.repeat(7000), 'e\u0301'].map((text) => ({
      text: text.length > 50 ? `${text.slice(0, 10)}…(${text.length})` : text,
      length: text.length,
      value: approximateTokens(text),
    })),
    tones,
    plausible: [
      'CORIN',
      'EVELYN STONE',
      'je suis',
      'Je',
      'Jean',
      "here's",
      'Here’s',
      'heres',
      'voici',
      'Voici:',
      'suggest',
      'suggestion',
      'try',
      'Trying',
      'consider',
      'maybe',
      'MAYBE ANNA',
      'I',
      'I am',
      'Ivan',
      '   padded   ',
      '',
      '   ',
      'a b c d e',
      'a b c d e f',
      'a\u00A0b\u00A0c\u00A0d\u00A0e\u00A0f',
      'a\u3000b',
      'x'.repeat(80),
      'x'.repeat(81),
      'line\nbreak',
      'cr\rbreak',
      'what?',
      'wait!',
      'semi;',
      'colon:',
      'JE\u00A0SUIS',
      'i\u2028am',
      'Voici\u00A0Marc',
    ].map((name) => ({ name, value: isPlausibleCharacterName(name) })),
  };
}

const CONTRACT_PAIRS: [string, string][] = [
  ['Un ciel.', 'CUT TO:'],
  ['Un ciel.', 'cut to:'],
  ['Un ciel.', 'SMASH CUT TO:'],
  ['Un ciel.', 'WORD TO:'],
  ['Un ciel.', 'ITO:'],
  ['Un ciel.', '> Texte centré <'],
  ['Un ciel.', '>   '],
  ['Un ciel.', '>x'],
  ['Un ciel.', 'FADE OUT.'],
  ['Un ciel.', 'fade out.'],
  ['Un ciel.', 'FIN'],
  ['Un ciel.', 'GÉNÉRIQUE FIN'],
  ['Un ciel.', 'THE END'],
  ['CUT TO:', 'CUT TO:'],
  ['Un ciel.\nFADE OUT', 'Autre.\nFADE OUT'],
  ['Un ciel.', 'Un ciel.\r\nCUT TO:\r\n'],
  ['Un ciel.', 'INT. LABO - NUIT'],
  ['INT. LABO - NUIT\n\nAlice attend.', 'INT. CAVE - JOUR\n\nBob.'],
  ['ALICE\nJe pars.', 'BOB\nJe reste.'],
  ['ALICE\nJe pars.', 'Un ciel.'],
  ['Un ciel.', '.SOUS-TITRE FORCÉ'],
  ['Un ciel.', '@Alice\nOui.'],
  ['Un ciel.', 'Un **ciel** *immense* _bleu_.'],
  ['Un **ciel**.', 'Un *ciel*.'],
  ['Un *ciel*.', 'Un *firmament*.'],
  ['Un ciel.', 'Un ***ciel***.'],
  ['CAMERA plonge.', 'CAMERA monte.'],
  ['Un ciel.', 'CAMÉRA'],
  ['Un ciel.', 'CAMERAS'],
  ['Un ciel.', 'camera, puis rien'],
  ['Un ciel.', 'PLAN SUR Alice'],
  ['Un ciel.', 'Plan  rapproché'],
  ['Un ciel.', 'POVERTY'],
  ['Un ciel.', 'POV'],
  ['Un ciel.', 'TILTED'],
  ['Un ciel.', 'ZOOM-in'],
  ['Un ciel.', 'INSERTION'],
  ['Un ciel.', 'ok\n  \n   INSERT clé'],
  ['', ''],
  ['', 'Un ciel.'],
];

export function aiContractGolden(): unknown {
  return CONTRACT_PAIRS.map(([selection, variant]) => ({
    selection,
    variant,
    structural: introducesStructuralEscape(selection, variant),
    emphasis: introducesEmphasisDrift(selection, variant),
    camera: introducesCameraStructure(selection, variant),
  }));
}

// ── Prompts built from each oracle fixture ──────────────────────────────────

const SENTINEL = '\u0001PAYLOAD\u0001';

/** The text around a payload: the golden keeps the template, the Swift test re-inserts the input. */
function template(
  build: (payload: string) => string,
  check: string,
): { before: string; after: string } {
  const parts = build(SENTINEL).split(SENTINEL);
  const [before, after] = parts;
  if (parts.length !== 2 || before === undefined || after === undefined) {
    throw new Error('prompt template does not hold its payload exactly once');
  }
  if (build(check) !== before + check + after) throw new Error('prompt is not a template');
  return { before, after };
}

const TONES: RewriteTone[] = [
  'neutral',
  'concise',
  'cinematic',
  'dramatic',
  'comic',
  'formal',
  'colloquial',
  'custom',
];

export function aiModule(source: string): unknown {
  const screenplay = parse(source);
  const scenes = screenplay.scenes;
  const sceneText = (index: number): string => {
    const scene = scenes[index];
    return scene ? source.slice(scene.range.from, scene.range.to) : '';
  };
  const views = scenes.map((scene) => ({
    number: scene.number,
    heading: scene.heading,
    location: scene.location,
    elements: scene.elements,
  }));
  const characters = [...screenplay.characters.keys()];

  const synonyms = scenes.slice(0, 3).flatMap((_, scene) => {
    const element = screenplay.scenes[scene]?.elements.find(
      (candidate) =>
        (candidate.kind === 'action' || candidate.kind === 'dialogue') &&
        candidate.text.trim().length > 0,
    );
    if (!element) return [];
    const word = element.text.trim().split(/\s+/)[0] ?? '';
    return [{ scene, word, prompt: buildSynonymPrompt(word, sceneText(scene)) }];
  });

  const rewrites = (
    ['action', 'dialogue', 'parenthetical', 'character', 'scene_heading'] as const
  ).flatMap((kind) => {
    const index = screenplay.elements.findIndex(
      (element) => element.kind === kind && element.text.length > 0,
    );
    const element = screenplay.elements[index];
    if (!element) return [];
    return [
      ...TONES.map((tone) => ({ tone, customStyle: '  Sec et elliptique  ' })),
      { tone: 'custom' as const, customStyle: '   ' },
    ].map(({ tone, customStyle }) => ({
      element: index,
      tone,
      customStyle,
      prompt: buildRewritePrompt({
        selection: element.text,
        elementKind: element.kind,
        speaker: element.speaker ?? null,
        tone,
        customStyle,
      }),
    }));
  });

  const names = characters.slice(0, 2).flatMap((name) => {
    const first = screenplay.characters.get(name)?.sceneIndexes[0] ?? -1;
    const context = sceneText(first);
    return (['common', 'rare', 'creative'] as const).flatMap((style) => [
      {
        name,
        scene: first,
        style,
        existing: characters.slice(0, 10),
        prompt: buildCharacterNamesPrompt(name, characters.slice(0, 10), context, style),
      },
      {
        name,
        scene: first,
        style,
        existing: [] as string[],
        prompt: buildCharacterNamesPrompt(name, [], context, style),
      },
    ]);
  });

  const sceneContents = scenes.map((_, index) => sceneText(index));
  const chunkings = [20_000, 800].map((limit) => {
    const chunks = chunkScenes(
      sceneContents.map((content) => ({ content })),
      limit,
    );
    // Each chunk is a run of whole scenes joined by a blank line; record the runs.
    const runs: [number, number][] = [];
    let cursor = 0;
    for (const chunk of chunks) {
      let end = cursor;
      let text = '';
      while (end < sceneContents.length && text.length < chunk.length) {
        text =
          end === cursor ? (sceneContents[end] ?? '') : `${text}\n\n${sceneContents[end] ?? ''}`;
        end++;
      }
      if (text !== chunk) throw new Error('chunk is not a run of whole scenes');
      runs.push([cursor, end]);
      cursor = end;
    }
    if (cursor !== sceneContents.length) throw new Error('chunks do not cover the scenes');
    return { limit, runs };
  });

  const digest = buildSceneDigest(views);
  const voices = characters.slice(0, 3).map((name) => {
    const context = buildCharacterVoiceContext(views, name);
    return {
      name,
      context,
      template: template((payload) => buildVoiceConsistencyPrompt(name, payload), context),
    };
  });

  const firstLocation = [...screenplay.locations.keys()][0];
  const bibleCases = [
    ...(characters[0] !== undefined
      ? [
          {
            kind: 'character' as const,
            name: characters[0],
            scene: screenplay.characters.get(characters[0])?.sceneIndexes[0] ?? -1,
          },
        ]
      : []),
    ...(firstLocation !== undefined
      ? [
          {
            kind: 'location' as const,
            name: firstLocation,
            scene: screenplay.locations.get(firstLocation)?.sceneIndexes[0] ?? -1,
          },
        ]
      : []),
  ].map(({ kind, name, scene }) => ({
    kind,
    name,
    scene,
    fields: [...BIBLE_FIELDS[kind]],
    prompt: buildBibleDraftPrompt(kind, name, BIBLE_FIELDS[kind], sceneText(scene)),
  }));

  return {
    tokens: approximateTokens(source),
    synonyms,
    rewrites,
    names,
    inconsistency: template(buildInconsistencyPrompt, source),
    factExtraction: template(buildFactExtractionPrompt, source),
    factCrossCheck: template(buildFactCrossCheckPrompt, source),
    chunkings,
    repetition: { digest, prompt: buildStructuralRepetitionPrompt(digest) },
    voices,
    bible: bibleCases,
  };
}
