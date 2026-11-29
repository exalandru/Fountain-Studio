# Architecture (native port)

Status: Steps 1, 2a and 2b done (FountainCore: lexer, parser, inline, incremental re-lex; pagination, stats, diff, repetition, revision, corkboard; companion-folder models, Electron import mapping, assistant prompts and parsers). Step 3 (FountainEditor: TextKit 2 editor engine, premise step) is in review. Store, AI, PDF and AppModel are still empty. Decisions: `docs/adr/0002-native-port.md`.

## Targets

SwiftPM, Swift 6 language mode, macOS 15, zero external dependencies, no Xcode project.

| Target | Kind | Owns | Depends on |
|---|---|---|---|
| `FountainCore` | library | Lexer, parser, inline, pagination, stats, diff, repetition, revision, corkboard operations, Codable models of the companion folder, AI prompts and response parsers. Foundation only. | none |
| `FountainStore` | library | Atomic writes, backup rotation, companion folder, versions directory, Save As copy, file presenters. | Core |
| `FountainAI` | library | Provider adapters on URLSession, streaming, Keychain. | Core |
| `FountainPDF` | library | CoreGraphics / CoreText renderer fed by Core's pagination. | Core |
| `FountainEditor` | library | TextKit 2 text view, styling, page geometry, margin drawing, line bar model. | Core, AppKit |
| `FountainAppModel` | library | GUI logic without SwiftUI (palette ranking, inspector selection, view state). Also owns the UI string catalog. | Core |
| `FountainStudio` | executable | SwiftUI shell, `NSDocument`, windows, sheets, settings, theme, bundled fonts. Product `FountainStudioApp` (the name `fountain` is reserved for a future CLI). | all |

Dependency direction: `FountainStudio` -> everything; `Store`, `AI`, `PDF`, `Editor`, `AppModel` -> `Core`;
`Core` -> nothing. Libraries never depend on each other except through Core.

Tests: `FountainEditorTests` (I2 on the editor, styling incrementality, undo, hiding, page plan convergence, typewriter, focus, line bar model), `FountainCoreTests` (golden presence, golden parity, ported vitest cases, incremental re-lex witness, I2 round-trip, recorded timings), `FountainAppModelTests`
(localization key sets, I9).

## Localization

String Catalog `Sources/FountainAppModel/Resources/Localizable.xcstrings` (EN + FR). `swift build`
compiles it into `en.lproj` / `fr.lproj` `Localizable.strings` inside the target's resource bundle
(checked in Step 0). `LocalizationTests` diffs the compiled key sets: a key missing in one language fails.

## Oracle

The frozen TypeScript domain (`src/shared`) is the reference, never a source to translate blindly.

    npx tsx scripts/oracle/dump.ts     # from the repository root

writes `native/Tests/Fixtures/*.fountain` (oracle set) and `native/Tests/Golden/<fixture>.<module>.json`
(modules: `lexer`, `parse`, `inline`, `pagination`, `stats`, `diff`, `repetition`, `revision`, `corkboard`, `ai`;
the Step 2a modules and `ai` are written without indentation, they are large). Step 2b also writes
`native/Tests/Fixtures/electron/{appdata,bible,snapshots}/*.json` (old-format files, valid and damaged),
`native/Tests/Fixtures/ai/*.txt` (recorded provider answers) and their goldens
(`electron-<kind>-<name>.sanitized.json`, `electron-snapshot-names.names.json`,
`ai-response-<name>.parsers.json`, `ai-constants.static.json`, `ai-contract.cases.json`); the code is in
`scripts/oracle/{electron,ai}.ts`.
Swift tests consume them through SwiftPM resources (`Bundle.module`). Goldens are never edited by hand
(see `Tests/Golden/README.md`). A missing golden fails the test.

## Companion folder (D12)

One folder beside the script, `<script name>.fountainstudio`, replaces the Electron companions:

    The Last Signal.fountain            plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      project.json    format version, revision state, view state, assistant memory
      bible.json      entries; images referenced by file name
      bible/          portraits (PNG, HEIC, or WebP imported from Electron; size-capped)
      versions/       one plain .fountain per version + index.json
      backups/        rotated copies of the last saves

