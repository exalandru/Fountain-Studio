import { createServer } from 'node:http';
import type { IncomingMessage, ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import { mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { _electron as electron } from '@playwright/test';
import type { ElectronApplication, Page } from '@playwright/test';
import { expect, test } from '@playwright/test';
import { openTrustedScreenplays } from './helpers/open.js';
import { chooseOption, chooser } from './helpers/select.js';

test.describe.configure({ mode: 'serial' });

interface CapturedRequest {
  path: string;
  body: Record<string, unknown> | null;
  authorization: string | undefined;
  /** Each provider authenticates through a different header. */
  apiKeyHeader: string | undefined;
  googleKeyHeader: string | undefined;
  anthropicVersion: string | undefined;
}

let app: ElectronApplication;
let page: Page;
let userData: string;
let screenplay: string;
let baseUrl: string;
let requests: CapturedRequest[] = [];

function header(request: IncomingMessage, name: string): string | undefined {
  const value = request.headers[name];
  return Array.isArray(value) ? value[0] : value;
}

function sse(response: ServerResponse): void {
  response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
}

/**
 * Anthropic Messages endpoint. It refuses `temperature` exactly as current Claude models
 * do, which exercises the degradation ladder and its memoisation.
 */
function anthropicResponse(response: ServerResponse, body: Record<string, unknown> | null): void {
  if (body?.['temperature'] !== undefined) {
    response.writeHead(400, { 'content-type': 'application/json' });
    response.end(
      JSON.stringify({
        type: 'error',
        error: {
          type: 'invalid_request_error',
          message: 'temperature: Extra inputs are not permitted',
        },
      }),
    );
    return;
  }
  if (body?.['stream'] === false) {
    response.writeHead(200, { 'content-type': 'application/json' });
    response.end(
      JSON.stringify({
        type: 'message',
        model: 'claude-test-model',
        content: [{ type: 'text', text: 'OK' }],
      }),
    );
    return;
  }
  // Named events, thinking block first, and no `[DONE]` sentinel.
  sse(response);
  response.write(`event: message_start\ndata: ${JSON.stringify({ type: 'message_start' })}\n\n`);
  response.write(
    `data: ${JSON.stringify({
      type: 'content_block_start',
      index: 0,
      content_block: { type: 'thinking', thinking: '' },
    })}\n\n`,
  );
  response.write(
    `data: ${JSON.stringify({
      type: 'content_block_delta',
      index: 0,
      delta: { type: 'text_delta', text: 'Claude ' },
    })}\n\n`,
  );
  response.write(
    `data: ${JSON.stringify({
      type: 'content_block_delta',
      index: 0,
      delta: { type: 'text_delta', text: 'native answer' },
    })}\n\n`,
  );
  response.end(`data: ${JSON.stringify({ type: 'message_stop' })}\n\n`);
}

/** Gemini native endpoint; the model and the verb both live in the path. */
function googleResponse(response: ServerResponse, path: string): void {
  if (path.endsWith(':generateContent')) {
    response.writeHead(200, { 'content-type': 'application/json' });
    response.end(
      JSON.stringify({
        modelVersion: 'gemini-test-pro-001',
        candidates: [{ content: { parts: [{ text: 'OK' }] } }],
      }),
    );
    return;
  }
  sse(response);
  response.write(
    `data: ${JSON.stringify({ candidates: [{ content: { parts: [{ text: 'Gemini ' }] } }] })}\n\n`,
  );
  response.end(
    `data: ${JSON.stringify({
      candidates: [{ content: { parts: [{ text: 'native answer' }] }, finishReason: 'STOP' }],
    })}\n\n`,
  );
}

/** Ollama native endpoint: newline-delimited JSON, one object per line. */
function ollamaResponse(response: ServerResponse, body: Record<string, unknown> | null): void {
  if (body?.['stream'] === false) {
    response.writeHead(200, { 'content-type': 'application/json' });
    response.end(
      JSON.stringify({ model: 'ollama-test:8b', message: { role: 'assistant', content: 'OK' } }),
    );
    return;
  }
  response.writeHead(200, { 'content-type': 'application/x-ndjson' });
  for (const message of [
    { role: 'assistant', content: '', thinking: 'pondering' },
    { role: 'assistant', content: 'Ollama ' },
    { role: 'assistant', content: 'native answer' },
  ]) {
    response.write(`${JSON.stringify({ model: 'ollama-test:8b', message, done: false })}\n`);
  }
  response.end(
    `${JSON.stringify({
      model: 'ollama-test:8b',
      message: { role: 'assistant', content: '' },
      done: true,
    })}\n`,
  );
}

const server = createServer((request, response) => {
  const chunks: Buffer[] = [];
  request.on('data', (chunk: Buffer) => chunks.push(chunk));
  request.on('end', () => {
    const raw = Buffer.concat(chunks).toString('utf8');
    const body = raw ? (JSON.parse(raw) as Record<string, unknown>) : null;
    const apiKeyHeader = header(request, 'x-api-key');
    requests.push({
      path: request.url ?? '',
      body,
      authorization: request.headers.authorization,
      apiKeyHeader,
      googleKeyHeader: header(request, 'x-goog-api-key'),
      anthropicVersion: header(request, 'anthropic-version'),
    });
    const path = (request.url ?? '').split('?')[0] ?? '';

    if (path === '/v1/models') {
      // Anthropic lists models at the same path with the same envelope; the auth header
      // is what tells the two providers apart.
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(
        JSON.stringify({
          data: apiKeyHeader
            ? [{ id: 'claude-test-model' }]
            : [{ id: 'test-model' }, { id: 'other-model' }],
        }),
      );
      return;
    }
    if (path === '/v1/messages') {
      anthropicResponse(response, body);
      return;
    }
    if (path === '/v1beta/models') {
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(
        JSON.stringify({
          models: [
            { name: 'models/gemini-test-pro', supportedGenerationMethods: ['generateContent'] },
            { name: 'models/gemini-test-flash', supportedGenerationMethods: ['generateContent'] },
            { name: 'models/embed-test', supportedGenerationMethods: ['embedContent'] },
          ],
        }),
      );
      return;
    }
    if (path.startsWith('/v1beta/models/')) {
      googleResponse(response, path);
      return;
    }
    if (path === '/api/tags') {
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(
        JSON.stringify({ models: [{ name: 'ollama-test:8b', model: 'ollama-test:8b' }] }),
      );
      return;
    }
    if (path === '/api/chat') {
      ollamaResponse(response, body);
      return;
    }
    if (path !== '/v1/chat/completions') {
      response.writeHead(404).end();
      return;
    }
    if (body?.['reasoning_effort'] === 'high') {
      response.writeHead(400, { 'content-type': 'application/json' });
      response.end(JSON.stringify({ error: { message: 'reasoning_effort unsupported' } }));
      return;
    }
    if (body?.['stream'] === false) {
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(
        JSON.stringify({
          model: 'test-model',
          choices: [{ message: { content: 'OK' } }],
        }),
      );
      return;
    }

    const messages = body?.['messages'];
    const serialized = JSON.stringify(messages);
    const lastMessage = Array.isArray(messages) ? messages.at(-1) : null;
    const lastContent =
      typeof lastMessage === 'object' &&
      lastMessage !== null &&
      typeof (lastMessage as { content?: unknown }).content === 'string'
        ? (lastMessage as { content: string }).content
        : '';
    if (lastContent.includes('MISTRAL_422_COMPATIBILITY')) {
      if (body?.['chat_template_kwargs']) {
        response.writeHead(422, { 'content-type': 'application/json' });
        response.end(
          JSON.stringify({
            object: 'error',
            message: {
              detail: [
                {
                  type: 'extra_forbidden',
                  loc: ['body', 'chat_template_kwargs'],
                  msg: 'Extra inputs are not permitted',
                },
              ],
            },
            type: 'invalid_request_error',
          }),
        );
        return;
      }
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      response.write(
        `data: ${JSON.stringify({
          choices: [{ delta: { content: 'Mistral compatible response' } }],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Suggest up to ten synonyms')) {
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  suggestions: [
                    'SECRET',
                    'MYSTERY',
                    'HIDDEN',
                    'PRIVATE',
                    'COVERT',
                    'UNKNOWN',
                    'CLASSIFIED',
                    'VEILED',
                    'CONCEALED',
                    'ARCANE',
                  ],
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('alternative names for the character')) {
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  suggestions: ['EVELYN STONE', 'MAYA VALE', 'NORA BLAKE'],
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Rewrite the selected passage')) {
      response.writeHead(200, {
        'content-type': 'text/event-stream',
        'cache-control': 'no-cache',
      });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  variants: ['VARIANT ONE', 'VARIANT TWO', 'VARIANT THREE'],
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Draft the bible sheet for')) {
      response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  fields: {
                    role: 'Ingénieure système du laboratoire.',
                    // The author already wrote this one; the draft must not touch it.
                    wants: 'CE QUE LE MODÈLE PROPOSE',
                    // Nothing in the screenplay establishes this, so the model says so.
                    fears: '',
                    invented: 'une clé que personne n’a demandée',
                  },
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Find the structural repetitions')) {
      response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  items: [
                    {
                      type: 'repetition',
                      severity: 'minor',
                      description: 'Scenes 1 and 2 both introduce the same threat.',
                      references: [
                        { sceneNumber: '1', heading: 'INT. LAB - NIGHT', quote: 'first pass' },
                        { sceneNumber: '2', heading: 'INT. LAB - DAWN', quote: 'second pass' },
                      ],
                      suggestion: 'Cut the second, or let it land differently.',
                    },
                  ],
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Analyse how consistent')) {
      response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
      response.write(
        `data: ${JSON.stringify({
          choices: [
            {
              delta: {
                content: JSON.stringify({
                  items: [
                    {
                      type: 'voice',
                      severity: 'major',
                      description: 'ALICE suddenly speaks in a formal register.',
                      references: [
                        {
                          sceneNumber: '1',
                          heading: 'INT. LAB - NIGHT',
                          quote: 'SECRET_SCENE_M5',
                        },
                      ],
                      suggestion: 'Keep her clipped.',
                    },
                  ],
                }),
              },
            },
          ],
        })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('Analyse the whole screenplay for inconsistencies')) {
      setTimeout(() => {
        response.writeHead(200, {
          'content-type': 'text/event-stream',
          'cache-control': 'no-cache',
        });
        response.write(
          `data: ${JSON.stringify({
            choices: [
              {
                delta: {
                  content: JSON.stringify({
                    items: [
                      {
                        type: 'continuity',
                        severity: 'minor',
                        description: 'The object changes hands.',
                        references: [
                          {
                            sceneNumber: '1',
                            heading: 'INT. LAB - NIGHT',
                            quote: 'SECRET_SCENE_M5',
                          },
                        ],
                        suggestion: 'Keep it in the same hand.',
                      },
                    ],
                  }),
                },
              },
            ],
          })}\n\n`,
        );
        response.end('data: [DONE]\n\n');
      }, 350);
      return;
    }
    if (lastContent.includes('reasoning stream')) {
      response.writeHead(200, {
        'content-type': 'text/event-stream',
        'cache-control': 'no-cache',
      });
      response.write(
        `data: ${JSON.stringify({ choices: [{ delta: { reasoning: 'Analyzing' } }] })}\n\n`,
      );
      setTimeout(() => {
        response.write(
          `data: ${JSON.stringify({ choices: [{ delta: { content: 'Visible answer' } }] })}\n\n`,
        );
        response.end('data: [DONE]\n\n');
      }, 250);
      return;
    }
    if (lastContent.includes('reasoning only')) {
      response.writeHead(200, {
        'content-type': 'text/event-stream',
        'cache-control': 'no-cache',
      });
      response.write(
        `data: ${JSON.stringify({ choices: [{ delta: { reasoning: 'Budget exhausted' } }] })}\n\n`,
      );
      response.end('data: [DONE]\n\n');
      return;
    }
    if (lastContent.includes('slow stream')) {
      response.writeHead(200, {
        'content-type': 'text/event-stream',
        'cache-control': 'no-cache',
      });
      response.write(
        `data: ${JSON.stringify({ choices: [{ delta: { content: 'Partial answer' } }] })}\n\n`,
      );
      const timer = setTimeout(() => response.end('data: [DONE]\n\n'), 5_000);
      response.on('close', () => clearTimeout(timer));
      return;
    }
    const answer = serialized.includes('SECRET_SCENE_M5')
      ? '## Attached\n- The screenplay was explicitly received.'
      : '## Private\n- No screenplay content was received.';
    response.writeHead(200, {
      'content-type': 'text/event-stream',
      'cache-control': 'no-cache',
    });
    response.write(
      `data: ${JSON.stringify({ choices: [{ delta: { content: answer.slice(0, 18) } }] })}\n\n`,
    );
    response.write(
      `data: ${JSON.stringify({ choices: [{ delta: { content: answer.slice(18) } }] })}\n\n`,
    );
    response.end('data: [DONE]\n\n');
  });
});

interface CollectedAnswer {
  content: string;
  error: string | null;
  reasoning: boolean;
}

/**
 * Drives one streaming request through the real IPC proxy and collects what came back.
 * Exercising the provider adapter and the stream decoder directly is far more precise
 * than asserting on rendered UI.
 */
async function collectAnswer(prompt: string, requestId: string): Promise<CollectedAnswer> {
  return page.evaluate(
    async ({ prompt: text, requestId: id }) => {
      const config = await window.quantum.invoke('ai:config:get', undefined);
      return new Promise<CollectedAnswer>((resolve) => {
        let content = '';
        let reasoning = false;
        const cleanups: Array<() => void> = [];
        const finish = (error: string | null) => {
          cleanups.forEach((cleanup) => cleanup());
          resolve({ content, error, reasoning });
        };
        cleanups.push(
          window.quantum.on('ai:reasoning', (event) => {
            if (event.requestId === id) reasoning = true;
          }),
          window.quantum.on('ai:chunk', (event) => {
            if (event.requestId === id) content += event.chunk;
          }),
          window.quantum.on('ai:done', (event) => {
            if (event.requestId === id) finish(null);
          }),
          window.quantum.on('ai:error', (event) => {
            if (event.requestId === id) finish(event.message);
          }),
        );
        void window.quantum.invoke('ai:chat:start', {
          requestId: id,
          profileId: config.activeProfileId,
          mode: 'factual',
          systemPrompt: 'Plain text only.',
          messages: [{ role: 'user', content: text }],
        });
      });
    },
    { prompt, requestId },
  );
}

async function runCommand(command: string): Promise<void> {
  await app.evaluate(async ({ BrowserWindow }, name) => {
    BrowserWindow.getAllWindows()[0]?.webContents.send('menu:command', { command: name });
  }, command);
}

test.beforeAll(async () => {
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  baseUrl = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  userData = await mkdtemp(join(tmpdir(), 'fountain-studio-ai-'));
  screenplay = join(userData, 'ai-story.fountain');
  await writeFile(
    screenplay,
    'Title: AI story\n\nINT. LAB - NIGHT\n\nALICE\nSECRET_SCENE_M5 stays off the network by default.\n',
    'utf8',
  );

  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (key !== 'ELECTRON_RUN_AS_NODE' && value !== undefined) env[key] = value;
  }
  env['LANG'] = 'en_US.UTF-8';
  env['LC_ALL'] = 'en_US.UTF-8';
  app = await electron.launch({
    args: ['out/main/index.js', `--user-data-dir=${userData}`, '--lang=en-US'],
    env,
  });
  page = await app.firstWindow();
  await page.waitForSelector('.cm-content');
  await openTrustedScreenplays(app, [screenplay]);
  await expect(page.locator('.cm-content')).toContainText('SECRET_SCENE_M5');
});

test.afterAll(async () => {
  if (app) {
    await app.evaluate(({ dialog }) => {
      dialog.showMessageBox = async () => ({ response: 1, checkboxChecked: false });
    });
    await app.close();
  }
  await new Promise<void>((resolve, reject) =>
    server.close((error) => (error ? reject(error) : resolve())),
  );
});

test('configures, tests and falls back on an OpenAI-compatible endpoint securely', async () => {
  await runCommand('ai.openSettings');
  const dialog = page.locator('.ai-settings-dialog');
  await expect(dialog).toBeVisible();
  await dialog.getByLabel('Base URL').fill(baseUrl);
  await dialog.getByLabel('API key').fill('SECRET_API_KEY_M5');

  await dialog.getByRole('button', { name: 'List models' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('2 models found');
  await dialog.getByRole('radio', { name: 'test-model' }).check();

  // Reasoning is off on a fresh profile, so the setting is switched on here — both to
  // exercise the new controls and so the probe below has a level to negotiate.
  await dialog.getByLabel('Let the model reason before answering').check();
  await chooseOption(page, chooser(dialog, 'Depth'), 'High');

  await dialog.getByRole('button', { name: 'Test connection' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('Connection successful');
  const connectionTests = requests.filter(
    ({ path, body }) => path === '/v1/chat/completions' && body?.['stream'] === false,
  );
  expect(connectionTests).toHaveLength(2);
  // The chosen depth reaches the wire; this endpoint refuses it, and the retry keeps
  // reasoning while dropping only the level.
  expect(connectionTests[0]?.body?.['reasoning_effort']).toBe('high');
  expect(connectionTests[1]?.body?.['reasoning_effort']).toBeUndefined();
  await dialog.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(dialog).toBeHidden();

  const settingsFile = await readFile(join(userData, 'ai-settings.json'), 'utf8');
  expect(settingsFile).toContain(baseUrl);
  expect(settingsFile).not.toContain('SECRET_API_KEY_M5');
  const secretsFile = await readFile(join(userData, 'ai-secrets.json'), 'utf8').catch(() => '');
  expect(secretsFile).not.toContain('SECRET_API_KEY_M5');
  expect(requests.some(({ authorization }) => authorization === 'Bearer SECRET_API_KEY_M5')).toBe(
    true,
  );
});

test('offers fast synonyms, renames a character and persists an inconsistency report', async () => {
  requests = [];
  const editor = page.locator('.cm-content');
  await page
    .locator('.cm-line')
    .filter({ hasText: 'SECRET_SCENE_M5' })
    .dblclick({ position: { x: 170, y: 8 } });
  expect((await page.evaluate(() => window.getSelection()?.toString() ?? '')).trim()).not.toContain(
    ' ',
  );
  await page
    .locator('.cm-line')
    .filter({ hasText: 'SECRET_SCENE_M5' })
    .click({ button: 'right', position: { x: 170, y: 8 } });
  const contextMenu = page.locator('.editor-context-menu');
  await expect(contextMenu).toBeVisible();
  await expect(contextMenu.getByRole('menuitem', { name: 'Find Synonyms…' })).toBeEnabled();
  await expect(contextMenu.getByRole('menuitem', { name: 'Rewrite Selection…' })).toBeDisabled();
  await contextMenu.getByRole('menuitem', { name: 'Find Synonyms…' }).click();

  const rewrite = page.locator('.rewrite-popover');
  await expect(rewrite).toBeVisible();
  await expect(rewrite.getByRole('button', { name: 'Rewrite', exact: true })).toHaveCount(0);
  await expect(rewrite.locator('.rewrite-variant')).toHaveCount(10);
  // Ten short words are chips, three rows wide, not ten stacked rows — which is what used
  // to force this popover to 620px tall. The counted class is the same either way.
  await expect(rewrite.locator('.rewrite-chips .rewrite-variant')).toHaveCount(10);
  await expect(rewrite.locator('.rewrite-results')).toHaveCount(0);
  const synonymRequest = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Suggest up to ten synonyms'),
  );
  expect(synonymRequest?.body?.['reasoning_effort']).toBe('none');
  expect(synonymRequest?.body?.['chat_template_kwargs']).toEqual({ enable_thinking: false });
  await rewrite.getByText('MYSTERY').click();
  await expect(editor).toContainText('MYSTERY');
  await page.keyboard.press('ControlOrMeta+z');
  await expect(editor).toContainText('SECRET_SCENE_M5');

  await page.locator('.cm-line').filter({ hasText: 'SECRET_SCENE_M5' }).click({ clickCount: 3 });
  await runCommand('ai.rewrite');
  await expect(rewrite.getByRole('button', { name: 'Synonyms', exact: true })).toHaveCount(0);
  await expect(rewrite.locator('.rewrite-variant')).toHaveCount(3);
  // Rewrites are three sentences, so they stay numbered rows.
  await expect(rewrite.locator('.rewrite-results .rewrite-variant')).toHaveCount(3);
  await expect(rewrite.locator('.rewrite-chips')).toHaveCount(0);
  const rewriteRequest = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Rewrite the selected passage'),
  );
  expect(rewriteRequest?.body?.['chat_template_kwargs']).toEqual({ enable_thinking: false });
  expect(rewriteRequest?.body?.['reasoning_effort']).toBe('none');
  await rewrite.getByRole('button', { name: 'Close rewriting' }).click();

  await page.locator('.cm-line').filter({ hasText: 'ALICE' }).click();
  await runCommand('ai.renameCharacter');
  const rename = page.locator('.character-name-popover');
  await expect(rename).toBeVisible();
  await rename.getByLabel('New name').fill('Eve');
  await rename.getByRole('button', { name: 'Rename everywhere' }).click();
  await expect(editor).toContainText('EVE');
  await page.keyboard.press('ControlOrMeta+z');
  await expect(editor).toContainText('ALICE');

  await page.locator('.cm-line').filter({ hasText: 'ALICE' }).click();
  await runCommand('ai.renameCharacter');
  await rename.getByRole('radio', { name: /Rare/ }).check();
  await rename.getByRole('button', { name: 'Suggest alternative names' }).click();
  await expect(rename.getByText('EVELYN STONE')).toBeVisible();
  const nameRequest = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('alternative names for the character'),
  );
  // The chosen style reached the model: 'rare' asks for real but uncommon names.
  expect(JSON.stringify(nameRequest?.body?.['messages'])).toContain('markedly less common');
  expect(nameRequest?.body?.['chat_template_kwargs']).toEqual({ enable_thinking: false });
  expect(nameRequest?.body?.['reasoning_effort']).toBe('none');
  await rename.getByText('EVELYN STONE').click();
  await expect(editor).toContainText('EVELYN STONE');

  await runCommand('ai.openInconsistencies');
  const dialog = page.locator('.consistency-dialog');
  const panel = dialog.locator('.consistency-pane');
  await expect(dialog).toBeVisible();
  await expect(page.getByRole('tab', { name: 'AI', exact: true })).toHaveCount(0);
  await panel.getByRole('button', { name: 'Analyse' }).click();
  await expect(panel.locator('.consistency-running')).toBeVisible();
  await expect(panel.locator('.consistency-running')).toContainText('Elapsed time');
  await expect(panel.locator('.consistency-item')).toContainText('The object changes hands.');
  const inconsistencyRequest = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Analyse the whole screenplay'),
  );
  // Consistency analysis carries no task override: it follows the profile, which has
  // reasoning switched on above. Nothing asks for reasoning to be off, and the level was
  // already degraded away by the probe — so neither hint is on the wire.
  expect(inconsistencyRequest?.body?.['reasoning_effort']).toBeUndefined();
  expect(inconsistencyRequest?.body?.['chat_template_kwargs']).toBeUndefined();
  /*
   * Both filters carry a visible name.
   *
   * They were two unnamed choosers side by side. Once `ui/Select` stopped being a native
   * element, an unnamed chooser announced only its own current value — "All types, button" —
   * with nothing saying what it filtered. `getByLabel` is the assertion that fails if the
   * name is ever dropped again; `getByRole` on the group does the same for severity, which
   * is a segmented control rather than a chooser and so has no label element of its own.
   */
  await expect(panel.getByLabel('Kind')).toBeVisible();
  const severity = panel.getByRole('group', { name: 'Severity' });
  await expect(severity).toBeVisible();
  await expect(severity.getByRole('button')).toHaveCount(4);

  // Filtering to a severity the single finding does not carry empties the list, and coming
  // back restores it. A segmented control that only painted itself would pass neither.
  await expect(panel.locator('.consistency-item')).toHaveCount(1);
  await severity.getByRole('button', { name: 'Info' }).click();
  await expect(panel.locator('.consistency-item')).toHaveCount(0);
  await severity.getByRole('button', { name: 'All' }).click();
  await expect(panel.locator('.consistency-item')).toHaveCount(1);

  /*
   * The chooser inside the finding, addressed by its trigger rather than by `select`. The
   * stored value itself is asserted below, straight out of the companion file, so the
   * contract this used to check with `toHaveValue` is still checked — and now against disk
   * rather than against the control's own mirror of itself.
   */
  const statusChooser = panel.locator('.consistency-item .select-trigger');
  await chooseOption(page, statusChooser, 'Resolved');

  await panel.locator('.consistency-reference').click();
  await expect(page.locator('.cm-activeLine')).toContainText('INT. LAB - NIGHT');

  await expect
    .poll(async () => {
      const companion = `${screenplay}.appdata.json`;
      try {
        const data = JSON.parse(await readFile(companion, 'utf8')) as {
          inconsistencies?: { items?: Array<{ status?: string }> };
        };
        return data.inconsistencies?.items?.[0]?.status;
      } catch {
        return null;
      }
    })
    .toBe('resolved');
});

test('analyses a character’s voice, and keeps the finding in the companion file', async () => {
  requests = [];
  await runCommand('ai.openVoiceConsistency');
  const panel = page.locator('.consistency-dialog');
  await expect(panel).toBeVisible();
  await expect(panel.getByRole('heading', { name: 'Voice consistency' })).toBeVisible();

  // Nothing to show until a character is chosen — the analysis is per voice.
  await expect(panel.locator('.panel-placeholder')).toContainText('Choose a character');

  // Earlier tests in this file rename the character, so the name is read from the rail
  // rather than assumed: what matters is that speaking characters are offered at all.
  // The rail states three things the chooser it replaced could not, and the assertions
  // below are what keeps them: every speaking voice is listed, each carries its speech
  // count, and the one already analysed is marked as such.
  const voices = panel.locator('.voice-rail .rail-row');
  await expect(voices.first()).toBeVisible();
  const speaker = (await voices.first().locator('.rail-name').textContent())?.trim();
  expect(speaker).toBeTruthy();
  // The tag shows the bare number, as the mockup does; the unit lives in the accessible
  // name, so both are asserted — a tag that dropped the label would leave a screen reader
  // reading "18" with nothing saying 18 of what.
  await expect(voices.first().locator('.voice-speeches')).toHaveText(/^\d+$/);
  await expect(voices.first().locator('.voice-speeches')).toHaveAccessibleName(/\d+ speech/);
  // Busiest first — the order a writer wonders about a voice in. A rail that lost the sort
  // would still show every name, so the order is asserted rather than assumed.
  const speechCounts = await voices.locator('.voice-speeches').allInnerTexts();
  const counts = speechCounts.map((text) => Number.parseInt(text, 10));
  expect(counts).toEqual([...counts].sort((a, b) => b - a));

  await voices.first().click();
  await expect(voices.first()).toHaveAttribute('aria-current', 'true');

  await panel.getByRole('button', { name: 'Analyse this voice' }).click();
  const finding = panel.locator('.consistency-item');
  await expect(finding).toHaveCount(1);
  await expect(finding).toContainText('formal register');
  // The dot is the fact the panel always held and never showed: this voice has a report
  // waiting. It is asserted against the count of rows rather than against a second row,
  // because the screenplay this suite carries does not always have two speaking parts —
  // exactly one row is marked, and it is the one that was analysed.
  await expect(voices.first().locator('.voice-analysed')).toHaveClass(/is-analysed/);
  await expect(panel.locator('.voice-analysed.is-analysed')).toHaveCount(1);
  // The type label comes from the shared consistency namespace, and the guard in
  // parseInconsistencies must accept 'voice' or the finding never arrives at all.
  await expect(finding.locator('.consistency-item-heading strong')).toHaveText('Character voice');
  await expect(finding).toHaveClass(/severity-major/);

  const prompt = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Analyse how consistent'),
  );
  // The reader's language is stated explicitly, so a report never arrives in a language the
  // panel around it does not speak. The quotes are exempted in the same breath.
  const system = JSON.stringify(prompt?.body?.['messages']);
  expect(system).toContain('in English');
  expect(system).toContain('never translated');
  // The context is built for one character, each speech tagged with the scene it sits in.
  const sent = JSON.stringify(prompt?.body?.['messages']);
  expect(sent).toContain(speaker);
  // The scene number travels with the heading, so the model can quote a reference that
  // actually resolves instead of inventing a number.
  expect(sent).toContain('[1 · INT. LAB - NIGHT]');

  // Findings are keyed by character in the companion file, so each voice keeps its own.
  await expect
    .poll(async () => {
      const raw = await readFile(`${screenplay}.appdata.json`, 'utf8');
      const data = JSON.parse(raw) as {
        voiceConsistency?: Record<string, { items?: unknown[] }>;
      };
      return data.voiceConsistency?.[speaker ?? '']?.items?.length ?? 0;
    })
    .toBe(1);

  await panel.getByRole('button', { name: 'Close voice analysis' }).click();
  await expect(panel).toBeHidden();
});

test('asks for reports in the interface language, and never for rewrites', async () => {
  // The wiring, not the wording: a hardcoded locale would pass every unit test and still send
  // English instructions to a French reader.
  await page.evaluate(() => window.quantum.invoke('settings:patch', { language: 'fr' }));
  requests = [];

  await runCommand('ai.openVoiceConsistency');
  const panel = page.locator('.consistency-dialog');
  await expect(panel).toBeVisible();
  // Addressed by class, not by label: the interface is in French for the length of this test.
  const voices = panel.locator('.voice-rail .rail-row');
  await expect(voices.first()).toBeVisible();
  const speaker = (await voices.first().locator('.rail-name').textContent())?.trim();
  expect(speaker).toBeTruthy();
  // The count is translated too: "réplique(s)", not "speech(es)". It reads from the
  // accessible name, since the tag itself now shows the bare number. A rail that hardcoded
  // the English plural would pass every assertion above and fail this one.
  await expect(voices.first().locator('.voice-speeches')).toHaveAccessibleName(/\d+ réplique/);
  await voices.first().click();
  // Located by class, not by label: the interface is in French for the length of this test.
  await panel.locator('.button-primary').click();
  await expect(panel.locator('.consistency-item')).toHaveCount(1);

  const report = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Analyse how consistent'),
  );
  const reportSystem = JSON.stringify(report?.body?.['messages']);
  // The instructions stay English — one prose to maintain — while the answer is asked for in
  // the reader's language.
  expect(reportSystem).toContain('You analyse how consistent');
  expect(reportSystem).toContain('in French');
  expect(reportSystem).not.toContain('in English');
  await panel.locator('.panel-close').click();
  await expect(panel).toBeHidden();

  // And the case that separates this design from a naive translation: with the interface in
  // French, a rewrite must still defer to the language of the excerpt rather than be pinned to
  // either language — an English screenplay gets English variants under a French interface.
  const editor = page.locator('.cm-content');
  await editor.click();
  await page.getByText('SECRET_SCENE_M5').first().dblclick();
  await runCommand('ai.rewrite');
  const rewrite = page.locator('.rewrite-popover');
  await expect(rewrite).toBeVisible();
  await expect
    .poll(() =>
      requests.some(({ body }) =>
        JSON.stringify(body?.['messages']).includes('Rewrite the selected passage'),
      ),
    )
    .toBe(true);
  const rewriteRequest = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Rewrite the selected passage'),
  );
  const rewriteSystem = JSON.stringify(rewriteRequest?.body?.['messages']);
  expect(rewriteSystem).toContain('language of the excerpt');
  expect(rewriteSystem).not.toContain('in French');
  expect(rewriteSystem).not.toContain('in English');

  // Close by class, not by label: this test leaves the interface in French until the
  // last lines, so an English aria-label would miss. Escape alone used to miss too —
  // the popover does not keep focus — but the button always works.
  await rewrite.locator('.panel-close').click();
  await expect(rewrite).toBeHidden();
  await page.evaluate(() => window.quantum.invoke('settings:patch', { language: 'en' }));
  await expect(page.locator('.statusbar')).toContainText('scene');
});

