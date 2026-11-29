import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

/**
 * Invariant I6 — label legibility is enforced by tokens, not by per-rule values.
 *
 * The dialog stylesheets each used to declare their own 10px or 11px `--text-muted` label,
 * which is the measurable half of "the forms are not legible". This test reads the real
 * stylesheet and asserts that no rule whose selector ends in a label declares a literal
 * font size or colour any more: the size comes from `--label-fs` and the colour from
 * `--label-color`, both defined once in `:root`.
 *
 * A regression here is a rule reintroducing a hardcoded label size, which is exactly the
 * failure mode the tokens exist to prevent.
 */

const css = readFileSync(
  fileURLToPath(new URL('../../src/renderer/index.css', import.meta.url)),
  'utf8',
);

/** Selector + declaration block for every top-level rule in the stylesheet. */
interface Rule {
  selector: string;
  body: string;
}

/**
 * A deliberately small parser rather than a CSS library: the file has no nested rules
 * other than `@media`/`@font-face` blocks, and comments are stripped first so a selector
 * can never be a comment fragment.
 */
function rules(source: string): Rule[] {
  const stripped = source.replace(/\/\*[\s\S]*?\*\//g, '');
  const found: Rule[] = [];
  const pattern = /([^{}]+)\{([^{}]*)\}/g;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(stripped)) !== null) {
    const selector = (match[1] ?? '').trim();
    if (selector === '' || selector.startsWith('@')) continue;
    found.push({ selector, body: match[2] ?? '' });
  }
  return found;
}

const all = rules(css);

/**
 * The CodeMirror search panel is a panel the editor injects into its own DOM, not a dialog
 * surface, and its 11px band is budgeted by CodeMirror's own layout. I6 is about dialog
 * form labels, so this scope is named and excluded rather than silently unmatched.
 */
const NOT_A_DIALOG = ['.cm-panel.cm-search'];

/**
 * A rule that styles a form label: its selector's last compound targets `label`, or a
 * `span`/`b` directly inside one, which is how the two-line label (name + hint) is built.
 *
 * The boundary is stated rather than derived, and worth knowing: a rule that reached a label
 * through a class of its own (`.pdf-options label.compact`) or through a deeper descendant
 * (`.ai-field-grid label em`) would escape the sweep. No such rule exists in the stylesheet
 * today; if one is written, it has to be added to this pattern rather than relied on to be
 * caught by it.
 */
const labelRules = all
  .filter(({ selector }) =>
    selector
      .split(',')
      .some((one) => /\blabel\b(\s*>?\s*(span|b))?(:[a-z-]+(\([^)]*\))?)?$/.test(one.trim())),
  )
  .filter(({ selector }) => !NOT_A_DIALOG.some((scope) => selector.includes(scope)));

const declares = (body: string, property: string) =>
  new RegExp(`(^|;)\\s*${property}\\s*:`).test(body);

const value = (body: string, property: string) =>
  new RegExp(`(?:^|;)\\s*${property}\\s*:([^;]*)`).exec(body)?.[1]?.trim() ?? '';

describe('label tokens', () => {
  /*
   * The values, not merely the declarations.
   *
   * Asserting only that `--label-fs` exists leaves `--label-fs: 11px` green, which is exactly
   * the illegibility the token was introduced to remove: the witness could not tell the target
   * from the defect. These are mockup B's numbers.
   */
  it('defines the label and hint tokens in :root, at the values mockup B specifies', () => {
    const root = all.filter((rule) => rule.selector.split(',').includes(':root'));
    expect(root).toHaveLength(1);
    const body = root[0]?.body ?? '';
    expect(value(body, '--label-fs')).toBe('12.5px');
    expect(value(body, '--label-color')).toBe('var(--text)');
    expect(value(body, '--hint-fs')).toBe('11.5px');
    expect(value(body, '--hint-color')).toBe('var(--text-muted)');
    expect(value(body, '--label-col')).toBe('190px');
  });

  /*
   * The dark theme has to restate the two colours as literals.
   *
   * A `var()` inside a custom property is substituted where the property is declared, not
   * where it is used. `--label-color: var(--text)` declared only on `:root` therefore
   * freezes the light `#1a1a19`, and every form label in the dark theme is black on
   * charcoal. That defect shipped once and was found by reading `getComputedStyle`, not by
   * reading the stylesheet — so it gets an oracle.
   */
  it('restates the label colours as literals in the dark theme', () => {
    const dark = all.filter((rule) =>
      rule.selector.split(',').some((one) => one.trim() === "body[data-theme='dark']"),
    );
    expect(dark).toHaveLength(1);
    for (const token of ['--label-color', '--hint-color']) {
      const declared = value(dark[0]?.body ?? '', token);
      expect(declared, `${token} missing from the dark theme`).not.toBe('');
      expect(declared, `${token} must not defer to another custom property`).not.toContain('var(');
    }
  });

  it('finds the label rules it is meant to police', () => {
    // Guards the parser itself: if the selector filter silently matched nothing, every
    // assertion below would pass vacuously.
    expect(labelRules.length).toBeGreaterThanOrEqual(10);
    expect(labelRules.map((rule) => rule.selector)).toContain('.pdf-options label');
    expect(labelRules.map((rule) => rule.selector)).toContain('.ai-field-grid label');
  });

  it('no label rule declares a literal font-size', () => {
    const offenders = labelRules
      .filter((rule) => declares(rule.body, 'font-size'))
      .filter((rule) => !value(rule.body, 'font-size').includes('var(--label-fs)'))
      .map((rule) => `${rule.selector} { font-size: ${value(rule.body, 'font-size')} }`);
    expect(offenders).toEqual([]);
  });

  it('no label rule declares a literal colour', () => {
    const offenders = labelRules
      .filter((rule) => declares(rule.body, 'color'))
      .filter((rule) => {
        const declared = value(rule.body, 'color');
        // `--label-color` for the name; `inherit`/`currentColor` pass the parent's through.
        return !/var\(--label-color\)|inherit|currentColor/.test(declared);
      })
      .map((rule) => `${rule.selector} { color: ${value(rule.body, 'color')} }`);
    expect(offenders).toEqual([]);
  });
});