The exact schema, limits and the Electron inventory are in `FORMAT.md`. Created lazily. A newer major `format` is refused (read-only), unknown fields of the current version
are preserved. The folder is not declared as a package: Finder shows a normal folder.
Electron companions are imported once, one way, by an isolated module.

## FountainCore (Step 1)

Ports of `src/shared/fountain/*` (frozen TS), proven against the goldens (I1) and the vitest cases.

| File | TS origin | Public API |
|---|---|---|
| `Mask.swift` | `mask.ts` | `maskAnnotations(_:)` (boneyard and notes become spaces, same UTF-16 length) |
| `Lexer.swift` | `lexer.ts` | `lexDocument(masked:)`, `splitLines`, `splitCharacter`, `isUpperCase`, `LexedLine`, `LineKind` |
| `Inline.swift` | `inline.ts` | `parseInline`, `inlineMarkerRanges`, `stripEmphasis` |
| `Parse.swift` | `parse.ts` | `parseScreenplay(_:)` (text or `LexDocument`): `Screenplay` with elements, scenes, sections, characters, locations, diagnostics; `parseHeading`, `classifyTimeOfDay`, `countWords`, `tokenizeWords` |
| `Text.swift` | `text/index.ts` | `foldDiacritics`, `foldedIncludes`, `foldedEquals` |
| `IncrementalLexer.swift` | new | `LexDocument`, `TextEdit`, `RelexResult` |
| `Source.swift` | oracle decoding | `decodeFountainText` (UTF-8, BOM kept as U+FEFF, never `String(contentsOf:)`) |
| `JSSemantics.swift` | n/a | JS `trim`/`\s`/`\b`/`toUpperCase` semantics on UTF-16 units, `OrderedMap` (JS Map), `exactlyEqual` |

Rules the code follows (do not break them in later steps):

- Offsets are UTF-16 code units (JS string indices, `NSString` locations). The lexer works on `[UInt16]`.
- `String ==` is canonical equivalence ("\u{E9}" == "e\u{301}"). Domain code compares code units
  (`exactlyEqual`, unit arrays) and keys maps by exact bytes (`OrderedMap`). Tests do the same.
