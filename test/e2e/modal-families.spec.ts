import { mkdtemp, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { _electron as electron } from '@playwright/test';
import type { ElectronApplication, Page } from '@playwright/test';
import { expect, test } from '@playwright/test';
import { openTrustedScreenplays } from './helpers/open.js';

/**
 * Invariants I1 and I7, in the rendered application.
 *
 * I1 — every surface is either settings-class (scrimmed, `aria-modal="true"`, fixed) or
 * tool-class (unscrimmed, `aria-modal="false"`, movable). Nothing is both, and nothing is
 * neither. The unit test beside this one proves the choice is made by which chassis a module
 * imports; this one proves the attribute and the scrim really land on the surface.
 *
 * I7 — `Dialog` renders its children as *direct* children of the surface. Twenty-four rules
 * in the stylesheet address these dialogs through the child combinator and two of them are
 * three-row grids, so a single wrapper `<div>` would collapse every dialog at once — silently,
 * because a child-combinator rule that stops matching does not error. Each assertion below
 * uses the child combinator itself, so a wrapper turns the count from 1 into 0.
 */

test.describe.configure({ mode: 'serial' });

let app: ElectronApplication;
let page: Page;
let userData: string;
let screenplay: string;

const SOURCE = `Title: Families

INT. LABORATORY - NIGHT

ALICE watches the servers hum. She says the same line twice.

ALICE
FAMILIES_TOKEN stays put.

EXT. STREET - DAY

BORIS
FAMILIES_TOKEN stays put.
`;

async function runCommand(command: string): Promise<void> {
  await app.evaluate(async ({ BrowserWindow }, name) => {
    BrowserWindow.getAllWindows()[0]?.webContents.send('menu:command', { command: name });
  }, command);
}

test.beforeAll(async () => {
  userData = await mkdtemp(join(tmpdir(), 'fountain-studio-families-'));
  screenplay = join(userData, 'families.fountain');
  await writeFile(screenplay, SOURCE, 'utf8');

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
  await expect(page.locator('.cm-content')).toContainText('FAMILIES_TOKEN');
});

test.afterAll(async () => {
  if (app) {
    await app.evaluate(({ dialog }) => {
      dialog.showMessageBox = async () => ({ response: 1, checkboxChecked: false });
    });
    await app.close();
  }
});

/**
 * The seven settings-class surfaces, each with the command that opens it, its own class, and
 * the element the stylesheet expects to find as a direct child of that class.
 */
const SETTINGS: ReadonlyArray<{ name: string; command: string; surface: string; child: string }> = [
  {
    name: 'PDF export',
    command: 'file.exportPdf',
    surface: '.pdf-dialog',
    child: '.pdf-dialog-body',
  },
  {
    name: 'AI settings',
    command: 'ai.openSettings',
    surface: '.ai-settings-dialog',
    child: '.ai-settings-layout',
  },
  {
    name: 'inconsistencies',
    command: 'ai.openInconsistencies',
    surface: '.consistency-dialog',
    child: '.consistency-pane',
  },
  {
    name: 'voice consistency',
    command: 'ai.openVoiceConsistency',
    surface: '.consistency-dialog',
    child: '.consistency-pane',
  },
  {
    name: 'narrative repetition',
    command: 'ai.openRepetitions',
    surface: '.consistency-dialog',
    child: '.consistency-pane',
  },
  { name: 'script bible', command: 'file.bible', surface: '.bible-dialog', child: '.bible-layout' },
  {
    name: 'snapshots',
    command: 'file.snapshots',
    surface: '.snapshot-dialog',
    child: '.snapshot-layout',
  },
];

test('every settings-class surface is modal, scrimmed and wrapper-free', async () => {
  for (const { name, command, surface, child } of SETTINGS) {
    await runCommand(command);
    const dialog = page.locator(surface);
    await expect(dialog, name).toBeVisible();

    // I1: the modality and the scrim, together. Neither on its own is the family.
    await expect(dialog, name).toHaveAttribute('aria-modal', 'true');
    await expect(dialog, name).toHaveRole('dialog');
    await expect(page.locator(`.modal-backdrop > ${surface}`), name).toHaveCount(1);

    // I7: header, body and footer are direct children. Written with the child combinator so
    // that a wrapper `<div>` makes the count 0 rather than changing nothing visible.
    await expect(page.locator(`${surface} > header`), name).toHaveCount(1);
    await expect(page.locator(`${surface} > ${child}`), name).toHaveCount(1);

    // Not movable: a settings sheet has no drag handle and no resize edge.
    await expect(dialog.locator('.tool-popover-drag'), name).toHaveCount(0);
    await expect(dialog.locator('.tool-popover-resize'), name).toHaveCount(0);

    await page.keyboard.press('Escape');
    await expect(dialog, name).toBeHidden();
  }
});

test('every tool-class surface is non-modal, unscrimmed and wrapper-free', async () => {
  const popover = page.locator('.rewrite-popover');

  await page.locator('.cm-content').click();
  await page.getByText('FAMILIES_TOKEN').first().dblclick();
  await runCommand('ai.rewrite');
  await expect(popover).toBeVisible();
  await expect(popover).toHaveAttribute('aria-modal', 'false');
  await expect(popover).toHaveRole('dialog');
  // The scrim is the visible half of modality: reaching what is behind a movable window is
  // the whole reason it can be moved.
  await expect(page.locator('.modal-backdrop')).toHaveCount(0);
  await expect(page.locator('.rewrite-popover > header')).toHaveCount(1);
  await expect(popover.locator('.tool-popover-drag')).toHaveCount(1);
  await expect(popover.locator('.tool-popover-resize')).toHaveCount(3);
  await page.keyboard.press('Escape');
  await expect(popover).toBeHidden();

  const rename = page.locator('.character-name-popover');
  // The cue line, not the action line that also names her.
  await page
    .locator('.cm-line')
    .filter({ hasText: /^ALICE$/ })
    .first()
    .click();
  await runCommand('ai.renameCharacter');
  await expect(rename).toBeVisible();
  // Composed onto the shared surface class, not replacing it: six E2E locators depend on both
  // names being present on the one element.
  await expect(page.locator('.rewrite-popover.character-name-popover')).toHaveCount(1);
  await expect(rename).toHaveAttribute('aria-modal', 'false');
  await expect(page.locator('.modal-backdrop')).toHaveCount(0);
  await expect(page.locator('.character-name-popover > header')).toHaveCount(1);
  // I3 for the other shape of source strip: the rewrite tool quotes a phrase in its sentence,
  // this one names the cue it is about to rename everywhere. `source={null}` would leave every
  // other assertion in this file green.
  await expect(rename.locator('.tool-popover-source b')).toHaveText('ALICE');
  await expect(rename.locator('.tool-popover-drag')).toHaveCount(1);
  await expect(rename.locator('.tool-popover-resize')).toHaveCount(3);
  await page.keyboard.press('Escape');
  await expect(rename).toBeHidden();
});
