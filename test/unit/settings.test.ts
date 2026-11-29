import { describe, expect, it } from 'vitest';
import { DEFAULT_SETTINGS } from '../../src/shared/ipc-contract.js';
import { sanitizeSettings } from '../../src/shared/settings/index.js';

describe('settings validation', () => {
  it('keeps defaults for unknown or invalid values', () => {
    expect(
      sanitizeSettings({
        theme: 'neon',
        language: 'xx',
        editorFontSize: Number.NaN,
        unknown: true,
      }),
    ).toEqual(DEFAULT_SETTINGS);
  });

  it('bounds numeric settings received through IPC or a hand-edited file', () => {
    expect(
      sanitizeSettings({
        editorFontSize: 900,
        autosaveSeconds: -12,
        backupCount: 999,
        minutesPerPage: 0,
      }),
    ).toMatchObject({
      editorFontSize: 28,
      autosaveSeconds: 0,
      backupCount: 20,
      minutesPerPage: 0.1,
    });
  });

  it('accepts every supported setting', () => {
    expect(
      sanitizeSettings({
        theme: 'dark',
        language: 'fr',
        editorFontSize: 17,
        autosaveSeconds: 60,
        backupCount: 5,
        minutesPerPage: 0.7,
        showNotes: false,
        showBoneyard: false,
        showSynopses: false,
        showSections: false,
        showSceneNumbers: false,
        focusMode: true,
        typewriterMode: true,
        formattedMode: true,
        spellcheckLanguage: 'system',
      }),
    ).toEqual({
      theme: 'dark',
      language: 'fr',
      editorFontSize: 17,
      autosaveSeconds: 60,
      backupCount: 5,
      minutesPerPage: 0.7,
      showNotes: false,
      showBoneyard: false,
      showSynopses: false,
      showSections: false,
      showSceneNumbers: false,
      focusMode: true,
      typewriterMode: true,
      formattedMode: true,
      spellcheckLanguage: 'system',
    });
  });

  it('migrates legacy French spell-check preference to system', () => {
    expect(sanitizeSettings({ spellcheckLanguage: 'fr' })).toMatchObject({
      spellcheckLanguage: 'system',
    });
  });

  /*
   * Kept tool-popover placements come off disk and go straight into an inline `style`, so a
   * hand-edited or truncated store must not put a NaN into a `left`. The key is optional, so
   * "dropped" here means absent rather than defaulted.
   */
  describe('tool popover positions', () => {
    const placement = { x: 10, y: 20, width: 520, height: 440 };

    it('keeps a well-formed record', () => {
      expect(
        sanitizeSettings({ toolPopoverPositions: { rewrite: placement } }).toolPopoverPositions,
      ).toEqual({ rewrite: placement });
    });

    it('is absent when nothing has been pinned', () => {
      expect(sanitizeSettings({}).toolPopoverPositions).toBeUndefined();
      expect(sanitizeSettings({ toolPopoverPositions: {} }).toolPopoverPositions).toBeUndefined();
    });

    it('drops an entry whose numbers are not finite', () => {
      for (const bad of [Number.NaN, Number.POSITIVE_INFINITY, '10', null]) {
        expect(
          sanitizeSettings({ toolPopoverPositions: { rewrite: { ...placement, x: bad } } })
            .toolPopoverPositions,
          `x = ${String(bad)}`,
        ).toBeUndefined();
      }
    });

    it('drops an entry whole rather than half-keeping it', () => {
      expect(
        sanitizeSettings({
          toolPopoverPositions: { rewrite: { x: 10, y: 20, width: 520 } },
        }).toolPopoverPositions,
      ).toBeUndefined();
    });

    it('keeps the sound entries beside a broken one', () => {
      expect(
        sanitizeSettings({
          toolPopoverPositions: {
            rewrite: placement,
            synonyms: { ...placement, y: Number.NaN },
            characterName: 'not an object',
          },
        }).toolPopoverPositions,
      ).toEqual({ rewrite: placement });
    });

    it('rejects a record that is not one', () => {
      for (const bad of [[placement], 'rewrite', 7, null]) {
        expect(
          sanitizeSettings({ toolPopoverPositions: bad }).toolPopoverPositions,
          `record = ${JSON.stringify(bad)}`,
        ).toBeUndefined();
      }
    });

    /*
     * No range check on purpose: a placement from a larger monitor is legitimately out of
     * range for the current window, and the popover clamps it at open time. Rejecting it here
     * would forget the author's position instead of honouring it as far as it can be.
     */
    it('keeps a placement that is out of range for any plausible window', () => {
      const offscreen = { x: 9_000, y: -400, width: 4_000, height: 3_000 };
      expect(
        sanitizeSettings({ toolPopoverPositions: { rewrite: offscreen } }).toolPopoverPositions,
      ).toEqual({ rewrite: offscreen });
    });
  });
});
