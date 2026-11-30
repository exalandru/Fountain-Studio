/**
 * Wire-format goldens for the native assistant (Step 9). Runs the TypeScript provider adapters, the TypeScript
 * stream reader and the TypeScript config sanitizer on synthetic inputs and writes what they produce, so
 * `FountainAITests` can prove the Swift adapters equal to them.
 *
 * Pure functions only: no request is sent, no key is read (the key below is a placeholder), nothing touches
 * the Electron app's configuration. Run from the repository root:
 *
 *     npx tsx native/scripts/oracle-ai-wire.ts
 */
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  aiEndpointOrigin,
  DEFAULT_AI_PROFILE,
  sanitizeAiConfig,
  type AiChatRequest,
  type AiConnectionProfile,
  type AiReasoningEffort,
} from '../../src/shared/ai/index.js';
import {
  PROVIDER_KINDS,
  PROVIDER_PRESETS,
  providerAdapter,
  type AiProviderKind,
  type ProviderCapabilities,
} from '../../src/shared/ai/providers/index.js';
import { buildBibleContext } from '../../src/shared/bible/facts.js';
import { parse } from '../../src/shared/fountain/index.js';
import { aiRequestLimits } from '../../src/shared/ai/limits.js';
import { AiRequestGuard } from '../../src/main/ai/guard.js';
import { readProviderStream } from '../../src/main/ai/stream.js';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', 'Tests', 'Fixtures', 'ai-wire');
mkdirSync(out, { recursive: true });
const write = (name: string, value: unknown, indent?: number) =>
  writeFileSync(join(out, name), JSON.stringify(value, null, indent) + '\n');

const KEY = 'TEST-KEY-NOT-REAL';
const EFFORTS: AiReasoningEffort[] = ['auto', 'low', 'medium', 'high'];
const bool = [false, true];

function profile(kind: AiProviderKind, o: Partial<AiConnectionProfile> = {}): AiConnectionProfile {
  const preset = PROVIDER_PRESETS[kind];
  return {
    ...DEFAULT_AI_PROFILE,
    provider: kind,
    baseUrl: preset.defaultBaseUrl,
    model: preset.defaultModel,
    maxTokens: 4_096,
    ...o,
  };
}

const planOf = (p: { method: string; url: string; headers: Record<string, string>; body?: string }) => ({
  method: p.method,
  url: p.url,
  headers: p.headers,
  body: p.body === undefined ? null : (JSON.parse(p.body) as unknown),
  // The exact text: key order and number formatting are part of the wire format too.
  bodyText: p.body ?? null,
});

