# Architecture (native port)

Status: every step of the port is implemented (Steps 0 to 10). The Electron sources were removed from the repository after the port; they remain at the tag `electron-final`. Decisions: section "Decisions" below (the D numbers used throughout).

## Decisions

The D numbers cited in this document and in source comments. Gaps (D2, D8–D11) were process choices of the port.

| # | Decision |
|---|---|
| D1 | One SwiftPM package, zero external dependencies, no Xcode project. Libraries `FountainCore` (Foundation only), `FountainStore`, `FountainAI`, `FountainPDF`, `FountainEditor`, `FountainAppModel`, executable `FountainStudio`. Rejected: one app target (domain testable only through the UI), an Xcode project (breaks the `make` workflow). |
| D3 | The TypeScript build of the Electron app is the oracle, never a source to translate blindly: its outputs are the goldens (section "Oracle"). |
| D4 | `NSDocument` on the plain `.fountain` file, companions beside it, no App Sandbox (distribution outside the App Store). Rejected: a file package wrapping the script (the script must stay a plain file); SwiftUI `DocumentGroup` (value snapshots do not fit incremental edits and a shared undo manager). |
| D5 | Editor: TextKit 2, one text container, pages drawn by the view. Page breaks are paragraph spacing at break lines; page backgrounds, numbers and revision marks are drawn outside the text storage; notes and boneyard are hidden with attributes, never by editing the text. |
| D6 | Localization: a String Catalog (EN, FR) compiled by `swift build`; a test diffs the key sets. |
| D7 | Settings: app-wide in `UserDefaults`, per script in the companion folder; assistant profiles in `UserDefaults`, keys in the Keychain. |
| D12 | Companion folder `<script>.fountainstudio/` beside the script (`script.json` (`project.json` in format 1), `bible.json`, `bible/`, `versions/`, `backups/`), versioned by a `format` field, not a package. Electron companions are imported once, one way. Details: `docs/FORMAT.md`. |
| D13 | Notes in the right margin (marker on the page, card beside it); never laid out in the page, so the screen pagination is the printed one. |
| D14 | ⇥ / ↩ follow Final Draft conventions. |
| D15 | Lyrics get their leading blank line (fixes a TypeScript bug; intentional golden divergence, listed by name). |
| D16 | Scene colour is automatic only (INT / EXT, time of day, none). |
| D17 | Action prints 60 characters wide (6 in column, Courier 10 cpi), fixing the TypeScript 61; intentional golden divergence. |
| D18 | Printed = displayed: pagination wraps like the typesetter (word wrap at the last fitting space, grapheme break for overlong words, widths measured in Courier cells through CoreText). |
| D19 | Lazy viewport-bounded revalidation of the page plan. Superseded by D20. |
| D20 | Exact page layout: the text is laid out contiguously from a valid watermark to the viewport before it is shown; whole at open, then catch-up in short slices interleaved with typing; a far jump may cost about 250 ms. TextKit 1 rejected. |
| D21 | Keystroke cost is accepted to grow with the laid-out tail (TextKit 2 updates every fragment below the caret): exact positions on screen take priority. |
| D22 | (implemented, plan step 3a; plan D-A) Shared state of a project = one `ProjectSession` per project root, a main-actor object ref-counted by the open documents, owning the project files, its own `UndoManager`, a debounced autosave and a file presenter. Rejected: each document writing the shared files (race, two undo stacks), a hidden `NSDocument`. |
| D23 | (implemented, plan step 3a; plan D-B) The project index is derived and in memory (`ProjectIndex`: one `ScriptAnalysis` per member script plus cross-script tables), cached per file by (path, size, date) and per lex generation; never persisted (a persisted index would be a second authority, I4). |
| D24 | (implemented, plan step 3a; plan D-C) Undo follows the view: Script view undoes the script, Bible / Ideas undo the project (`windowWillReturnUndoManager` returns the session's manager); a bible edit never sits in a script's undo history. |
| D25 | (planned; plan D-D) Retrieval for Ask is lexical + entities, zero dependency: scenes of every member script scored by entity hits plus BM25 over folded words, packed under a character budget with `[script · Sc. n · heading]` tags. Embeddings rejected for now. |
| D26 | (planned; plan D-E) Ask, canon extraction and sparring ask the model for JSON (`script`, `scene`, `quote` per claim), parsed with one bounded repair; every quote is verified by the locator before it is shown as cited. A plain-text answer is never shown as a cited answer. |
| D27 | (models implemented in Step 1, resolution planned; plan D-F) References are `(script relative path, scene heading, quote)`, never offsets (`SourceRef`); resolved against the current text at display time; a moved script is found again by file name when exactly one candidate exists. |
| D28 | (manifest: Step 1; `script.json` rename: implemented in Step 2; plan D-G) Vocabulary: "project" names the universe. The project folder's state file is `manifest.json`; the script companion's `project.json` became `script.json` in companion format 2, upgraded lazily (the next write of the script state writes `script.json` and removes `project.json` last; both present = `script.json` wins; opening never writes). |
| D29 | Stock fiction is fought in code, not by naming it in a prompt (a named word primes it): the names task appends a spread drawn at random (three initials, `buildNameSpreadInstruction`) to its TypeScript-parity user prompt and drops from the answer the first names models overuse and the names in use (`dropStockAndUsedNames`, Core `StockPatterns.swift`); the open sparring runs (Questions, Options) carry an anchor in the card's specifics. Source: "Elias in the Lighthouse, Again?", arXiv 2605.26492. |

## Targets

SwiftPM, Swift 6 language mode, macOS 27, zero external dependencies, no Xcode project.

| Target | Kind | Owns | Depends on |
|---|---|---|---|
| `FountainCore` | library | Lexer, parser, inline, pagination, stats, diff, repetition, revision, corkboard operations, Codable models of the companion folder, AI prompts and response parsers. Foundation only. | none |
| `FountainStore` | library | Atomic writes, backup rotation, companion folder, versions directory, Save As copy, file presenters. | Core |
| `FountainAI` | library | Provider adapters on URLSession, streaming, Keychain. | Core |
| `FountainPDF` | library | CoreGraphics / CoreText renderer fed by Core's pagination (`makePDFPlan`, `layoutPDFPages`, `renderPDF`, `makePrintOperation`). | Core |
| `FountainEditor` | library | TextKit 2 text view, styling, page geometry, margin drawing, line bar model. | Core, AppKit |
| `FountainAppModel` | library | GUI logic without SwiftUI (palette ranking, inspector selection, view state). Also owns the UI string catalog. | Core |
| `FountainStudio` | executable | SwiftUI shell, `NSDocument`, windows, sheets, settings, theme, bundled fonts. Product `FountainStudioApp` (the name `fountain` is reserved for a future CLI). | all |

Dependency direction: `FountainStudio` -> everything; `Store`, `AI`, `PDF`, `Editor`, `AppModel` -> `Core`;
`Core` -> nothing. Libraries never depend on each other except through Core.

Tests: `FountainEditorTests` (I2 on the editor, styling incrementality, undo, hiding, page plan convergence, typewriter, focus, line bar model), `FountainCoreTests` (golden presence, golden parity, ported vitest cases, incremental re-lex witness, I2 round-trip, recorded timings), `FountainAppModelTests`
(localization key sets, I9; navigator lists, current scene, stats tags, palette ranking, session analysis), `FountainStudioTests` (NSDocument read / write on every fixture, external edits, navigator click).

## Localization

String Catalog `Sources/FountainAppModel/Resources/Localizable.xcstrings` (EN + FR). `swift build`
compiles it into `en.lproj` / `fr.lproj` `Localizable.strings` inside the target's resource bundle
(checked in Step 0). `LocalizationTests` diffs the compiled key sets: a key missing in one language fails.

## Oracle

The frozen TypeScript domain (`src/shared`) is the reference, never a source to translate blindly. The TypeScript sources and
the oracle scripts are no longer in the tree: they are at the tag `electron-final` (every `src/…`, `test/…` and `scripts/oracle/…`
path in this document and in source comments refers to that tag). The goldens are frozen; to regenerate them, check the tag out in a
separate worktree (`git worktree add ../fs-electron electron-final`, then `npm ci` there) and run, from that worktree:

    npx tsx scripts/oracle/dump.ts

which writes `native/Tests/Fixtures/*.fountain` (oracle set) and `native/Tests/Golden/<fixture>.<module>.json` (in that worktree's
layout; copy them to `Tests/` here)
(modules: `lexer`, `parse`, `inline`, `pagination`, `stats`, `diff`, `repetition`, `revision`, `corkboard`, `ai`;
the Step 2a modules and `ai` are written without indentation, they are large). Step 2b also writes
`Tests/Fixtures/electron/{appdata,bible,snapshots}/*.json` (old-format files, valid and damaged),
`Tests/Fixtures/ai/*.txt` (recorded provider answers) and their goldens
(`electron-<kind>-<name>.sanitized.json`, `electron-snapshot-names.names.json`,
`ai-response-<name>.parsers.json`, `ai-constants.static.json`, `ai-contract.cases.json`); the code is in
`scripts/oracle/{electron,ai}.ts`.
Step 3c adds `scripts/oracle/completion.ts` (run apart, with `--tsconfig tsconfig.base.json`): `Golden/completion-<name>.cases.json`,
which `dump.ts` leaves in place.
Swift tests consume them through SwiftPM resources (`Bundle.module`). Goldens are never edited by hand
(see `Tests/Golden/README.md`). A missing golden fails the test.

## Companion folder (D12)

One folder beside the script, `<script name>.fountainstudio`, replaces the Electron companions:

    The Last Signal.fountain            plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      script.json     format version, revision state, view state, assistant memory (project.json in format 1, read lazily)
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
| `CompanionSupport.swift` | n/a | `CompanionError` (`unreadable`, `invalidFormat`, `newerFormat(Int)`, `invalidSchema`), `companionFormatVersion` (2), `isCompanionId`; internal `Rec`, `jsEntries` (JS property order) |
| `ScriptFile.swift` | `appdata/index.ts` | `ScriptFile(decoding:)`, `encoded()`: `view`, `revision`, `assistant`; `Finding`, `FindingsState` (was `ProjectFile`; D28) |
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
pure naming pieces are here), bible facts / reconciliation (Step 7: in `FountainAppModel/BibleModel.swift`, because they derive from the `ScriptAnalysis`; the Electron location grouping suggestions are not ported).

## Projects (plan step 1)

Status: the projects and second-brain plan (`.hermes/plans/2026-12-01_projects-and-second-brain.md`) is implemented through its last step (9: Ideas and the sparring partner, below). Its sections follow in step order.

Pure models of the project folder (`<Name>.fountainproject/`, `docs/FORMAT.md` "Project folder (format 1)"), in
`FountainCore`, Foundation only, no file access (the disk is Step 2, the session and UI Step 3). Plan:
`.hermes/plans/2026-12-01_projects-and-second-brain.md`. (The disk side is the next section; the script companion became format 2 there.)

| File | Public API |
|---|---|
| `ProjectSupport.swift` | `projectFormatVersion` (1, independent of `companionFormatVersion`, now 2), `SourceRef` (`script`, `scene`, `quote`), `isProjectScriptPath`, `isCollectionFolderName`; internal helpers shared by the files (`projectRoot`, id claims, id and source list readers) |
| `ManifestFile.swift` | `ManifestFile(decoding:)`, `encoded()`: `name`, `ProjectBrief` (`BriefTheme`, `BriefReference`), `collections` (`CollectionNote`), `ContextSwitches`, `assistant` (verbatim); `moodImageName(id:ext:)`, `isMoodImageName` |
| `WorldFile.swift` | `WorldFile(decoding:)`: `WorldRule`, `WorldEvent` |
| `CanonFile.swift` | `CanonFile(decoding:)`: `CanonFact`, `CanonProposals` / `CanonProposal` (a cache, not preserved), `canonFieldKeys`, `isCanonField` |
| `IdeasFile.swift` | `IdeasFile(decoding:)`: `IdeaCard`, `IdeaKind`, `SparringEntry` / `SparringList` / `SparringItem` (a cache; an item over `maxSparringItemLength` = 300 units is dropped, not cut) |
| `BibleFile.swift` (changed) | `BibleRelation`, `BibleEntry.relations` (optional, absent bytes stay absent), `bibleFormatVersion` (its own constant, 1: the codec no longer follows `companionFormatVersion`; bytes of every bible fixture verified identical) |
| `ProjectMembership.swift` | `ProjectMembership.resolve(entries:)` over `ProjectEntry` -> `ProjectMember` (relative path, collection) and `ProjectExclusion` (reason); `ProjectLocator.locate(ancestors:)` over `ProjectAncestor` -> `ProjectLocation` (`project`, `ambiguous`, `loose`) |

Every file decodes with the companion rules (`CompanionError`; wrong type -> default; strings cut in UTF-16 units;
malformed entries dropped; a repeated id keeps the first), keeps unknown fields where `FORMAT.md` says (root, each
rule / event / fact / card / relation, Brief, collection values) and encodes deterministically. `companionRoot` gained
a `current:` parameter so each file kind is gated by its own constant. A reference never holds an offset (D27).
Membership and location are decisions over a listing the caller made, so the symlink and walk-bound policy stays
testable without a disk.

## Projects on disk (plan step 2)

`FountainStore` (Foundation + Core), `docs/FORMAT.md` "Project folder (format 1) > On disk (Step 2)" and "Companion
format 2". The session and the Bible on the project are plan step 3a ("Project session and index" below); creating a project from the UI and the migration of companion bibles are step 3b.

**Rename (D28).** Core `ProjectFile` is `ScriptFile`; `companionFormatVersion` is 2 (`script.json`,
`versions/index.json`; format 1 reads, everything is written as 2); `bibleFormatVersion` stays 1. `CompanionFile.project`
is `.script` (raw value `script.json`), `CompanionLayout.projectFile` is `scriptFile`, plus `legacyProjectFile` for the
read and the removal. `CompanionSet.project` and `CompanionDirty.project` keep their names (the property holds the
script's state; renaming them would touch every document and test for no behaviour). `CompanionFingerprint` holds
`script` and `legacyScript`: an external edit of either name is detected. `CompanionStore.load` reads `script.json`, else
`project.json`; it never writes. `CompanionStore.write` of the script state writes `script.json`, then (after the other
removals) removes `project.json`; a legacy file of a newer major keeps the folder read-only.

| Type | Role |
|---|---|
| `ProjectLayout(root:, folderName:)` | URLs of `<root>/<folderName>/` and its `manifest.json`, `bible.json`, `bible/`, `world.json`, `canon.json`, `ideas.json`, `moods/`; `url(of: ProjectFileKind)` |
| `ProjectStore` | `load(layout) -> (ProjectSet, ProjectFingerprint)` (never throws, never writes); `write(set, dirty:, changes:, to:, io:)` (order: plain files -> bible -> world -> canon -> ideas -> manifest -> removals; dirty-only, default-absent files not created, `.damaged` once, a newer file = whole project read-only `ProjectStoreError.readOnly`, temporaries older than 60 s swept); `create(in:name:io:)` (staging `.<id>.creating`, one rename; refuses a second project in the folder and an invalid name) |
| `ProjectSet`, `ProjectDirty`, `ProjectFileChanges`, `ProjectFingerprint`, `ProjectFileKind` | The five files with per-file health (`CompanionHealth`: absent / ok / damaged / newer), the dirty flags, the plain-file writes and removals (`bible/<name>`, `moods/<mood image name>`), the bytes compared for external edits |
| `ProjectLocator.find(forScript:home:)` | Extension of Core's `ProjectLocator` (one type name in both modules): the chain of ancestors of the resolved script, child directories (never symlinks) ending in `.fountainproject`, bounded after home or at the volume root; Core's `locate` decides; returns `ProjectDiscovery` (`project(root:folderName:)`, `ambiguous(folder:names:)`, `loose`) |
| `ProjectScanner.scan(root:prune:)` | `FileManager.enumerator(atPath:)` without following links -> `ProjectEntry` -> Core's `ProjectMembership.resolve`; pruning only saves descent, members and report are the same without it |

Tests (real temporary directories): locator (nearest, ambiguous, loose, symlinked project folder, symlinked ancestor,
home bound, home through a link), scanner (fixture with versions, backups, hidden, `.rtfd`, loop, nested project,
two collections; pruned = unpruned), store (round trip and order, lazy, damaged, newer, paths and sizes, sweep), fault
injection (fail / kill / disk full at every step of a full write, of a first write, of `create`, and of the
`project.json` -> `script.json` upgrade).

## Project session and index (plan step 3a)

`FountainStudio/ProjectSession.swift`, `FountainAppModel/ProjectIndex.swift`; decisions D22, D23, D24. A script inside a
project (`ProjectLocator.find`) uses the PROJECT's bible, shared live by every window of that project. A loose script
had, in 3a, today's behaviour (companion bible); since 3b it has no bible (see "Project creation and bible migration"). Not in 3a:
creating a project from the UI, migrating companion bibles, the migration sheet (3b, below); navigator, collections, Welcome
(4); peek / Context (5); Brief / World / relations (6); Canon, Ideas, AI (7–9).

**Ownership.** `ProjectSession` (`@MainActor`, a plain class, NOT `@Observable`: it pushes its state into the
`SessionModel` of each attached document with `mirror(into:)`, so the views keep observing the window's `SessionModel` as
before). It owns `ProjectSet` + `ProjectFingerprint` (the bytes last read or written), the dirty flags and pending
`ProjectFileChanges` (portraits), the read-only state (a newer format: edits refused with `project.error.readOnly`),
ONE `UndoManager`, the write through `StoreIO` (`ProjectStore.write`) and two `NSFilePresenter`s. Documents never write
the project; the session never writes a script (I-P5).

**Lifetime.** Registry keyed by the standardized, symlink-resolved path of the `.fountainproject` folder.
`FountainDocument.syncProjectMembership()` attaches on open (`openCompanions`), on a file URL change (`fileURL` didSet:
move, Save As) and on `move(to:)`; it detaches on `close()` or when the file leaves the project. The session lives while
at least one document is attached; the last detach writes what is pending and drops the session. A failure there is shown
(`ProjectSession.presentFailure`), nothing is swallowed.

**Write triggers.** (1) Debounced by the `autosaveSeconds` preference after a project edit (0 = only on the events
below); (2) immediately after any attached document's EXPLICIT save (⌘S, Save As, close with Save): the override of
`save(to:ofType:for:completionHandler:)` calls `flushProject()` in the completion handler, after
`DocumentSaver.save` has ended, so a project write is its own call and never inside a document's save transaction;
timed autosaves of the script do not trigger it; (3) the last detach; (4) `applicationShouldTerminate` calls
`ProjectSession.flushAll()`: a failure is shown with Don't Quit / Quit Anyway. A failed write keeps everything pending.

**Bible routing, one door.** `FountainDocument.editBible` (and `bibleImageData`, `bibleThumbnail`, portrait store /
import / paste / drop, `isBibleEditable`) read the project for a member and the companion for a loose script; the pure
`BibleEdits` closures are shared. For a member the edit is applied to the session's bible, portraits go to its pending
`bible/` changes (same `BiblePortrait` normaliser, 2 MB rule at write), the undo step is registered on the SESSION's undo
manager, the document's change count is NOT touched, and every attached window's `session.bible` is refreshed (the
selection stays while its sheet exists). A member whose companion still holds a `bible.json`: the companion bible is left
on disk and ignored, and the status bar says so once per open (`project.companionBible.ignored`).

**Undo follows the view (D24).** `DocumentWindowController.windowWillReturnUndoManager` returns the session's manager
while the window shows the Bible view AND the document is a member; otherwise the editor's. AppKit does the rest (the
window's `undoManager`, the first responder chain, the Edit menu title: proven by `ProjectSessionTests`, through
`window.undoManager`, `firstResponder.undoManager` and `window.validateMenuItem`). An external reload clears the project's
undo stack (its steps describe files that were just replaced).