test('measures literal repetition without a request, then asks about structure', async () => {
  requests = [];
  // A screenplay with one deliberate tic: the same line, twice, in two mouths.
  const editor = page.locator('.cm-content');
  await editor.click();
  await page.keyboard.press('ControlOrMeta+a');
  await page.keyboard.insertText(
    'INT. LAB - NIGHT\n\nALICE\nWe never talk about the second door.\n\n' +
      'EXT. STREET - DAY\n\nBORIS\nWe never talk about the second door.\n',
  );
  await expect(editor).toContainText('BORIS');

  await runCommand('ai.openRepetitions');
  const panel = page.locator('.consistency-dialog');
  await expect(panel).toBeVisible();

  // The literal half is computed from the AST, so it is there before any request is made.
  const finding = panel.locator('.repetition-item');
  await expect(finding).toHaveCount(1);
  await expect(finding.locator('strong')).toHaveText('we never talk about the second door');
  // Two mouths, so it reads as the writer's formula rather than a character's signature.
  await expect(finding.locator('.repetition-badge')).toHaveClass(/is-spread/);
  expect(requests).toHaveLength(0);
  // Default tab is the textual reading; structural CTA must not share that panel.
  await expect(panel.getByRole('tab', { name: 'Text repetitions' })).toHaveAttribute(
    'aria-selected',
    'true',
  );
  await expect(panel.locator('#repetition-panel-text')).toBeVisible();
  await expect(panel.locator('#repetition-panel-structural')).toBeHidden();
  await expect(panel.getByRole('button', { name: 'Look for structural repetition' })).toHaveCount(
    0,
  );

  // Each occurrence takes the editor to the block it sits in.
  await finding.getByRole('button', { name: /places it appears/ }).click();
  await expect(panel.locator('.repetition-occurrences li')).toHaveCount(2);

  // The structural half is a judgement, so it is asked for explicitly — on its own tab.
  await panel.getByRole('tab', { name: 'Structural repetitions' }).click();
  await expect(panel.locator('#repetition-panel-structural')).toBeVisible();
  await expect(panel.locator('#repetition-panel-text')).toBeHidden();
  await expect(panel.locator('.repetition-item:visible')).toHaveCount(0);
  await expect(panel.locator('.repetition-structural-empty')).toContainText('has not been run');
  await panel.getByRole('button', { name: 'Look for structural repetition' }).click();
  const structural = panel.locator('.repetition-structural .consistency-item');
  await expect(structural).toHaveCount(1);
  await expect(structural).toContainText('same threat');
  // 'repetition' has to be in both runtime guards, or the finding never arrives.
  await expect(structural.locator('.consistency-item-heading strong')).toHaveText(
    'Narrative repetition',
  );

  const prompt = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Find the structural repetitions'),
  );
  // The model reads a one-line digest per scene, not the screenplay.
  const sent = JSON.stringify(prompt?.body?.['messages']);
  expect(sent).toContain('INT. LAB - NIGHT');
  expect(sent).not.toContain('second door');

  // Findings and the textual filter survive a round-trip through the other tab.
  await panel.getByRole('tab', { name: 'Text repetitions' }).click();
  await expect(panel.locator('.repetition-item:visible')).toHaveCount(1);
  await panel.getByRole('tab', { name: 'Structural repetitions' }).click();
  await expect(structural).toBeVisible();
  await expect(structural).toHaveCount(1);

  await expect
    .poll(async () => {
      const raw = await readFile(`${screenplay}.appdata.json`, 'utf8');
      const data = JSON.parse(raw) as { repetitions?: { items?: Array<{ type?: string }> } };
      return data.repetitions?.items?.[0]?.type;
    })
    .toBe('repetition');

  await panel.getByRole('button', { name: 'Close repetition analysis' }).click();
  await expect(panel).toBeHidden();
});

