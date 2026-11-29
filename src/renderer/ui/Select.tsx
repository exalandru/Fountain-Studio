import { Children, isValidElement, useContext } from 'react';
import type { OptionHTMLAttributes, ReactNode } from 'react';
import {
  Button,
  ListBox,
  ListBoxItem,
  Popover,
  Select as AriaSelect,
  SelectValue,
} from 'react-aria-components';
import { FieldLabelContext } from './Field.js';
import type { ControlScale } from './Button.js';

export interface SelectProps {
  scale?: ControlScale;
  /** The chosen value. `''` is a real value here: several rows use it as their prompt. */
  value: string;
  /** The chosen value, not a change event: there is no `<select>` underneath any more. */
  onChange: (value: string) => void;
  disabled?: boolean;
  /** Placed on the wrapper, so a scope rule can size the whole control. */
  className?: string;
  /** For the choosers whose visible name is their own first row rather than a label. */
  'aria-label'?: string;
  /** `<option>` elements. Their markup is unchanged from the native control. */
  children: ReactNode;
}

interface Choice {
  value: string;
  label: ReactNode;
  /** What typeahead matches and what the trigger shows. */
  text: string;
  disabled: boolean;
}

/**
 * The text a screen reader and the typeahead need, out of arbitrary option children.
 *
 * Options in this application are a translated string, occasionally with a `<small>` detail
 * beside it. Walking the tree rather than reading `String(children)` keeps the detail out of
 * the trigger while leaving it in the list.
 */
function plainText(node: ReactNode): string {
  if (node === null || node === undefined || typeof node === 'boolean') return '';
  if (typeof node === 'string' || typeof node === 'number') return String(node);
  if (Array.isArray(node)) return node.map(plainText).join('');
  if (isValidElement(node)) {
    const { children } = node.props as { children?: ReactNode };
    return node.type === 'small' ? '' : plainText(children);
  }
  return '';
}

/**
 * The `<option>` children, flattened.
 *
 * `Children.toArray` flattens the arrays that `.map()` produces at most call sites, so a
 * mapped list and a literal list arrive the same way.
 */
function choices(children: ReactNode): Choice[] {
  const found: Choice[] = [];
  for (const child of Children.toArray(children)) {
    if (!isValidElement(child) || child.type !== 'option') continue;
    const props = child.props as OptionHTMLAttributes<HTMLOptionElement> & { children?: ReactNode };
    const label = props.children ?? null;
    found.push({
      value: String(props.value ?? ''),
      label,
      text: plainText(label),
      disabled: props.disabled === true,
    });
  }
  return found;
}

/**
 * A chooser.
 *
 * The native `<select>` is gone from the renderer: it drew the platform's own list, which no
 * stylesheet can reach, so the one control in the interface that opened a popup opened a
 * light-on-light system menu in the dark theme and could not show a detail beside an option.
 * This is the same control built out of `react-aria-components`, so the list is the
 * application's own markup and the keyboard behaviour — Up, Down, Home, End, Enter, Escape,
 * typeahead — comes from a library that implements the listbox pattern rather than from here.
 *
 * Two things are load-bearing rather than aesthetic.
 *
 * There is a wrapper element now, `.select-field`, and there could not be one before: the
 * six layout rules that sized the native control addressed it as `select`, one of them as a
 * direct child (`.voice-controls > select`). All six move to the wrapper in the same commit,
 * because a rule left pointing at `select` does not fail — it silently stops applying.
 *
 * The caret is an inline `<svg>` stroked with `currentColor`, replacing the two background
 * gradients the native control needed. The gradients existed because a data-URI SVG freezes
 * its fill at authoring time and cannot follow the theme; `currentColor` on real markup can.
 */
export function Select({
  scale = 'standard',
  value,
  onChange,
  disabled,
  className,
  'aria-label': ariaLabel,
  children,
}: SelectProps) {
  const labelId = useContext(FieldLabelContext);
  const options = choices(children);

  return (
    <AriaSelect
      className={`select-field control-${scale}${className ? ` ${className}` : ''}`}
      // An explicit `aria-label` wins: a few choosers stand outside a `Field` and name
      // themselves. Otherwise the enclosing field's name is used by reference, so the
      // accessible name is the label alone and not the label plus the hint plus the value.
      {...(ariaLabel === undefined
        ? labelId === null
          ? {}
          : { 'aria-labelledby': labelId }
        : { 'aria-label': ariaLabel })}
      isDisabled={disabled === true}
      selectedKey={value}
      onSelectionChange={(key) => onChange(String(key))}
    >
      <Button className="field select-trigger">
        {/*
         * `SelectValue`, not a plain `<span>`, and its render prop rather than its default
         * children.
         *
         * The element carries the id that `useSelect` puts first in the trigger's
         * `aria-labelledby`, so this is what makes the chosen row part of the control's
         * accessible name (I5). A plain span left that reference dangling: the trigger was
         * named "Provider" and a screen reader never heard which provider.
         *
         * The render prop returns `selectedText` — the option's `textValue` — rather than the
         * default rendered children, which would drag an option's `<small>` detail into the
         * trigger. The detail belongs to the row that explains the choice.
         */}
        <SelectValue className="select-value">{({ selectedText }) => selectedText}</SelectValue>
        <svg className="select-caret" viewBox="0 0 24 24" aria-hidden="true">
          <path d="m6 9 6 6 6-6" />
        </svg>
      </Button>
      <Popover className="select-popover">
        <ListBox className="select-list">
          {options.map((option) => (
            <ListBoxItem
              key={option.value}
              id={option.value}
              className="select-option"
              textValue={option.text}
              isDisabled={option.disabled}
            >
              <svg className="select-tick" viewBox="0 0 24 24" aria-hidden="true">
                <path d="m5 13 4 4 10-10" />
              </svg>
              <span className="select-option-label">{option.label}</span>
            </ListBoxItem>
          ))}
        </ListBox>
      </Popover>
    </AriaSelect>
  );
}