// --- request plans ---------------------------------------------------------------------------
const plans: unknown[] = [];
const requests: Array<{ name: string; request: AiChatRequest }> = [
  {
    name: 'factual',
    request: {
      requestId: 'r', profileId: 'p', mode: 'factual', systemPrompt: 'Tu es un assistant. « Éé »',
      messages: [{ role: 'user', content: 'Bonjour\n"cité" \\ \u0001 😀' }],
    },
  },
  {
    name: 'creative-override-disabled',
    request: {
      requestId: 'r', profileId: 'p', mode: 'creative', temperature: 0.8, reasoning: 'disabled',
      systemPrompt: 'System', messages: [{ role: 'user', content: 'A' }],
    },
  },
  {
    name: 'history',
    request: {
      requestId: 'r', profileId: 'p', mode: 'factual', temperature: 0.9, systemPrompt: 'S',
      messages: [
        { role: 'assistant', content: 'leading assistant' },
        { role: 'user', content: 'u1' },
        { role: 'user', content: 'u2' },
        { role: 'assistant', content: 'a1' },
        { role: 'user', content: 'u3' },
      ],
    },
  },
];
for (const kind of PROVIDER_KINDS) {
  for (const reasoningEnabled of bool) {
    for (const effort of EFFORTS) {
      const prof = profile(kind, { reasoningEnabled, reasoningEffort: effort });
      for (const reasoning of bool)
        for (const graded of bool)
          for (const disable of bool)
            for (const temperature of bool) {
              const caps: ProviderCapabilities = {
                reasoning, gradedReasoning: graded, disableReasoning: disable, temperature,
              };
              const adapter = providerAdapter(kind);
              plans.push({
                kind: 'probe', provider: kind, profile: prof, caps,
                plan: planOf(adapter.probeRequest(prof, KEY, caps)),
              });
              for (const { name, request } of requests) {
                // The history case only matters for the providers that reshape messages, at two depths.
                if (name === 'history' && !(effort === 'auto' || effort === 'medium')) continue;
                plans.push({
                  kind: 'chat', provider: kind, profile: prof, caps, requestName: name, request,
                  plan: planOf(adapter.chatRequest(prof, KEY, request, caps)),
                });
              }
            }
    }
  }
}
// Endpoint spellings.
for (const kind of PROVIDER_KINDS) {
  for (const baseUrl of [
    PROVIDER_PRESETS[kind].defaultBaseUrl,
    PROVIDER_PRESETS[kind].defaultBaseUrl + '/',
    'http://localhost:8000/v1',
    'http://localhost:8000/v1///',
    'https://example.test/api',
    'http://127.0.0.1:1234/api/',
    'https://example.test/v1beta',
  ]) {
    for (const model of ['m1', 'models/gemini-x', 'qwen3:8b']) {
      const prof = profile(kind, { baseUrl, model });
      const a = providerAdapter(kind);
      plans.push({ kind: 'models', provider: kind, profile: prof, plan: planOf(a.modelsRequest(prof, KEY)) });
      plans.push({ kind: 'models-nokey', provider: kind, profile: prof, plan: planOf(a.modelsRequest(prof, '')) });
      plans.push({
        kind: 'chat', provider: kind, profile: prof,
        caps: { reasoning: false, gradedReasoning: false, disableReasoning: false, temperature: true },
        requestName: 'factual', request: requests[0]!.request,
        plan: planOf(a.chatRequest(prof, '', requests[0]!.request, { reasoning: false, gradedReasoning: false, disableReasoning: false, temperature: true })),
      });
    }
  }
}
write('plans.json', plans);