test('drafts a bible sheet into the empty fields only', async () => {
  requests = [];
  await runCommand('file.bible');
  const dialog = page.locator('.bible-dialog');
  await expect(dialog).toBeVisible();

  // Earlier tests in this file rename the character, so the sheet is named after what the
  // screenplay says by now.
  await chooseOption(page, chooser(dialog, 'Kind of sheet'), 'Character');
  // The repetition test rewrote the document; ALICE is who it holds now.
  await dialog.getByLabel('Name of the new sheet').fill('ALICE');
  await dialog.getByRole('button', { name: 'New sheet' }).click();
  await expect(dialog.locator('.rail-row')).toHaveCount(1);

  // The author writes one field themselves before asking for a draft.
  const wants = dialog.getByLabel('What they want');
  await wants.fill('CE QUE L’AUTEUR A ÉCRIT');
  await dialog.getByLabel('Role in the story').click();

  await dialog.getByRole('button', { name: 'Draft the empty fields' }).click();
  await expect(dialog.getByLabel('Role in the story')).toHaveValue(/Ingénieure système/);
  // The author always wins: their own sentence is untouched.
  await expect(wants).toHaveValue('CE QUE L’AUTEUR A ÉCRIT');
  // A field the model returned empty stays empty rather than storing a blank.
  await expect(dialog.getByLabel('What they fear')).toHaveValue('');
  await expect(dialog.locator('.bible-drafted-note')).toBeVisible();

  const prompt = requests.find(({ body }) =>
    JSON.stringify(body?.['messages']).includes('Draft the bible sheet for'),
  );
  // Extraction, not reasoning: thinking first is what made this time out on a local model.
  expect(prompt?.body?.['reasoning_effort']).toBe('none');
  // The sheet is drafted from the character's own scenes, tagged with their numbers.
  expect(JSON.stringify(prompt?.body?.['messages'])).toContain('[1 · INT. LAB - NIGHT]');

  // An invented key never reaches the author's file.
  await expect
    .poll(async () => {
      const raw = await readFile(`${screenplay}.bible.json`, 'utf8');
      return raw.includes('invented');
    })
    .toBe(false);

  await dialog.getByRole('button', { name: 'Close', exact: true }).click();
});

