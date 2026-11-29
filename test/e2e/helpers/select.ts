import type { Locator, Page } from '@playwright/test';
import { expect } from '@playwright/test';

/**
 * The chooser named `name`, inside `scope`.
 *
 * By role and accessible name, never by label. `getByLabel` is ambiguous here:
 * react-aria-components renders an inert `aria-hidden` mirror of each chooser for browser
 * autofill, and that mirror is a real `<select>` sitting inside the field's wrapping
 * `<label>` — so Playwright associates the label with both it and the trigger. Addressing the
 * role also states the contract under test: the chooser is reachable as a control with a
 * name, which is what invariant I5 asks for.
 *
 * Substring, not exact: the accessible name of a chooser is its chosen row *and* its field's
 * name, in that order — "OpenAI Provider". That is the point of I5's clause about the value
 * being readable by an accessible-name query, so the match has to tolerate it. An exact match
 * here would pass only against a chooser whose value is missing from its name.
 */
export function chooser(scope: Page | Locator, name: string): Locator {
  return scope.getByRole('button', { name });
}

/**
 * Clicks a row in the chooser.
 *
 * `selectOption()` cannot serve any more: there is no native `<select>` a user can reach.
 * react-aria-components does render an inert `aria-hidden` mirror of each chooser for browser
 * autofill, which still matches a `select` locator — so an assertion left pointing at
 * `select` would read the mirror and pass while the interface itself did nothing. Everything
 * here goes through the trigger the author clicks and the listbox they see.
 */
export async function chooseAction(page: Page, trigger: Locator, option: string): Promise<void> {
  await expect(trigger).toBeEnabled();
  await trigger.click();
  const list = page.getByRole('listbox');
  await expect(list).toBeVisible();
  await list.getByRole('option', { name: option, exact: true }).click();
  await expect(list).toBeHidden();
}

/**
 * Picks a row from the chooser and asserts the value it settled on.
 *
 * Two assertions, because I5 asks for two different things. `toHaveText` is what the author
 * reads on the trigger; `toHaveAccessibleName` is what a screen reader is told. They came
 * apart once already: the trigger showed "Anthropic (Claude)" while its accessible name was
 * the bare word "Provider", because the element carrying the value was not the one the
 * control's `aria-labelledby` pointed at. Only the second assertion could see that.
 *
 * One chooser in this application is not a value chooser at all — re-attaching an orphaned
 * bible sheet acts on the choice and then disappears with the whole panel. It uses
 * `chooseAction` and asserts the effect instead; there is no value left to read.
 */
export async function chooseOption(page: Page, trigger: Locator, option: string): Promise<void> {
  await chooseAction(page, trigger, option);
  await expect(trigger).toHaveText(option);
  await expect(trigger).toHaveAccessibleName(new RegExp(escapeForName(option)));
}

/** Escapes a chooser's visible name for use inside an accessible-name pattern. */
function escapeForName(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}