// --- model lists, probes, frames -------------------------------------------------------------
const samples: Record<string, unknown[]> = {
  openai: [
    { data: [{ id: 'gpt-5' }, { id: 'gpt-4o' }, { id: '' }, { id: 'gpt-5' }, { id: 'Zeta' }, { id: 'alpha' }] },
    { data: 'x' }, {}, null, [],
  ],
  mistral: [{ data: [{ id: 'mistral-large-latest' }, { id: 'a' }] }],
  anthropic: [{ data: [{ id: 'claude-b' }, { id: 'claude-a' }, { type: 'model' }] }, { models: [] }],
  google: [
    {
      models: [
        { name: 'models/gemini-2.5-pro', supportedGenerationMethods: ['generateContent'] },
        { name: 'models/embedding-001', supportedGenerationMethods: ['embedContent'] },
        { name: 'models/gemini-nomethods' },
        { name: 'gemini-plain', supportedGenerationMethods: ['generateContent', 'countTokens'] },
      ],
    },
    { models: 3 },
  ],
  ollama: [
    { models: [{ name: 'llama3.1:latest' }, { model: 'qwen3:8b', name: 'ignored' }, { name: 'a' }, {}] },
  ],
};
const probes: Record<string, unknown[]> = {
  openai: [{ model: 'gpt-5-2025' }, {}, { model: 3 }],
  mistral: [{ model: 'm' }],
  anthropic: [{ model: 'claude-x' }, { content: [] }],
  google: [{ modelVersion: 'gemini-2.5-pro-001' }, { model: 'wrong-key' }],
  ollama: [{ model: 'llama3.1' }, {}],
};
const frames: Record<string, string[]> = {
  openai: [
    '{"choices":[{"delta":{"content":"Bon"}}]}',
    '{"choices":[{"delta":{"role":"assistant","content":""}}]}',
    '{"choices":[{"delta":{"reasoning":"hmm"}}]}',
    '{"choices":[{"delta":{"reasoning":""}}]}',
    '{"choices":[{"delta":{"reasoning_details":[{"type":"x"}]}}]}',
    '{"choices":[{"delta":{"reasoning_details":[]}}]}',
    '{"choices":[{"message":{"content":"whole body","reasoning":"r"}}]}',
    '{"choices":[]}', '{"choices":"x"}', '{"choices":[null]}',
    '{"error":{"message":"quota"}}', '{"error":{}}', '{"error":"flat"}',
    '[1]', '"str"', 'null', 'not json', '', '{"choices":[{"delta":{"content":42}}]}',
    '{"choices":[{"delta":{"content":"é😀\\n"}}]}',
  ],
  anthropic: [
    '{"type":"content_block_start","content_block":{"type":"thinking"}}',
    '{"type":"content_block_start","content_block":{"type":"text"}}',
    '{"type":"content_block_delta","delta":{"type":"text_delta","text":"Salut"}}',
    '{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":""}}',
    '{"type":"content_block_delta","delta":{"type":"signature_delta","signature":"x"}}',
    '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
    '{"type":"error"}', '{"type":"message_start","message":{}}', '{"type":"ping"}',
    '{"content":[{"type":"thinking","thinking":"t"},{"type":"text","text":"OK"},{"type":"text","text":"!"}],"model":"c"}',
    '{"content":[]}', '{"content":"x"}', 'nope', '[]',
  ],
  google: [
    '{"candidates":[{"content":{"parts":[{"text":"Bon"},{"text":"jour"}]}}]}',
    '{"candidates":[{"content":{"parts":[{"text":"hid","thought":true},{"text":"shown"}]}}]}',
    '{"candidates":[{"content":{"parts":[{"thought":true}]}}]}',
    '{"candidates":[{"content":{}}]}', '{"candidates":[]}', '{"candidates":"x"}',
    '{"error":{"message":"API key not valid"}}', '{"error":{"code":400}}', 'nope', '{}',
  ],
  ollama: [
    '{"model":"m","message":{"role":"assistant","content":"Bon"},"done":false}',
    '{"message":{"content":"","thinking":"hm"}}',
    '{"message":{"content":"x","thinking":""}}',
    '{"error":"model not found"}', '{"done":true}', '{"message":"x"}', 'nope', '[]', '{"error":""}',
  ],
};
frames['mistral'] = frames['openai']!;
const adapterCases: unknown[] = [];
for (const kind of PROVIDER_KINDS) {
  const a = providerAdapter(kind);
  adapterCases.push({
    provider: kind,
    apiKeyRequired: a.apiKeyRequired,
    framing: a.framing,
    models: (samples[kind] ?? []).map((json) => ({ json, parsed: a.parseModels(json) })),
    probes: (probes[kind] ?? []).map((json) => ({ json, parsed: a.parseProbe(json, 'fallback-model') })),
    frames: (frames[kind] ?? []).map((data) => ({ data, parsed: a.parseFrame(data) })),
  });
}
write('adapters.json', adapterCases, 1);

// --- degradation ladders -----------------------------------------------------------------------
const bodies = ['', 'temperature is not supported', 'Unsupported parameter: thinking', 'output_config.effort invalid',
  'unknown field think', 'reasoning_effort', 'Temperature', 'THINKING', 'something else', 'effort'];
const degrade: unknown[] = [];
for (const kind of PROVIDER_KINDS) {
  for (const reasoning of bool)
    for (const graded of bool)
      for (const disable of bool)
        for (const temperature of bool)
          for (const body of bodies) {
            const caps: ProviderCapabilities = { reasoning, gradedReasoning: graded, disableReasoning: disable, temperature };
            degrade.push({ provider: kind, caps, body, status: 400, next: providerAdapter(kind).degrade(caps, 400, body) });
          }
}
write('degrade.json', degrade);

