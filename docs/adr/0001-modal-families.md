# ADR 0001 — Two modal families: fixed settings sheets and movable tool popovers

## Status

Accepted — 2026-08-26. Superseded by [ADR 0002](0002-native-port.md): it describes the Electron build, whose
sources were removed (tag `electron-final`).

First ADR in this repository. `docs/adr/` is created by this record.

## Context

The renderer opens nine overlay surfaces. Two kinds of thing were sharing one idea of
"a panel that appears on top":

- **Settings-class surfaces** — PDF export, AI settings, the inconsistency report, voice
  consistency, narrative repetition, the script bible, snapshots. The author configures or
  reads something, decides, and closes. Nothing behind the surface is relevant while it is
  open.
- **Tool-class surfaces** — rewrite, synonyms, character rename. The author operates on a
  phrase that is *in the editor behind the surface*. What is behind matters continuously.

Facts established by inspection before this decision (OBSERVED):

- The two families were already distinguished by `aria-modal`: the settings surfaces used
  `"true"`, the three tool surfaces `"false"`. Nothing else in the code marked the split, and
  nothing enforced it.
- Neither family was movable. `grep onPointerDown` across the renderer returned two hits,
  neither of them a dialog.
- The tool popovers were placed by presumed content height:
  `Math.min(window.innerHeight - 520, …)` in the rewrite popover and `- 480` in the character
  rename one. Neither measured the element. Both held the popover inside the window only while
  its content stayed under the constant.
- `Dialog` rendered its children as direct children of the surface, and 24 stylesheet rules
  addressed those dialogs through the child combinator, two of them as three-row grids.
- The synonyms tool renders ten short words. As ten stacked rows they were what forced the
  popover's 620px maximum height, which is the height the 520px placement constant was
  guessing at.

The repository owner's brief (PREFERENCE, not to be relitigated): tool surfaces should be
movable and resizable; settings surfaces should stay fixed and centred.

## Decision drivers

- **Enforceability.** The split must be impossible to get wrong at a call site, not merely
  documented.
- **Correctness of placement.** Containment must hold for any content height, not for the
  heights that happen to exist today.
- **Not breaking a working DOM contract.** 24 child-combinator rules and roughly a hundred
  E2E locators address these surfaces. A change that silently stops a rule from matching is
  worse than no change: a child-combinator rule that no longer matches does not error.
- **Visual identity.** The project owns its token system. A component library that ships
  opinions about colour or spacing would replace it.
- **Maintenance.** Correct dragging and a correct listbox are more code by hand than by
  reference, with worse keyboard and touch coverage.

## Alternatives considered

### One chassis with a `movable` prop

*Mechanism:* keep a single `Dialog` and add props for modality, scrim and drag.

*Rejected.* It puts the choice at the call site, so a call site can ask for a scrimmed movable
modal — precisely the combination the split exists to forbid. The invariant would be a
convention, and conventions are not witnessed.

### Two chassis components

*Mechanism:* `ui/Dialog.tsx` for the settings family, a new `ui/ToolPopover.tsx` for the tool
family. A surface chooses its family by choosing its import.

*Chosen.* The choice is a single import, which is statically checkable.

### Hand-rolled dragging and a hand-rolled listbox

*Mechanism:* pointer handlers on the popover header; a `div` with `role="listbox"` and click
handlers for the chooser.

*Rejected.* The repository already carries roughly 950 lines of hand-written UI primitives.
Correct pointer *and* touch *and* keyboard dragging, and a correct listbox with typeahead,
active-descendant management and focus restoration, are strictly more code than a reference
implementation and are the kind of code that is wrong in ways nobody notices.

### React Spectrum

*Rejected.* It ships Adobe's visual language, which would replace the project's own.

### `react-aria-components` (headless)

*Chosen.* It ships zero CSS — verified: `find node_modules/react-aria-components/dist -name
'*.css'` returns nothing — so every pixel remains the project's own. Apache-2.0 throughout its
`@react-aria`/`@react-stately`/`@internationalized` tree, which the licence gate admits
without an override.

## Decision

