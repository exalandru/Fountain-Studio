import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

/**
 * Invariant I1 — family separation is structural, not incidental.
 *
 * A surface is either settings-class (fixed, scrimmed, `aria-modal="true"`) or tool-class
 * (movable, resizable, unscrimmed, `aria-modal="false"`). The property this file defends is
 * that the choice is made by which chassis a module imports, and nowhere else: no call site
 * may set `aria-modal`, and no call site may import both chassis and pick between them.
 *
 * Source text rather than a rendered tree, and that is a *substitution* for the witness the
 * plan names ("a unit test asserting each exported surface component renders exactly one of
 * the two chassis"). It is declared rather than hidden, because the substitution has costs:
 * `toContain('<Dialog')` would also be satisfied by `<DialogFooter`, and a call site that set
 * the attribute through a spread would defeat the `aria-modal` check.
 *
 * What it does establish, and a rendering test would not, is that no call site *has* the
 * choice at all: that is a statement about imports, whereas a render only ever observes the
 * branch that happened to be taken. The rendered half of I1 — that the attribute, the scrim
 * and the drag affordance really land on each of the nine surfaces — is asserted against the
 * live application in `test/e2e/modal-families.spec.ts`.
 */

const read = (path: string) =>
  readFileSync(fileURLToPath(new URL(`../../src/renderer/${path}`, import.meta.url)), 'utf8');

/** Every surface the application opens, and the chassis each is required to use. */
const SURFACES: ReadonlyArray<{ path: string; chassis: 'Dialog' | 'ToolPopover' }> = [
  { path: 'pdf/PdfExportDialog.tsx', chassis: 'Dialog' },
  { path: 'ai/AiSettingsDialog.tsx', chassis: 'Dialog' },
  { path: 'ai/InconsistencyPanel.tsx', chassis: 'Dialog' },
  { path: 'ai/VoiceConsistencyPanel.tsx', chassis: 'Dialog' },
  { path: 'repetition/RepetitionPanel.tsx', chassis: 'Dialog' },
  { path: 'bible/BiblePanel.tsx', chassis: 'Dialog' },
  { path: 'snapshots/SnapshotDialog.tsx', chassis: 'Dialog' },
  { path: 'ai/RewriteDialog.tsx', chassis: 'ToolPopover' },
  { path: 'ai/CharacterNameDialog.tsx', chassis: 'ToolPopover' },
];

describe('modal families', () => {
  it('covers every surface the application opens', () => {
    // Nine surfaces: seven settings-class and two tool-class. A tenth added without a line
    // here would escape every assertion below.
    expect(SURFACES).toHaveLength(9);
    expect(SURFACES.filter((one) => one.chassis === 'Dialog')).toHaveLength(7);
    expect(SURFACES.filter((one) => one.chassis === 'ToolPopover')).toHaveLength(2);
  });

  it('each surface uses exactly one chassis', () => {
    for (const { path, chassis } of SURFACES) {
      const source = read(path);
      const other = chassis === 'Dialog' ? 'ToolPopover' : 'Dialog';
      expect(source, `${path} must import ${chassis}`).toContain(`ui/${chassis}.js`);
      expect(source, `${path} must not import ${other}`).not.toContain(`ui/${other}.js`);
      expect(source, `${path} must render <${chassis}`).toContain(`<${chassis}`);
      expect(source, `${path} must not render <${other}`).not.toContain(`<${other}`);
    }
  });

  it('only the two chassis declare a modality', () => {
    for (const { path } of SURFACES) {
      expect(read(path), `${path} must not set aria-modal itself`).not.toContain('aria-modal');
    }
    expect(read('ui/Dialog.tsx')).toContain('aria-modal="true"');
    expect(read('ui/ToolPopover.tsx')).toContain('aria-modal="false"');
  });

  it('only the settings chassis draws a scrim', () => {
    // The scrim is the visible half of modality. A movable window that dimmed what is behind
    // it would be telling the author not to reach for something they can still reach.
    expect(read('ui/Dialog.tsx')).toContain('modal-backdrop');
    expect(read('ui/ToolPopover.tsx')).not.toContain('modal-backdrop');
  });

  it('only the tool chassis is movable and resizable', () => {
    expect(read('ui/ToolPopover.tsx')).toContain('useMove');
    expect(read('ui/ToolPopover.tsx')).toContain('resizePlacement');
    expect(read('ui/Dialog.tsx')).not.toContain('useMove');
    expect(read('ui/Dialog.tsx')).not.toContain('Placement');
  });

  it('no chassis takes a prop that would let a call site pick the other behaviour', () => {
    // The failure I1 names: one parameterised component whose call site can ask for a
    // scrimmed movable modal.
    for (const chassis of ['ui/Dialog.tsx', 'ui/ToolPopover.tsx']) {
      const source = read(chassis);
      for (const forbidden of ['isMovable', 'movable?', 'modal?:', 'scrim?']) {
        expect(source, `${chassis} must not offer ${forbidden}`).not.toContain(forbidden);
      }
    }
  });
});