// --- the stream reader on recorded-shaped wire samples ----------------------------------------
const enc = new TextEncoder();
function sse(...events: string[]): string {
  return events.map((e) => `data: ${e}\n\n`).join('');
}
const wire: Array<{ name: string; provider: AiProviderKind; contentType: string; text: string }> = [
  { name: 'openai-plain', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"choices":[{"delta":{"role":"assistant","content":""}}]}', '{"choices":[{"delta":{"content":"Bon"}}]}', '{"choices":[{"delta":{"content":"jour é😀"}}]}', '[DONE]') },
  { name: 'openai-reasoning-then-answer', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"choices":[{"delta":{"reasoning":"let me think"}}]}', '{"choices":[{"delta":{"reasoning":" more"}}]}', '{"choices":[{"delta":{"content":"Answer"}}]}', '[DONE]') },
  { name: 'openai-crlf', provider: 'openai', contentType: 'text/event-stream',
    text: ('data: {"choices":[{"delta":{"content":"A"}}]}\r\n\r\ndata: {"choices":[{"delta":{"content":"B"}}]}\r\n\r\ndata: [DONE]\r\n\r\n') },
  { name: 'openai-comments-and-events', provider: 'openai', contentType: 'text/event-stream',
    text: ': keep-alive\n\nevent: message\ndata: {"choices":[{"delta":{"content":"X"}}]}\n\nid: 7\nretry: 100\n\ndata:{"choices":[{"delta":{"content":"Y"}}]}\n\n' },
  { name: 'openai-multiline-data', provider: 'openai', contentType: 'text/event-stream',
    text: 'data: {"choices":[{"delta":\ndata: {"content":"Z"}}]}\n\ndata: [DONE]\n\n' },
  { name: 'openai-no-trailing-blank', provider: 'openai', contentType: 'text/event-stream',
    text: 'data: {"choices":[{"delta":{"content":"tail"}}]}' },
  { name: 'openai-stops-at-done', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"choices":[{"delta":{"content":"before"}}]}', '[DONE]', '{"choices":[{"delta":{"content":"after"}}]}') },
  { name: 'openai-error-frame', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"error":{"message":"overloaded"}}') },
  { name: 'openai-reasoning-only', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"choices":[{"delta":{"reasoning":"all budget"}}]}', '[DONE]') },
  { name: 'openai-empty', provider: 'openai', contentType: 'text/event-stream', text: '' },
  { name: 'openai-malformed-frame-skipped', provider: 'openai', contentType: 'text/event-stream',
    text: sse('{"choices":[{"delta":{"content":"ok"}}]}', 'not json', '{"choices":[{"delta":{"content":"!"}}]}', '[DONE]') },
  { name: 'openai-ignored-stream-json', provider: 'openai', contentType: 'application/json',
    text: '{"choices":[{"message":{"content":"whole answer"}}]}' },
  { name: 'openai-ignored-stream-error', provider: 'openai', contentType: 'application/json',
    text: '{"error":{"message":"bad model"}}' },
  { name: 'mistral-plain', provider: 'mistral', contentType: 'text/event-stream; charset=utf-8',
    text: sse('{"choices":[{"delta":{"content":"Salut"}}]}', '[DONE]') },
  { name: 'anthropic-thinking-and-text', provider: 'anthropic', contentType: 'text/event-stream',
    text:
      'event: message_start\n' + sse('{"type":"message_start","message":{"id":"m"}}') +
      'event: content_block_start\n' + sse('{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}') +
      'event: content_block_delta\n' + sse('{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}') +
      'event: content_block_start\n' + sse('{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}') +
      'event: content_block_delta\n' + sse('{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hel"}}') +
      'event: content_block_delta\n' + sse('{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"lo é"}}') +
      'event: message_stop\n' + sse('{"type":"message_stop"}') },
  { name: 'anthropic-no-sentinel-text-only', provider: 'anthropic', contentType: 'text/event-stream',
    text: sse('{"type":"content_block_delta","delta":{"type":"text_delta","text":"only"}}') },
  { name: 'anthropic-error-event', provider: 'anthropic', contentType: 'text/event-stream',
    text: 'event: error\n' + sse('{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}') },
  { name: 'anthropic-ping', provider: 'anthropic', contentType: 'text/event-stream',
    text: 'event: ping\n' + sse('{"type":"ping"}') + sse('{"type":"content_block_delta","delta":{"type":"text_delta","text":"k"}}') },
  { name: 'anthropic-non-streaming-body', provider: 'anthropic', contentType: 'application/json',
    text: '{"id":"m","content":[{"type":"text","text":"OK"}],"model":"c"}' },
  { name: 'google-sse', provider: 'google', contentType: 'text/event-stream',
    text: sse('{"candidates":[{"content":{"parts":[{"text":"Bon"}],"role":"model"}}]}', '{"candidates":[{"content":{"parts":[{"text":"jour"}]},"finishReason":"STOP"}],"usageMetadata":{}}') },
  { name: 'google-thought-part', provider: 'google', contentType: 'text/event-stream',
    text: sse('{"candidates":[{"content":{"parts":[{"text":"hidden","thought":true}]}}]}', '{"candidates":[{"content":{"parts":[{"text":"shown"}]}}]}') },
  { name: 'google-error', provider: 'google', contentType: 'text/event-stream',
    text: sse('{"error":{"code":429,"message":"Resource exhausted"}}') },
  { name: 'ollama-ndjson', provider: 'ollama', contentType: 'application/x-ndjson',
    text:
      '{"model":"m","message":{"role":"assistant","content":"","thinking":"hm"},"done":false}\n' +
      '{"model":"m","message":{"role":"assistant","content":"Bon"},"done":false}\n' +
      '{"model":"m","message":{"role":"assistant","content":"jour é😀"},"done":false}\n' +
      '{"model":"m","message":{"role":"assistant","content":""},"done":true}\n' },
  { name: 'ollama-crlf-blank-lines', provider: 'ollama', contentType: 'application/x-ndjson',
    text: '{"message":{"content":"a"}}\r\n\r\n   \r\n{"message":{"content":"b"}}\r\n' },
  { name: 'ollama-no-final-newline', provider: 'ollama', contentType: 'application/x-ndjson',
    text: '{"message":{"content":"a"}}\n{"message":{"content":"b"}}' },
  { name: 'ollama-error-line', provider: 'ollama', contentType: 'application/x-ndjson',
    text: '{"error":"model \\"x\\" not found"}\n' },
  { name: 'ollama-not-sse-content-type-ok', provider: 'ollama', contentType: 'text/plain',
    text: '{"message":{"content":"plain"}}\n' },
];
const streams: unknown[] = [];
for (const item of wire) {
  const adapter = providerAdapter(item.provider);
  const bytes = enc.encode(item.text);
  const response = new Response(
    new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(bytes);
        controller.close();
      },
    }),
    { headers: { 'content-type': item.contentType } },
  );
  const controller = new AbortController();
  const limits = aiRequestLimits(60_000);
  const guard = new AiRequestGuard(controller, limits);
  const chunks: string[] = [];
  let reasoningSignals = 0;
  const outcome = await readProviderStream(
    response, adapter.framing, (d) => adapter.parseFrame(d), (c) => chunks.push(c), () => (reasoningSignals += 1), guard, limits,
  );
  guard.dispose();
  streams.push({ ...item, expected: { chunks, reasoningSignals, ...outcome } });
}
write('streams.json', streams, 1);