**External edits.** The root presenter: a change below the project root re-scans the scripts (debounced 500 ms), except
inside `*.fountainstudio` and `*.fountainproject` folders; a change inside `*.fountainproject`, and every app activation,
compare the five JSON files with the fingerprint: no pending change = reload silently and tell the windows
(`project.reloaded`); pending changes = ask once per disk version (Keep My Version / Reload from Disk, as the companion).

**The index (D23).** `ProjectIndex` (pure value): per member script, in membership order (root scripts first, then
collections), its relative path, display name, collection and `ScriptAnalysis`. `ProjectIndexer.build` (off the main
actor) takes `ProjectScanner.scan`, the LIVE analysis of every attached document (keyed by relative path, I-P6) and, for
the others, reads the file (`decodeFountainText`) and builds `ScriptAnalysis(text:)`, cached by (relative path, size,
modification date) in `ProjectIndexCache`; `.fountainstudio/versions/*.fountain` never contributes (the scanner). Rebuilt
on attach / detach, when an attached document's analysis changes (200 ms after the document's own 250 ms analysis delay;
no disk listing then), on root presenter events and on activation; a generation counter drops superseded results. Each
window mirrors the index in `SessionModel.projectIndex`; `SessionModel.bibleIndex` swaps in the window's own live analysis.

**Bible facts across scripts.** `BibleModel.appearances / suggestions / isOrphan / cards / counts` take a `ProjectIndex`;
the single-analysis forms are thin wrappers over an index of one (one implementation). Appearances are grouped by script
(`BibleScriptAppearances`), suggestions are names used in ANY member without a sheet, scene counts add up the scripts.
The Bible header reads "Bible · <project name>" (manifest name, else folder name), "not in the script" becomes "not in the
project". "Appears in" shows the groups; a click on a scene of the window's script goes there, a click on another
member's scene opens that script through `NSDocumentController` (a tab of the same window) and reveals the scene.

**What is not proven.** The Edit-menu title is checked through `window.validateMenuItem`, not by clicking the live menu;
the root presenter is exercised through its handler (`rootChanged`), not by an outside process writing a file; a symlinked
project folder is keyed by its resolved path only through the locator tests of step 2.

## Project creation and bible migration (plan step 3b)

`FountainAppModel/BibleMerge.swift` (pure), `FountainStudio/ProjectMigration.swift` (executor + sheet state),
`FountainStudio/MigrationSheet.swift` (the sheet and the entry points), `CompanionStore.removeBible`,
`ProjectSession.applyMigration`. Mockup contract: `.hermes/mockups/fs-project.html`, state `migrate`.

**BibleMerge rules** (Q3). Input: the project's bible (the base, may be empty) and the incoming bibles in order
`(scriptPath, scriptName, BibleFile, portrait fingerprints)`; output a `BibleMergePlan` with `apply(decisions)`.
- *Matching.* Same kind and the same folded name (`foldedEquals`, the one folding of the bible: accents and case) first; else a
  name or alias both sheets cover = an **alias match** (listed, with a per-match "Keep separate" switch: separate = the
  incoming sheet is added as its own sheet). A sheet added by the same incoming bible never matches that bible's other sheets.
- *Per field* (every prose field of the kind, the picture): equal after whitespace normalisation (spaces and tabs collapsed
  inside a line, ends trimmed: the sanitiser's collapsing, kept per line so paragraphs survive) = merged silently (equality is
  that normalised equality and nothing else: a different text is a conflict even if it is a part of the other); one side empty = filled silently (counted when the result gained text); both different
  = a `BibleConflict` with `left` (the base's, else the earlier bible's value), `right`, the right script's name. Aliases:
  union, folded duplicates dropped, at most 50. Relations: union by target after the id remap, at most 50.
- *Decisions* keep left / keep right / keep both. Keep both = `left + "\n\n" + "From <rightScript>: " + right`, cut at
  4 000 UTF-16 units (cut, never refused). A picture is a conflict when two different byte contents meet (SHA-256 of the
  files): keep left / keep right only, `apply` refuses keep both.