test('retries a Mistral-style 422 response without non-standard parameters', async () => {
  requests = [];
  const result = await page.evaluate(async () => {
    const config = await window.quantum.invoke('ai:config:get', undefined);
    return new Promise<{ content: string; error: string | null }>((resolve) => {
      const requestId = 'mistral-422';
      let content = '';
      const cleanups: Array<() => void> = [];
      const finish = (error: string | null) => {
        cleanups.forEach((cleanup) => cleanup());
        resolve({ content, error });
      };
      cleanups.push(
        window.quantum.on('ai:chunk', (event) => {
          if (event.requestId === requestId) content += event.chunk;
        }),
        window.quantum.on('ai:done', (event) => {
          if (event.requestId === requestId) finish(null);
        }),
        window.quantum.on('ai:error', (event) => {
          if (event.requestId === requestId) finish(event.message);
        }),
      );
      void window.quantum.invoke('ai:chat:start', {
        requestId,
        profileId: config.activeProfileId,
        mode: 'creative',
        reasoning: 'disabled',
        systemPrompt: 'Plain text only.',
        messages: [{ role: 'user', content: 'MISTRAL_422_COMPATIBILITY' }],
      });
    });
  });

  expect(result).toEqual({ content: 'Mistral compatible response', error: null });
  const attempts = requests.filter(({ body }) =>
    JSON.stringify(body?.['messages']).includes('MISTRAL_422_COMPATIBILITY'),
  );
  expect(attempts).toHaveLength(2);
  expect(attempts[0]?.body?.['chat_template_kwargs']).toEqual({ enable_thinking: false });
  expect(attempts[0]?.body?.['reasoning_effort']).toBe('none');
  expect(attempts[1]?.body?.['chat_template_kwargs']).toBeUndefined();
  expect(attempts[1]?.body?.['reasoning_effort']).toBeUndefined();
  expect(JSON.stringify(attempts[1]?.body?.['messages'])).toContain('/no_think');
});