// --- config sanitizer and origin ---------------------------------------------------------------
const rawConfigs: unknown[] = [
  null, 5, 'x', [], {}, { profiles: [] }, { profiles: 'x' },
  { activeProfileId: 'b', profiles: [{ id: 'a', name: ' Claude ', provider: 'anthropic', baseUrl: 'https://api.anthropic.com/', model: ' claude-opus-5 ', timeoutMs: 300000.5, maxTokens: 8000.4, reasoningEnabled: true, reasoningEffort: 'high' }, { id: 'b', provider: 'ollama', baseUrl: 'http://localhost:11434', model: 'qwen3' }] },
  { activeProfileId: 'zzz', profiles: [{ id: 'a' }, { id: 'a', name: 'dup' }, { id: 'bad id!' }, { id: '', name: 'x'.repeat(200), model: 'm'.repeat(300) }] },
  { profiles: [{ id: 'p', provider: 'weird', baseUrl: 'ftp://x', timeoutMs: 1, maxTokens: 1, reasoningEnabled: 'yes', reasoningEffort: 'extreme' }] },
  { profiles: [{ id: 'p', baseUrl: 'https://user:pw@host', timeoutMs: 99999999, maxTokens: 999999 }] },
  { profiles: [{ id: 'p', baseUrl: 'HTTP://LOCALHOST:8000/V1///', timeoutMs: 60000, maxTokens: 64 }] },
  { profiles: [{ id: 'p', baseUrl: 'https://api.openai.com', maxTokens: 63.5 }, { id: 'q', timeoutMs: 'x' }] },
  { profiles: Array.from({ length: 12 }, (_, i) => ({ id: `p${i}`, name: `P${i}` })) },
  { profiles: [{ id: 'old', name: 'Legacy', baseUrl: 'http://localhost:8080', model: 'local' }] },
];
write('config.json', rawConfigs.map((raw) => ({ raw, sanitized: sanitizeAiConfig(raw) })), 1);
const urls = ['https://api.openai.com', 'HTTPS://API.OPENAI.COM:443/v1', 'http://localhost', 'http://localhost:80', 'http://localhost:8000/v1',
  'ftp://x', 'not a url', '', 'https://u:p@x.test', 'http://[::1]:8080/a', 'https://example.test:8443'];