- Text is never normalised; a BOM stays U+FEFF; CRLF and lone CR are kept (I2).
- TS behaviour is replicated, quirks included; Unicode predicates follow the Swift runtime's Unicode
  data (newer than Node's ICU for a few thousand rare scalars, see the step 1 report).

### Incremental re-lex contract

`LexDocument` holds the lexer result (source units, masked units, annotations, lines) plus the per-line
lexer state. `mutating func apply(_ edit: TextEdit) -> RelexResult` replaces a UTF-16 range
(scalar boundaries) and updates the result so that it EQUALS `LexDocument(text: newText)` in every field.

- Masking restarts one unit before the edit (or at the start of the annotation containing it) and stops
  at the first position after the edit where the previous scan was outside an annotation too; old
  annotations after that point are reused, shifted.
- Lexing restarts one line before the first changed line and stops at the first later line whose inputs
  (state before it, emptiness of the previous line) equal the previous version's.
- `RelexResult.changedLines` (new indices): lines before it are unchanged; lines at or after its upper
  bound are the previous line `index - lineDelta`, identically lexed, with `from`/`to` shifted by
  `offsetDelta` and `line` by `lineDelta`. `stats.linesClassified` is the work counter.
- Cost: classification is local (2 lines for a character typed in an action line); the array splices
  and offset shifts are O(lines) integer work. Edits that change masking (`/*`, `[[`) re-lex as far as
  the masking really changes, up to the end of the document.
- `apply(_:newText:)` verifies a caller-supplied text and returns nil without mutating on mismatch.
- The parser is not incremental: `parseScreenplay(document)` derives the AST from a lexed document.

## FountainCore derived models (Step 2a)

Ports of `src/shared/{pagination,stats,diff,repetition,revision,corkboard}`: the vitest cases are ported as
Swift Testing suites and every module has golden parity (I1) on 18 fixtures.

| File | TS origin | Public API |
|---|---|---|
| `Pagination.swift` | `pagination/index.ts` | `paginateScreenplay(_:options:)` and `paginateScreenplay(elements:scenes:options:)`: they take an already parsed document, nothing is re-lexed or re-parsed. `PageFormat` (`letter` 54 lines, `a4` 58), `PaginationOptions` (sections, synopses, notes, `lockedPageStarts`), `PaginationResult` (pages with `number` / `lockIndex`, `scenePages`); `paginatePreview`, `estimateElementLines`, `wrapElement` |
| `Stats.swift` | `stats/index.ts` | `calculateStatistics(_:format:minutesPerPage:)` or `calculateStatistics(_:pagination:minutesPerPage:)` (reuses a pagination the editor already holds), `statisticsToCsv`, `statisticsToJson` |
| `Diff.swift` | `diff/index.ts` | `diffLines`, `collapseToHunks`, `diffScenes(before:after:)`; lines are interned by exact code units before the LCS |
| `Repetition.swift` | `repetition/index.ts` | `findRepeatedPhrases(_:options:)`, `buildSceneDigest`, `SceneView` |
| `Revision.swift` | `revision/index.ts` | `RevisionColour` (`paper`, `next`), `revisedLines`, `alignLines`, `revisedElements`, `sceneNumbering`, `planSceneNumbering` (returns `[TextEdit]`), `pageLabel` |
| `Corkboard.swift` | `corkboard/index.ts` | `sceneBlocks`, `planSceneMove` returning a `SceneMovePlan`, `gapToTargetIndex`, `planSynopsisEdit` returning a `TextEdit?` |
| `Edits.swift` | `apply()` of the TS tests | `[TextEdit].applied(to:)`: reference application of a batch in original coordinates (nil on overlap or out of bounds) |
| `JSValues.swift` | n/a | `jsNumberString`, `jsParseNumber`, `jsRound`, `jsLocaleCompare`, `stableSorted`, `JSONOut` (`JSON.stringify` key order and number format) |

### Corkboard contract (I4)

A reorder is never a stored scene order. `planSceneMove` returns a `SceneMovePlan`: `changes` is a list of
`TextEdit` (UTF-16 ranges in the ORIGINAL `.fountain` text, ascending, non-overlapping: one removal and one
insertion) and `caret` is where the moved heading starts afterwards. The caller applies the whole batch in one
transaction (one undo step). `planSceneNumbering` and `planSynopsisEdit` follow the same rule.
Witness: `DerivedParityTests.corkboardMatchesGolden` applies the Swift edits to the fixture and compares the
text with the TS output, code unit for code unit, for every golden move and synopsis edit.
`LexDocument.apply` takes one edit at a time, so a batch has to be applied from the last edit to the first
(or with `applied(to:)` on a plain string).

Pagination timings (120 pages, parsed document) are recorded by `PerformanceRecordTests` (`PERF pagination` lines).

## FountainCore companion models and assistant (Step 2b)

Pure code, no file access (FountainStore, Step 4, reads and writes the files).

| File | TS origin | Public API |
|---|---|---|
| `JSON.swift` | n/a | `JSONValue` (a `JSON.parse` value: ordered keys, last duplicate wins, strict grammar, depth <= 128), `encoded()` (sorted keys, 2 spaces, trailing newline); `Codable` |
| `CompanionSupport.swift` | n/a | `CompanionError` (`unreadable`, `invalidFormat`, `newerFormat(Int)`, `invalidSchema`), `companionFormatVersion`, `isCompanionId`; internal `Rec`, `jsEntries` (JS property order) |
| `ProjectFile.swift` | `appdata/index.ts` | `ProjectFile(decoding:)`, `encoded()`: `view`, `revision`, `assistant`; `Finding`, `FindingsState` |
| `BibleFile.swift` | `bible/index.ts` | `BibleFile(decoding:)`, `canonicallyOrdered()`, `BibleEntry`, `sanitizeBibleName/Field`, `isBibleImageName` |
| `VersionsIndex.swift` | `snapshots/index.ts` | `VersionsIndex(decoding:)`, `VersionEntry`, `VersionNaming` (slug, stamp, file name, `parse(fileName:)`, time zone explicit) |
| `ElectronImport.swift` | `main/files/*` | `ElectronAppData.parse`, `ElectronBible.parse`, `ElectronSnapshotIndex.interpret` (the old sanitizers), `ElectronImport.run(_:)` -> `ElectronImportResult` (new models, `ImportFileCopy` plan, `ImportReport`) |
| `AI.swift` | `ai/index.ts`, `ai/rewrite-contract.ts` | prompt constants and builders, `parseRewriteVariants`, `acceptRewriteVariants`, `parseShortSuggestions`, `parseCharacterNameSuggestions`, `parseInconsistencies(_:now:)`, `parseBibleDraft`, `chunkScenes`, `buildCharacterVoiceContext`, the rewrite contract |

Rules: a decode throws only for what makes the file unusable as a whole (`CompanionError`); inside, every
value is sanitised like the TypeScript did. Unknown fields are kept where `FORMAT.md` says. The importer reads
the OLD files with the old rules (dropping unknown fields, which it reports) and is meant to be deleted
once the owner's scripts are migrated. `Date.now()` (ids of findings) and the time zone (version file names)
are parameters, never read from the clock.

Not ported: `sanitizeAiConfig`, request limits and endpoint origin checks of `ai/` (provider configuration,
Step 9), snapshot catalog diagnosis and repair over a directory (Step 8; the rule is in `FORMAT.md`, the
pure naming pieces are here), bible facts / reconciliation / grouping (Step 7).

## FountainEditor (Step 3)

An AppKit TextKit 2 editor, one `NSTextContainer`, hosted in a bare window (`EditorWindow`). The
`NSTextStorage` of its `NSTextContentStorage` holds EXACTLY the file text (I2): everything below is
attributes, view drawing or layout geometry, never characters.

| File | Role |
|---|---|
| `EditorController.swift` | `FountainEditorController`: owns the view, storage, `LexDocument`, options; the edit path (storage delegate -> `LexDocument.apply` -> restyle `changedLines` +-1), counters |
| `EditorController+Plan.swift` | page plan scheduling (debounced, off the main actor), geometry, hidden-text selection rules, typewriter, line bar actions (undoable edits), debug save |
| `LineStyler.swift` | attributes per line: element columns, fonts, emphasis, hidden syntax, hidden annotations, focus dimming |
| `PagePlan.swift` | `makePagePlan`: Core pagination -> per-line spacing, page labels, MORE / CONT'D flags, scene numbers (pure, `Sendable`) |
| `PageGeometry.swift` | `EditorMetrics` (em scale, Letter / A4, margins), `ElementColumn`, `EditorOptions` |
| `FountainTextView.swift` | `NSTextView` subclass: drawing of desk, sheets, page numbers, scene numbers, current-scene bar; ⇥ / ↩; selection filter |
| `LineBarModel.swift` | pure line bar rules (current element, ⇥ cycle, ↩ next element, click on a segment) |
| `EditorHost.swift` | scroll view + floating line bar + bare window |
| `EditorDemo.swift`, `EditorBench.swift` | `--editor-demo <file>` / `--editor-bench <file>` debug entries (also `make editor-demo`, `make editor-bench`) |
| `PaperPalette.swift`, `EditorFonts.swift` | the single definition of the paper tokens (the app's `Theme.Paper` is built from it); Courier Prime lookup |

**Scale.** 1 em = 12 pt printed = 14.5 view points (`--page-fs` of the mockup, 1.2083x). Letter is 51 x 66 em,
A4 49.61 x 70.16 em, margins 9 em left and 6 em top / right / bottom, text column 36 em (6 in) on both formats
(A4 loses right margin rather than wrap differently from the paginator), 1 em line height (6 lines per inch).

**Styling.** Each source line is one TextKit paragraph. `didProcessEditing` turns the storage edit into a
`TextEdit`, `LexDocument.apply` returns `changedLines`, and only those lines (+-1 for the collapse rule) are
restyled with `setAttributes`. A 1-character edit in an action line of the 120-page script classifies 2 lines and
restyles 3 (witness in `StylingIncrementalityTests`). `counters` exposes the work.

**Page breaks (D5).** Core pagination runs on a snapshot of the lexed document in a detached task (never the main
thread), 150 ms after the last edit; a generation counter discards a result superseded by a newer edit
(`stalePlansDiscarded`), otherwise the `PagePlan` is applied on the main actor. Breaks are rendered without
characters, and WITHOUT exclusion paths (measured: any `exclusionPaths` makes TextKit 2's per-keystroke cost grow
with the caret's distance from the document start: 2 / 18 / 101 ms at top / middle / end of 120 pages):
(1) a sheet break is real paragraph spacing: at an element boundary the paginator chose, `paragraphSpacing` of the
line BEFORE the break line is the free rows of the sheet plus the whole gap between the sheets (13.655 em: the
24 pt desk gap and the margins, plus the (MORE) row and the next sheet's (CONT'D) row); TextKit positions everything
below from it, so the break line lands exactly on the next sheet's text top and nothing needs moving;
(2) a paragraph that the paginator splits across two sheets is laid out by `PagedFragment` (a custom
`NSTextLayoutFragment` from `NSTextLayoutManagerDelegate`): the lines that would fall in the gap are drawn below
it, and the same gap is added as paragraph spacing after the paragraph that holds the sheet's last line (the plan
finds it from the wrapped line counts), so the paragraphs below start where the drawn text ends. The drawing never
moves a line that TextKit does not know about: an earlier version enlarged the fragment frame instead, TextKit
ignored the larger frame for the paragraphs below in some layout paths (a jump to the middle of the document),
and every line after a forced page break was drawn on the same row (`NoOverprintTests`). Blank lines are never moved.

**Contiguous layout (D20, D21).** Sheets are drawn at fixed positions from the plan, so the text must sit at its real
position. TextKit 2 does not guarantee that: it lays a viewport out from an anchor estimated from the cached frames
of the whole document and gives the anchor the estimated position. Measured on the 120-page script: stepping by
660 pt through a laid-out document is exact, but a jump (forward or backward) or a move that follows a viewport
elsewhere anchors at an estimate (30 of 30 shown fragments 3-75 em off), because TextKit drops the fragments away from
the viewport when it moves; `ensureLayout` from the top to the target first makes it exact. Fragments laid out at an
estimated position stay cached as valid, so layout must be invalidated before it is laid out in order (the earlier
"175 s, no change" try returned them from the cache and walked from the start for every pass).

Mechanism. `layoutValidOffset/Y` is the end of the contiguous layout known to be valid from the top.
(1) `FountainTextView.viewportBounds(for:)` and the clip view's scroll notification call `prepareLayout`: a move of
more than 1.2 viewports, or one beyond a valid end that is not the end of the text, drops the valid layout to the top
(`invalidateLayoutTail` once, then chunks of 80 lines are only ensured, in order, down to half a viewport below the
viewport). (2) TextKit's own scroll observer runs first and lays the viewport out from an estimate; the first pass
after a jump relocates, the second uses the real frames. `settleViewport` (also at the end of every pass,
`textViewportLayoutControllerDidLayout`) repeats the pass until the fragments shown cover the visible rectangle (a
sheet gap at the top is not a fragment), the viewport does not start far above it, and the frames of probes (three
fragments in the visible rectangle) and of the chunk starts nearby are where the in-order layout put them; if a pass
moved them the layout is redone from the top (once per scroll position). This was the window defect of D21: the
fragments shown sat 8000 pt above the visible rectangle (an empty sheet at pages 138 and 139) because the pass after the
notification anchored at an estimate and nobody repeated it; headless tests called `layoutViewport` once and did not
see it. (3) `apply(plan:)` drops the valid end to the first line whose spacing or split state changed, rewrites those
spacing attributes and invalidates the tail. (4) The caret rectangle extends the layout through the caret first.
(5) Catch-up (D21): after an edit, a plan and whenever the valid layout was dropped, `scheduleCatchUp` runs slices of at
most 4 ms (20-line chunks) with a 1 ms pause between them on the main actor, so a key waits for at most one slice and
the slice that follows comes after its display; it runs until the valid end is the end of the text. (6) Open:
`layOutWholeDocument()` computes the plan and lays the whole document out before the first display; if that is
predicted to take longer than 150 ms (`LayoutProgressPolicy`, unit-tested, 100 ms for a far jump) the host shows its
window with a progress bar and the work goes on in slices. The jump path itself is synchronous; its progress bar
uses the same policy.

ACCEPTED (D21): every laid-out fragment below the caret is updated by TextKit at each edit, so keystrokes cost more
the more of the document is laid out below the caret. Release, on-screen, generated-120pages, n = 240, median / p95:
with the whole document laid out: top 20.1 / 20.6 ms, middle 12.5 / 13.2, end 5.7 / 5.8; while the catch-up runs
(slice between keys): top 22.2 / 24.3, middle 12.8 / 15.9, end 6.3 / 9.8; first keys of the benchmark (catch-up idle,
document partly laid out) top 8.5 / 9.0, middle 6.4 / 6.8, end 5.9 / 6.1 (tight figures before D21: 1.7 / 2.4 / 1.2).
Open: plan + whole-document layout before the first display 145 ms (layout 107 ms, 26 slices), under the 150 ms
threshold. After an edit at the top the plan applies 270 ms later and the document is fully laid out 495 ms after that
(765 ms from the edit). Jumps (median / max of 7): top -> page 70 56 / 127 ms; top -> last page 104 / 191; last -> page
70 backwards 126 / 184; top -> last page after an edit at the top and its plan 104 / 265 (one run over 250 ms).
Witnesses: `NoOverprintTests` (static, 80 cases; after typing at 0.0 / 0.5 / 1.0 with a scroll-through and page-start
convergence on four fixtures; 30 seeded random jumps after an edit at the top), `WindowedLayoutTests` (a real window:
for every catch-up state 0 / 3 / 12 / 40 slices / complete, pages 1, 70, 137, 138, 139 and the last page: fragments
cover the visible rectangle and equal a fresh layout; the demo's open path at pages 1, 70, 137-140),
`catchUpReachesTheEndOfTheDocumentWithoutInput`, `theProgressIndicatorAppearsOnlyAboveTheThreshold`. Bench modes:
`BENCH_D21`, `BENCH_JUMPS`, `BENCH_AFTER_APPLY`.

**Keystroke cost (I5, recorded, not asserted).** Release build, on-screen window, `NSTextView.insertText` +
viewport layout + display, generated-120pages, n = 240 per position, median / p95: tight typing top 2.24 / 2.53 ms,
middle 2.44 / 2.64, end 1.45 / 1.53 (a stock TextKit 2 view: 1.32 / 1.73, so our view costs about 1.2-1.7x of it).
Paced typing (30 ms between keys) costs 15-19 ms median at all three positions (about 1.4-1.7x of the stock view,
which gives 11.1 ms in the same mode); disabling the plan, the sheet gaps or the drawing changes nothing, a busy wait
instead of the sleep gives 3 ms again. The cause is the CPU's idle-wake state, not the editor: a plain arithmetic
loop (no AppKit) takes 1.49 ms back to back and 4.16 ms right after a 30 ms sleep (2.8x), and the same wake penalty
is in every code path that runs after the thread slept. The factor of our view over a stock `NSTextView` is
constant (about 1.4-1.7x) in both modes and does not depend on the position in the document. Bench modes:
`--editor-bench` with `BENCH_PACED`, `BENCH_STOCK`, `BENCH_CONTROL`, `BENCH_SOLO` (environment).

**Hiding** (notes, boneyard, sections, synopses) is attributes only: hidden ranges get a 0.1 pt clear font, a line
that shows nothing gets a 0.01 pt line height, and a blank line that follows hidden lines collapses when a blank
precedes them (so the paginator's single blank line is what remains). The characters stay in the storage, copy is
faithful, toggling returns the same bytes. The caret never rests inside hidden text: it is moved to the far edge
(moving forward) or near edge (backward) of a hidden stretch, to the next visible line start or previous visible
line end for hidden lines; a selection keeps hidden text it spans but its edges are visible. Typing next to hidden
text edits only visible characters. At the very end of a document that ends with hidden lines the caret can sit
after them.

**Line bar (Final Draft conventions, owner decision 2026-11-29; the Electron build had none).** All are `TextEdit`s
applied through the text view in one undo group.

| Current element | ⇥ becomes | ⇧⇥ becomes | ↩ at end of line opens | separator |
|---|---|---|---|---|
| Scene | Action | Transition | Action | blank line |
| Action | Character | Scene | Action | blank line |
| Character | Transition | Action | Dialogue | one break |
| Dialogue | Parenthetical | Parenthetical | Action | blank line |
| Parenthetical | Dialogue | Dialogue | Dialogue | one break |
| Transition | Scene | Character | Scene | blank line |

A cue the user has just typed (upper case, extensions such as `(V.O.)` or `^`, after a blank line) is lexed as Action until a line follows it. `LineBarModel.anticipatesCharacter` runs the Core lexer on the document with a probe line after it (never a copy of the rule): ↩ at its end then inserts ONE break (Character → Dialogue), the line bar shows Character on it and Dialogue on the empty line below, and while the caret is on that empty line the cue is DRAWN as a Character (centred; attributes only, the text is unchanged). Leaving the empty line, or ↩ on it, falls back to what the lexer says (Action).\n\nAn EMPTY line takes the element its position implies: Dialogue under a Character or Parenthetical, Scene after a
blank line that follows a Transition, else Action. ⇥ / ⇧⇥ on it inserts the starter of the target: `@` (Character),
`()` with the caret inside (Parenthetical), `INT. ` (Scene), `>` (Transition); nothing when the target is Action or
Dialogue. Re-typing keeps the line's text, using the natural spelling when the lexer reads it back as the target
(upper-case for Character / Transition) and the forced form (`.` `!` `@` `>`) otherwise; Dialogue and Parenthetical
need a cue above (no forced form), so they are skipped (no edit) elsewhere. ↩ elsewhere than at the end of a
non-empty line is the plain line break.

**Known limits.** Keystrokes cost 6-22 ms at 120 pages once the document is laid out (D21, accepted, see above); a far jump costs up to about 260 ms; at the very end of the document TextKit moves frames with every pass (the layout is redone once per scroll position and then left as TextKit has it). Lines the paginator does not count (visible `[[notes]]`, extra blank lines) overflow a full sheet
and the last element lands on the next one; hidden, the displayed breaks equal Core's on every fixture and on
`typesetter-script` (generated-120pages 138 / 138, 100 %). Intentional divergences from the TS: lyrics get their
leading blank line (Q20), action, scene headings, centered text, sections and synopses wrap at 60 characters like
the 36 em column (Q21), the wrap follows the typesetter with widths in cells (Q22, Q23). A tab is one cell wide in the editor (the paragraph style's default tab interval is 0.6 em), as the paginator
counts it. Title block lines the parser does not take as keys are drawn as title text. Margin notes are Step 3b.

## Build

Run from `native/`:

    swift build            # debug build
    swift test             # all suites (alias: make test)
    make app               # dist/Fountain Studio.app, release, ad-hoc signed
    make run               # build and open
    make install           # copies into /Applications, REPLACING an installed app
    make dmg               # TODO (Step 10)
    make editor-demo       # Step 3: open the editor test window (FILE=, STATE= optional)
    make editor-bench      # Step 3: release timings (I5)
    make clean
    scripts/make-icon.sh   # regenerates assets/AppIcon.icns from ../build/icon.png

`make app` copies the SwiftPM resource bundles (`FountainStudio_*.bundle`) into `Contents/Resources`,
where `Bundle.module` looks for them.