### D1 — A surface belongs to exactly one family, chosen by its chassis

`ui/Dialog.tsx` owns the settings family: a scrim, a centred fixed surface, `aria-modal="true"`,
Escape, a Tab trap, and focus returned to the opener.

`ui/ToolPopover.tsx` owns the tool family: no scrim, `aria-modal="false"`, a drag handle, three
resize edges, Escape, and focus returned to the opener.

Neither chassis takes a prop that would let a call site adopt the other's behaviour. Neither
family's attributes are written anywhere but in its chassis.

**Target invariant.** Every overlay surface renders exactly one chassis; `aria-modal`, the
scrim and the drag affordance agree with that chassis.

### D2 — Settings surfaces do not move

Not an omission. A movable surface tells the author that what is behind it matters. For a
settings sheet it does not, and moving it would only be a way to see something that is
deliberately unavailable while the sheet is open.

### D3 — Tool geometry is owned by one pure module, in inline style

`ui/toolPopoverPosition.ts` owns placement, containment, movement and resizing. It is pure,
takes the viewport as an argument, and knows nothing about the DOM. The chassis writes `top`,
`left`, `width` and `height` as inline style; the stylesheet declares none of the four for the
surface.

Two authorities for one box is how a clamp silently stops applying, which is exactly what the
previous arrangement was: the stylesheet declared `width: min(520px, …)` and
`max-height: min(620px, …)` while the component placed itself with `innerHeight - 520`.

**Target invariant.** After opening, after a drag, after a resize and after a window resize,
the popover's rendered bounding box is inside the viewport with a margin on every side — for
any content height, with no presumed constant anywhere in the placement path. The `520` and
`480` constants are deleted, not ported.

The popover's height is fixed by the chassis and its body scrolls. That is what makes the
invariant hold for any content: content height has no say in where the popover sits.

### D4 — The operated-on text is rendered inside the tool popover

A movable, unscrimmed window can be dragged over the very phrase it describes.

**Target invariant.** Whenever a tool popover is open, the text it operates on is inside it,
independent of whether the editor selection is visible.

### D5 — Position persistence is per-tool and opt-in, and yields to containment

A pin control writes the popover's placement to `AppSettings.toolPopoverPositions`, keyed by
tool id. Unpinned, a popover opens anchored to the selection.

`AppSettings` carries no schema version and its sanitiser drops unknown keys, so an optional
key is compatible in both directions without a migration. A stored placement is untrusted
input: only finite numbers survive the sanitiser, and an entry missing any of its four numbers
is dropped whole.

**Target invariant.** A placement stored in one window size never opens the popover outside a
smaller one. Containment dominates persistence.

**Target invariant.** One tool's placement is never lost by another tool's write.

`settings:patch` replaces the `toolPopoverPositions` object wholesale, so every writer has to
send the other tools' entries back along with its own. Reading that record from the renderer
store is not safe: the store is refreshed by the `app:settingsChanged` broadcast, so two writes
closer together than that round trip both build their patch from the same record and the second
drops the first. Both tool popovers can be mounted at once, so this is reachable by hand.

Writes are therefore **serialised** inside the renderer: one module-level promise chain, each
link basing its patch on the record the previous link agreed with the main process rather than on
the store. Pinning is also flushed on unmount rather than cancelled — the write is debounced so a
held arrow key is not one disk write per repeat, and cancelling it meant unpin-then-close
discarded the unpin.

Deliberate non-guarantee: across *windows* this remains last-write-wins. Each renderer has its
own chain, and nothing arbitrates between them. Single-window is the configuration the
application's window model makes reachable, and the only one under test.

Deliberate non-guarantee: a placement is *not* range-checked when it is read from disk. A
position from a larger monitor is legitimate, and rejecting it would forget the author's
choice rather than honour it as far as the current window allows.

### D6 — `Dialog` renders children as direct children of the surface

No wrapper element, of any kind, ever.

**Target invariant.** For every settings surface, `header`, the body element and `footer` are
direct children of the surface. A wrapper would collapse every dialog at once, and silently.