write('origins.json', urls.map((url) => ({ url, origin: aiEndpointOrigin(url) })));

// --- bible context --------------------------------------------------------------------------------
const fixture = join(here, '..', 'Tests', 'Fixtures', 'complet.fountain');
const screenplay = readFileSync(fixture, 'utf8');
const parsed = parse(screenplay);
const entries: unknown[] = [];
const names = new Map<string, Set<string>>();
for (const c of parsed.characters.values()) names.set(`character|${c.name}`, new Set());
for (const l of parsed.locations.values()) names.set(`location|${l.name}`, new Set());
for (const key of [...names.keys()].slice(0, 40)) {
  const [kind, name] = key.split('|') as ['character' | 'location', string];
  for (const max of [12_000, 300]) {
    entries.push({ kind, name, aliases: [], max, context: buildBibleContext({ kind, name, aliases: [] }, parsed.scenes, max) });
  }
}
for (const name of ['la', 'LUNE', 'téléphone']) {
  entries.push({ kind: 'object', name, aliases: [], max: 12_000, context: buildBibleContext({ kind: 'object', name }, parsed.scenes) });
  entries.push({ kind: 'concept', name, aliases: ['x'], max: 12_000, context: buildBibleContext({ kind: 'concept', name, aliases: ['x'] }, parsed.scenes) });
}
{
  const first = [...parsed.characters.values()][0];
  if (first) {
    entries.push({ kind: 'character', name: first.name.toLowerCase(), aliases: [first.name, '  other '], max: 12_000, context: buildBibleContext({ kind: 'character', name: first.name.toLowerCase(), aliases: [first.name, '  other '] }, parsed.scenes) });
  }
}
write('bible-context.json', { fixture: 'complet.fountain', entries }, 1);
console.log(`wrote ${plans.length} plans, ${streams.length} streams, ${degrade.length} degrade cases to ${out}`);
