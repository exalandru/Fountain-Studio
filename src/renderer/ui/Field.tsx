import { createContext, useId } from 'react';
import type { ReactNode } from 'react';

interface FieldProps {
  /**
   * A node rather than a string: the API key field composes its name from the provider's
   * requirement and from whether a key is already stored, and the E2E suite matches both
   * spellings.
   */
  label: ReactNode;
  /**
   * Hides the label from sight while leaving it in the accessibility tree — for the fields
   * whose visible name is a heading, a legend, or the placement itself. Never drop the label
   * instead: `getByLabel` is how some thirty E2E assertions find these controls.
   */
  labelHidden?: boolean;
  /** A note or a hint drawn under the control, inside the same label. */
  hint?: ReactNode;
  className?: string;
  children: ReactNode;
}

/**
 * The id of the enclosing field's name, for the controls that cannot take it implicitly.
 *
 * `null` outside a `Field`, which is a real case: a few choosers stand on their own and name
 * themselves with `aria-label`.
 */
export const FieldLabelContext = createContext<string | null>(null);

/**
 * A control with its name.
 *
 * A wrapping `<label>` rather than `htmlFor`/`id` for the native controls: the association
 * survives a control moving between files, and there is no generated id to collide with
 * another dialog's.
 *
 * The name also gets an id, published on `FieldLabelContext`, because one control cannot use
 * the implicit association: the chooser's trigger is a `<button>`, and a `<button>` inside a
 * `<label>` takes the label's *whole* subtree as its accessible name — the hint under the
 * control and the chosen value included. "Provider" became "Provider OpenAI-compatible: also
 * works with LM Studio…", measured with `ariaSnapshot`. Pointing the trigger at this id
 * instead names it exactly what the reader sees above it.
 */
export function Field({ label, labelHidden = false, hint, className, children }: FieldProps) {
  const labelId = useId();
  return (
    <label className={className}>
      <span id={labelId} className={labelHidden ? 'sr-only' : undefined}>
        {label}
      </span>
      <FieldLabelContext value={labelId}>{children}</FieldLabelContext>
      {hint}
    </label>
  );
}