Everything mockup B asks of a settings form — a fixed label column, a hint under the name,
switches instead of ticks, group headings — is reached by CSS grid placement on the elements
that already exist.

The grammar applies where there is a form. Three of the seven settings surfaces — the
inconsistency report, voice consistency and snapshots — are reports and lists: every field in
them is label-hidden and none contains a checkbox, so a label column would be an empty gutter.
They are settings-class because of their modality, not because they are forms. `Field` renders a name, a control and an optional hint as three siblings
inside one `<label>`; a two-column grid with automatic placement puts the name at (1,1), the
control at (2,1) and the hint at (1,2), which is the mockup's row exactly.

### D7 — One chooser, built on a listbox, replacing every native `<select>`

The native `<select>` drew its option list with the platform. No stylesheet can reach that
list, so the one control in the interface that opened a popup opened a light-on-light system
menu in the dark theme, and it could not carry a detail beside an option.

All nineteen call sites already funnelled through `ui/Select.tsx`, so rewriting that one
component converts them together. The six stylesheet rules that sized the native element by
tag name — one of them `.voice-controls > select`, as a direct child — move to the new
wrapper class in the same change. They are rewritten, not left to "probably still work": a
rule left pointing at `select` does not error, it stops applying.

**Target invariant.** Every chooser is a listbox: keyboard-operable with Up, Down, Home, End,
Enter, Escape and typeahead, and reachable as a control whose accessible name carries both its
field's name and the row it has settled on.

The name comes from `FieldLabelContext`, published by `Field`, and from RAC's `SelectValue`,
which carries the id `useSelect` places first in the trigger's `aria-labelledby`. Both halves are
needed, and each was wrong on its own first: the implicit `<label>` association gave the trigger
the label's *whole* subtree, hint included ("Provider OpenAI-compatible: also works with LM
Studio…"), while a plain `<span>` in place of `SelectValue` left the value id dangling, so the
trigger read "Anthropic (Claude)" on screen and announced only "Provider". It now reads
"OpenAI Provider".

**Declared departure from the invariant as written.** The plan states the control should expose
`role="combobox"`/`listbox`. The popup list is `role="listbox"` and its rows are `role="option"`,
but the *trigger* is a `<button>` with `aria-haspopup="listbox"` and `aria-expanded`, not a
combobox. That is RAC's deliberate choice — the select-only combobox pattern is announced badly
by iOS VoiceOver — and it is not configurable from the outside. Changing it would mean
abandoning RAC's `Select` for a hand-built composite, which D1 rejected. The keyboard contract
and the accessible name, which are what the invariant is protecting, are both met.

## Consequences

### Positive

- The family split is enforced by imports and witnessed by two tests rather than by a comment.
- Containment holds for any content height. The two presumed-height constants are gone.
- The chooser's list is the application's own markup, so it follows the theme, can carry a
  detail per row, and is keyboard-operable by a reference implementation rather than by hand.
- Label size and colour resolve through `--label-fs` and `--label-color`, defined once.

### Negative

- **Bundle.** The renderer chunk grows from 563.6 KB gzipped to 654.9 KB, +91.3 KB. Larger
  than the +56.9 KB a bench of the minimal component subset predicted, because RAC's `Select`
  pulls in overlay positioning and collection machinery that the bench did not. Electron loads
  from local disk, so this is startup parse cost, not download cost. Reported, not accepted as
  a target.
- **An inert mirror per chooser.** `react-aria-components` renders a hidden `aria-hidden`
  `<select>` beside each chooser for browser autofill and form submission. The application
  submits no forms, so it is dead weight, and it is unconditional — there is no prop to
  suppress it. Two consequences follow, both handled: `Dialog`'s focus trap excludes
  `aria-hidden` subtrees, and the E2E suite addresses choosers by role and name rather than by
  label, because the mirror sits inside the field's wrapping `<label>` and Playwright
  associates the label with both.
- **`react-aria` is a direct dependency.** `useMove` lives in `react-aria`, not in
  `react-aria-components`, which merely depends on it. Importing a transitive dependency is
  fragile, so it is declared explicitly and pinned. Same licence, same tree, no new bytes.