/**
 * These run last: each iteration repoints the active profile at another provider, and the
 * base URL deliberately stays on the local server (switching provider only re-targets a
 * URL still holding the previous provider's default).
 */
test('speaks the Anthropic protocol, degrading temperature and remembering it', async () => {
  requests = [];
  await runCommand('ai.openSettings');
  const dialog = page.locator('.ai-settings-dialog');
  await expect(dialog).toBeVisible();
  await chooseOption(page, chooser(dialog, 'Provider'), 'Anthropic (Claude)');
  await expect(dialog.getByLabel('Base URL')).toHaveValue(baseUrl);

  await dialog.getByRole('button', { name: 'List models' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('1 models found');
  await dialog.getByRole('radio', { name: 'claude-test-model' }).check();
  await dialog.getByRole('button', { name: 'Test connection' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('Connection successful');

  // The probe is rejected over `temperature`, then retried without it.
  const probes = requests.filter(
    ({ path, body }) => path === '/v1/messages' && body?.['stream'] === false,
  );
  expect(probes).toHaveLength(2);
  expect(probes[0]?.body?.['temperature']).toBe(0);
  expect(probes[1]?.body?.['temperature']).toBeUndefined();
  expect(probes[0]?.apiKeyHeader).toBe('SECRET_API_KEY_M5');
  expect(probes[0]?.anthropicVersion).toBe('2023-06-01');
  expect(probes[0]?.authorization).toBeUndefined();

  await dialog.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(dialog).toBeHidden();

  requests = [];
  const answer = await collectAnswer('Anthropic native check', 'anthropic-native');
  expect(answer).toEqual({ content: 'Claude native answer', error: null, reasoning: true });

  const chats = requests.filter(
    ({ path, body }) => path === '/v1/messages' && body?.['stream'] === true,
  );
  // A single attempt: the rejection observed during the probe is memoised per model.
  expect(chats).toHaveLength(1);
  expect(chats[0]?.body?.['temperature']).toBeUndefined();
  expect(chats[0]?.body?.['system']).toBe('Plain text only.');
  expect(chats[0]?.body?.['max_tokens']).toBeDefined();
  expect(chats[0]?.body?.['thinking']).toEqual({ type: 'adaptive' });
  // The depth chosen in the dialog travels in `output_config`, never as a token budget.
  expect(chats[0]?.body?.['output_config']).toEqual({ effort: 'high' });
});

test('speaks the native Gemini protocol', async () => {
  requests = [];
  await runCommand('ai.openSettings');
  const dialog = page.locator('.ai-settings-dialog');
  await expect(dialog).toBeVisible();
  await chooseOption(page, chooser(dialog, 'Provider'), 'Google (Gemini)');
  await expect(dialog.getByLabel('Base URL')).toHaveValue(baseUrl);

  await dialog.getByRole('button', { name: 'List models' }).click();
  // The embedding-only model is filtered out.
  await expect(dialog.locator('.ai-feedback')).toContainText('2 models found');
  await dialog.getByRole('radio', { name: 'gemini-test-pro' }).check();
  await dialog.getByRole('button', { name: 'Test connection' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('gemini-test-pro-001');
  await dialog.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(dialog).toBeHidden();

  requests = [];
  const answer = await collectAnswer('Gemini native check', 'google-native');
  // Gemini is not asked for its thoughts, so the reasoning indicator stays silent.
  expect(answer).toEqual({ content: 'Gemini native answer', error: null, reasoning: false });

  const chat = requests.find(({ path }) => path.includes(':streamGenerateContent'));
  expect(chat?.path).toBe('/v1beta/models/gemini-test-pro:streamGenerateContent?alt=sse');
  expect(chat?.googleKeyHeader).toBe('SECRET_API_KEY_M5');
  expect(chat?.authorization).toBeUndefined();
  expect(chat?.body?.['systemInstruction']).toEqual({ parts: [{ text: 'Plain text only.' }] });
  expect(chat?.body?.['contents']).toEqual([
    { role: 'user', parts: [{ text: 'Gemini native check' }] },
  ]);
  expect(chat?.body?.['generationConfig']).toMatchObject({
    temperature: 0.2,
    // Gemini grades thinking by budget, so the "high" depth is a number here.
    thinkingConfig: { thinkingBudget: 24_576 },
  });
});

test('speaks the native Ollama protocol over newline-delimited JSON', async () => {
  requests = [];
  await runCommand('ai.openSettings');
  const dialog = page.locator('.ai-settings-dialog');
  await expect(dialog).toBeVisible();
  await chooseOption(page, chooser(dialog, 'Provider'), 'Ollama (local)');
  await expect(dialog.getByLabel('API key (optional)')).toBeVisible();

  await dialog.getByRole('button', { name: 'List models' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('1 models found');
  // Installed models come from the native tags endpoint, not from /v1/models.
  expect(requests.some(({ path }) => path === '/api/tags')).toBe(true);
  await dialog.getByRole('radio', { name: 'ollama-test:8b' }).check();
  await dialog.getByRole('button', { name: 'Test connection' }).click();
  await expect(dialog.locator('.ai-feedback')).toContainText('ollama-test:8b');
  await dialog.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(dialog).toBeHidden();

  requests = [];
  const answer = await collectAnswer('Ollama native check', 'ollama-native');
  expect(answer).toEqual({ content: 'Ollama native answer', error: null, reasoning: true });

  const chat = requests.find(({ path, body }) => path === '/api/chat' && body?.['stream'] === true);
  // Ollama takes the depth as a level string rather than a bare boolean.
  expect(chat?.body?.['think']).toBe('high');
  expect(chat?.body?.['options']).toMatchObject({ temperature: 0.2 });
  expect(chat?.body?.['messages']).toEqual([
    { role: 'system', content: 'Plain text only.' },
    { role: 'user', content: 'Ollama native check' },
  ]);
});

/**
 * Invariant I5, the half no other assertion covers: the chooser is fully operable without a
 * pointer.
 *
 * Not one mouse event is issued. `focus()` is a programmatic focus, not a click, and every
 * subsequent step is a key — so a chooser that only responded to pointer events, or that
 * opened on a key but committed on a click, fails here. The listbox is also required to close
 * on Escape without committing, which is the case a "press Enter and see if it changed" test
 * would miss.
 */
test('drives a chooser with the keyboard alone', async () => {
  await runCommand('ai.openSettings');
  const dialog = page.locator('.ai-settings-dialog');
  await expect(dialog).toBeVisible();

  const provider = chooser(dialog, 'Provider');
  await expect(provider).toHaveText('Ollama (local)');

  const list = page.getByRole('listbox');
  /*
   * Opens the chooser and waits for the list.
   *
   * The wait on the trigger regaining focus is not padding: closing the list restores focus
   * asynchronously, so a key pressed the instant the list disappears can land on nothing at
   * all. It is also the assertion that dismissing a chooser hands the keyboard back.
   */
  const open = async () => {
    await expect(provider).toBeFocused();
    await page.keyboard.press('Enter');
    await expect(list).toBeVisible();
  };

  // Escape leaves the value alone: a dismissed chooser has not chosen anything.
  await provider.focus();
  await open();
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Escape');
  await expect(list).toBeHidden();
  await expect(provider).toHaveText('Ollama (local)');

  // Home goes to the first row, and Enter commits it.
  await open();
  await page.keyboard.press('Home');
  await page.keyboard.press('Enter');
  await expect(list).toBeHidden();
  await expect(provider).toHaveText('OpenAI');

  // Down from the first row lands on the second, whatever the list's length.
  await open();
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Enter');
  await expect(list).toBeHidden();
  await expect(provider).toHaveText('Anthropic (Claude)');

  // End goes to the last row.
  await open();
  await page.keyboard.press('End');
  await page.keyboard.press('Enter');
  await expect(list).toBeHidden();
  await expect(provider).toHaveText('Mistral');

  // Typeahead: the listbox pattern's own affordance, and the reason this is a library
  // listbox rather than a div with a click handler.
  await open();
  await page.keyboard.type('Google');
  await page.keyboard.press('Enter');
  await expect(list).toBeHidden();
  await expect(provider).toHaveText('Google (Gemini)');

  await chooseOption(page, provider, 'Ollama (local)');
  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
});

/**
 * Invariants I2, I3 and I4 for the tool-class chassis.
 *
 * The window is deliberately shortened to 600px before the popover opens. The placement
 * this replaces was `Math.min(window.innerHeight - 520, …)`, which in a 600px window puts
 * the top edge at 80px and the 440px-tall popover's bottom edge at 520px — inside, but only
 * because the content happened to be shorter than the constant. Any content taller than
 * 520px broke it. The assertions below are about the rendered box, so an implementation
 * that guesses a height cannot satisfy them.
 */
test('keeps a tool popover inside a short window, through drag, resize and reopen', async () => {
  /*
   * Two different numbers, deliberately.
   *
   * `MARGIN` is the containment floor invariant I2 states — "inside the viewport with a ≥8px
   * margin". Every containment assertion uses it, so the test does not become an assertion
   * about the implementation's taste.
   *
   * `CLAMP` is the margin the chassis actually keeps, from mockup 007 and from
   * `VIEWPORT_MARGIN` in `ui/toolPopoverPosition.ts`. Only the "where did it land" assertions
   * use it, because a corner has to be a specific place for "it moved" to be distinguishable
   * from "it never moved".
   */
  const MARGIN = 8;
  const CLAMP = 16;
  /** Shrinks the window and waits until the renderer has observed the new height. */
  const shrinkWindow = async (width: number, height: number) => {
    await app.evaluate(
      ({ BrowserWindow }, size) => {
        BrowserWindow.getAllWindows()[0]?.setContentSize(size.width, size.height);
      },
      { width, height },
    );
    await expect
      .poll(async () => (await page.evaluate(() => window.innerHeight)) <= height + 1)
      .toBe(true);
  };
  const viewport = () => page.evaluate(() => ({ width: innerWidth, height: innerHeight }));
  const popover = page.locator('.rewrite-popover');
  const handle = popover.locator('.tool-popover-drag');

  const assertContained = async (what: string) => {
    const box = await popover.boundingBox();
    const view = await viewport();
    expect(box, `${what}: popover has no box`).not.toBeNull();
    if (!box) return;
    expect(box.x, `${what}: left edge`).toBeGreaterThanOrEqual(MARGIN);
    expect(box.y, `${what}: top edge`).toBeGreaterThanOrEqual(MARGIN);
    expect(box.x + box.width, `${what}: right edge`).toBeLessThanOrEqual(view.width - MARGIN);
    expect(box.y + box.height, `${what}: bottom edge`).toBeLessThanOrEqual(view.height - MARGIN);
  };

  /*
   * Its own screenplay. Earlier specs in this serial file replace the document wholesale, so
   * a phrase from the fixture is not there by the time this runs.
   */
  const editor = page.locator('.cm-content');
  const openRewrite = async () => {
    await editor.click();
    await page.getByText('TELEMETRY_PHRASE').first().dblclick();
    await runCommand('ai.rewrite');
    await expect(popover).toBeVisible();
  };

  const original = await viewport();
  try {
    await shrinkWindow(1000, 600);
    await editor.click();
    await page.keyboard.press('ControlOrMeta+a');
    await page.keyboard.insertText(
      'INT. INSIDE THE TELEMETRY - NIGHT\n\nNARRATOR\nI ended up in the TELEMETRY_PHRASE without ever meaning to.\n',
    );
    await expect(editor).toContainText('TELEMETRY_PHRASE');

    await openRewrite();
    await assertContained('on open');

    // I3 — the phrase the tool operates on is inside the popover, not merely behind it, and
    // it is shown in the sentence it came from.
    const strip = popover.locator('.tool-popover-source');
    await expect(strip).toContainText('TELEMETRY_PHRASE');
    await expect(strip.locator('b')).toHaveText('TELEMETRY_PHRASE');
    await expect(strip).toContainText('without ever meaning to');

    /*
     * I2 under pointer drag.
     *
     * Each throw asserts where the box *landed*, not merely that it is still inside. The box
     * is already contained before the loop starts, so a popover whose pointer drag is inert —
     * `moveProps` not spread, `onMove` never firing — satisfies containment at every step
     * without moving a pixel. The corner it is thrown at is the corner it has to end up in.
     */
    const view = await viewport();
    const far = (box: { width: number; height: number }) => ({
      x: view.width - box.width - CLAMP,
      y: view.height - box.height - CLAMP,
    });
    const targets = [
      { x: -600, y: -600, name: 'top left', corner: () => ({ x: CLAMP, y: CLAMP }) },
      {
        x: view.width + 600,
        y: -600,
        name: 'top right',
        corner: (box: { width: number; height: number }) => ({ x: far(box).x, y: CLAMP }),
      },
      {
        x: -600,
        y: view.height + 600,
        name: 'bottom left',
        corner: (box: { width: number; height: number }) => ({ x: CLAMP, y: far(box).y }),
      },
      {
        x: view.width + 600,
        y: view.height + 600,
        name: 'bottom right',
        corner: (box: { width: number; height: number }) => far(box),
      },
    ];
    for (const target of targets) {
      const grip = await handle.boundingBox();
      expect(grip).not.toBeNull();
      if (!grip) return;
      await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2);
      await page.mouse.down();
      await page.mouse.move(target.x, target.y, { steps: 8 });
      await page.mouse.up();
      await assertContained(`after dragging toward ${target.name}`);
      const landed = await popover.boundingBox();
      expect(landed).not.toBeNull();
      if (!landed) return;
      const wanted = target.corner(landed);
      expect(Math.round(landed.x), `${target.name}: left edge`).toBe(Math.round(wanted.x));
      expect(Math.round(landed.y), `${target.name}: top edge`).toBe(Math.round(wanted.y));
    }

    // The drag handle is keyboard-operable, which is the whole reason the chassis uses
    // react-aria's useMove rather than a hand-rolled pointer listener.
    const beforeKeys = await popover.boundingBox();
    await handle.focus();
    await page.keyboard.press('ArrowLeft');
    await page.keyboard.press('ArrowUp');
    const afterKeys = await popover.boundingBox();
    expect(beforeKeys).not.toBeNull();
    expect(afterKeys).not.toBeNull();
    if (!beforeKeys || !afterKeys) return;
    expect(afterKeys.x).toBeLessThan(beforeKeys.x);
    expect(afterKeys.y).toBeLessThan(beforeKeys.y);
    await assertContained('after arrow keys');

    /*
     * I2 under resize, one handle at a time.
     *
     * The three handles map to three different edges in the chassis, and nothing else in the
     * suite distinguishes them: an implementation that passed `corner` for all three, or that
     * swapped `right` and `bottom`, or that left two of them unwired, would satisfy a
     * containment-only assertion. So each handle is pulled on its own and the axis it is *not*
     * supposed to move is required not to move.
     */
    const drag = async (from: { x: number; y: number }, to: { x: number; y: number }) => {
      await page.mouse.move(from.x, from.y);
      await page.mouse.down();
      await page.mouse.move(to.x, to.y, { steps: 8 });
      await page.mouse.up();
    };
    const centreOf = async (selector: string) => {
      const box = await popover.locator(selector).boundingBox();
      expect(box, selector).not.toBeNull();
      return box === null
        ? { x: 0, y: 0 }
        : { x: box.x + box.width / 2, y: box.y + box.height / 2 };
    };

    // Back to a corner with room in both directions, so a resize has somewhere to grow.
    const grip = await handle.boundingBox();
    expect(grip).not.toBeNull();
    if (!grip) return;
    await drag({ x: grip.x + grip.width / 2, y: grip.y + grip.height / 2 }, { x: -600, y: -600 });

    const rightBefore = await popover.boundingBox();
    await drag(await centreOf('.tool-popover-resize-right'), {
      x: view.width + 800,
      y: (rightBefore?.y ?? 0) + 40,
    });
    const rightAfter = await popover.boundingBox();
    expect(rightBefore).not.toBeNull();
    expect(rightAfter).not.toBeNull();
    if (!rightBefore || !rightAfter) return;
    expect(rightAfter.width, 'right edge grows the width').toBeGreaterThan(rightBefore.width);
    expect(Math.round(rightAfter.height), 'right edge leaves the height alone').toBe(
      Math.round(rightBefore.height),
    );
    await assertContained('after resizing from the right edge');

    const bottomBefore = await popover.boundingBox();
    await drag(await centreOf('.tool-popover-resize-bottom'), {
      x: (bottomBefore?.x ?? 0) + 40,
      y: view.height + 800,
    });
    const bottomAfter = await popover.boundingBox();
    expect(bottomBefore).not.toBeNull();
    expect(bottomAfter).not.toBeNull();
    if (!bottomBefore || !bottomAfter) return;
    expect(bottomAfter.height, 'bottom edge grows the height').toBeGreaterThan(bottomBefore.height);
    expect(Math.round(bottomAfter.width), 'bottom edge leaves the width alone').toBe(
      Math.round(bottomBefore.width),
    );
    await assertContained('after resizing from the bottom edge');

    // The corner shrinks both, so it cannot pass by doing nothing after the two edges above
    // have already grown the box to the far margins.
    const cornerBefore = await popover.boundingBox();
    await drag(await centreOf('.tool-popover-resize-corner'), {
      x: (cornerBefore?.x ?? 0) + 380,
      y: (cornerBefore?.y ?? 0) + 260,
    });
    const cornerAfter = await popover.boundingBox();
    expect(cornerBefore).not.toBeNull();
    expect(cornerAfter).not.toBeNull();
    if (!cornerBefore || !cornerAfter) return;
    expect(cornerAfter.width, 'corner shrinks the width').toBeLessThan(cornerBefore.width);
    expect(cornerAfter.height, 'corner shrinks the height').toBeLessThan(cornerBefore.height);
    await assertContained('after resizing from the corner');

    /*
     * I2 after a *window* resize, with the popover open.
     *
     * This is the only ordering that exercises the chassis's `resize` listener: shrinking the
     * window while nothing is on screen only ever tests the opening placement. The popover is
     * first thrown into the bottom-right corner so that the shrink is guaranteed to cut it.
     */
    const bottomRight = await handle.boundingBox();
    expect(bottomRight).not.toBeNull();
    if (!bottomRight) return;
    await drag(
      { x: bottomRight.x + bottomRight.width / 2, y: bottomRight.y + bottomRight.height / 2 },
      { x: view.width + 600, y: view.height + 600 },
    );
    const beforeShrink = await popover.boundingBox();
    expect(beforeShrink).not.toBeNull();
    if (!beforeShrink) return;
    await shrinkWindow(920, 570);
    await expect(popover).toBeVisible();
    await assertContained('after the window shrank under an open popover');
    const afterShrink = await popover.boundingBox();
    expect(afterShrink).not.toBeNull();
    if (!afterShrink) return;
    // Not merely contained: it had to be pulled back, because it was at the old far margin.
    expect(afterShrink.y).toBeLessThan(beforeShrink.y);

    // I4 — pinning keeps the placement for the next opening of this tool, and only of this
    // tool. Unpinned, the popover goes back to following the selection.
    const pin = popover.getByRole('button', { name: 'Keep this position for next time' });
    await expect(pin).toHaveAttribute('aria-pressed', 'false');
    await handle.focus();
    await page.keyboard.press('ArrowUp');
    await page.keyboard.press('ArrowUp');
    await pin.click();
    await expect(pin).toHaveAttribute('aria-pressed', 'true');
    const pinnedBox = await popover.boundingBox();
    expect(pinnedBox).not.toBeNull();
    if (!pinnedBox) return;

    /*
     * The placement reaches disk on a short trailing delay, so a held arrow key is not one
     * write per repeat. Waiting on the file rather than on a timeout also makes this the
     * witness that the position really is persisted rather than merely held in memory.
     */
    const settingsFile = join(userData, 'settings.json');
    const storedPositions = async (): Promise<Record<string, { x: number; y: number }> | null> => {
      try {
        const data = JSON.parse(await readFile(settingsFile, 'utf8')) as {
          settings?: { toolPopoverPositions?: Record<string, { x: number; y: number }> };
        };
        return data.settings?.toolPopoverPositions ?? null;
      } catch {
        return null;
      }
    };
    await expect
      .poll(async () => (await storedPositions())?.['rewrite']?.x ?? null)
      .toBe(Math.round(pinnedBox.x));
    // Per-tool, as I4 requires: pinning the rewrite popover said nothing about any other tool.
    expect(Object.keys((await storedPositions()) ?? {})).toEqual(['rewrite']);

    await page.keyboard.press('Escape');
    await expect(popover).toBeHidden();
    await openRewrite();
    const reopened = await popover.boundingBox();
    expect(reopened).not.toBeNull();
    if (!reopened) return;
    expect(Math.round(reopened.x)).toBe(Math.round(pinnedBox.x));
    expect(Math.round(reopened.y)).toBe(Math.round(pinnedBox.y));
    await expect(
      popover.getByRole('button', { name: 'Keep this position for next time' }),
    ).toHaveAttribute('aria-pressed', 'true');

    /*
     * I4 yields to I2: a placement kept in a 1000px-wide window must not open off-screen in
     * an 880px one. 880×560 is the smallest the main window permits (`minWidth`/`minHeight`
     * in `src/main/index.ts`), so it is the strongest form of this case the app can be put
     * into — the pinned left edge of ~452 has no room at all for a 520px-wide popover.
     */
    await page.keyboard.press('Escape');
    await expect(popover).toBeHidden();
    await shrinkWindow(880, 560);
    await openRewrite();
    await assertContained('reopened in a smaller window');
    const clamped = await popover.boundingBox();
    expect(clamped).not.toBeNull();
    if (!clamped) return;
    // Not merely inside: the stored left edge was actually overridden.
    expect(Math.round(clamped.x)).toBeLessThan(Math.round(pinnedBox.x));

    /*
     * Unpinning, and closing straight afterwards.
     *
     * The close is the point. The write is debounced, and cancelling it on unmount instead of
     * flushing it meant this exact sequence — one click, one Escape — discarded the unpin and
     * left the tool reopening at a position the author had abandoned. Only an assertion on
     * disk *after* the popover is gone can see that.
     */
    await popover.getByRole('button', { name: 'Keep this position for next time' }).click();
    await page.keyboard.press('Escape');
    await expect(popover).toBeHidden();
    await expect.poll(async () => (await storedPositions())?.['rewrite'] ?? null).toBeNull();

    // And the tool follows the selection again rather than the position it used to keep.
    await openRewrite();
    await assertContained('reopened unpinned');
    await expect(
      popover.getByRole('button', { name: 'Keep this position for next time' }),
    ).toHaveAttribute('aria-pressed', 'false');
    await page.keyboard.press('Escape');
    await expect(popover).toBeHidden();
  } finally {
    // Best effort: the platform may refuse to grow the window back past its work area, and
    // this spec is the last in the file, so a residual size cannot affect another test.
    await app.evaluate(({ BrowserWindow }, size) => {
      BrowserWindow.getAllWindows()[0]?.setContentSize(size.width, size.height);
    }, original);
  }
});

/**
 * Invariant I4's "per-tool" clause, under the only conditions that can break it.
 *
 * `settings:patch` replaces the whole `toolPopoverPositions` object, so a writer has to send the
 * other tools' entries back along with its own. The renderer's copy of the settings is refreshed
 * by a broadcast that arrives *after* a patch resolves, so two tools pinned closer together than
 * that round trip would both build their patch from the same stale record and the second would
 * silently drop the first. Both tool popovers can be mounted at once, so this is reachable by
 * hand, not only in theory.
 *
 * The assertion is therefore that the record holds *both* keys. A last-write-wins implementation
 * leaves exactly one.
 */
test('two tools pinned at once each keep their own position', async () => {
  const settingsFile = join(userData, 'settings.json');
  const storedPositions = async (): Promise<Record<string, unknown> | null> => {
    try {
      const data = JSON.parse(await readFile(settingsFile, 'utf8')) as {
        settings?: { toolPopoverPositions?: Record<string, unknown> };
      };
      return data.settings?.toolPopoverPositions ?? null;
    } catch {
      return null;
    }
  };
  const pinOf = (surface: string) =>
    page.locator(surface).getByRole('button', { name: 'Keep this position for next time' });

  const editor = page.locator('.cm-content');
  await editor.click();
  await page.keyboard.press('ControlOrMeta+a');
  await page.keyboard.insertText(
    'INT. TWO TOOLS - DAY\n\nNARRATOR\nPIN_TOKEN sits in this line.\n',
  );
  await expect(editor).toContainText('PIN_TOKEN');

  // Both surfaces open together: nothing closes one when the other appears.
  await editor.click();
  await page.getByText('PIN_TOKEN').first().dblclick();
  await runCommand('ai.rewrite');
  await expect(page.locator('.rewrite-popover')).toBeVisible();
  await page
    .locator('.cm-line')
    .filter({ hasText: /^NARRATOR$/ })
    .first()
    .click();
  await runCommand('ai.renameCharacter');
  await expect(page.locator('.character-name-popover')).toBeVisible();

  /*
   * Both pins in one task, not two round trips.
   *
   * Two `click()` calls are ~100ms apart, which is longer than the patch takes to resolve and
   * broadcast on a fast machine — so the second writer would read an already-refreshed record
   * and the race would not reproduce. Dispatched together, both debounce timers are scheduled in
   * the same tick and fire in the same tick, which is the case a stale read actually loses.
   */
  await page.evaluate(() => {
    for (const pin of document.querySelectorAll<HTMLButtonElement>('.tool-popover-pin')) {
      pin.click();
    }
  });
  await expect(pinOf('.character-name-popover')).toHaveAttribute('aria-pressed', 'true');
  await expect(pinOf('.rewrite-popover:not(.character-name-popover)')).toHaveAttribute(
    'aria-pressed',
    'true',
  );

  await expect
    .poll(async () => Object.keys((await storedPositions()) ?? {}).sort())
    .toEqual(['characterName', 'rewrite']);

  // And unpinning one leaves the other alone.
  await pinOf('.character-name-popover').click();
  await expect.poll(async () => Object.keys((await storedPositions()) ?? {})).toEqual(['rewrite']);
  await pinOf('.rewrite-popover:not(.character-name-popover)').click();
  await page.keyboard.press('Escape');
  await expect(page.locator('.rewrite-popover')).toBeHidden();
  await expect.poll(async () => await storedPositions()).toBeNull();
});