- *Three or more bibles.* The first holder's value is `left` of the first conflict; a later bible equal to an earlier value
  adds no conflict; a later different one is a new conflict whose left is the value the earlier decisions resolve to
  (`effectiveLeft`). So every case is expressible as left / right / both: no rule beyond Q3 was needed (the plan's STOP did not fire).
- *Ids.* An incoming sheet whose id collides with a different sheet of the result gets a deterministic fresh valid id
  (`<id>-2`, `-3`, ...); only the relations of the incoming bible follow it (no other file names sheet ids yet). A portrait
  is copied under `bib-<id>.<ext>` of the sheet it ends up on; the plan lists every copy `(fromScript, fromName, toName)`
  and, when a picture of the base is replaced, the base file to remove.
- *Identical content.* Merging a bible whose content the project already holds (same texts after normalisation) gives no
  conflict, no new sheet and no copy. Convergence after a kill does NOT rest on this: it rests on the migration record below.
- Counts for the sheet: identical sheets, identical fields, empty fields filled, alias matches, conflicts, new sheets, result sheets.

**Executor** (`BibleMigration.run`), the order and why it is crash-safe.
1. (a) The project. *Create:* `ProjectStore.create` (staged under a hidden folder, renamed into place: no half project),
   then `ProjectStore.write` of `bible.json` with the portrait writes: portraits first, `bible.json` second, so no project
   bible names a missing portrait at any instant (I-P5). If the write fails the just-created project folder is removed.
   *Merge:* `ProjectSession.applyMigration` (the session flushes what it holds, then writes the merged bible and the portraits
   the same way; no undo step is recorded and the stack is cleared: a file operation). The `bible.json` written here holds
   the merged sheets AND, in `migrated`, one record per migrated companion: its path below the project root and the SHA-256
   of that companion `bible.json`'s exact bytes as read for the plan (`CryptoKit`, a system framework). One atomic file: the
   sheets and the records exist together or not at all.
2. (b) Only after (a) returned: per migrated script, `CompanionStore.removeBible` (the Store's write path: the portraits the
   companion bible named, then `bible.json`, then an empty `bible/` folder). A script open in a window goes through that
   document (`FountainDocument.removeCompanionBible`: its companion state and baseline follow, nothing is marked edited,
   never behind its back); a closed one through the Store directly. `script.json`, `versions/`, `backups/` are untouched.
3. *A kill at any step.* Before the project's `bible.json` is renamed into place: every companion bible is intact and no
   record exists (the project folder, if it exists, has no `bible.json`; the staging folder is swept by the next create); a
   re-run merges from scratch (create mode, or merge mode through the banner) and decides again. After it: the project holds
   the whole merge and the records; each companion has its bible, a bible whose portraits are gone, an empty `bible/`, or
   nothing. A member script whose companion `bible.json` hash is RECORDED for its path is *already migrated*: no banner, the
   companion bible is ignored (`MigrationSource` is not offered, the merge sheet finds nothing), and the leftovers are removed
   at the next companion write of that document (`FountainDocument.addLeftoverBibleCleanup`, added to the dirty set
   `.bibleRemoved` + the portrait removals; removals go last in `CompanionStore.write`; opening never writes, and nothing is
   written for the cleanup alone: the same lazy rule as `project.json` -> `script.json`). The same cleanup takes an empty
   `bible/` folder a kill left between removing `bible.json` and the folder. So a re-run never re-merges, and the decisions of
   the author (keep left / right / both) survive a kill exactly: the project is not merged into a second time. A companion
   `bible.json` whose hash differs from the record (it changed since) is not migrated: banner as for any leftover bible, and
   not removed. Witness: `ProjectMigrationTests` kills / fails / fills the disk at every primitive of the executor, checks
   after each fault (old bibles intact and no record) or (sheets and records in the project), then reopens: no banner when
   recorded, leftovers gone one companion write later; a keep-left and a keep-right migration both survive the kill and the
   reopen unchanged; a changed companion bible shows the banner again; opening a recorded member writes nothing.
4. A removal that fails is reported (status bar: "An old bible could not be removed… it is already merged and goes at the next companion save"); the
   project is complete and recorded by then, so the leftovers go at the next companion write of that script. The migration has no undo: it is a file operation, the sheet says so.

**Entry points.** `File > New Project…` (`AppDelegate.newProject`, works without a window): an open panel that can create
folders; a folder that is, or lies under, a project gets an alert with Open (reveals the project's folder), otherwise the sheet
on the front window, or in a window of its own (app-modal, same view) when there is none. "Create Project Here…" (File menu,
enabled for a saved loose script only) and the Bible empty state's primary button: the folder is the script's. The banner of a
member script whose companion still holds a bible: "This script still has its own bible (N sheets). Merge it into the
project…" opens the same sheet in merge mode (title "Merge bible · <script>", primary "Merge"). ONE view (`MigrationSheetView`)
with two modes. Create = `ProjectStore.create` under the typed name (default: the folder's name; invalid name = primary
disabled with the reason in the hint slot), the merge write, the removals, then every open document under the folder runs
`syncProjectMembership()` and joins the new session; the status bar says "Project created · N sheets · M scripts".

**Loose scripts (Q2).** `SessionModel.isProjectMember` false: `BibleView` shows `LooseBibleState` (title, one line, "N sheets
in its own bible: they move into the project", "Create project here…") with no gallery and no inspector; every
`FountainDocument` bible edit is refused (`bible.loose.refused`); `session.bible` is empty. A companion `bible.json` of a
loose script stays untouched on disk. Readers of the bible: `BibleView`/`BibleInspector`/`BibleModel` (the session's bible),
`AssistantController.draftBible` and `.newNameIdeas` (the session's bible: the project's for a member, nothing for a loose
script), `openBible(character:)`, `FountainDocument.bibleImageData/Thumbnail` (the project's portraits); nothing reads
`companions.bible` except the migration and the leftover-bible count. The scene-based AI context builders (`buildBibleContext`,
`buildCharacterVoiceContext`) read the script's scenes, not the bible.

**Not proven here.** The sheet is compared with the mockup by capture, not pixel-diffed; `New Project…`'s open panel and the
alert are not clicked by a test (their decision, `MigrationModel.existing`, is tested); the standalone (no window) sheet is
built but only the shared view is captured.

## Project navigation (plan step 4)

Mockup `fs-project.html`, states `project` and `welcome`. Nothing changes on disk (FORMAT.md untouched).

**Collection colours** (`CollectionPalette`, AppModel, pure: the ONE function; the navigator block, the popover, the Welcome
and the migration sheet all call it). Root scripts (no collection) are `main` (`--col-main` violet). The collections take
`palette[i % palette.count]`, `i` being the collection's index in the membership order (`CollectionPalette.order(of:)`: first
appearance among the members, the order the popover and the Welcome list them). So no two collections share a colour until the
palette (6) is used up, then it wraps; the first collection is teal. (A hash over six colours collided as soon as a few
collections existed.) The palette is the mockup's tokens: `--col-spin` teal, accent, live, warn, the avatar pink, down. A
collection inserted before another by the membership order shifts the colours after it. The Welcome's project stack keeps its
rule (the first collection's colour). No manifest field holds a colour: a user-chosen colour is a later decision.
Witnesses: `ProjectNavigationTests` (order, no collision within palette size, wrap, popover = Welcome = block).

**Relative dates** (`RelativeDates.text`, AppModel; popover and Welcome): "just now" under a minute, "5 min ago" / "2 h ago"
(app strings `date.minutesAgo` / `date.hoursAgo`) under a day, then `RelativeDateTimeFormatter` (`.full`, `.named`: yesterday,
3 days ago, last week, 3 weeks ago), older than 28 days the month (`LLLL`, + the year when it is not the current one). Mixed on
purpose: no Foundation unit style yields both "2 h ago" and "3 days ago" (`.abbreviated` "2h ago"/"last wk.", `.short` "2 hr.
ago"; recorded by `foundationsUnitStylesDoNotGiveTheMockupsWording`).

**Project block** (`ProjectBlock`, top of the navigator, member scripts only; a loose script's navigator is unchanged and
has no "Create project here" row there, the mockup shows none). 52 high (`rowH`), bar in the colour of the current script's
collection, the project's name, "Collection · Script" (the script alone at the root), chevron. A click toggles
`session.projectPopoverOpen`; `SessionModel.memberScriptName` is the file name without the extension (the document's
display name carries it or not, depending on the Finder setting).

**Popover** (`ProjectPopoverView`, drawn by `ShellRoot` over the navigator and the page: left 16, 8 below the block, 352
wide, arrow at 40; a click outside or Esc closes it, Esc giving the keyboard back to the editor: `escapeClosesProjectPopover`, called by the window's Esc monitor). Its content is `ProjectPopoverModel` (AppModel, pure): the project index's
scripts grouped by collection, in the index's order (root first, then the collections, each by name), with per row: name,
current / open-now flags, the title page's revision line, "edited <relative>" from the file's modification date
(`RelativeDates`), pages and ≈ minutes from the analysis. The window makes it when it
opens and again at every index rebuild while it is open (`DocumentWindowController.refreshProjectPopover`, called from
`ProjectSession.buildIndex`); "open now" is any document attached to the project's session, whatever its window. The root's
group is titled "Main story" (`project.root.name`), as in the mockup. A collection is listed by its scripts: an empty folder
is not (the index is the one authority for membership). Footer: "New script in <current collection>…", "New collection…",
"Reveal “<Name>.fountainproject” in Finder" (the folder the mockup names; the Finder selects it inside the project folder).
A click on a row opens that script through the window's `openDocument` door (a tab of this window, see Window shell) or brings
the window that shows it to the front; the script of this window just closes the popover.

**New script / new collection** (`DocumentWindowController+Project`, `ProjectFolderOps`). A name prompt (an alert with a text
field, `NamePrompt`; it comes back with the reason when the name is refused). `ProjectNaming` (pure) decides: a script name is
trimmed, loses a typed `.fountain`, must pass `isContainedFileName`, no `:`, no control character; a collection name must pass
`isCollectionFolderName`, no `:` or `\`, and must not end in `.fountainstudio` / `.fountainproject` (the membership rules would
hide it); both are refused when the folder already holds that name (case and Unicode composition ignored). The script is created
EMPTY, which is what `File > New` writes for a text nobody typed in; the file and the folder are made inside an
`NSFileCoordinator` write, never over an existing item (`.withoutOverwriting`; a folder is created without intermediate
directories), never behind an open document. Then `ProjectSession.scriptsChanged()` rescans and the script opens through
`openDocument`; opening attaches it to the same session. **New collection** creates the folder, then chains the "New script in
<it>" prompt (choice: a collection nobody can see is of no use; cancelling the second prompt leaves the empty folder, which the
popover does not list).

**Titles.** Toolbar: `Project › Script` (the chevron dimmed, weight 400, as in the mockup; the mockup does not dim the project's
name), subtitle `Collection · Draft · saved`. Window title (Window menu, Mission Control, tab): `Script — Project`
(`ProjectTitles.windowTitle`, `DocumentWindowController.windowTitle(forDocumentDisplayName:)`), refreshed when the script joins
or leaves a project. A loose script keeps both unchanged.

**Welcome** (`RecentsModel`, `RecentsResolver`, `WelcomeListing`). Projects first (stack icon with the colour strip, name, one
dot + "collection · count" per collection, "N scripts", last edit), then the loose scripts as before; New Project…, New
Screenplay, Open…. The window paints its recents at once as loose rows. The resolution is LAZY and OFF the main actor (the plan's
STOP: never block launch reading every recent folder): a detached task (1) `ProjectLocator.find` for each recent, which walks up
from the script and lists only ancestor folders, plus the manifest's name; two recents of one project make ONE row, in the order
of its most recent script; (2) per project, `ProjectScanner.scan` (I-P2) and the modification dates of its scripts, which fills
the collections, counts and last edit. A row appears at step 1 (its path shown until step 2); its recents leave the loose list.
A newer `reload()` supersedes an older resolution (generation check). A click opens the most recently opened script of the
project that is still a member, else the first script of the membership order. Measured (release build of a copy, fixture of 10
recents: 5 in two projects, 5 loose, 7 runs each, window controller creation + layout + first draw, `--shell-state welcome`):

| | first Welcome paint (ms) | locator answered | every project listed |
|---|---|---|---|
| before (step 3b code) | mean 82, median 78, 69–98 | – | – |
| after | mean 88, median 89, 84–91 | 11 ms | 90 ms |

The paint is not measurably slower: the mean is about 5 ms higher, inside the spread of the "before" runs (cause not isolated);
the projects settle about 90 ms after `reload()`. Not measured: a recent on a slow or disconnected volume (the stat of each
recent's modification date, as before, still runs on the main actor), and a project root with very many files (its scan runs
off the main actor but is not capped).

**Witnesses.** `ProjectNavigationTests` (AppModel: colours, popover model, names, titles, Welcome grouping) and
`ProjectNavigationStudioTests` (real documents and folders: a new script lands in the collection, joins the session, refuses
duplicates, creation is announced to file presenters, the prompt loop, the chained collection, the window title, the Welcome
resolution off the main thread while `reload()` returns first). The capture hook `--shell-state newscript=Collection/Name`
proved on a real window that the new script opens as a TAB of the same window, in the same session, and appears in the index
(`projectpopover=1`, `welcome=1,recents=<file>` complete the hooks; captures use a copy with its own bundle id).

## Peek and Context (plan step 5)

Both read what is already in memory (the lexed text, `session.bible`, the `ProjectIndex`); nothing is stored (I4), no AI, no Task.

**`SheetMention` (AppModel, pure).** A character cue names the character of the cue (extensions `(V.O.)`/`(CONT'D)` and the dual `^`
stripped by `splitCharacter`, the analysis's normalisation); a scene heading names the location sheet by the Bible's location key
(`BibleModel.key`); any other line: the words around the position are matched against every sheet name and alias, case and diacritics
folded, WHOLE WORDS only (a word is a run of letters and digits, so "Mara's" names Mara, "MARAthon" nothing), the longest match wins
("RADIO REPAIR SHOP" over "RADIO"). Notes, boneyard, sections, synopses, title page and blank lines name nothing. `SheetMention.sheet(at:in:bible:)`
works on the lexed document (the text on screen, even before the debounced analysis).

**Gesture.** NSTextView uses ⌘-click for discontiguous selection, so `FountainTextView.mouseDown` first asks
`PeekGesture.decide(modifiers:clickCount:mention:)`: ⌘ alone, one click, and the click's character names a sheet -> `.peek(id)`: the event
is consumed (no `super`, the selection does not move); everything else is `.passThrough` (⌘-drag and ⌘-click elsewhere unchanged; a plain
click never resolves a mention). A loose script has no bible (Q2): the resolver answers nil, the click is AppKit's and nothing is said.
Tests call the routing function directly; no mouse event is synthesised into the tracking loop.

**Card (`PeekModel.card`).** Name, kind/role line, appearances per script (collection colour dot, scenes, lines), three real lines (scripts
most recently modified first, then scene order; for a location the scenes' headings / first action lines), "last seen" (last scene of the
most recently modified script), "Open in Bible" (Bible view, sheet selected). Placement: on the desk beside the line with the margin-card
machinery (D13: a view of the notes layer; the page moves left by half the reserve, the note cards step aside, a connector), only when the
inspector and Focus are off and the desk is wide enough (`peekFitsOnDesk`); otherwise a popover anchored on the word. Dismiss: Esc,
click outside, typing. Instant: built synchronously from the index.

**Context tab (`ContextModel`, `ContextFollower`).** Inspector tabs: Scene · Context · Assistant · Stats (a loose script shows the
"The bible lives in a project" empty state). Sections in order: In this scene (characters by first cue: role, relations among those present
in both directions without duplicates, last appearance in ANOTHER script, one real line taken from that last appearance, else from anywhere but this scene), Location (atmosphere,
other scripts), canon (accepted facts with source) and related ideas: each shown only when non-empty (both empty until steps 8/9), then
the "Ask the universe" field (enabled by plan step 7, see below). It rebuilds on a scene change, a new analysis or a project change only, never per keystroke.
A character opens its peek; a last-appearance chip opens that script at that scene (3a's cross-script open).

**Timings (release, copy of the capture bundle, the fixture "The Last Signal", MARA).** Click-to-card-model (resolution + `PeekModel.card`):
median 0.05-0.11 ms, max 0.5 ms over 20 peeks (target < 16 ms). Keystroke bench (`proj-step5-bench.sh`, 240 keys in the 120-page fixture,
full shell), alternating HEAD build / this step, 2 rounds, medians top/middle/end: tight 24.36/16.68/8.63 and 24.39/16.81/8.66 before,
24.38/16.82/8.78 and 24.47/16.65/8.74 after; with a run loop turn per key 28.20/20.88/13.11 and 28.40/20.92/13.03 before, 28.35/20.95/13.06
and 28.44/20.95/13.14 after. No difference beyond noise (<= 0.15 ms).

## Brief, World and the assistant context (plan step 6)

**The Bible's segments.** `BibleTab`: Brief · Characters · Locations · World · Notes · Canon. Characters / Locations / Notes are galleries
(`isGallery`: the search field and the sheet inspector belong to them); Brief and World are pages of the project; Canon exists and shows a
quiet empty state (no extraction before plan step 8; the mockup draws no empty state). A loose script keeps the step-3b empty state. The
inspector follows the segment: Brief -> the "What the assistant sees" panel, World -> the selected event, galleries -> the selected sheet.

**Editing and undo.** `ProjectSession` has three doors: `editBible`, `editManifest`, `editWorld`, all one private `apply(Edit)`: the new value
of each file touched, plus the plain files that go with it (portraits of `bible/`, mood images of `moods/`). One edit = ONE step of the
PROJECT's undo manager (D-C: Brief, World and sheets are undone with the view), nothing is marked edited in any script, the write is the
session's `flush` (debounced; `manifest.json` / `world.json` / `bible.json` through `ProjectStore.write`, images first, removals last). The
pure edits (`BriefEdits`, `WorldEdits`, `RelationEdits`, AppModel) return the file through the SAME sanitiser as a read (`encoded()` then
`init(decoding:)`), so memory holds what the next load would give and an edit that changes nothing is `false` (no undo step, no write).
`FountainDocument+Brief` is the thin door the views call; a loose script has no project: every edit is refused with the 3b message.

**Brief page (`BriefPage`, `BriefView`).** Logline; one collection block per collection of the MEMBERSHIP (order of the index, colour by
`CollectionPalette`) with its format and note (`manifest.collections[folder]`); themes (add / edit / remove / drag to reorder); tone
keywords; references (title, year, note); mood images (file panel, drop, ⌘V; the `BiblePortrait` normaliser and its 2 MB rule; names
`mood-<uuid>.<heic|png>`, the Core rule `isMoodImageName`). World rules appear ONLY as the link row "World rules · N · One home: edited in
World" (I-P3): `BriefPage` holds the count and the link, no rule text, and `BriefView` has no door to `WorldEdits` (a test scans the source).

**World page (`WorldView`).** Rules (ordered; Add rule; hover pencil = inline edit; delete; drag to reorder); chronology (events in story
order: label, title, text, sheet tags, source chips); glossary = the concept sheets (`WorldModel.glossary`, read only, link "Open in
Bible > Notes"). The event inspector edits label / title / text, the sheet tags (a dangling id is shown dimmed "Sheet not found" and kept)
and removes sources. Adding a source is not offered by this step (sources come with canon, step 8). A chip resolves with `WorldSources.resolve`
(FountainStudio, because it reuses the finding locator of FountainAI): script path (a moved script is found again by its file name when exactly
one member has it), scene heading (folded), then the quote inside that scene (`locate`: exact, folded, leading words); a quote that is not found
makes the source `notFound`. Never an offset. Not found = dimmed chip "not found", the source stays in `world.json`. Found -> the 3a
cross-script open (`openScene(inScript:offset:)`). The cited scripts' texts are read off the main thread (the open script's own text is the
editor's, live).

**Relations (character inspector).** "Relationships": add (a menu of the other sheets), edit the text (on blur / Return), remove; stored on the
sheet in `bible.json` `relations` (step 1); one undo step each (`relation.undo.*`); a target that no sheet has any more is dimmed and kept.

**`ProjectContextBuilder` (FountainCore, pure) — the ONE assembly of what a model is told about the project.**
Input `ProjectContextInput`: manifest (Brief, collection notes, `context` switches), world, bible, canon (accepted facts only), ideas, the
current script's path (its first folder is its collection) and `relevantNames`. Output `ProjectContext`: ordered `parts`
`[ContextPart { key, title, text, tokenEstimate, enabled }]` for `brief, world, sheets, canon, ideas` (a part with nothing in it is absent: no
canon / ideas before steps 8 / 9), and `text` = the ENABLED parts' texts joined by a blank line (an off part is listed, with its size, for the
panel, and is not in the string). Each text starts with its `[Title]` line.

- Brief: logline, tone, themes, references and the note of the CURRENT script's collection (no other collection's); mood images are not text.
- World: numbered rules then the chronology (label · title - text [sheet names; a dangling id is left out]).
- Sheets: relevant sheets first (name or alias found in the selection / scene, folded), then the rest in the bible's order; each sheet = name,
  kind, aliases, its non-empty fields and its relations (dangling targets left out).
- Canon: `- SHEET · field: text` per accepted fact (a fact about a deleted sheet is left out). Ideas: `- [kind] text` in the author's order.
- Budget: `maxBibleContextCharacters` (12 000, the constant that already bounded one sheet's context, now in `AI.swift`): every list-shaped part
  (sheets, world, canon, ideas) stops BEFORE the item that would pass it; the first item always goes in. The Brief is bounded by its format limits.
- Token estimate: `approximateTokens` (3.5 code points per token): an ESTIMATE, never a provider's count.

`SessionModel.projectContextInput(selection:scene:)` is the only place the inputs are made (nil for a loose script: it sends no bible); the names
come from `ProjectContextNames.mentioned` (whole words, folded) in the selection and the scene of the caret. Both the commands and the panel call
it (`projectContext` / `assistantSees`), and the builder is called from there only.

**How it reaches a request.** `ProjectContextBuilder.wrap(context, around: prompt)` puts `<project>\n<context>\n</project>\n\n` before the
command's own user prompt (the system prompts are untouched, so the TypeScript-parity constants and goldens still hold; an empty context adds
nothing: a loose script, or every part off, sends exactly what it sent before). Every assistant command takes `projectContext:` and wraps its
user message with it: synonyms, rewrite, ask, names (the selection tools, the Assistant tab and "Suggest a name"), coherence (the direct pass
and every chunk pass), voice, repetitions, bible draft. A repair request keeps the context in its first message.

**Callers before / after.** Before: `buildBibleContext` (bible draft) and `buildCharacterVoiceContext` (voice) assembled SCREENPLAY passages
from the open script only; the other commands sent no project knowledge at all (the sheets, the Brief and the world reached no model). After:
those two still assemble the screenplay evidence the command is about (they read scenes and know nothing of the project, so they are not a second
assembly of project knowledge and are kept); the project context of every command comes from the builder. A source scan in the tests asserts the
builder is called from `ProjectPages.swift` only and `wrap` from `Tasks.swift` only.

**"What the assistant sees" (`AssistantSeesPanel`, `AssistantSeesModel`).** The Brief segment's tag "Sent to the assistant" and its button
"What the assistant sees ≈ N tokens" show it in the inspector (the button opens the inspector when it is closed). Rows: the five parts with title, a detail line,
size, a bar and a switch; the switch writes `manifest.context` (one undo step, `sees.undo.switch`); a row opens the exact text of that part;
"Open full text" shows the string a request carries. The model is built by `SessionModel.assistantSees(selection:scene:)` for the editor's
CURRENT selection and caret scene: the same inputs and the same builder a command that starts now would use.

**I-P8 witness** (`ProjectContextStudioTests`, through the real document, the window's assistant and a `StubTransport`): for each of the eight
commands, the context inside the user message that reached the stub (between `<project>` and `</project>`) equals, byte for byte, the panel
model's text for the same state (and the command's prompt follows it); with the world and sheets switched off, neither appears anywhere in the
request body, and the panel's text equals the request's again; with every part off the message has no `<project>` block; a loose script
has no panel and no block. `ProjectContextInRequestsTests` (FountainAI) pins the wrapping per task, including the chunked coherence and the repair.

## Ask the universe (plan step 7)

A question about the whole project, answered with citations that are verified before they are shown. Nothing is persisted and nothing is
sent unless the author presses the button (I7, I-P8).

**Retrieval (`UniverseRetrieval`, AppModel, pure).** Candidates are the SCENES of every member script (heading line included, cut at the next
heading; a scene longer than the budget is cut to it on a line). Score = lexical + entity. Lexical: the question's words folded
(`foldDiacritics`, the folding of `SheetMention`; a word is a run of letters and digits, an apostrophe ends it) minus a fixed English + French
stop-word list in the code (`stopWords`, folded); per distinct question word that a scene holds as a WHOLE word, `idf x tf*2.2/(tf+1.2)`
(BM25 without length normalisation, `idf = ln(1 + scenes/df)`). A word inside another word never matches. Entity: a sheet (any kind) whose name or
alias is in the question as whole words adds `entityBoost` (6.0) to every scene of any script that names it, once per sheet. Zero score = not a
candidate. Order: score, then the script's place in the membership, then the scene's place in its script: deterministic. Passages are taken in
that order until the next would pass `maxBibleContextCharacters` (12 000, the assistant context's budget; the first always goes in). No
embeddings, no dependency (D-D). Each passage is labelled `[script path · script name · scene heading]`.

**Request (`AssistantTasks.universe` in Tasks.swift, the task layer that wraps the context; prompts and `parseUniverseAnswer` in Core `UniverseAnswer.swift`).** One user message:
`<project>` = `ProjectContextBuilder` output (the SAME call every command makes, `AssistantController.requestContext()`: same switches, the
panel's text byte for byte), then the question and `<passages>`. The model answers
`{"claims":[{"text","citations":[{"script","scene","quote"}]}],"notFound":bool}`; `generateWithRepair` gives one bounded repair; a reply that is
not that shape after the repair is `AssistantFailure.invalidResponse` (the card shows the provider error, never a cited answer). Command name
`assistant.universe`, factual mode, temperature 0.2.

**Verification (`UniverseVerification`, FountainAI; I-P7, D-F).** Every citation is resolved against the text of the cited script NOW
(`AskController.gatherTexts`: an open document's live text, else the file read like the indexer, off the main actor), after the answer arrived.
The script: the cited path when it is a member's, else the ONE member with that file name (extension ignored: a moved script is found again; two
candidates or none = unresolved). The scene: the scene(s) whose heading equals the cited one (case and accents folded; a heading can head
several scenes, each is tried). The quote: the EXISTING locator `locate` (FindingLocator: exact, then without case / accents / curly quotes /
spacing, then the leading words of a shortened quote) over THAT scene only, so a quote that lives in another scene is unresolved. An
unresolved citation is dropped, a claim left with none is dropped and counted (`dropped`), and `notFound` is the model's flag or "no claim
survived". The text a card shows is what the SCRIPT says at the located range, not the model's words (when the model quoted only a prefix, the tail
it invented never shows). A click on a citation puts the caret at the located quote (`quoteOffset`), in a tab of this window for another script.

**UI.** `AskBar` (Context tab, project members only; a loose script shows the 3b state and has no field): the field edits `AskController.draft`;
↩ or the key button calls `start`, the one trigger. Below it "Runs only on ↩" and the provider tag. `AnswerCard` (under the scene header, mockup
`.cx-ans`): the question, a dismiss ×, each claim with `CiteBlock`s ("script · Sc. n", the quote in the script's face; `arrow.right` for this
script = go to the scene, `arrow.up.right` for another = `openScene(inScript:offset:)`, the step-3a path), the line "N claims dropped" when N > 0,
the dashed "Not found in the canon" line when `notFound`, then the provider tag (model, seconds; its tooltip lists the tag of every passage sent:
"Passages sent (N)") and Run again. While it runs: the question, a progress line and Stop (`cancel`; a cancelled run leaves nothing behind).
⌘K: when the query matches NO command and the script is a project member, `PaletteEngine` adds the row "Ask the universe: <query>"
(`PaletteAction.ask`); choosing it calls `askUniverse`: script view, inspector open on Context, then `start`. Typing, opening the palette and
selecting never send.

**Kept / not kept.** Answers live in `AskController.entries`, the last 10 of the window; × pops the shown one and the one before it shows again;
Run again replaces the shown one. Nothing is written to disk (a test snapshots the project folder across 12 asks). A question none of whose words
occurs in any scene sends nothing and shows "not found" (no passage = nothing a citation could rest on).


## Canon extraction and review (plan step 8)

The assistant reads the scripts of a scope and PROPOSES facts; the author accepts them one by one. Nothing is sent unless the author presses
Run (I7), and nothing reaches `canon.json`'s `facts` unless the author accepts (I-P9).

**One home (I-P3).** An accepted fact lives ONLY in `canon.json` `facts` (`{ id, sheet, field, text, sources, acceptedAt }`). Accept does not
write into the sheet's free-text fields (a witness compares `bible.json` bytes before and after). The `field` key classifies the fact: the sheet
inspector shows the sheet's facts in its "Accepted canon" section grouped by the field's label, the Context tab and the assistant context
(`ProjectContextBuilder`, canon part) read them from `canon.json`.

**Request (`CanonExtractor` in FountainAI, parsers and prompts in Core `CanonExtraction.swift`, command `assistant.canon`, factual, 0.2).**
Scope = this script / its collection (the folder; offered only when the script has one) / the whole project. The scripts' text is gathered like
Ask does (`AskController.gatherTexts`: the open document's live text, else the file). Per script the scenes are cut as the analysis cuts them
(`UniverseVerification.sceneSpans`) and grouped by the EXISTING `chunkScenes` (20 000 tokens); one script never shares a chunk with another, so a
cited scene belongs to one script. Chunks are asked sequentially (progress "chunk i of n", Stop cancels and keeps nothing). One user message per
chunk: `<project>` = the SAME `AssistantController.requestContext()` as every command (I-P8, same switches), then `<accepted>` (the accepted
facts, with ids, of the sheets whose name or alias appears in the chunk, whole words folded, cut to `maxBibleContextCharacters`), then
`<script path="...">` with the scene headings and the chunk text. Answer `{"facts":[{sheet, field, statement, quote, scene, conflictsWith}]}`
through `generateWithRepair` (one repair, then `invalidResponse`). A `field` that is no key of any kind and not `fact` drops the item.

**Verification (I-P7).** Each fact's quote is resolved by `UniverseVerification` (no second resolver: `CanonExtractor.resolve` wraps
`verify`) in the chunk's script and the cited scene. Unresolved = dropped and counted ("N proposals dropped: their quotes are not in the
scripts"). A source is stored as `SourceRef { script path, scene heading as the script writes it, quote = the script's text at the located range }`.

**Dedupe and Reject (`CanonKey`).** `key = SHA-256 hex(folded(sheet name) | field | normalised statement)`, normalised = folded (case, accents,
spacing) without sentence punctuation at the end. The sheet name is the SHEET's (name or alias both resolve to it); an unresolved name is used as
written. `proposals.rejected` holds the keys of rejected proposals; accepted facts are compared by the same key. A proposal equal to a rejected
key, an accepted fact or an earlier proposal of the run is dropped silently; a run that finishes after an accept or reject in the meantime is
filtered again (`CanonEdits.fresh`).

**Cache.** `proposals.items` + `analyzedAt` are written through the session (`ProjectSession.setProposals`, dirty `.canon`, the flush rules of 3a)
with no undo step (a cache). They survive a relaunch.

**Review (`CanonReview`/`CanonEdits` in AppModel, pure; `CanonController`, `CanonViews` in Studio).** A row: statement, sheet name (avatar) ›
field label, `New` or `Conflicts with an accepted fact`, Accept|Replace, Edit, Reject, the source chips as `CiteBlock`s. A `conflictsWith` naming an
accepted fact that exists shows "Already in the canon" and "Proposed" side by side with their quotes and Replace (old fact removed, new one
added); an unknown id is a plain new proposal. A name nobody in the bible has (name, alias, folded) turns Accept into a menu "Create <kind> sheet
and accept" (kind preselected when the field belongs to exactly one kind: `canonKind(forField:)`). Edit edits the statement inline, then Accept
(sources stay the verified ones). Selecting a row selects its sheet in the inspector, which stays visible (callouts "Proposed" and "Conflict");
the segment count is the number of pending proposals; "Extract canon…" in the Bible header switches to the Canon segment.

**Undo.** Every canon edit goes through the ProjectSession (`editCanon`, `editSheetsAndCanon`): Accept, Replace, Reject, remove a fact and
create-sheet-and-accept are each ONE step of the project undo manager; a test undoes and compares the bytes of `canon.json` (and `bible.json`)
after flush. Sources are looked up again in the text now (`CanonController.refreshSources`); a source that no longer resolves shows dimmed "Source
not found" and STAYS in the file (I-P7 display rule); a click on a found one opens the script at the quote (`openScene`, step 3a).


## Ideas and the sparring partner (plan step 9)

The fifth view (`ShellView.ideas`, `lightbulb`, ⌘5 by the existing `⌘<position>` rule, also in the View menu and the palette) is the project's board of
free cards; the inspector beside it is the sparring partner of the selected card. Members only: a loose script shows the 3b empty state adapted
("Ideas live in a project" + Create project here…), with no inspector. A card is an IDEA: it enters a script only through → Scene, the bible only
through → Bible note.

**Board (`IdeasView`, pure part `IdeasBoard` / `IdeaEdits` in AppModel `IdeasModel.swift`).** Three columns by kind (`idea`, `whatIf`, `question`), each
in the author's `order`; header: title, "N cards", the kind segment (All / Ideas / What-ifs / Questions: hides columns), the collection segment (Whole
project / one per collection of the membership: only the cards tagged with it), "New idea". A column has its own "+" and a dashed "New …" tile; a new
card is written in place (the draft becomes a card when committed with some text, so "add" is one undo step, never add + delete). A card: kind tag, text
(inline edit by double click or the context menu; ↩ commits, esc cancels, losing focus commits), the avatars of its sheets, the collection tag in the colour
of `CollectionPalette`, a tag button (popover: the bible's sheets with a folded search and the collection list), hover or selection shows → Scene and →
Bible note. Dragging reuses the Board's machinery (named coordinate space, card frames collected by a preference key, an insertion bar) with its own pure
`IdeasBoard.dropTarget` (nearest column by x, then the card by y): within a column = reorder, into another column = the kind changes. Only the cards whose
position changes are written; `updatedAt` moves only when the KIND changes, so a reorder does not make results stale. Selection (`SessionModel.ideasSelection`,
window state) shows the card's sparring partner; the Context tab's "Related ideas" (cards tagged with the scene's sheets) now click through to the Ideas view
with that card selected (`showIdea`, which also clears the filters).

**Undo (D-C, D24).** Every card edit (create, edit text, kind change by moving columns, reorder, tags, collection, delete) goes through
`ProjectSession.editIdeas` and is ONE step of the project's undo manager; while the window shows the Ideas view `windowWillReturnUndoManager` returns the
project's (the Bible view's rule). The sparring cache is NOT undoable: `apply` takes the new CARDS of an edit (and, for its undo, the old ones) and keeps the
current `sparring` map, so an undo never takes results with it, and `setSparring` records no step (as `setProposals`).

**→ Scene (`IdeaScene.stub`, `IdeasController.toScene`).** ONE text edit in the CURRENT script through `FountainEditorController.applyTextEdits` (the
editor's own undo manager, one step, byte-exact undo): after the scene that holds the caret (the end of its last element, then the end of that line), a blank
line, `INT. ` and a synopsis line `= <first line of the card>` (Fountain synopsis); the caret goes after `INT. `; the window switches to the Script view. The
card stays. A caret before the first heading, or a script without a scene, appends at the end of the text; CRLF documents keep CRLF. Needs a project member,
an editable text view and an unlocked file, and a card with text.

**→ Bible note (`IdeaEdits.makeBibleNote`).** A CONCEPT sheet named after the card's first line (collapsed, cut to the sheet name limit) with the card's text in
its main field (`definition`), and the card REMOVED (one home), in ONE project undo step (`editIdeasAndBible`). A concept sheet of that name that exists already
takes the text after its own (a name is never two sheets). The window shows Bible › Notes with the sheet selected. A card without text, or a full bible, does nothing.

**Sparring (`Sparring` in FountainAI, prompts and parser in Core `IdeasSparring.swift`, command `assistant.sparring`).** Per card three independent runs
(`SparringKind`: Questions / Contradictions / Options), each only on its own Run button (I7; `IdeasController.start` is the only entry). One request per
run: the user message is `<project>` = the SAME `AssistantController.requestContext()` as every command (I-P8, same switches), then `<idea kind sheets
collection>` (text, kind, the names of the tagged sheets, the collection) and, for Contradictions only, `<canon>`: the accepted facts of the TAGGED sheets
(Step 8, `sparringFacts`: accepted order, cut to `maxBibleContextCharacters`) with their sources, which are what a citation is copied from. Contradictions on a card
whose sheets have no accepted fact send nothing and say so. Answer `{ "items": [ { "text", "citations": [ { "script", "scene", "quote" } ] } ] }` through
`generateWithRepair` (one repair; still not the shape = `invalidResponse`, shown as an error, never as text). Questions and Options: creative, 0.7; Contradictions: factual, 0.2. Questions and Options end their system prompt with the stock-fiction anchor (D29): every item grows out of the card and the project, the first idea any story of the kind would suggest is left out.

**Parser rules (`parseSparringItems`).** Prose is refused: not a JSON object with an `items` array = nil (repair, then the error state); a non-empty list in which
nothing is an item is nil too. An item is kept when it is an object with a non-empty `text` of ONE line: over 300 UTF-16 units (`maxSparringItemLength`) or
holding a line break = DROPPED, never cut, and counted ("N items dropped: too long for one line"); at most 50 items (the `ideas.json` cap). Questions and
Options carry no citation (any is ignored). Contradictions: every citation is resolved with `UniverseVerification.verify` (I-P7; no second resolver) against the
scripts' text NOW; an item left without a citation the scripts back is dropped and counted ("N items dropped: no citation found in the scripts"). A kept
contradiction stores `SourceRef { script path, scene heading as the script writes it, the quote as the script says it }`. The two counts live in the window
(`IdeasController.dropped`), not in the file (no new field).

**Cache and staleness.** The result of a run is `ideas.json` `sparring[cardID].<kind>` with `analyzedAt` = the START of the run, written through
`ProjectSession.setSparring` (dirty `.ideas`, the flush rules of 3a). A result is STALE when `card.updatedAt > analyzedAt` (`isSparringStale`, derived: no
stored flag): the list is shown dimmed under "Card changed since — Run again" and is never re-run by itself; a card edited while the model works is newer
than the run that started before the edit, so it comes back stale; undoing the edit makes it current again. Text, kind, tags and collection are edits; a reorder
is not. Sources are looked up in the text now (`IdeasController.refreshSources`, `CanonExtractor.resolve` over `verify`); a source the text no longer holds
shows "source not found" and stays in the file; a click on a found one opens the script at the quote. A deleted card's cache entry stays (a cache; undo brings the
card back with it; at most 2 000 entries are read).

**Canon search.** The Bible header's search field is also on the Canon segment: `CanonReview.searched` keeps the proposals whose statement or sheet name (the
sheet's own, or the name the proposal gives) contains the query, folded; it narrows the All / Conflicts / By sheet filter.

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
| `MarginNotes.swift` | margin notes (D13): note list, marker / card / popover views over the text view, card edits, page shift for the cards |
| `EditorCompletion.swift` | The autocomplete popup and its keys (Step 3c, see "Autocomplete") |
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

**Intermittent far-jump and overprint failures (root cause, fixed).** `-[NSTextView layout]` runs a viewport pass of its
own; AppKit calls it from inside TextKit calls that the in-order layout makes (`ensureLayout` -> the view's
`layoutSubtreeIfNeeded`) whenever a layout request is pending, which depends on whether a display cycle ran in between
(about 1 open in 25 in one process; stack captured: `NSTextView.layout` <- `_NSViewLayout` <- `ensureLayout` <-
`extendContiguousLayout`). That pass anchored at an estimate and laid fragments out at estimated positions IN THE MIDDLE of
the in-order layout; they stayed in it and the later chunks were placed against them (the valid layout ended 5000-9000 pt
above where it should), and `settleViewport` then called the viewport "covered" because `atEnd` was decided from the
viewport's end offset alone (a viewport whose last fragments are not laid out ends at the end of the text too). Fixes:
(1) `FountainTextView.layout()` is held back while the in-order layout runs (`isPreparing`) and asked for again after it
(`layoutHeldBack` -> `needsLayout`); `counters.heldBackLayouts` counts them, `counters.nestedViewportPasses` must stay 0;
(2) `reachesDocumentEnd`: the end of the text only counts when the last fragment also sits at the bottom of the last sheet;
(3) `counters.layoutDiscontinuities` (the first fragment of a chunk must start where the previous chunk ended) is asserted 0
by the windowed tests, so a disturbed layout cannot pass again.

**Scrolling on the last page (root cause, fixed).** Scrolling near the end of the script cost a full re-layout per scroll
step (100-170 ms, `tailInvalidations` 1 per step). It was never TextKit moving frames at the end; `settleViewport` misread
two things as a pass that had moved the in-order layout. (1) `checkpointsHold` asked `textLayoutFragment(for:)` for the chunk
starts near the viewport; TextKit drops the fragments away from the viewport, and what that returns for them is an unplaced
fragment (`state == .none`, frame y 0), compared with the recorded y as if it had moved. `laidOutFragmentY` now compares only
fragments in `state == .layoutAvailable`. (2) `reachesDocumentEnd` required the last fragment to reach the bottom of the last
SHEET; a last sheet that is only partly filled (every real script) leaves padding below the last fragment, so a visible
rectangle reaching into it (the last page, the elastic bounce) was never "covered", used four passes and the last-resort full
re-layout at every step. The end of the text is now where the in-order layout put it (`layoutValidY` once the layout is valid
to the end of the text); a visible rectangle above the first fragment (visTop < 0) counts as covered. In a small or magnified
window that padding can fill the whole visible rectangle: `viewportKeepingText` keeps the last lines in the viewport, because
with no text in it TextKit re-places the fragments from an estimate on the way back up (a full re-layout). Measured with
`BENCH_SCROLL` (`make editor-bench`): scrolling in 2 / 10 / 40 pt steps through the last three sheets, past the bottom and back:
no tail invalidation, no repass, median 0.3-0.6 ms and p95 under 10 ms per step, on the 120-page script, a short one and a 120-page script cut so that its last sheet is a third full (the first step after the positioning jump can take 40 ms: the display it had pending). Tests:
`WindowedLayoutTests.scrollingThroughTheLastSheetsNeverLaysTheDocumentOutAgain`. Residual: in the middle of the 120-page script
one spot (about y 69900) still makes TextKit re-base fragments beyond the viewport by 5-15 pt, which is caught and costs one
66 ms re-layout per crossing, not per step.

The overprint failures of the realistic / notes scripts in a full run (about 1 in 9 `make test` runs; never in 54 isolated
repeats) had another cause, found with the diagnostics the tests now print on failure: `CellWidthProvider.shared` is
process-wide and its cache held `cells("é") = 1.004` in the failing runs. Root cause: the cache was keyed by `Character`,
whose equality is canonical, so a precomposed "é" (U+00E9, 1.000 cell) and "e" + U+0301 (1.004 cell: the combining accent
is set from a fallback font) shared one entry and whichever was measured first in the process won for both. The suite runs
the `nfd` fixture in some orders before the accented scripts, hence the intermittence. A 60-letter line then counted 60.2
cells and the paginator wrapped it one row before TextKit did (`wrapDiff 9`), so the plan and the display disagreed at every
following sheet. Fix: the cache is keyed by the exact Unicode scalars (`CellWidthTests` proves either measuring order gives
each form its own width; it fails with a canonical key) and `paginatorWrapsLikeTheTypesetter` now also runs on `realistic-script`. No other static
state is shared by the suites: the editor tests never read `UserDefaults` (the Display options are read by `DisplayDefaults`
in the Studio target only, whose tests restore them).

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
`BENCH_D21`, `BENCH_JUMPS`, `BENCH_SCROLL` (with `BENCH_ONLY=scroll` it stops after the scroll bench), `BENCH_AFTER_APPLY`.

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

**Known limits.** Keystrokes cost 6-22 ms at 120 pages once the document is laid out (D21, accepted, see above); a far jump costs up to about 260 ms. Lines the paginator does not count (extra blank lines, hidden sections / synopses) are collapsed in the display, so a full sheet does not overflow; notes are never laid out (margin notes, below), so the displayed breaks equal Core's on every fixture, on `typesetter-script`, on `notes-script` and on the owner's real script (local check). Intentional divergences from the TS: lyrics get their
leading blank line (Q20), action, scene headings, centered text, sections and synopses wrap at 60 characters like
the 36 em column (Q21), the wrap follows the typesetter with widths in cells (Q22, Q23). A tab is one cell wide in the editor (the paragraph style's default tab interval is 0.6 em), as the paginator
counts it. Title block lines the parser does not take as keys are drawn as title text. A card edit of a margin note is one undo step per keystroke (no coalescing yet).

**Margin notes (Step 3b, D13).** A `[[note]]` is never laid out in the page: its characters are hidden with attributes exactly
as Show Notes off did (0.1 pt clear font, a note-only line collapses), the plan is always computed without notes, I2 is
untouched, and `EditorOptions.showNotes` now means "show the notes in the margin". `MarginNotes.swift`: `marginNotes` lists
the closed `[[…]]` notes of the lexer; the card text is the note trimmed, a card edit replaces only that core (the brackets
and the spaces around it stay), and `]]` and blank lines are refused (`] ]`, one newline). `NotesLayerView` is a layer over
the text view (it scrolls with the page; reconciled with the viewport after each viewport pass, plan and resize) holding, for
the notes of the viewport only: the marker (22 x 22, `text.bubble`, warn on a 14 % tint, 1.5 em from the sheet's right edge,
centred on the row of the note, taken from the layout's text segment at the note's start), and, when the desk has room
(`notesBesideThePage`, set by the shell while the inspector is hidden, and the text view at least a sheet + 270 pt wide), the
card (230 wide, 28 pt from the sheet, `--panel`, 2 px warn border, 13 / 1.45, 8 pt above its row, pushed down by the card above)
with its connector line; the sheet then moves left by half of the 270 pt (`pageLeft(width:)`, the mockup's `.noins`).
With the inspector open the marker opens the same card in a popover. Focus hides markers and cards. A click on a card or a
marker puts the caret on the note in the text: the note stays hidden (a revealed raw `[[…]]` would be rows the paginator does
not count), so the caret goes to the note's start or, for a note-only (collapsed) line, to the nearest visible position
(the hidden-text rule); the text is edited in the card, whose editor writes the change through the text view (undoable,
`Edit Note`). Witnesses: `MarginNotesTests` (the option moves nothing: same plan and fragment positions on every fixture;
marker / card geometry in a window; popover; an edit is one undo step; the caret is never inside a note),
`displayedBreaksConvergeToPagination`, `NoOverprintTests` and `WindowedLayoutTests` on `realistic-script` and `notes-script`.

## Documents (Step 4a)

`FountainDocument` (`FountainStudio` target) is an `NSDocument` on the plain `.fountain` file (D4). The type is the
imported UTI `com.exalandru.fountainstudio.fountain-screenplay` of `Info.plist` (`NSDocumentClass` =
`FountainStudio.FountainDocument`; `FountainDocumentController` also maps the type). The document owns a
`FountainEditorController` and a `SessionModel`; it makes one `DocumentWindowController` per screenplay.

| Concern | Mechanism |
|---|---|
| Read (I2) | `read(from:ofType:)` decodes with Core's `decodeFountainText` (never `String(contentsOf:)`: a BOM stays U+FEFF) and loads the editor. A file whose bytes are not valid UTF-8 is REFUSED (`DocumentError.notUTF8`): decoding would replace the bad bytes with U+FFFD and the next save would write different bytes. |
| Write (I2) | `data(ofType:)` returns the editor's storage as UTF-8 (`encodedBytes()`): LF / CRLF, BOM, NFD and a missing final newline are exactly what was read. Witness: `DocumentTests` round-trips every fixture through `read` / `data` and through `writeSafely` onto disk. |
| New / Open / Open Recent / Save / Save As / Revert | The standard `NSDocumentController` / `NSDocument` actions, wired in `MainMenu`. Open Recent is filled by AppKit; the Welcome window lists the same recents. Dropping a `.fountain` on the Dock icon or a window is the standard `application(_:openFiles:)` of a document-typed app. |
| Autosave | `autosavesInPlace`: edits are written to the file by NSDocument (an untitled document autosaves into the autosave folder until the first Save As). Tools that open a fixture must open a COPY: the app really writes. |
| Edited state | `undoManager` is the editor's `UndoManager`; NSDocument counts changes from its undo groups (on the next run loop turn). The window shows the edited dot, `SessionModel.isEdited` feeds the toolbar subtitle and the status bar tag. |
| Close guard | Standard: a named document autosaves, an untitled edited one asks Save / Don't Save. |
| External edits | `presentedItemDidChange` (NSFilePresenter, replaces NSDocument's own reaction) calls `handleExternalChange`: bytes equal to the held text -> nothing; document not edited -> `revert(toContentsOf:)` (editor reloaded, undo cleared); edited -> `confirmReload` (an alert: Keep My Version / Reload from Disk), once per disk version. Keeping leaves `fileModificationDate` alone, so NSDocument's own conflict alert still guards the next save. |
| Tabs | `tabbingMode = .preferred`, one `tabbingIdentifier`; the Window menu has the system tab items. With a tab bar the toolbar moves below it (`SessionModel.topInset`). |

## Documents (Step 4b)

`FountainStore` (Foundation + Core only) owns every byte written next to the script:

| Type | Role |
|---|---|
| `StoreIO` | The only door to the disk (create dir, write, fsync, rename, fsync dir, remove, copy). An optional hook can fail, truncate (disk full) or "kill" any step: the fault-injection tests enumerate every step of a sequence. |
| `AtomicFile` | Temp + fsync + rename + dir fsync (the Electron `atomic.ts`). |
| `CompanionStore` | Reads / writes `script.json` (reads `project.json` of format 1 when `script.json` is absent; the write of the script state removes it last), `bible.json`, `versions/index.json` through the Core models (unknown fields kept, `.damaged` copy, read-only on a newer `format`, lazy creation) and plain files under `bible/`, `versions/`. |
| `BackupChain` | `backups/backup-N.fountain` rotation with a pending copy (rotation after the publish, recovery after a kill). |
| `BiblePortrait` | Portrait normaliser (ImageIO): longest edge 2048 px, HEIC 0.85 (PNG fallback), at most 2 MB (Step 7). |
| `DocumentSaver` | The order of one save around the caller's text publish; Save As folder copy (`CompanionFolder`). |
| `ElectronMigration` | The one-way import (isolated, deletable). |

`FountainDocument` wires it: `read(from:url)` opens the companions (importing first when needed, recovering a pending
backup), `writeSafely(to:ofType:for:)` runs `DocumentSaver` with NSDocument's own safe write as the text publish,
`updateCompanions` is the door for companion changes (marks dirty, counts as an edit, refused read-only, one pending operation per file; Bible edits and the stored view choices go through it, Step 7),
`CompanionPresenter` + app activation + pre-save check detect external edits, `move(to:)` renames the folder.
Untitled documents autosave elsewhere (text only, companions untouched); a recovered document (system relaunch from
the autosave file) takes the companions from beside its real script. The Electron import shows a status-bar message
(Theme `warn` colour, as the other status messages) and, when the report is not empty, one native alert sheet
listing it (no mockup exists for it; `UI-DIRECTION.md` untouched).

### Decision point: order of a save (plan Step 4 STOP)

NSDocument publishes the text itself (`writeSafely`, which keeps metadata and its modification-date bookkeeping), so
the text and the companion files cannot be one atomic transaction (two paths, two renames). The Store therefore orders
the steps; this is a persistence decision the plan reserved, implemented provisionally and reported:

    1 recover leftovers   2 copy previous text to .backup-pending   3 companions   4 publish text   5 rotate backups

Why companions BEFORE the text: a step that throws AFTER NSDocument has published leaves NSDocument believing the file
is unchanged (`fileModificationDate` not advanced, document still edited): its next save meets an unknown change on
disk and raises its conflict alert. Witness: `SaveOrderEvidenceTests.aStepThatFailsAfterTheTextIsPublished...`. With
companions first, a failing companion write aborts the save before the text moves (witness:
`aCompanionWriteThatFailsAbortsTheSaveBeforeTheTextMoves...`), and the only step after the publish (the backup rotation)
never throws: its pending copy survives and is finished by the next open or save. What a crash between 3 and 4
leaves: new companions, old text (each file complete, every reference valid; companions never hold a hash or offset of
the text). Alternative for the owner: text first, companions second (closer to "the script is the authority") at the
price above. The order lives in `DocumentSaver.save`, one function.

### Backups and the autosave cadence

`autosavesInPlace` writes the file every few seconds of editing; the Electron policy (rotate on every save that changes
the text, `backupCount` 3) applied literally makes the three backups the last three autosaves, i.e. the last minute.
Decided (orchestrator, owner may revise): an explicit save (⌘S, close) always rotates; an autosave in place rotates only
when the last rotation is `BackupChain.autosaveInterval` (10 min) old — slot 1's modification date is stamped with the
rotation time. Three backups then span at least the last half hour of work, and NSDocument's own versions (Browse All
Versions) cover the finer grain. Witness: `autosavesRotateAtMostOncePerIntervalAndAnExplicitSaveAlways` (red with the
interval check removed).

### Crash recovery

- Titled document: `autosavesInPlace`, the file on disk holds the edits after each autosave; a new process opens them
  (witness `autosaveInPlaceWritesTheEditsAndACrashedSessionReopens...`, which also checks the companion change made
  before the autosave). The system version store (`NSFileVersion`, the Versions browser) records one version per
  save (2 after two saves in `saveWritesVersionsInTheSystemVersionStore...`).
- Untitled document: autosaved elsewhere (`autosavedContentsFileURL`); a document created from that file has the text
  (`anUntitledDocumentAutosavedElsewhereReopens...`). The document needs a `fileType` (the document controller sets it
  for a new document; the test does it by hand).
- Titled document recovered from an autosave file (`init(for:withContentsOf:)`): text from the autosave file,
  companions from beside the real script.
- A killed save: `.backup-pending` finished or dropped, temporaries swept (see FORMAT.md).

### Fault injection (I3)

`AtomicFileTests` (fail / kill / disk full at each of the 5 steps), `CompanionStoreTests` (a companion set write killed,
failed or truncated at every step: each file is the old or the new one, never damaged, every lock / portrait / version
reference resolves, a plain retry converges), `BackupChainTests` (the whole save, text publish included, killed or failed
at every step: text is the old or the complete new one, the previous text is still held by the text, the pending copy or
slot 1, recover + retry converge with slot 1 = the old text), `SaveAsTests` (a Save As killed at every step leaves no
half folder; the source is intact), `ElectronMigrationTests` (the import killed at every step leaves no half folder and
the old files intact). `ScriptCompanionTests` (the `project.json` -> `script.json` upgrade write killed, failed or truncated at every step: the old pair, both files or the new single file, never neither; a retry converges), `ProjectStoreTests` (a full project write and a first write of a project at every step; `create` at every step: no half folder). `DocumentCompanionTests` covers the NSDocument seams. `OwnerWitnessTests` is the read-only
witness on copies (runs only with `FS_OWNER_WITNESS=<dir>`).

## Window shell (Step 5)

The accepted mockup state `write`, built from `Theme.swift` tokens. UI logic that needs no window lives in
`FountainAppModel` (tested); views are SwiftUI in `FountainStudio`; the editor is the AppKit `EditorHostView` hosted by an
`NSViewRepresentable` (created once by the window controller, kept in the tree and hidden when another view is selected,
so scroll position and layout survive).

| File | Role |
|---|---|
| `AppModel/StatsDigest.swift`, `StatsChartLayout.swift` | The Stats tab's figures (key figures, action / dialogue and INT-EXT / day-night splits, scene-length columns grouped by act, characters ranked by dialogue lines) derived in `ScriptAnalysis` from the Core statistics, and the chart's column geometry shared by drawing and hit test. |
| `AppModel/ScriptAnalysis.swift` | Pure: Core parse + pagination + statistics -> navigator items (sections and scenes in source order), characters, locations, page starts, stats tags, per-scene length / page / characters / notes. Computed off the main actor from a snapshot of the lexed document. |
| `AppModel/SessionModel.swift` | `@Observable`: the latest analysis, caret offset -> current scene, page / scene status, navigator filter (accents and case ignored), view state (view, navigator / inspector, tabs, focus, palette). A window opens with the inspector closed; whatever needs it opens it (the assistant, Ask the universe, choosing a sheet, an event or an idea card). The Bible and the Ideas have their own flag (`inspectorShown`). `textChanged` debounces 250 ms and supersedes stale results by generation. |
| `AppModel/Palette.swift`, `Commands.swift` | `PaletteEngine` (subsequence match on folded text, ranges for the highlight, groups Scenes / Characters / Commands / Assistant, capped), `AppCommand` (title key, SF Symbol, key equivalent shared by the menu and the palette), `ShellView`, tabs. |
| `AppModel/SceneColour.swift` | D16 colour classes (INT / EXT, time of day, none), as `scene-color.ts`. |
| `Studio/ShellRoot.swift` | Toolbar / navigator / main / inspector / status bar, focus overlays, palette overlay, line bar, empty states. |
| `Studio/ToolbarView, NavigatorView, InspectorView, PaletteView, WelcomeView` | The mockup parts. Scene rows are a colour bar and a name, no icons. The Assistant tab and the toolbar buttons of later steps (Versions, Export, Assistant) are drawn disabled with a tooltip. |
| `Studio/Components.swift` | `IconButton` (32), `Tag` (22), `Segmented` (32), `FilterField`, `FlowLayout`, `Blur`. |
| `Studio/DocumentWindowController.swift`, `DocumentCommands.swift`, `MainMenu.swift` | Window (hidden title bar, traffic lights re-centred in the 52 pt toolbar), `perform(AppCommand)` for the menu, toolbar and palette, menu validation (checkmarks), Esc leaves Focus. |
| `Studio/AppDelegate.swift` | Plain AppKit entry (the SwiftUI `App` lifecycle is not used: documents are `NSDocument`). Welcome window when no document is open. Debug / capture launch arguments: `--open <file> --shell-state k=v,… --ready-file <path>`, `--editor-demo`, `--editor-bench`. |

**Data flow.** keystroke -> text storage -> `LexDocument.apply` (incremental) -> `onTextChanged` -> `SessionModel.textChanged(lex)`
-> (250 ms, detached) `ScriptAnalysis` -> navigator, inspector, status bar. Caret: `onSelectionOrTextChanged` ->
`SessionModel.caretMoved` -> current scene (binary search on the analysis, no parse). Navigator / palette click:
`DocumentWindowController.goTo(offset:)` -> `FountainEditorController.reveal(offset:)` (caret there, scrolled to the middle,
through the D20 contiguous layout path).

**Shortcuts** (Electron `src/main/menu.ts` where it had one): ⌘N ⌘O ⌘S ⇧⌘S ⌘W, ⇧⌘E (Export, disabled until Step 8), ⌘F find, ⌥⌘F
replace (the editor's `NSTextFinder` bar), ⇧⌘F focus, ⇧⌘T typewriter. From the mockup: ⌘K palette (Electron had ⇧⌘P), ⌘1-⌘4 views
(Electron had ⌥⌘T timeline and ⇧⌘B board), ⌘⇧O filter the navigator. Chosen here (the mockup draws no shortcut): ⌃⌘S / ⌥⌘0
navigator / inspector (⌘0 is Actual Size), ⌥⌘1-⌥⌘6 line element (the palette mockup shows ⌘6 for Line -> Transition, which collides with ⌘1-⌘4 views).
Zoom ⌘+ / ⌘- / ⌘0 (see Display options). Not ported: ⌥⌘R rewrite (Step 9), theme and language menus (Step 10).

**Differences from the mockup** (kept, listed in the Step 5 report): traffic lights are the native ones; the Focus tag shows
words added since the window opened (the mockup's "words today" needs a stored tally); the scene inspector has no Revision
section and the synopsis is read-only (Step 8, and an edit is a text edit of Step 6); the palette has no "open beside";
character rows go to the first cue (the mockup says "open in Bible", Step 7); the Assistant fallback row is drawn disabled.

**Keystroke cost in the shell (I5).** `scripts/shell-bench.sh` opens a copy of the file in the BUILT app and runs the
`EditorBench` loop inside the document window. Release, generated-120pages, n = 240, median / p95: tight top 27.9 / 29.6 ms,
middle 19.1 / 20.7, end 10.4 / 11.5; with a run loop turn per key (SwiftUI processes the caret and analysis invalidation)
top 31.8 / 33.5, middle 19.1 / 23.2, end 13.0 / 15.3. The bare editor window, same machine and minute (`BENCH_D21`, whole document
laid out): top 29.4 / 31.0, middle 18.8 / 20.6, end 8.6 / 10.2. The shell adds nothing measurable at top and middle and about
2 ms at the end of the document (4 ms more with the run loop turn); one key at the end costs 170 ms in each run (a plan
application after the earlier positions were edited), not in the bare window. (The machine was slower than when D21 was
recorded: 20 / 12.5 / 5.7 then.)

Re-run after Step 3b and the layout fixes (release, same file, n = 240, median / p95): tight top 21.5 / 22.2, middle 13.6 / 14.2,
end 7.3 / 7.4; with a run loop turn per key top 23.4 / 24.1, middle 13.5 / 16.4, end 9.6 / 10.1. The margin notes cost nothing
measurable (the layer reconciles only the notes of the viewport). The one slow key at the end is key 0 of the run and nothing
else (`slow keys [end]: key 0: 168 ms` / 177 ms, `tailInval=1 viewportRepasses=1 layoutExt=82`): the jump to the end drops the
valid layout once and the first key lays the 82 chunks out in order; keys 1-239 are at the median. It happens once per jump,
not per key.


### Step 5 follow-ups (owner's hands-on test)

**Overprinted rows on a real script.** Two causes, both invisible on every fixture, found on the owner's script (kept
outside the repository) and reproduced by `RealisticScript` (a generated script of the same shape, own text: hidden
sections and synopses, blank lines typed twice, adjacent `>centered<` lines, `**` / `*` marks, accents and quotes,
(V.O.) / (CONT'D) cues, speeches split across sheets):
1. A split paragraph's gap (`PagePlan.lineSpacing` after the paragraph that holds the sheet's last line) assumed the
   sheet was filled exactly as the paginator counted it. The paginator counts one blank line between elements and none
   between adjacent ones (two `>centered<` lines in a row), so a sheet shows `drift` rows more or fewer; the break
   spacing for a split paragraph ignored it and every row below the gap sat one row off its sheet; the lines the
   paragraph's gap then carried landed on rows already used (the first rows of the next sheet drawn on top of each
   other). The spacing now subtracts the sheet's drift, as the non-split break already did.
2. A hidden line is not zero-high (0.01 pt, `collapsedLineHeightPoints`). Hundreds of hidden section / synopsis /
   blank lines add up to more than the 0.5 pt gap tolerance by the middle of a script, and the last row of a sheet is
   then taken for a line crossing the gap and drawn on the next sheet. `compensateCollapsedHeights` reduces each
   spacing by the height of the collapsed lines laid out since the previous one.
Also: a second blank line in a row is collapsed (display only, `computeCollapsed` / `isBlankSource`: "blank" is what the
source holds, a line with only a note is lexed `.empty` too), so the text is where the paginator counted it. Notes are
never laid out (Step 3b, margin notes above), so the overflow a full sheet had with Show Notes on (507 overlapping row
pairs on the owner's script) is gone. Witnesses: `NoOverprintTests`, `displayedBreaksConvergeToPagination`
(a sheet that opens with the `NAME (CONT'D)` cue has that row first) and `WindowedLayoutTests.realisticScriptShowsNoOverprintedRows`
on `realistic-script`, red on the Step 3 sources (12 failures in a clean copy of HEAD) and green now.

**Title page.** The title block is displayed as the PDF lays it out (`TitleBlock` in `FountainCore/PrintLayout.swift`, whose `lines(format:cellWidth:)` is the one layout; the editor draws it in
`FountainTextView.drawTitlePage`, the PDF as its first page): Title bold upper case, Credit, Author(s), Source centred from 38 % of the sheet
height; Contact and Copyright bottom left; every other key bottom right as `key: value`; its own sheet without page number;
the body starts on the next sheet. Display only (I2): the title lines are collapsed (`titleRevealed`), the plan carries
the fields. Editing: a click on the drawn title page (or `editTitlePage()`) shows the raw `Key: value` lines and puts the
caret in them; they fold again when the caret leaves the block (and the line after it). Inline emphasis marks are not drawn.

**Window tabs.** Every document window has `tabbingMode = .preferred` and one `tabbingIdentifier`; New, Open, Open Recent
and drops attach the new window to the frontmost document window with `addTabbedWindow(_:ordered:)` before showing it,
whatever the system's "Prefer tabs" setting. With a tab bar the content starts under the title bar row AND the tab bar:
`SessionModel.topInset` is the measured difference (`windowDidUpdate`), the shell's toolbar goes below it.
`TabTests`: three documents -> one window with three tabs; closing one leaves two.

**Formatting (B / I / U).** `InlineFormatter` (pure) wraps the selection in `**` / `*` / `_` or removes the marks that
surround it, one undo step, selection kept on the inner text; the lit state is Core's inline spans of the selection's
lines. Difference from the Electron `formatSelection`: the check counts the run of the marker character (Electron removes one
star on each side of `**x**` when asked for italic, turning bold into italic; here it wraps: `***x***`). An empty
selection does nothing and says so in the status bar. The selection bar (B I U, divider, Synonyms / Rewrite / Ask…
disabled until Step 9) floats above a non-empty selection; ⌘B ⌘I ⌘U and the Format menu run the same command.

**Line bar docking.** The shell's line bar is docked to the script view: as wide as the sheet (`SessionModel.sheetLeading` /
`sheetWidth`, fed by `onSheetGeometryChanged`, so it follows the sheet when the cards move it), attached to the bottom edge of
the view, rounded on top only (owner decision; the mockup draws the same bar as a floating pill). The selection bar's left edge is
5 pt before the selection's. The caret is not drawn on a hidden line (`updateCaretColour`): the 0.01 pt row of the collapsed title
block drew a one-pixel dot at the top left of the sheet.

**Display options.** Toolbar: Focus (⇧⌘F) and the eye button, which opens the popover of the mockup (Focus, Typewriter
scrolling ⌥⌘T, Scene numbers, Sections & synopses, Notes, Boneyard, Paper Night / White, Text size). Every row is a command
in the View menu too; the settings are remembered in `UserDefaults` (`display.*`; Focus is a mode and is not). Notes (markers and
cards in the margin) default to ON now that they take no rows in the page. Formatted mode (rendered / raw
markup, `display.formatted`) is the first row of the Show group. Text size is a ZOOM of the desk, not a font size: the editor's
`NSScrollView` magnifies the whole document view (sheets, text, margin notes), so the printed page and its pagination (Core) are
untouched. Steps 75 / 90 / 100 / 110 / 125 / 150 / 175 / 200 % (`ZoomSteps`), the popover's stepper, View > Zoom In ⌘+ / Zoom Out ⌘- /
Actual Size ⌘0 and Settings > Editor > Zoom write ONE value (`display.zoom`) and every window applies it. The text view is as wide
as the visible area in magnified coordinates but never narrower than the sheet (+ 32 pt); a sideways scroller exists only while the
sheet does not fit. `session.sheetLeading/sheetWidth` (the floating bars' column) are reported in host coordinates, zoom and
scroll applied; the line bar is at least as wide as its content and at most one unzoomed sheet. Witness: `zoomedDeskShowsNoOverprintAndNoBlankArea`
(75 % and 200 %, every page of a long script: no overlapping rows, the fragments cover the visible rectangle, pagination unchanged).

## Board and Timeline (Step 6)

Mockup states `board` and `timeline`, in the main area of the shell (`MainArea` swaps the editor for them; the editor stays
in the tree, hidden). Nothing is stored: every card, band, lane and the playhead is derived from `session.analysis` (I4)
and recomputed when it changes (off-main, as for the navigator); the views cost the editor nothing while Script is shown.

| File | Role |
|---|---|
| `FountainAppModel/BoardModel.swift` | `BoardGrouping` (act / location / character), `BoardModel.groups` (acts = the text's own top-level sections, a scene before the first one gets an untitled group; sub-sections do not split an act; a scene is in every character group it speaks in; filter by heading, synopsis, number, cast), drop resolution (`dropTarget`, `isMove`), tested |
| `FountainAppModel/TimelineModel.swift` | scene starts/lengths in eighths of a page, act band, lanes (characters by scene count then first appearance, locations, colour classes), playhead = caret position inside its scene, tested |
| `FountainCore/Corkboard.swift` | `planSceneDrop(…, slot: .before(i) / .after(i))`: same block semantics as `planSceneMove` (a scene moves with its synopsis, notes, boneyard and trailing blank lines; the separator is rebuilt; CRLF kept; section headings never move) but tells the two sides of a section heading apart: "behind the last scene of Act 1" and "in front of the first scene of Act 2" are the same flat gap and two different text positions |
| `FountainEditor/EditorController+Board.swift` | `moveScene(id:relativeTo:after:)`: resolves the ids against the text AS IT IS (the board can be one analysis behind), applies the plan's edits back to front inside one `UndoManager` group through the text view (`shouldChangeText` / `replaceCharacters` / `didChangeText`), puts the caret on the moved heading, one undo step (`SceneMoveUndoTests`) |
| `FountainStudio/BoardView.swift`, `TimelineView.swift`, `ViewHeader.swift` | the SwiftUI views |

**Board.** 220 pt-minimum adaptive columns (4 at the mockup's width), `LazyVStack` of acts, `LazyVGrid` per act: only the
cards in view exist. Card = colour bar (3 pt, automatic colour, D16), number + length tag, title-cased location, synopsis
(3 lines), setting tag (`INT · day`), up to four avatars; hover shows the "open in script" button, lifts the card by 1 pt and
swaps the shadow. Click selects (the caret goes to the heading, the inspector and the status bar follow, the view stays);
double click or the hover button opens the scene in Script. Header: scene / act count tags, Colour (INT / EXT · Time of day ·
None, the session's `colourMode`, shared with the navigator), grouping, Filter popover. Drag (4 pt threshold, only in the Act
grouping with no filter, because the other groupings are not the text's structure): the card follows the pointer, the
nearest card centre and the side of the pointer choose a `SceneDropSlot` (Electron's `dropPointAt`), an accent bar is drawn in
the gap, release performs ONE text edit. Gaps that change nothing (either side of the card, the neighbouring gap inside the same act)
draw no bar. Card frames are collected with a preference key into a plain object (scrolling does not re-render).

**Timeline.** Ruler (a page label every N pages so two never touch), act band, scene row, one lane per character /
location / colour class, legend, playhead (2 pt line with a glow and a dot, x = scene start + caret fraction of the scene). Width =
page length: the lanes fit the window, but a page is never narrower than 40 pt, so a long script scrolls sideways and
opens with the playhead centred. Scenes are a `LazyHStack` (contiguous blocks), the lanes are ONE `Canvas`. Click selects,
double click opens, dragging a scene reorders with the same slot logic (the horizontal position only). Undo / Redo (⌘Z, ⇧⌘Z) from
these views reach the editor's undo manager through `windowWillReturnUndoManager`.

**Differences from the mockup, on purpose.** "Story time" (Fountain has no story time) and the dashed "New scene" tile are
drawn dimmed and disabled; the Colour / grouping / lanes / filter choices are stored per script in `script.json` (Step 7, below). An empty act (a section with no scene) shows its header and the dimmed tile but has no card to drop on, so a scene cannot be
dropped into it. No autoscroll while dragging past the edge of the viewport (wheel / trackpad scrolling works during a drag).

**Timeline blocks** are filled with `color-mix(scene colour 22 %, panel)` (32 % on hover); the selected block adds the accent
tint and a 2 pt accent border. (Step 6 stacked two `.background`s in the wrong order, the later one is BEHIND: the opaque
panel hid the tint, the blocks looked neutral.)

**Measured** (release build, 3-page and 139-page generated scripts, `--shell-state openviews=9`, view switch from Script to the
first drawn frame, `SHELLPERF open …` lines in `build/agents/step6/perf*.log`): see the step report.

## Bible and stored view choices (Step 7)

**Bible view** (`BibleView`, `BibleInspector`; mockup state `bible`). A 4-column gallery (`LazyVGrid`, adaptive 220) of portrait cards:
4:3 portrait (initials on a gradient of the name's colour until an image exists), name, two lines of prose, tags (scene count,
"Suggested", "Not in the script"); the portrait button appears on hover. Header: Characters / Locations / Notes with counts (sheets
+ suggestions; notes = objects and notions) and a search field (names, aliases and prose, accents ignored). The last tile is the dashed
"New …" card (a popover asks for the name; the AI "Suggest a name" button is drawn dimmed, Step 9). The inspector (no tabs) shows the
selected sheet: portrait with replace / remove, the name (edited in place), tags, "Also called" (aliases as chips, add / remove), the prose
fields of the kind, "Appears in" (colour bar, `number · title`, length; a click goes to the scene) and "Delete sheet". Text values commit on
Return or when the field loses the focus, so one edit is one undo step.

**Where the logic lives.** `FountainAppModel/BibleModel.swift`: pure functions of the `BibleFile` and the `ScriptAnalysis`
(`BibleModel.appearances / suggestions / isOrphan / cards / counts`, `BibleEdits.add / rename / addAlias / removeAlias / setField / setImage /
delete`), tested without a window. `FountainStore/BiblePortrait.swift`: the image normaliser (ImageIO). The window state
(`session.bible`, `bibleSelection`, `bibleTab`, `bibleSearch`, `bibleReadOnly`) mirrors `bible.json`; the document refreshes the mirror after
every companion change and reload.

**One door.** Every Bible edit is `FountainDocument.editBible`, which calls `updateCompanions` (marks `.bible`, with the portrait writes and
removals) and registers ONE undo step in the document's undo manager; the undo handler calls the same function with the previous sheets and the
previous bytes of the files the edit touched, so an undo restores portraits too (and its inverse is the redo). `updateCompanions` keeps one pending
operation per file (a write cancels a pending removal of the path and vice versa: the Store writes first and removes last, so both would delete
the file). Pending portrait bytes are readable before the save (`bibleImageData`). Order on disk is unchanged: plain files, then `bible.json`.
Portraits arrive by the file panel, a drop on a card or on the inspector portrait (file URL or image data) or ⌘V (the window controller's `paste:`,
reached only when nothing editable has the focus; enabled in the Bible view with a selected sheet). Verified with real events: a 17 MB 3600 x 2400
PNG dragged from another process's window onto a card became a 1.2 MB 2048 x 1365 HEIC in `bible/`, and a pasted image replaced it.

**Keyboard focus.** `SessionModel.onViewChanged`: leaving the script view moves the first responder off the editor (it stays in the hierarchy under
the other views; ⌘V used to go to it), returning puts it back.

**View choices per script.** Grouping, filter, lanes and colour mode go through `FountainDocument.viewChoicesChanged` into `script.json`
(FORMAT.md: `view.corkboard.{grouping, filter, colorMode}`, `view.timeline.{lanes, colorMode}`; minor additions to format 1). With no companion
folder on disk (and no other companion change pending) the choice stays in memory (`viewStateHeld`) and does not mark the document edited: the
folder is created only by a real companion change, which carries the held choice along (a save into an existing folder does too). They are read
back on open and on an external reload without being reported as changes.

**Layout pitfalls found in this step.** (1) A `ScrollView` whose content overflows by a few points with `.scrollIndicators(.hidden)` still
gets a legacy scroller on some systems: the content width flips by the scroller's width, the text re-wraps, overflow appears and disappears, and
the layout never settles (the app stops responding, release build only). The inspector uses `.never`; the same risk exists in any scrolling
column whose height DEcreases when its width does (a 4:3 portrait; the Bible). The Scene inspector is text only (narrower = taller, so a scroller
cannot make the content fit again) and was checked in the release build with synopses of 3 to 14 sentences (`build/agents/step8a/shots/legacy*`): no hang. A legacy scroller could not be
forced on a SwiftUI `ScrollView` from inside the process (the `-AppleShowScrollBars Always` argument and `NSScroller` styles reach only the editor's
AppKit scroll view), so the Scene inspector (and the Export sheet's option column) now use `.never` as well, the same defence as the Bible inspector. (2) A `Grid` with vertical-axis `TextField`s sizes
its cells exponentially; the inspector uses `Column` / `KeyValueRow` (custom layouts, `Components.swift`) instead of nested alignment stacks.

## PDF export (Step 8a)

**One plan.** `makePDFPlan(screenplay, options:, cellWidth:)` calls Core's `paginateScreenplay` with the editor's `CellWidthProvider` (CoreText advances), i.e.
the call `makePagePlan` makes for the editor's sheets: the wrapped lines, the page breaks, `(MORE)` / `NAME (CONT'D)` and the page labels are Core's; the
renderer never wraps or breaks a line (D18, printed = displayed). `PDFPlan` holds the screenplay, the `PaginationResult` and the pages printed.
Notes (`includeNotes`) are added as `note` elements (`screenplayWithNotes`, port of `withNotes`), sections are never printed, synopses on request,
boneyards never. Sides (`content == .sides`) paginate only the elements inside the selected scenes (a new pagination: the pages of the sides count from 1,
scene numbers stay the script's) and carry no title page; `titlePageOnly` prints the title sheet alone (an empty title block still prints its empty Title).

**Layout (Core, `PrintLayout.swift`).** `PrintColumn.of(kind)` (the 36 em text column: character 13.2 em, dialogue 6, parenthetical 9.6, transition
right-aligned at 26.4...36, centred 0...36) is the editor's `ElementColumn` too (the editor's table now delegates to it); `TitleBlock.lines` is the title sheet.
`layoutPDFPages` turns a plan into `PDFRun`s (text, x, top, alignment, a style per character: bold / italic / underline from the inline spans), pure data the
renderer draws and the tests read. 1 em = 12 pt; text starts 72 pt from the top (6 em), the page label sits at 36 pt (right edge at pageWidth - 72);
scene numbers (None / Left / Right / Both, bold) at x = 72 and pageWidth - 102 as in `render.ts`; a page label is `N.` from page 2 (page 1 and the title page carry none, as the
editor's sheets do). `renderPDF` draws each run as one CTLine (Courier Prime, falling back to Courier like the editor), underline through CoreText, watermark rotated
35 degrees at 12 % opacity, Letter 612 x 792 / A4 595.28 x 841.89 pt. Text stays text (PDFKit extracts it). Fonts are embedded by CoreGraphics.

**Export sheet (`ExportSheet.swift`, `ExportModel.swift`).** An overlay of the shell (like the palette; `session.exportOpen`, `DocumentWindowController.exportModel`):
1180 x 760 under the toolbar, window dimmed `rgba(5,7,10,.55)` (the 3 px blur of the mockup is not drawn), header (title, document tag, Script / Sides / Title page only),
preview (PDFView, single page, page navigator capsule), options column 380 (Paper, Contents: scene numbers, bold headings, notes, synopses, title page, watermark;
Range: All / Pages from-to / Selected scenes with a scene list), footer (page count, format, Cancel, Print..., Export...). Every change re-plans and re-renders off the main
actor (debounced 120 ms, stale results dropped by generation) and the PDFView shows the very bytes Export... writes. Export... is an `NSSavePanel` sheet; Print... is
`makePrintOperation(for:)` (PDFKit's `printOperation`, run modally on the window). Opening: File > Export PDF... (⇧⌘E), the toolbar button, the palette.
Capture states: `export=1`, `exportformat=a4`, `exportmode=script|sides|titlePage`, `exportscenes=2+3`, `exportwm=TEXT`, `exportnotes=1`, `exportpage=N`, `exportto=file.pdf`.
The `pdfrev` revision group is built in Step 8b (below).

**Witnesses** (`Tests/FountainPDFTests`, reports in `build/agents/step8a/tests/`): (1) on every corpus fixture, Letter and A4: the PDF's page count equals the plan's and the editor's
`makePagePlan` page count, every page label equals the editor's, the first line of every page is a break of the editor plan (a spacing key or a split element) and is the first row of the layout
and on the page; (2) text extraction of every page has exactly the characters of the layout (scene numbers, labels, title page included), and without scene numbers the body reads in
the plan's order; (3) `compare-electron.txt` against Electron PDFs rendered from `src/main/pdf/render.ts` for the same fixtures (below); notes, emphasis, sides, title only, watermark
and `NSPrintOperation` to a file are tested separately. PDFKit's reading order is not geometric (a label or a margin number may come anywhere), so the tests compare character bags and
the order of body text, not rows.

**Differences from the Electron PDF** (measured: 11 013 matched lines on the corpus have the same position, 2 252 are 7.2 pt right, a few dozen differ by a line):
parenthetical column 9.6 em (the editor's, mockup) against Electron's 9 em: +7.2 pt; centred text is centred in the 36 em column (Electron: 61 characters); A4 keeps the 60 character
column at 1.5 in from the left, so its right margin is 55 pt instead of 72 and a transition ends at 540 pt (+16.7 pt); action, headings, sections and synopses wrap at 60 characters (D17), so
`complet` is 4 pages in Letter against Electron's 3; lyrics are preceded by a blank line (Core's documented divergence); the title block strips emphasis marks (Electron prints
`_**TITLE**_`); page labels `2.` from page 2 (Electron prints `1`, `2`... on every page including the first); `(MORE)` is left-aligned in the dialogue column (Electron: right-aligned);
fonts fall back through CoreText (emoji, combining marks) where pdfkit has no fallback, so the Unicode fixtures (`astral`, `nfd`) differ in glyphs; dual dialogue is printed one speech
after the other (Core's paginator has no dual layout; Electron the same). Notes are printed in the text flow as Electron does (grey italic), not in the margin as the mockup's hint says.

## Versions and production revisions (Step 8b)

**Where the logic lives.** Pure rules in `FountainCore`: `VersionCatalog.swift` (inspect / repair decisions of the versions folder, take / rename /
delete plans, the 50-version limit), `VersionComparison.swift` (the Versions sheet's scene rows, paragraph and word diffs, and the two restore
edits), `Revision.swift` (`lockedPageStarts`, `revisionInkHex`, next to the numbering and colours). Disk: `FountainStore/VersionStore.swift`
(read-only `inspect`, explicit `repair`). The document: `FountainStudio/FountainDocument+Versions.swift`. The sheet: `VersionsSheet.swift`,
`VersionsModel.swift`.

**One door.** Take, rename, delete, lock, issue and unlock are `updateCompanions` calls: they mark `.versions` / `.project` (the script state), carry the version
texts as `versions/<file>` writes and removals, and reach the disk with the next save in the Store's order (version texts, `versions/index.json`,
`script.json`, removals). A rename writes the new file and removes the old one in the same change (the slug is part of the name). The only write
outside the door is the explicit repair of a damaged index, because a damaged index is not loadable; a pending version change makes the repair
refuse ("save first"). While `versions/index.json` is damaged the document refuses every version change (`VersionError.indexDamaged`); the Store
refuses too (`CompanionStoreError.damagedVersionsIndex`).

**Restores are text edits (I4).** "Restore this version" is ONE edit replacing the whole text with the version's. "Restore this scene" is ONE edit
that replaces the scene's range (modified) or inserts the scene where it stood (removed: in front of the first following scene that still exists, else
at the end after a blank line), with the text's own line ending. Both go through `FountainEditorController.applyTextEdits` (the Board's mechanism, made
public): one undo group, so one undo brings the previous text back. Witnesses: `VersionCatalogTests` (the edits applied to strings),
`RevisionEditorTests`, `DocumentVersionsTests` (the NSDocument's undo manager: one undo is the edited text, the next undo is the earlier edit).

**Damaged index repair.** Every case of `test/unit/snapshot-repair.test.ts` is a test in `VersionRepairTests` (a table over the real folder): file
names round-trip; unknown orphans are rejected; a healthy empty history is not a corrupt index; diagnose lists the recoverable versions without writing
and without trusting them; a missing index; a metadata mismatch is reported and not normalised; repair keeps the ids and leaves `index.json.damaged`
once; a stray file is never adopted; a production revision keeps its version id through corrupt then repair; ambiguous ids refuse (index untouched,
no `.damaged`); a second repair never overwrites the first `.damaged`; version changes are refused while damaged and accepted after repair (the native
equivalent of the Electron "Save As refused while damaged": Save As here copies the folder as it is). Added: a newer-format index is refused, not
repaired; a failed write of the repaired index puts the damaged bytes back.

**Production revisions.** Lock: scenes numbered `1...n` (one undo step), a version of the NUMBERED text, `script.json` `revision = {versionId,
lockedAt, colour: blue}`. Issue: new scenes lettered (`12A`, one undo step), a version named `<Colour> revision`, the colour moves on (blue, pink,
yellow, green, goldenrod, buff, salmon, cherry, blue: `RevisionColour.next`), the new version becomes the locked draft. Unlock: `versionId` and
`lockedAt` cleared, numbers and versions stay. The locked draft cannot be deleted while locked. Commands: File > Versions, Lock / Issue / Unlock
(File menu), the palette, the toolbar clock button.

**Marks in the editor (display only, I2).** `FountainEditorController.revision` (`EditorRevision`: locked text, colour, header) makes the controller
diff the text with the locked draft off the main actor (`revisedLines`, 350 ms after the last edit, superseded results dropped); the text view draws a
bold `*` in the revision's strong tint (`revisionInkHex`) in the right margin beside each changed line, and the header on every sheet at 3 em from the
top and 6 em from the left (the PDF's position). Nothing is written to the text. The status bar shows `Locked · <Colour> revision`; the scene inspector
has a Revision line (`Unchanged since <locked draft>` / `Revised since ...`).

**PDF revision options (`pdfrev`).** `PDFOptions.revision: PDFRevision?` (locked text, current text, colour, composed header, mode header / page /
both, marks, locked pages, only revised pages). Same page plan: `makePDFPlan` derives the revised elements (`revisedLines`, `revisedElements`), the
locked page starts (`lockedPageStarts`: the locked draft paginated again with the same options, its page starts moved onto today's text by the line
diff and passed to `paginateScreenplay` as `lockedPageStarts`, so overflow pages are `12A`) and the pages kept by "revised pages only".
`layoutPDFPages` adds the header (x 72 pt, top 36 pt), a `*` at `pageWidth - 64` pt (Electron's `MARK_X`) beside each printed line of a revised element,
and the paper tint (white = none, header-only = none); `renderPDF` paints the tint first. The Export sheet shows the Revision group (colour swatches,
Header / Tint / Both, marks, locked page numbers, revised pages only) and the `Locked · <colour> revision` / `N revised pages` tags only when the
script is locked. There is no Electron PDF golden of a revision (the Electron renderer needs its own process): the rules are table tests derived from
`render.ts` (`PDFRevisionTests`); the revision goldens (`*.revision.json`, the `lockedPageStarts` variants of `*.pagination.json`) keep guarding Core.

**Print fix A, dual dialogue marker.** A cue ending in ` ^` printed the caret (Electron too). `printedCueText` (Core, `PrintLayout.swift`) drops the
marker and the space before it from the printed cue line; the source keeps it (I2). The editor styles the ` ^` as markup: hidden when the formatted
view is on, muted otherwise (`LineStyler`). The side-by-side dual layout is not built.

**Print fix B, French typography.** A plain space before `?` `!` `:` `;` `»` and after `«` is not a line-break opportunity. Core: `wrapLine` treats
such a space as glue (`isFrenchGlueSpace`), so the paginator never leaves a mark alone on a line (the reported `...première fois ?`) and never ends a
line with `«`. Editor: `NSTextContentStorageDelegate.textContentStorage(_:textParagraphWith:)` hands TextKit a displayed paragraph in which those
spaces are no-break spaces (U+00A0: one UTF-16 unit, one Courier cell, same offsets); the storage, which is the file, is untouched (I2; witness:
no U+00A0 in `c.text`, `textView.string == text`). MEASURED on this system (macOS 27.2): TextKit 2's own line breaker already keeps those marks with
the word before them (`theTypesetterAloneKeepsTheMarksTogetherOnThisSystem`: with the substitution off, no displayed line starts with a mark in
`french-script`). So the lone `?` seen in review was the PAGINATOR counting a break that the typesetter did not take (a wrap difference between the
plan and the display); the substitution is a guarantee for systems whose breaker lacks those rules, not the cure observed here. Witnesses:
`displayedBreaksConvergeToPagination` and `paginatorWrapsLikeTheTypesetter` run on the new synthetic `french-script` (action lines of 44 to 64
characters x 8 tails, dialogue cues of 24 to 38 characters x 8 tails, with and without `^`), `FrenchTypographyTests` (no displayed line starts with a
mark or ends with `«`; the displayed lines equal the paginator's wrapped lines line by line, with the substitution on AND off; bytes untouched) and
`FrenchTypographyCoreTests` (the glue table, the reported case, a sweep over every line length). They go red with `isFrenchGlueSpace` disabled.

## Assistant (Step 9)

`FountainAI` (Foundation + Security, depends on Core only) holds everything that talks to a model; the app target holds the
views and the per-window controller. **No code path reaches a model unless the author pressed a button** (I7): every request
goes through `AiClient`, which asks a transport to send it and names the command that caused it.

| File | Role | TypeScript origin |
|---|---|---|
| `Profile.swift` | `ConnectionProfile`, `AiConfig` (same JSON shape as the Electron `ai-settings.json`), `sanitize`, presets, `aiEndpointOrigin` | `shared/ai/index.ts`, `origin.ts`, `providers/index.ts` |
| `Providers.swift` | the four adapters (openai incl. Mistral and the `local` `/v1` server, anthropic, google, ollama): request plans, `parseFrame`, `degrade`; `compactJSON` writes bodies like `JSON.stringify` | `shared/ai/providers/*` |
| `Stream.swift` | limits, `RequestGuard` (deadline, idle: 30 s, 5 min when the model may reason, byte / frame / content caps), SSE and NDJSON reader | `shared/ai/limits.ts`, `main/ai/guard.ts`, `stream.ts` |
| `Client.swift` | `AiClient`: capability memo per (provider, URL, model), degradation ladder (4 attempts), `chat` / `testConnection` / `listModels`, error classification, origin check | `main/ai/proxy.ts` |
| `Transport.swift` | `AiTransport`; `URLSessionTransport` (ephemeral, no cache / cookies / credentials, redirects refused, the command in a URLProtocol property that never goes on the wire) | `fetch` of `proxy.ts` |
| `StubTransport.swift` | in-process transport replaying wire samples: what every test and every capture uses | n/a |
| `Keys.swift` | `KeychainKeyStore` (generic passwords, `WhenUnlockedThisDeviceOnly`), `AiKeys` (account `helpers.<provider>`, memory fallback, reported), `AiProfileStore` (profiles in UserDefaults, key `ai.config`; migration from `assistant.config`) | `main/ai/settings.ts` |
| `AiSettings.swift` | `apply`: `saveAiConfig` rules (a key leaves with its profile; M4: a key never follows a profile to another origin) | `main/ai/settings.ts` |
| `Tasks.swift` | `AssistantTasks`: synonyms, rewrite, names (spread drawn per request, stock and used names dropped, D29), coherence (chunked above 50 000 tokens), voice, repetitions, bible draft, ask; one bounded repair; `buildBibleContext`; `partialVariants` (live preview) | the `*Panel.tsx` / `RewriteDialog` / `CharacterNameDialog` / `BiblePanel` flows |
| `FindingLocator.swift` | a finding's reference -> a range of the script (exact, then folded, then leading words, then the scene) | n/a |

**Providers and profiles.** `ProviderKind`: openai, anthropic, google, mistral, ollama, `local` (any OpenAI-compatible server:
the OpenAI wire, key optional, default `http://localhost:8080`). There is ONE profile per provider, its id the provider's raw value;
`activeProfileId` is the helpers' provider (`AiConfig.onePerProvider` / `activate`). Switching provider keeps each one's address,
model, limits and key. `ReasoningChoice` (Off / Auto / Low / Medium / High) is a view over `reasoningEnabled` + `reasoningEffort`.

**Migration** (`AiProfileStore.migrate`, run by `AiService.init`). While `ai.config` is absent, `load()` computes it from
`assistant.config`: per provider the active profile, else the first; an `openai` profile whose origin is not api.openai.com becomes
`local`. `migrate` writes `ai.config` and copies each kept profile's key, only to a profile that still has the origin of the old one.
Providers still to copy are listed in `ai.config.keysToCopy`: a Keychain refusal is retried at the next launch, and a key the author
sets or removes meanwhile drops off the list. The old blob and the old items are never written: an older build keeps working.

**Stored where.** Profiles: UserDefaults (D7). Keys: Keychain only (service `io.fountainstudio.assistant`, account
`helpers.<provider>`; the accounts without a prefix are the earlier builds' and are only read — a profile id holds no dot, so the two
cannot meet), or memory for the session when the Keychain refuses (the settings pane says so). Findings, voice analyses, structural repetitions and
the last rewrite tone: `script.json` > `assistant` through `updateCompanions` (`FountainDocument+Assistant.swift`), no undo step
(they are a cache). The Electron `ai-settings.json` is NOT imported: the plan does not ask for it (its profile shape is accepted by
`AiConfig.sanitize`, the secrets file is never read).

**Window side.** `AssistantController` (one per window): the Assistant tab's runs and phases, the tool popover (`ToolSession`), the
reveal of a finding, the rename of a character from a name idea, bible drafting. A replacement of the selection is ONE
`applyTextEdits` (one undo step), refused when the text under the selection changed. An analysis whose answer arrives after the
script changed is discarded (the TypeScript `operation.stale`). `ToolPopoverCard` is the popover (380 wide). Tool popovers are MOVABLE, settings sheets are fixed (ADR 0001 of the
Electron build, tag `electron-final`): the header is a drag handle (grab cursor) and the card moves inside the script area. Position rule
(`ToolPlacement`, pure, tested): it opens under the selection (above the selection bar when there is no room below); once dragged, its position
is kept for the window's session and the next popover opens there; containment dominates persistence: the kept position is clamped into the
area at every layout with the card's MEASURED size (shrinking the window pulls the card in, enlarging it again gives the position back; no
presumed height). Not persisted across launches. (The earlier "detach into a floating panel" is gone.) The settings apply every edit at once (no Save / Cancel).

**Stub for captures.** `--ai-stub` (never set in normal use) makes `AiRuntime` build the service on `StubScenario`: canned answers in
the wire format of the active profile, profiles in a throw-away defaults domain, the key in memory (`--ai-stub-provider=<kind>`,
`--ai-stub-nokey`; with `--open-settings=ai`: `--ai-advanced=1`, `--ai-provider-list=1`). Capture states: `selecttext=TEXT`,
`assistant=synonyms|rewrite|ask|review|settings` (+ `question=`, `voice=1`, `repetitions=1`, `names=1`, `test=1`).

**Tests.** `FountainAITests`: wire parity against `Tests/Fixtures/ai-wire/*.json` (written by `native/scripts/oracle-ai-wire.ts` at the tag `electron-final`, which
RUNS the TypeScript adapters, stream reader, sanitizer and `buildBibleContext`; 2 555 request plans, 800 degradation cases, 27
recorded-shaped streams read whole, in 2 / 3 / 7 pieces and byte by byte), client behaviour on the stub (degradation memo, error
classes, cancellation, deadline, idle, size limits, redirect refusal), a URLProtocol guard that fails any request not marked with a
command (I7), Keychain round trip on a unique service, key never in UserDefaults / plans / errors, task flows with a fake
completer. `FountainStudioTests/DocumentAssistantTests`: the tools through a real `NSDocument` (one undo step, stale refusal,
findings in `script.json` and back, quote selected, nothing sent by opening / typing / selecting, nothing sent without a key).

## Autocomplete (Step 3c)

Port of `src/renderer/editor/autocomplete.ts` (the CodeMirror completion source) plus the part of `@codemirror/autocomplete`
that decides what the author sees. Suggestions come from the document itself, offered by context.

**Core (`FountainCore/Completion.swift`, pure).** `CompletionIndex` (characters, locations, times of day, most frequent
first, ties by `localeCompare`) is `buildCompletionIndex(screenplay)`, the same function as `src/shared/analysis`. It is
built in the page plan's detached task (`makePagePlan`), i.e. off the main thread, from the parse the plan already makes:
no second parse, and the editor takes it with the plan (`completionIndex`). `completionSource(lines:lineIndex:textBefore:index:)`
is the TS source, rule by rule and in the same order (title-page key at the top; inside a heading, a time of day after a
` - `, a location after `INT.`/`EXT.`/`EST.`/`INT./EXT.`/`I/E.`/`.`; `@` forced character; start of a block: characters +
`INT.` `EXT.` `EST.` `INT./EXT.` `I/E.` + transitions; anything else: nothing), with its `from`, its option list (label, type,
boost `base - index`) and its `validFor` pattern. `rankCompletions` is CodeMirror's `sortOptions` + `FuzzyMatcher` (score + boost,
ties by `localeCompare`, equal neighbours collapsed), including the quirk that the by-word buffer outlives a word.
Differences from the TS, all deliberate: none in the rules; the index of the editor is the one of the LAST APPLIED PLAN (the TS
index is the parse worker's last answer: both lag a keystroke or two behind the text).

**Witness.** `scripts/oracle/completion.ts` (run with `npx tsx --tsconfig tsconfig.base.json scripts/oracle/completion.ts`, apart
from `dump.ts` because it imports the renderer module through the path aliases) runs the REAL `fountainCompletion` source at
every caret position of 20 documents (13 fixtures, 7 synthetic ones covering every branch) and writes
`Golden/completion-<name>.cases.json` (8 678 probes: `from`, option labels / types / boosts in order, `validFor`).
`CompletionParityTests` compares Swift to it at every probe; `CompletionContextTests` is the table of every branch with the TS
line numbers; `CompletionRankingTests` works the scores out from `FuzzyMatcher`.

**Editor (`FountainEditor/EditorCompletion.swift`).** A Theme-styled child window (blurred `.popover` material tinted `--panel`,
1 px `--line`, radius 12, rows 28 pt = the S size, selection `--accent-tint` radius 8, the typed prefix in `--accent`, the kind
tag muted at the right: Title page / Time / Location / Character / Scene / Transition, from the EN + FR catalog), at most 8 rows
(it scrolls past them), under the start of the replaced text (above when the screen has no room). It is never key or main: the text
view keeps the keyboard. NSTextView's stock `complete:` is not used (the F5 / ⌥⎋ key calls our own `startCompletion`).
- *Opens* as in Electron (`activateOnTyping`): after text typed through `insertText`, a result stays while the typed text still
  matches its `validFor` (only the filtering changes), is asked again when it no longer does, and closes on anything that is not
  typing (caret moved, undo, paste, focus lost, Esc, a line break). Backspace keeps an open popup and never opens one. Nothing is
  offered when the best option is already what is typed. `EditorOptions.autocomplete` (default on) switches it off.
- *Keys, precedence:* popup visible -> the popup wins: ↑ ↓ ⇞ ⇟ move (wrap), ↩ and ⇥ accept, Esc closes, ⇧⇥ closes and then cycles
  back as before. No popup -> every key is exactly what it was: Final Draft ↩ / ⇥ element cycling (D14), the anticipated-cue ↩,
  the plain edit. A fully typed name leaves nothing to complete, so ↩ after `JULIE` is the anticipated-cue rule, not a held key.
- *Accept* replaces `[from, caret)` by the label through `shouldChangeText` / `replaceCharacters` / `didChangeText`: ONE undo step
  ("Complete"); the file keeps only that text (I2). A click on a row accepts it.
- *Cost:* the model (rank, selection) is updated in the key; creating, moving and ordering the window out are posted to the next
  run loop turn (`flushCompletionPanel`), because ordering a window out cost 2-6 ms inside the key.

**Latency (I5, recorded, not asserted).** `BENCH_COMPLETION=1 BENCH_ONLY=1 make editor-bench` (release, generated-120pages,
n = 240 per position, completion switched on and off ALTERNATELY inside one series so both arms share the document's layout
state), insertText + layoutViewport + displayIfNeeded, median / p95 ms, off vs on: (a) lower-case action text, where the source
answers "nothing" every time: top 7.2 / 8.1 vs 7.2 / 8.3, middle 9.6 / 10.1 vs 9.6 / 10.1, end 5.4 / 5.6 vs 5.4 / 5.5; (b) the
letters J U L I E at the start of a block (popup opens, narrows, closes; 4 ms between keys): top 14.8 / 15.8 vs 14.6 / 15.7,
middle 10.8 / 12.5 vs 10.3 / 12.2, end 9.6 / 12.8 vs 10.1 / 13.1. The completion work inside the key is 0.002-0.014 ms median
(p95 <= 0.03, max 0.08); the popup window passes between keys cost 0.15-0.21 ms each. The paced series (b) is at its level
because of the idle-wake state described under "Keystroke cost" (the same keys with no pause are the (a) level); the machine was
not in the state of the D21 figures above (tight top 20.1 / 20.6 there, 7.2 here), so the figures compare on / off in one run,
not with D21's.

## Settings, spelling, packaging (Step 10)

**Settings window** (⌘, , `SettingsWindow.swift`, mockup states `general` / `editor` / `raset*`): 760 wide, 776 high for the AI pane and
620 for the others (the top edge stays put), three panes (General, Editor, AI) in a segmented
control, no Save / Cancel, every control stores at once. `Preferences` (main actor, `@Observable`) is the one model over one
`UserDefaults`; the stored keys are `appLanguage` (+ `AppleLanguages`, applied by AppKit at the next launch only), `spellingLanguage`,
`autosaveSeconds` (0 / 30 / 60 / 300; 0 = written when the document closes), `backupCount` (0...20, read by `FountainDocument` through
`Preferences.shared`), `minutesPerPage` (0.1...10, feeds `calculateStatistics` through `SessionModel.minutesPerPage`) and the display keys. The
display options are NOT a second copy: Editor-pane toggles write the `display.*` keys the View menu and the Display popover write
(`DisplayDefaults`), and `.displayDefaultsSaved` / `.preferencesChanged` notifications keep Settings and every open window in step.
`display.lineBar` (the element bar) exists only here. The AI pane is `AssistantSettingsPane` over `AssistantSettingsModel`
(created when the pane is first shown) and `SpeechSettingsModel`: two blocks, Helpers and Speech, one provider each (see "Read aloud: in the app"). `--open-settings=ai`
shows it (`assistant` is still accepted). The key field stores on Return, on leaving it and on closing; the address likewise, and an
address that is not http(s) is not stored. A request leaves only for what the author just asked: Test connection, a model list,
a speech key just saved (checked at no cost on the voice list), or a sign-in (the account's models are then listed). The provider list is drawn by the app (`.ra-menu`), not a native menu, to put the note on the same line as the name.
The document-window sheet of Step 9 is gone: the Assistant menu, the inspector's
button and a refused analysis (no key) all call `openAssistantSettings()`, which shows this pane. Zoom is the
same stepper as the Display popover (`display.zoom`).

**Provider logos** (`ProviderIcons`): Lobe Icons SVG in `Resources/Providers`, template images at 16 pt; the local server is the
`server.rack` symbol. macOS's SVG reader drops a path whose arc flags are written without separators, so the copies have them
separated (a test draws each one).

**Spelling.** Default `auto`: `SpellingChoice.language(of:)` takes the dominant language of the PROSE of the script (NaturalLanguage, over the first
20 000 characters of action, dialogue, lyrics and synopses taken from the lexer, emphasis marks removed; confidence > 0.5) among the languages
`NSSpellChecker` offers and sets it. Sluglines, cues, transitions, title keys and notes are not fed to the recognizer: on a French script
with English-looking structure they outweigh the prose and the whole text reads as English (measured on the owner's script: `en` 0.99 on the
whole text, `fr` 1.00 on the prose). `NSSpellChecker`'s own automatic mode is used
only when there is too little prose to tell: it picks among the languages ticked in System Settings, which on an English-only Mac never includes
French. The checker's language is one per app, so a window applies its own when it
becomes key. The status bar's language tag shows the language in use (`Français · auto` under Automatic) and opens an AppKit menu with the same
choices as Settings > General > Spelling (`SpellingChoice.choices()`, one source of truth: `Preferences.setSpelling`), the current one checked. Other choices: Off, Follow macOS (the `AppleLanguages` of the launch), or one language. Filtering, in the editor
(`EditorController+Spelling.swift`, `NSTextViewDelegate.textView(_:shouldSetSpellingState:range:)`, which TextKit 2 calls): no dot on
sluglines, cues, transitions, page breaks, title-page keys and the boneyard, and none on a word that is a character name or a word of a
slugline anywhere in the script (derived from the lexed lines, dropped when the lexer state changes). Prose is checked.

**Launch arguments and AppKit.** AppKit reads the command line as `-key value` PAIRS (the `NSUserDefaults` argument domain),
whatever the words mean to the app: a flag swallows the next word, `--flag=value` included. A word left over that does not start
with `-` is opened as a document, and a modal "could not be opened" alert blocks the launch with no window reported. So
`--open /path` or `--ready-file /path` works or hangs depending on how many words precede it (`=value` on the OTHER flags does
not help). Rule for launchers: the system pairs first (`-AppleLanguages "(en)"`), then every app flag as ONE word
(`--open=/path`, `--ready-file=/path`, `--open-settings=ai`). The app accepts both forms; `shell-capture.sh` and
`step10-capture.sh` pass only the single-word one.

**Packaging.** `make dmg` = `make app` + `scripts/make-dmg.sh` -> `dist-dmg/Fountain-Studio-<CFBundleShortVersionString>.dmg` (UDZO). The app and the
image are signed by `scripts/sign.sh` (inside-out, no `--deep`): ad-hoc by default; `make release QUANTUM_SIGN_IDENTITY="Developer ID
Application: NAME (TEAMID)"` refuses an uncommitted tree (`scripts/release-guard.sh`), signs with the hardened runtime, notarizes and staples
both (keychain profile `quantum-notary`). `CFBundleVersion` is the commit count (`__BUILD__` in Info.plist, `BUILD=<n>` overrides). Three stages (UDRW, Finder AppleScript for the window,
UDZO), `.VolumeIcon.icns` from `assets/AppIcon.icns` written after the Finder pass, background `assets/dmg/background*.png` committed and
redrawn only by `make dmg-background` (`scripts/dmg-background.py`, refuses to draw over the icon lane; the icon panel is light because
Finder draws icon captions dark). `make dmg DIST=<dir>` builds and packs elsewhere (a running `dist/` app is untouched).

**I5 re-measured at Step 10** (`APP=<copy with its own bundle id> scripts/shell-bench.sh`, release, generated-120pages, n = 240, three runs,
median of medians, p95 range; the owner's app was running on the same machine; spelling on, default `auto`): tight top 26.0 (p95 28.2-29.5),
middle 17.7 (19.4-19.6), end 9.6 (9.9-11.6); with a run loop turn per key top 30.5 (33.3-34.5), middle 23.0 (24.2-26.0), end 14.3 (15.3-17.2).
Key 0 of the end run: 178-200 ms, once per jump (unchanged). One run with spelling off: tight 24.2 / 16.7 / 8.5, run loop turn 26.9 / 19.9 / 12.4:
continuous spell checking costs about 1.5-3 ms per key. Against the Step 5 re-run (21.5 / 13.6 / 7.3, 23.4 / 13.5 / 9.6) the machine was slower
in the same way as at Step 5 (spelling off, tight: +2.6 / +3.1 / +1.2); recorded, not asserted.

## Read aloud: the engine (plan read-aloud step 2)

| Where | What |
|---|---|
| `FountainCore/ReadingUnits.swift` | `readingUnits(_:options:)`: from the parse, one unit per element with its speaker, spoken text (marks, notes, boneyard removed; whitespace as one space), cues, source range and scene. Cue extensions, parentheticals, sections, synopses, page breaks and the title page are never read. `readingCues` maps a parenthetical (EN, FR) to `ReadingCue`; a part that is not exactly a known term directs nothing and leaves no trace. |
| `FountainAI/Speech.swift` | `SpeechProvider`, `SpeechRequest`, `SpeechVoice`, `SpeechError`, `SpeechClient` (speak, list voices, check a key) over `AiTransport`: one deadline per request, 48 MB cap, commands `speech.speak` / `speech.voices` / `speech.testKey`. A line refused as busy (429, 503) is asked again at most twice, honouring `Retry-After` up to 20 s; Pause, Stop and closing cancel the wait. |
| `FountainAI/SpeechAdapters.swift` | Mistral (`/v1/audio/speech`, `/v2/audio/voices`), ElevenLabs (`/v1/text-to-speech/{voice}`, `/v2/voices`), Gemini (`:generateContent`, `/v1beta/voices`), local server (`/v1/audio/speech`, `/v1/audio/voices?model=`). `[ ] < > |` of the script are replaced before sending, so no script text acts as a tag; a cue a provider cannot act is left out. Mistral gets no emotion or pace tag when the first sentence exceeds `MistralSpeech.longestTaggedSentence` (documented risk of early end). |
| `FountainAI/SpeechSettings.swift` | `speech.config` in `UserDefaults` (no key) and the key rule: account `speech.<provider>`, else the Helpers key of the same account when that profile has the same origin. For a server the author chooses the origin is part of the account (`speech.local|<origin>`, `helpers.local|<origin>`, `helpers.ollama|<origin>`), so a refused write or delete cannot hand a key to another address. Online providers are only called at their official address. |
| `FountainStudio/MacVoices.swift` | Mac voices rendered to memory (WAV); cues shift pitch, rate, volume. The synthesizer delivers on the main queue, so the silence limit is counted there. |
| `FountainStudio/SpeechAudio.swift` | `decodeSpeechAudio`: WAV or MP3 to `AVAudioPCMBuffer`. |
| `FountainStudio/ReadAloudCache.swift` | `~/Library/Caches/<bundle id>/ReadAloud/`, name = SHA-256 of provider, model, voice, text, cues, language (R7); 500 MB, least recently used first. |
| `FountainStudio/ReadingVoices.swift` | `scriptLanguage` and `suggestedVoices` (deterministic, never written). |

Chosen reading voices are stored per provider on the bible sheet or in `script.json` (`FORMAT.md`).

## Read aloud: in the app (plan read-aloud step 3)

| Where | What |
|---|---|
| `FountainAppModel/ReadAloudPlayer.swift` | The player, a pure state machine (idle, preparing, playing, paused, failed): events in, effects out. Requests carry a `generation`, audio a `take`: a clip or an end of clip that arrives after stop, pause, a skip, an edit or a change of voices is dropped. One request at a time, at most 3 units ahead (R1). A failure ahead is said when the reading reaches that unit. `ReadingSpan`: from the caret, end of scene, selection (whole units). |
| `FountainEditor/EditorReading.swift` | `readingMark`: drawn by `drawDesk` under the text (the whole speech block for a line, the element otherwise), one rectangle per sheet; `scrollToReadingMark` puts it a third of the way down. Nothing is written to the storage (R4). |
| `FountainStudio/ReadAloudController.swift` | One per window (`DocumentWindowController.readAloud`): carries out the effects, casts the voices, asks the cache / Mac / provider, watches edits, caret, scrolling and view changes. A new reading pauses the one of another window. |
| `SpeechService.swift`, `SpeechOutput.swift` | The outside world, replaced by tests and captures: client, settings, keys, cache, Mac voices, and the loudspeaker (`AVAudioEngine` + time-pitch: speed costs no request). Voice lists are asked once per provider and kept for the session. |
| `ReadingCast.swift` | Who reads with which voice: sheet, else `script.json`, else the suggestion. A stored voice the provider no longer lists is replaced for the reading and kept. Among Mac voices the old synthetic family is suggested only when the language has no other. |
| `ReadAloudViews.swift`, `VoicesSheet.swift`, `SpeechSettingsPane.swift` | Reading bar (in place of the line bar), first-use question, options, voices sheet, the sheet's "Reading voice", the Speech block of Settings. |

**Cache.** A clip is kept only once it has been decoded; a kept file that does not decode is deleted and asked for once. A line
with no letter or digit is a beat of silence for every provider and is not sent.

**ChatGPT session and several copies of the app.** A renewal is stored only if the stored refresh token is still the one that was
sent; a sign-out or sign-in made meanwhile wins (after a sign-out the late tokens are revoked). There is no lock across processes,
so two windows remain: between that read and the write, a sign-out elsewhere can still be overwritten; and of two copies renewing
together, the loser is told the token was reused and removes the record, after which the winner discards its own result (both
sign in again). Serialising renewals across processes would close both.

**Following.** The page follows the reading until the author scrolls (wheel, trackpad, scroller, Home / End / Page keys) or moves the
caret; Play, Resume, Previous, Next or a new reading take it up again. Reduce Motion: no scroll animation, a still spinner.

**Pausing.** An edit of the script pauses; Play computes the units again from the caret (a selection is then no longer the scope).
Leaving the script view and opening the voices sheet pause. The provider changes only by the author's hand (R3): the options,
the sheet, Settings or "Continue with Mac voices", which changes the Speech setting.

**Sound device.** `AVAudioEngine` stops by itself when its device changes (headphones unplugged) and never reports the clip as heard:
`SpeechOutput.interrupted` makes the player start the current unit again, or on the next Play when paused.

**First use.** Play shows the question and nothing is listed or sent until "Start reading" (`speech.config` `firstUseAnswered`).
The bar's options (`dialogueOnly`, `stopAtSceneEnd`, `announceNames`, `speed`) are stored in `speech.config` too.

**Shortcuts** (Playback menu): ⌥⌘R read / pause / resume, ⌥⌘← and ⌥⌘→ previous and next line, Esc stops. The space bar and the media
keys are left alone.

**Captures** (only with `--ai-stub`, which also stubs speech): `--speech-provider=`, `--speech-answered`, `--speech-stub-hang`,
`--speech-stub-fail=network|key`, `--capture-reading-volume=0`, `--capture-reading-log=<file>`, `--ai-speech-list=1`; shell states
`read=1|TEXT`, `readoptions=1`, `readwait=1`, `voices=NAME`. A rebuilt ad-hoc copy that opens a document on an external volume
blocks in `open()` on the macOS permission prompt: put the documents, ready file and log in the scratch folder.

## Continue with ChatGPT (plan read-aloud step 4)

The helpers on OpenAI are paid by an API key or by the author's ChatGPT plan (`OpenAIAccess`: `plan` / `key` / `none`, never changed
by the app's own initiative). The plan follows OpenAI's documented flow for open source apps: public client, PKCE, dynamic
registration (`dynamic_agent_client`, then the issued client ID), no secret, no server of ours. Endpoints, scopes and names are in
`FountainAI/ChatGPT.swift` and nowhere else.

| Where | What |
|---|---|
| `LoopbackListener.swift` | A socket bound to 127.0.0.1, random port, path `/auth/callback`, one attempt, 5 minutes at most. One valid `GET` (right `Host` and `state`); anything else is answered 400 and ignored. Fixed pages, nothing echoed. |
| `ChatGPTIdentity.swift` | ID token: RS256 only, signature against the published JWKS (Security), `iss`, `aud` / `azp`, `exp` / `iat` / `nbf` (5 s), `nonce`, `sub`. |
| `ChatGPTSession.swift` (actor) | Sign-in, one account. Keychain item `chatgpt.session` (tokens, removed at sign-out) and `chatgpt.registration` (host ID, issued client ID, subject, email; no token). Renewal 60 s before expiry, serialised, the rotated refresh token stored before use; a terminal refresh error removes the tokens. Sign-out stops requests, revokes (3 tries), always removes the record. |
| `ChatGPTPlan.swift` | `POST /v1/responses`: `model`, `instructions`, `input`, `reasoning.effort`, `store: false`, `stream: true`; no `temperature`, no output limit, no system message. Success only on `response.completed`. A refused `reasoning` is dropped and remembered. Documented error codes to `AiErrorCode`. |
| `AiService` (`Tasks.swift`) | Picks the route; one renewal on 401, two retries of a 503 refusal, none on the usage limit (flag for the card). The model list is asked at sign-in and on demand, then kept. |
| `FountainStudio` | The Account row, the welcome message and the privacy sheet (`ChatGPTViews.swift`), the limit card (`AssistantTab`). |

`UserDefaults`: `ai.openai.access`, `ai.openai.planModel`, `ai.openai.planModels` (slug and name), `ai.chatgpt.welcomeShown`; no
token. Speech has no path to the ChatGPT token (it is not an `AiKeys` account). Nothing is sent by opening the settings.

The app is not sandboxed and needs no entitlement to listen on the loopback: `<app>/Contents/MacOS/FountainStudio
--loopback-probe=<file>` proves it on a signed bundle (no window, no browser). `PRIVACY.md` at the root is a resource of the app.
Captures: `--ai-stub --ai-stub-provider=openai --ai-chatgpt=out|plan|welcome|limit`.

## Build

Run from the repository root:

    swift build            # debug build
    make test              # all suites, through scripts/swift-test-guarded.sh (never a bare `swift test`)
    make app               # dist/Fountain Studio.app, release, ad-hoc signed
    make run               # build and open
    make install           # copies into /Applications, REPLACING an installed app
    make dmg               # Step 10: dist-dmg/Fountain-Studio-<version>.dmg (DIST=<dir> to build elsewhere)
    make release           # signed, notarized, stapled app + image (QUANTUM_SIGN_IDENTITY=Developer ID, committed tree)
    make dmg-background    # Step 10: redraw assets/dmg/background*.png
    make editor-demo       # Step 3: open the editor test window (FILE=, STATE= optional)
    make editor-bench      # Step 3: release timings (I5)
    scripts/shell-capture.sh <name> <state> [file]   # Step 5: capture the built app (build/agents/step5/shots)
    scripts/shell-bench.sh [file] [keys]             # Step 5: keystroke timings in the full shell (APP=, BENCH_DIR=)
    scripts/step10-capture.sh <name> <en|fr> <args>  # Step 10: capture a window of a copy with its own bundle id
    make clean
    scripts/make-icon.sh   # regenerates assets/AppIcon.icns from assets/icon/icon.png

`make app` copies the SwiftPM resource bundles (`FountainStudio_*.bundle`) into `Contents/Resources`,
where `Bundle.module` looks for them.


## Feedback batch 1 (owner trial)

- **Sidebars** (`SidebarLayout`, `SidebarResizeHandle`): the navigator and the inspector are resized by dragging their inner edge (resize cursor);
  defaults 272 / 340 (the mockup), min 220 / 280, max 480 / 560 and never more than 40 % of the window nor leaving the script column
  360 pt; stored app-wide (`layout.navigatorWidth`, `layout.inspectorWidth`), a double click on the edge resets. `MainArea` sizes itself from the
  editor alone (the floating bars are an overlay) so a narrow area never pushes the editor out of its column.
- **Live resize**: the page is centred in the text view, so a new width moves the text column; `FountainTextView.setFrameSize` asks for ONE
  viewport pass per run-loop turn (`columnMoved`), which makes the text follow the sheets during a window or sidebar drag.
- **Pointer and hover**: every clickable control uses `HandButtonStyle` (`.hand`, or `.handLift` where the control draws no hover of its own):
  pointing hand through `pointerStyle(.link)` (wins over the text view's I-beam cursor rects under the floating bars) and the lighter hover fill of
  the mockup. Tap-gesture rows use `.handCursor()`. Text fields keep the I-beam.
- **B / I / U** (`InlineFormatter`): adding a mark over text that already holds the same mark inside (a triple-clicked line with one bold word)
  first drops the inner delimiters; before, `**Un **x** y**` was written, which no parser reads as bold, so its stars were shown in formatted
  mode and every further click stacked more.

## Feedback batch 2

- **Sideways scroller** (`DeskScrollView`): the text view is as wide as the clip (never narrower than the sheet) and the scroller exists
  only while the magnified sheet does not fit. Both depend on the clip's width, which AppKit changes in `NSScrollView.tile()` (a scroller
  style flip overlay <-> legacy takes 15 pt after a mouse event, a scroller toggling, the zoom) without always announcing it as a bounds
  change. The controller now re-checks after every `tile()` (`onTile` -> `syncTextViewWidth`, re-entrancy guarded), so a document view
  wider than the clip, or a scroller left on while the sheet fits, cannot outlive the next layout of the scroll view.
  Witness: `WindowedLayoutTests.sheetThatFitsNeverGetsASidewaysScroller` (100 % and 125 %, width sequences, zoom steps, legacy style).
- **Stats tab** (`StatsTab`, mockup `fs-main.html#stats`): every figure is `session.analysis.digest` (`StatsDigest`), computed with the
  analysis (off the main actor, debounced like the navigator) from `calculateStatistics` of the production pagination. Core gained
  `CharacterStatistic.lines` and `ScreenplayStatistics.dialogueLineCount` (source lines of dialogue per speaker, from the parse; not in
  the CSV / JSON, which keep the reference shape). Scene colours come from `sceneColourKind` / `Theme.sceneColour`. The chart is a
  `Canvas` (one column per scene stays cheap at 1000 scenes) with the hover tooltip, click = `goTo(offset:)` like the navigator and the
  current scene outlined; acts are the shallowest section level. A character row opens its Bible sheet (the sheet covering the name or an
  alias; with none, the Bible's Characters tab filtered on the name). "Change..." opens Settings > General (the minutes-per-page row).
  Export CSV / JSON are `statisticsToCsv` / `statisticsToJson` of the same analysis through an `NSSavePanel`.