- **A second nav idiom.** The narrative-repetition dialog's rail is a vertical `role="tablist"`,
  not the mockup's `aria-current` navigation. Two mutually exclusive panels, both mounted, one
  shown, is what tabs are; the mockup is the authority on the pixels, not on the roles.
- **`aria-modal="false"` and the tool popover.** A non-modal dialog is correct here, but it
  means assistive technology does not confine the reader to the popover. That is the intent.

### Operational and maintenance

- The `520`/`480` constants must not come back. `test/unit/tool-popover-position.test.ts`
  exercises a viewport shorter than the popover's own opening height specifically so that an
  implementation which guesses a height fails.
- The label tokens are restated in the dark theme and have to be. A `var()` inside a custom
  property is substituted where the property is *declared*, not where it is used, so
  `--label-color: var(--text)` declared only on `:root` freezes the light value.

## Validation

Witnessed now:

- **D1** — `test/unit/modal-families.test.ts` (each surface imports exactly one chassis; only
  a chassis declares a modality or a scrim) and `test/e2e/modal-families.spec.ts` (the
  attribute, the scrim and the drag affordance as rendered, for all nine surfaces).
- **D3** — `test/unit/tool-popover-position.test.ts` (24 cases over the pure module, including
  a stored placement off-screen for the current viewport and a content height exceeding the
  viewport) and an end-to-end case that shortens the window to 600px, throws the popover at each
  of the four corners and asserts the corner it *landed* in, pulls the right, bottom and corner
  resize handles separately with the untouched axis required not to move, and shrinks the window
  while the popover is open. Each assertion is the landing position or a size delta, not merely
  containment: the box is already contained before every gesture, so a containment-only oracle
  passes against a gesture that does nothing.
- **D4** — the same end-to-end case asserts the selected phrase inside the popover's source
  strip, in the sentence it came from; `test/e2e/modal-families.spec.ts` asserts the other shape
  of strip, the cue name, for the character-rename tool.
- **D5** — the same case pins, closes, reopens at the stored placement, then shrinks the window
  to the smallest the application permits and asserts the stored left edge was overridden; then
  unpins, closes, and asserts the entry is gone. A separate case opens both tool popovers, pins
  both in one task, and asserts the record holds both keys. Every value is read from
  `settings.json` on disk, not from memory.
- **D6** — `test/e2e/modal-families.spec.ts` asserts every settings surface's structure with
  the child combinator, so a wrapper turns each count from 1 into 0.
- **D7** — thirteen migrated call sites, each asserting both the value the chooser shows and the
  value in its accessible name, plus a keyboard-only case that issues no mouse event and covers
  Escape-without-committing, Home, Down, End and typeahead.
- Licence gate: `npm run check:licenses` exits 0 and regenerates `THIRD-PARTY-NOTICES.md`.

Not witnessed, and not claimed:

- Windows and Linux. `build:win` and `build:linux` were not run; macOS only.
- Screen-reader behaviour with a real assistive technology. The roles and names are asserted;
  how they are *announced* is not.
- Visual fidelity to the mockups. No snapshot harness exists. "Matches the mockup" is a human
  judgement here and is recorded as one.
- That keyboard dragging is *discoverable*. Only that it exists.

## Open questions

- The drag handle is a focusable labelled group. No ARIA role describes "the handle that moves
  a window", so it has none. Whether a real screen reader makes that usable is unknown.
- Whether the +91.3 KB is acceptable is the repository owner's call, not this record's.

## References

- `PLAN-modal-overhaul.md` — the approved plan this record documents.
- `sketches/005-modal-structured-sheet/index.html` — settings-class visual target.
- `sketches/007-tool-popover-movable/index.html` — tool-class visual target.
- `src/renderer/ui/Dialog.tsx`, `src/renderer/ui/ToolPopover.tsx`,
  `src/renderer/ui/toolPopoverPosition.ts`, `src/renderer/ui/Select.tsx`,
  `src/renderer/ui/Field.tsx`.
- `src/shared/ipc-contract.ts` and `src/shared/settings/index.ts` — the optional
  `toolPopoverPositions` key and its sanitiser.
